#include "d3d11_video_renderer.hpp"

#ifdef _WIN32

#include <algorithm>
#include <cstring>

extern "C" {
#include <libavutil/hwcontext.h>
#include <libavutil/hwcontext_d3d11va.h>
}

#pragma comment(lib, "d3d11.lib")
#pragma comment(lib, "dxgi.lib")

namespace dongwen {

namespace {

template <typename T>
void safe_release(T** ptr) {
  if (ptr && *ptr) {
    (*ptr)->Release();
    *ptr = nullptr;
  }
}

AVPixelFormat normalize_sw_pix_fmt(AVPixelFormat fmt) {
  switch (fmt) {
    case AV_PIX_FMT_YUVJ420P:
      return AV_PIX_FMT_YUV420P;
    case AV_PIX_FMT_YUVJ422P:
      return AV_PIX_FMT_YUV422P;
    case AV_PIX_FMT_YUVJ444P:
      return AV_PIX_FMT_YUV444P;
    case AV_PIX_FMT_YUVJ440P:
      return AV_PIX_FMT_YUV440P;
    default:
      return fmt;
  }
}

class ScopedD3DLock {
 public:
  ScopedD3DLock(void (*lock_fn)(void*), void (*unlock_fn)(void*), void* ctx)
      : unlock_fn_(unlock_fn), ctx_(ctx) {
    if (lock_fn) lock_fn(ctx_);
  }
  ~ScopedD3DLock() {
    if (unlock_fn_) unlock_fn_(ctx_);
  }

 private:
  void (*unlock_fn_)(void*);
  void* ctx_;
};

}  // namespace

D3D11VideoRenderer::~D3D11VideoRenderer() { shutdown(); }

bool D3D11VideoRenderer::initialize() {
  std::lock_guard<std::mutex> lock(mu_);
  if (initialized_) return true;

  // Create a shared FFmpeg D3D11VA hardware device context backed by hardware GPU.
  AVBufferRef* dev_ref = nullptr;
  if (av_hwdevice_ctx_create(&dev_ref, AV_HWDEVICE_TYPE_D3D11VA, nullptr, nullptr, 0) < 0 ||
      !dev_ref) {
    return false;
  }

  auto* hw_dev = reinterpret_cast<AVHWDeviceContext*>(dev_ref->data);
  auto* d3d = hw_dev ? static_cast<AVD3D11VADeviceContext*>(hw_dev->hwctx) : nullptr;
  if (!d3d || !d3d->device || !d3d->device_context || !d3d->video_device || !d3d->video_context) {
    av_buffer_unref(&dev_ref);
    return false;
  }

  // Verify this is a real hardware adapter (not Microsoft Basic Render Driver on headless CI).
  IDXGIDevice* dxgi_dev = nullptr;
  IDXGIAdapter* adapter = nullptr;
  bool is_hardware_adapter = true;
  if (SUCCEEDED(d3d->device->QueryInterface(__uuidof(IDXGIDevice), reinterpret_cast<void**>(&dxgi_dev))) &&
      dxgi_dev) {
    if (SUCCEEDED(dxgi_dev->GetAdapter(&adapter)) && adapter) {
      DXGI_ADAPTER_DESC desc{};
      if (SUCCEEDED(adapter->GetDesc(&desc))) {
        // VendorId 0x1414 + DeviceId 0x8c = Microsoft Basic Render Driver (software WARP)
        if (desc.VendorId == 0x1414 && desc.DeviceId == 0x8c) {
          is_hardware_adapter = false;
        }
      }
      safe_release(&adapter);
    }
    safe_release(&dxgi_dev);
  }
  if (!is_hardware_adapter) {
    av_buffer_unref(&dev_ref);
    return false;
  }

  // Enable D3D11 multithread protection so ANGLE/FFmpeg/VideoProcessor can coexist safely.
  ID3D10Multithread* mt = nullptr;
  if (SUCCEEDED(d3d->device->QueryInterface(__uuidof(ID3D10Multithread), reinterpret_cast<void**>(&mt))) &&
      mt) {
    mt->SetMultithreadProtected(TRUE);
    safe_release(&mt);
  }

  hw_device_ctx_ = dev_ref;
  device_ = d3d->device;
  device_ctx_ = d3d->device_context;
  video_device_ = d3d->video_device;
  video_ctx_ = d3d->video_context;
  d3d_lock_ = d3d->lock;
  d3d_unlock_ = d3d->unlock;
  d3d_lock_ctx_ = d3d->lock_ctx;

  video_ctx_->QueryInterface(__uuidof(ID3D11VideoContext1), reinterpret_cast<void**>(&video_ctx1_));
  initialized_ = true;
  return true;
}

void D3D11VideoRenderer::release_surfaces_locked() {
  safe_release(&output_view_);
  safe_release(&shared_output_tex_);
  shared_handle_ = nullptr;
  out_w_ = 0;
  out_h_ = 0;

  safe_release(&vp_);
  safe_release(&vp_enum_);
  vp_in_w_ = vp_in_h_ = vp_out_w_ = vp_out_h_ = 0;

  safe_release(&sw_nv12_staging_);
  safe_release(&sw_nv12_gpu_);
  sw_nv12_w_ = sw_nv12_h_ = 0;

  safe_release(&sw_bgra_staging_);
  sw_bgra_w_ = sw_bgra_h_ = 0;
  if (sws_) {
    sws_freeContext(sws_);
    sws_ = nullptr;
  }
  sws_w_ = sws_h_ = 0;
  sws_fmt_ = AV_PIX_FMT_NONE;

  safe_release(&cap_rt_view_);
  safe_release(&cap_rt_tex_);
  safe_release(&cap_staging_tex_);
  cap_w_ = cap_h_ = 0;
}

void D3D11VideoRenderer::shutdown() {
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_) return;
  {
    ScopedD3DLock d3d_guard(d3d_lock_, d3d_unlock_, d3d_lock_ctx_);
    release_surfaces_locked();
    safe_release(&video_ctx1_);
  }
  device_ = nullptr;
  device_ctx_ = nullptr;
  video_device_ = nullptr;
  video_ctx_ = nullptr;
  d3d_lock_ = nullptr;
  d3d_unlock_ = nullptr;
  d3d_lock_ctx_ = nullptr;
  if (hw_device_ctx_) {
    av_buffer_unref(&hw_device_ctx_);
    hw_device_ctx_ = nullptr;
  }
  initialized_ = false;
  frame_seq_ = 0;
}

