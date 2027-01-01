#ifndef DONGWEN_CORE_D3D11_VIDEO_RENDERER_HPP_
#define DONGWEN_CORE_D3D11_VIDEO_RENDERER_HPP_

#ifdef _WIN32

#include <d3d11.h>
#include <d3d11_1.h>
#include <dxgi1_2.h>

#include <cstdint>
#include <mutex>

extern "C" {
#include <libavutil/buffer.h>
#include <libavutil/frame.h>
#include <libswscale/swscale.h>
}

#include "dongwen_core.h"

namespace dongwen {

/**
 * Commercial-grade Windows D3D11 Zero-Copy GPU Video Renderer:
 * - Owns a shared FFmpeg AV_HWDEVICE_TYPE_D3D11VA device context so D3D11VA decoded
 *   NV12 / 10-bit P010 surfaces are blitted directly on GPU via ID3D11VideoProcessor
 *   with ZERO CPU readback.
 * - Exports a single stable DXGI Shared Handle (DXGI_FORMAT_B8G8R8A8_UNORM) directly
 *   consumed by Flutter Windows GpuSurfaceTexture (ANGLE EGL_D3D_TEXTURE_2D_SHARE_HANDLE_ANGLE).
 * - Handles BT.601 / BT.709 / BT.2020 HDR10 PQ / HLG color-space conversion on GPU.
 * - Supports on-demand low-res (e.g. 256x144) GPU downscale readback for AI danmaku mask.
 */
class D3D11VideoRenderer {
 public:
  D3D11VideoRenderer() = default;
  ~D3D11VideoRenderer();

  D3D11VideoRenderer(const D3D11VideoRenderer&) = delete;
  D3D11VideoRenderer& operator=(const D3D11VideoRenderer&) = delete;

  bool initialize();
  void shutdown();

  bool is_initialized() const { return initialized_; }

  /**
   * Returns a borrowed FFmpeg AV_HWDEVICE_TYPE_D3D11VA buffer ref (caller must av_buffer_ref).
   * Sharing this exact device context allows D3D11VA decoder frames to blit zero-copy.
   */
  AVBufferRef* hw_device_ctx() const { return hw_device_ctx_; }

  /**
   * Renders an AVFrame (either AV_PIX_FMT_D3D11 zero-copy HW surface or CPU software frame)
   * into the shared DXGI output texture and flushes GPU commands.
   */
  bool render_frame(
      const AVFrame* frame,
      dw_hdr_format_t hdr_format,
      int64_t pts_us,
      dw_gpu_surface_info_t* out_info);

  bool get_surface_info(dw_gpu_surface_info_t* out_info) const;

  /**
   * On-demand GPU downscale + tiny staging readback for AI danmaku mask (zero per-frame cost).
   */
  int32_t capture_low_res_rgba(
      int32_t target_w,
      int32_t target_h,
      uint8_t* out_rgba,
      int32_t buf_bytes);

 private:
  bool ensure_output_texture_locked(int32_t width, int32_t height);
  bool ensure_video_processor_locked(int32_t in_w, int32_t in_h, int32_t out_w, int32_t out_h);
  bool ensure_sw_nv12_textures_locked(int32_t width, int32_t height);
  bool ensure_sw_bgra_staging_locked(int32_t width, int32_t height);
  void configure_color_space_locked(dw_hdr_format_t hdr_format, int32_t height);
  void release_surfaces_locked();

  mutable std::mutex mu_;
  bool initialized_{false};

  AVBufferRef* hw_device_ctx_{nullptr};
  ID3D11Device* device_{nullptr};
  ID3D11DeviceContext* device_ctx_{nullptr};
  ID3D11VideoDevice* video_device_{nullptr};
  ID3D11VideoContext* video_ctx_{nullptr};
  ID3D11VideoContext1* video_ctx1_{nullptr};

  void (*d3d_lock_)(void*){nullptr};
  void (*d3d_unlock_)(void*){nullptr};
  void* d3d_lock_ctx_{nullptr};

  ID3D11Texture2D* shared_output_tex_{nullptr};
  ID3D11VideoProcessorOutputView* output_view_{nullptr};
  HANDLE shared_handle_{nullptr};
  int32_t out_w_{0};
  int32_t out_h_{0};

  ID3D11VideoProcessorEnumerator* vp_enum_{nullptr};
  ID3D11VideoProcessor* vp_{nullptr};
  int32_t vp_in_w_{0};
  int32_t vp_in_h_{0};
  int32_t vp_out_w_{0};
  int32_t vp_out_h_{0};

  // Software-decode upload helpers (used only if codec falls back to CPU decode).
  ID3D11Texture2D* sw_nv12_staging_{nullptr};
  ID3D11Texture2D* sw_nv12_gpu_{nullptr};
  int32_t sw_nv12_w_{0};
  int32_t sw_nv12_h_{0};

  ID3D11Texture2D* sw_bgra_staging_{nullptr};
  int32_t sw_bgra_w_{0};
  int32_t sw_bgra_h_{0};
  SwsContext* sws_{nullptr};
  int32_t sws_w_{0};
  int32_t sws_h_{0};
  AVPixelFormat sws_fmt_{AV_PIX_FMT_NONE};

  // On-demand low-res capture textures.
  ID3D11Texture2D* cap_rt_tex_{nullptr};
  ID3D11VideoProcessorOutputView* cap_rt_view_{nullptr};
  ID3D11Texture2D* cap_staging_tex_{nullptr};
  int32_t cap_w_{0};
  int32_t cap_h_{0};

  int64_t last_pts_us_{0};
  uint64_t frame_seq_{0};
};

}  // namespace dongwen

#endif  // _WIN32

#endif  // DONGWEN_CORE_D3D11_VIDEO_RENDERER_HPP_