bool D3D11VideoRenderer::ensure_output_texture_locked(int32_t width, int32_t height) {
  if (shared_output_tex_ && output_view_ && shared_handle_ &&
      out_w_ == width && out_h_ == height) {
    return true;
  }

  safe_release(&output_view_);
  safe_release(&shared_output_tex_);
  shared_handle_ = nullptr;
  out_w_ = 0;
  out_h_ = 0;

  D3D11_TEXTURE2D_DESC desc{};
  desc.Width = static_cast<UINT>(width);
  desc.Height = static_cast<UINT>(height);
  desc.MipLevels = 1;
  desc.ArraySize = 1;
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.SampleDesc.Count = 1;
  desc.Usage = D3D11_USAGE_DEFAULT;
  desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
  desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;

  if (FAILED(device_->CreateTexture2D(&desc, nullptr, &shared_output_tex_)) || !shared_output_tex_) {
    return false;
  }

  IDXGIResource* res = nullptr;
  if (FAILED(shared_output_tex_->QueryInterface(__uuidof(IDXGIResource), reinterpret_cast<void**>(&res))) ||
      !res) {
    safe_release(&shared_output_tex_);
    return false;
  }
  const HRESULT h_hr = res->GetSharedHandle(&shared_handle_);
  safe_release(&res);
  if (FAILED(h_hr) || !shared_handle_) {
    safe_release(&shared_output_tex_);
    shared_handle_ = nullptr;
    return false;
  }

  out_w_ = width;
  out_h_ = height;
  return true;
}

bool D3D11VideoRenderer::ensure_video_processor_locked(
    int32_t in_w, int32_t in_h, int32_t out_w, int32_t out_h) {
  if (vp_ && vp_enum_ && output_view_ &&
      vp_in_w_ == in_w && vp_in_h_ == in_h &&
      vp_out_w_ == out_w && vp_out_h_ == out_h) {
    return true;
  }

  safe_release(&output_view_);
  safe_release(&vp_);
  safe_release(&vp_enum_);

  D3D11_VIDEO_PROCESSOR_CONTENT_DESC content{};
  content.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
  content.InputWidth = static_cast<UINT>(in_w);
  content.InputHeight = static_cast<UINT>(in_h);
  content.OutputWidth = static_cast<UINT>(out_w);
  content.OutputHeight = static_cast<UINT>(out_h);
  content.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;

  if (FAILED(video_device_->CreateVideoProcessorEnumerator(&content, &vp_enum_)) || !vp_enum_) {
    return false;
  }
  if (FAILED(video_device_->CreateVideoProcessor(vp_enum_, 0, &vp_)) || !vp_) {
    safe_release(&vp_enum_);
    return false;
  }

  D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC ov_desc{};
  ov_desc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
  ov_desc.Texture2D.MipSlice = 0;
  if (FAILED(video_device_->CreateVideoProcessorOutputView(
          shared_output_tex_, vp_enum_, &ov_desc, &output_view_)) ||
      !output_view_) {
    safe_release(&vp_);
    safe_release(&vp_enum_);
    return false;
  }

  vp_in_w_ = in_w;
  vp_in_h_ = in_h;
  vp_out_w_ = out_w;
  vp_out_h_ = out_h;
  return true;
}

bool D3D11VideoRenderer::ensure_sw_nv12_textures_locked(int32_t width, int32_t height) {
  if (sw_nv12_staging_ && sw_nv12_gpu_ && sw_nv12_w_ == width && sw_nv12_h_ == height) {
    return true;
  }
  safe_release(&sw_nv12_staging_);
  safe_release(&sw_nv12_gpu_);
  sw_nv12_w_ = sw_nv12_h_ = 0;

  D3D11_TEXTURE2D_DESC gpu_desc{};
  gpu_desc.Width = static_cast<UINT>(width);
  gpu_desc.Height = static_cast<UINT>(height);
  gpu_desc.MipLevels = 1;
  gpu_desc.ArraySize = 1;
  gpu_desc.Format = DXGI_FORMAT_NV12;
  gpu_desc.SampleDesc.Count = 1;
  gpu_desc.Usage = D3D11_USAGE_DEFAULT;
  gpu_desc.BindFlags = D3D11_BIND_DECODER;  // widely accepted as VideoProcessor input

  if (FAILED(device_->CreateTexture2D(&gpu_desc, nullptr, &sw_nv12_gpu_))) {
    // Fallback without D3D11_BIND_DECODER if driver prefers shader resource bind flag
    gpu_desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    if (FAILED(device_->CreateTexture2D(&gpu_desc, nullptr, &sw_nv12_gpu_))) {
      return false;
    }
  }

  D3D11_TEXTURE2D_DESC stg_desc = gpu_desc;
  stg_desc.Usage = D3D11_USAGE_STAGING;
  stg_desc.BindFlags = 0;
  stg_desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
  if (FAILED(device_->CreateTexture2D(&stg_desc, nullptr, &sw_nv12_staging_))) {
    safe_release(&sw_nv12_gpu_);
    return false;
  }

  sw_nv12_w_ = width;
  sw_nv12_h_ = height;
  return true;
}

bool D3D11VideoRenderer::ensure_sw_bgra_staging_locked(int32_t width, int32_t height) {
  if (sw_bgra_staging_ && sw_bgra_w_ == width && sw_bgra_h_ == height) {
    return true;
  }
  safe_release(&sw_bgra_staging_);
  sw_bgra_w_ = sw_bgra_h_ = 0;

  D3D11_TEXTURE2D_DESC desc{};
  desc.Width = static_cast<UINT>(width);
  desc.Height = static_cast<UINT>(height);
  desc.MipLevels = 1;
  desc.ArraySize = 1;
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.SampleDesc.Count = 1;
  desc.Usage = D3D11_USAGE_STAGING;
  desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
  if (FAILED(device_->CreateTexture2D(&desc, nullptr, &sw_bgra_staging_))) {
    return false;
  }
  sw_bgra_w_ = width;
  sw_bgra_h_ = height;
  return true;
}

void D3D11VideoRenderer::configure_color_space_locked(dw_hdr_format_t hdr_format, int32_t height) {
  if (!vp_) return;
  if (video_ctx1_) {
    DXGI_COLOR_SPACE_TYPE in_cs = (height >= 720)
                                      ? DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709
                                      : DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P601;
    switch (hdr_format) {
      case DW_HDR_HDR10:
      case DW_HDR_HDR10_PLUS:
      case DW_HDR_DOVI_P7:
      case DW_HDR_DOVI_P8:
      case DW_HDR_DOVI_OTHER:
        in_cs = DXGI_COLOR_SPACE_YCBCR_STUDIO_G2084_LEFT_P2020;
        break;
      case DW_HDR_HLG:
        in_cs = DXGI_COLOR_SPACE_YCBCR_STUDIO_GHLG_TOPLEFT_P2020;
        break;
      default:
        break;
    }
    video_ctx1_->VideoProcessorSetStreamColorSpace1(vp_, 0, in_cs);
    video_ctx1_->VideoProcessorSetOutputColorSpace1(vp_, DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709);
  } else {
    D3D11_VIDEO_PROCESSOR_COLOR_SPACE cs{};
    cs.Usage = 0;  // playback
    cs.RGB_Range = 0;
    cs.YCbCr_Matrix = (height >= 720) ? 1 : 0;  // BT.709 vs BT.601
    cs.YCbCr_xvYCC = 0;
    cs.Nominal_Range = D3D11_VIDEO_PROCESSOR_NOMINAL_RANGE_16_235;
    video_ctx_->VideoProcessorSetStreamColorSpace(vp_, 0, &cs);
  }
}

bool D3D11VideoRenderer::render_frame(
    const AVFrame* frame,
    dw_hdr_format_t hdr_format,
    int64_t pts_us,
    dw_gpu_surface_info_t* out_info) {
  if (!frame || frame->width <= 0 || frame->height <= 0) return false;
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_) return false;

  const int32_t w = frame->width;
  const int32_t h = frame->height;

  ScopedD3DLock d3d_guard(d3d_lock_, d3d_unlock_, d3d_lock_ctx_);

  if (!ensure_output_texture_locked(w, h)) {
    return false;
  }

  bool ok = false;

  // Path 1 (Fastest — ZERO CPU copy): D3D11VA hardware surface direct VideoProcessorBlt!
  if (frame->format == AV_PIX_FMT_D3D11 && frame->data[0]) {
    auto* in_tex = reinterpret_cast<ID3D11Texture2D*>(frame->data[0]);
    const UINT array_slice = static_cast<UINT>(reinterpret_cast<intptr_t>(frame->data[1]));
    D3D11_TEXTURE2D_DESC in_desc{};
    in_tex->GetDesc(&in_desc);
    const int32_t in_w = static_cast<int32_t>(in_desc.Width);
    const int32_t in_h = static_cast<int32_t>(in_desc.Height);

    if (ensure_video_processor_locked(in_w, in_h, w, h)) {
      D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC iv_desc{};
      iv_desc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
      iv_desc.Texture2D.MipSlice = 0;
      iv_desc.Texture2D.ArraySlice = array_slice;

      ID3D11VideoProcessorInputView* in_view = nullptr;
      if (SUCCEEDED(video_device_->CreateVideoProcessorInputView(in_tex, vp_enum_, &iv_desc, &in_view)) &&
          in_view) {
        RECT src_rc{0, 0, w, h};
        RECT dst_rc{0, 0, w, h};
        video_ctx_->VideoProcessorSetStreamSourceRect(vp_, 0, TRUE, &src_rc);
        video_ctx_->VideoProcessorSetStreamDestRect(vp_, 0, TRUE, &dst_rc);
        video_ctx_->VideoProcessorSetOutputTargetRect(vp_, TRUE, &dst_rc);
        video_ctx_->VideoProcessorSetStreamAutoProcessingMode(vp_, 0, FALSE);
        configure_color_space_locked(hdr_format, h);

        D3D11_VIDEO_PROCESSOR_STREAM stream{};
        stream.Enable = TRUE;
        stream.pInputSurface = in_view;
        ok = SUCCEEDED(video_ctx_->VideoProcessorBlt(vp_, output_view_, 0, 1, &stream));
        safe_release(&in_view);
      }
    }
  } else {
    // Path 2 (Software-decoded 8-bit YUV420P / NV12): upload compact 1.5 BPP NV12 & convert on GPU!
    const AVPixelFormat norm_fmt = normalize_sw_pix_fmt(static_cast<AVPixelFormat>(frame->format));
    if ((norm_fmt == AV_PIX_FMT_YUV420P || norm_fmt == AV_PIX_FMT_NV12) &&
        (w % 2 == 0) && (h % 2 == 0) &&
        ensure_sw_nv12_textures_locked(w, h) &&
        ensure_video_processor_locked(w, h, w, h)) {
      D3D11_MAPPED_SUBRESOURCE mapped{};
      if (SUCCEEDED(device_ctx_->Map(sw_nv12_staging_, 0, D3D11_MAP_WRITE, 0, &mapped)) && mapped.pData) {
        uint8_t* dst_y = static_cast<uint8_t*>(mapped.pData);
        const int32_t dst_pitch = static_cast<int32_t>(mapped.RowPitch);
        // Copy Y plane
        for (int32_t y = 0; y < h; ++y) {
          std::memcpy(
              dst_y + static_cast<size_t>(y) * dst_pitch,
              frame->data[0] + static_cast<size_t>(y) * frame->linesize[0],
              static_cast<size_t>(w));
        }
        // Copy / interleave UV plane
        uint8_t* dst_uv = dst_y + static_cast<size_t>(h) * dst_pitch;
        const int32_t uv_h = h / 2;
        if (norm_fmt == AV_PIX_FMT_NV12) {
          for (int32_t y = 0; y < uv_h; ++y) {
            std::memcpy(
                dst_uv + static_cast<size_t>(y) * dst_pitch,
                frame->data[1] + static_cast<size_t>(y) * frame->linesize[1],
                static_cast<size_t>(w));
          }
        } else {
          const int32_t uv_w = w / 2;
          for (int32_t y = 0; y < uv_h; ++y) {
            const uint8_t* u_row = frame->data[1] + static_cast<size_t>(y) * frame->linesize[1];
            const uint8_t* v_row = frame->data[2] + static_cast<size_t>(y) * frame->linesize[2];
            uint8_t* d_row = dst_uv + static_cast<size_t>(y) * dst_pitch;
            for (int32_t x = 0; x < uv_w; ++x) {
              d_row[x * 2] = u_row[x];
              d_row[x * 2 + 1] = v_row[x];
            }
          }
        }
        device_ctx_->Unmap(sw_nv12_staging_, 0);
        device_ctx_->CopyResource(sw_nv12_gpu_, sw_nv12_staging_);

        D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC iv_desc{};
        iv_desc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
        ID3D11VideoProcessorInputView* in_view = nullptr;
        if (SUCCEEDED(video_device_->CreateVideoProcessorInputView(sw_nv12_gpu_, vp_enum_, &iv_desc, &in_view)) &&
            in_view) {
          RECT rc{0, 0, w, h};
          video_ctx_->VideoProcessorSetStreamSourceRect(vp_, 0, TRUE, &rc);
          video_ctx_->VideoProcessorSetStreamDestRect(vp_, 0, TRUE, &rc);
          video_ctx_->VideoProcessorSetOutputTargetRect(vp_, TRUE, &rc);
          video_ctx_->VideoProcessorSetStreamAutoProcessingMode(vp_, 0, FALSE);
          configure_color_space_locked(hdr_format, h);

          D3D11_VIDEO_PROCESSOR_STREAM stream{};
          stream.Enable = TRUE;
          stream.pInputSurface = in_view;
          ok = SUCCEEDED(video_ctx_->VideoProcessorBlt(vp_, output_view_, 0, 1, &stream));
          safe_release(&in_view);
        }
      }
    }

    // Path 3 (Universal software fallback — e.g. 10-bit SW HEVC/AV1, YUV444P, odd dimensions):
    // Single-pass sws_scale straight into mapped BGRA staging texture -> GPU CopyResource.
    if (!ok && ensure_sw_bgra_staging_locked(w, h)) {
      if (!sws_ || sws_w_ != w || sws_h_ != h || sws_fmt_ != norm_fmt) {
        if (sws_) sws_freeContext(sws_);
        sws_ = sws_getContext(
            w, h, norm_fmt, w, h, AV_PIX_FMT_BGRA,
            SWS_FAST_BILINEAR, nullptr, nullptr, nullptr);
        sws_w_ = w;
        sws_h_ = h;
        sws_fmt_ = norm_fmt;
      }
      if (sws_) {
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (SUCCEEDED(device_ctx_->Map(sw_bgra_staging_, 0, D3D11_MAP_WRITE, 0, &mapped)) && mapped.pData) {
          uint8_t* dst_planes[4] = {static_cast<uint8_t*>(mapped.pData), nullptr, nullptr, nullptr};
          int dst_linesize[4] = {static_cast<int>(mapped.RowPitch), 0, 0, 0};
          sws_scale(sws_, frame->data, frame->linesize, 0, h, dst_planes, dst_linesize);
          device_ctx_->Unmap(sw_bgra_staging_, 0);
          device_ctx_->CopyResource(shared_output_tex_, sw_bgra_staging_);
          ok = true;
        }
      }
    }
  }

  if (!ok) return false;

  // Flush D3D11 command queue so ANGLE sees the completed shared texture immediately.
  device_ctx_->Flush();
  last_pts_us_ = pts_us;
  ++frame_seq_;

  if (out_info) {
    out_info->shared_handle = shared_handle_;
    out_info->width = out_w_;
    out_info->height = out_h_;
    out_info->pts_us = last_pts_us_;
    out_info->frame_seq = frame_seq_;
  }
  return true;
}

bool D3D11VideoRenderer::get_surface_info(dw_gpu_surface_info_t* out_info) const {
  if (!out_info) return false;
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_ || !shared_handle_ || frame_seq_ == 0 || out_w_ <= 0 || out_h_ <= 0) {
    return false;
  }
  out_info->shared_handle = shared_handle_;
  out_info->width = out_w_;
  out_info->height = out_h_;
  out_info->pts_us = last_pts_us_;
  out_info->frame_seq = frame_seq_;
  return true;
}

int32_t D3D11VideoRenderer::capture_low_res_rgba(
    int32_t target_w,
    int32_t target_h,
    uint8_t* out_rgba,
    int32_t buf_bytes) {
  if (target_w <= 0 || target_h <= 0 || !out_rgba) return -1;
  const int64_t needed = static_cast<int64_t>(target_w) * static_cast<int64_t>(target_h) * 4;
  if (buf_bytes < needed) return -2;

  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_ || !shared_output_tex_ || frame_seq_ == 0 || out_w_ <= 0 || out_h_ <= 0) {
    return 0;
  }

  ScopedD3DLock d3d_guard(d3d_lock_, d3d_unlock_, d3d_lock_ctx_);

  // Allocate tiny on-demand GPU downscale target + staging buffer (e.g. 256x144 = 144KB).
  if (!cap_rt_tex_ || !cap_staging_tex_ || cap_w_ != target_w || cap_h_ != target_h) {
    safe_release(&cap_rt_view_);
    safe_release(&cap_rt_tex_);
    safe_release(&cap_staging_tex_);
    cap_w_ = cap_h_ = 0;

    D3D11_TEXTURE2D_DESC rt_desc{};
    rt_desc.Width = static_cast<UINT>(target_w);
    rt_desc.Height = static_cast<UINT>(target_h);
    rt_desc.MipLevels = 1;
    rt_desc.ArraySize = 1;
    rt_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    rt_desc.SampleDesc.Count = 1;
    rt_desc.Usage = D3D11_USAGE_DEFAULT;
    rt_desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    if (FAILED(device_->CreateTexture2D(&rt_desc, nullptr, &cap_rt_tex_))) return -3;

    D3D11_TEXTURE2D_DESC stg_desc = rt_desc;
    stg_desc.Usage = D3D11_USAGE_STAGING;
    stg_desc.BindFlags = 0;
    stg_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    if (FAILED(device_->CreateTexture2D(&stg_desc, nullptr, &cap_staging_tex_))) {
      safe_release(&cap_rt_tex_);
      return -3;
    }
    cap_w_ = target_w;
    cap_h_ = target_h;
  }

  D3D11_VIDEO_PROCESSOR_CONTENT_DESC cdesc{};
  cdesc.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
  cdesc.InputWidth = static_cast<UINT>(out_w_);
  cdesc.InputHeight = static_cast<UINT>(out_h_);
  cdesc.OutputWidth = static_cast<UINT>(target_w);
  cdesc.OutputHeight = static_cast<UINT>(target_h);
  cdesc.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;

  ID3D11VideoProcessorEnumerator* c_enum = nullptr;
  ID3D11VideoProcessor* c_vp = nullptr;
  ID3D11VideoProcessorInputView* in_v = nullptr;
  ID3D11VideoProcessorOutputView* out_v = nullptr;

  bool blitted = false;
  if (SUCCEEDED(video_device_->CreateVideoProcessorEnumerator(&cdesc, &c_enum)) && c_enum &&
      SUCCEEDED(video_device_->CreateVideoProcessor(c_enum, 0, &c_vp)) && c_vp) {
    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC iv{};
    iv.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC ov{};
    ov.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    if (SUCCEEDED(video_device_->CreateVideoProcessorInputView(shared_output_tex_, c_enum, &iv, &in_v)) &&
        SUCCEEDED(video_device_->CreateVideoProcessorOutputView(cap_rt_tex_, c_enum, &ov, &out_v))) {
      D3D11_VIDEO_PROCESSOR_STREAM st{};
      st.Enable = TRUE;
      st.pInputSurface = in_v;
      blitted = SUCCEEDED(video_ctx_->VideoProcessorBlt(c_vp, out_v, 0, 1, &st));
    }
  }
  safe_release(&out_v);
  safe_release(&in_v);
  safe_release(&c_vp);
  safe_release(&c_enum);
  if (!blitted) return -4;

  device_ctx_->CopyResource(cap_staging_tex_, cap_rt_tex_);
  D3D11_MAPPED_SUBRESOURCE mapped{};
  if (FAILED(device_ctx_->Map(cap_staging_tex_, 0, D3D11_MAP_READ, 0, &mapped)) || !mapped.pData) {
    return -5;
  }
  for (int32_t y = 0; y < target_h; ++y) {
    const uint8_t* src = static_cast<const uint8_t*>(mapped.pData) + static_cast<size_t>(y) * mapped.RowPitch;
    uint8_t* dst = out_rgba + static_cast<size_t>(y) * target_w * 4;
    for (int32_t x = 0; x < target_w; ++x) {
      // BGRA -> RGBA
      dst[x * 4 + 0] = src[x * 4 + 2];
      dst[x * 4 + 1] = src[x * 4 + 1];
      dst[x * 4 + 2] = src[x * 4 + 0];
      dst[x * 4 + 3] = 255;
    }
  }
  device_ctx_->Unmap(cap_staging_tex_, 0);
  return 1;
}

}  // namespace dongwen

#endif  // _WIN32
