#ifndef DONGWEN_CORE_D3D11_VIDEO_RENDERER_HPP_
#define DONGWEN_CORE_D3D11_VIDEO_RENDERER_HPP_

#ifdef _WIN32

#include <d3d11.h>
#include <d3d11_1.h>
#include <dxgi1_6.h>

#include <cstdint>
#include <mutex>

extern "C" {
#include <libavformat/avformat.h>
#include <libavutil/buffer.h>
#include <libavutil/frame.h>
}

#include "dongwen_core.h"
#include "hdr_dovi_metadata.hpp"

namespace dongwen {

struct HdrRenderTelemetry {
  double display_max_nits = 203.0;
  double sdr_white_nits = 203.0;
  bool monitor_hdr_enabled = false;
  bool hdr_passthrough_active = false;
  bool swapchain_active = false;
  bool dovi_rpu_active = false;
  int32_t dovi_profile = 0;
  double max_cll_nits = 0.0;
  double max_fall_nits = 0.0;
  double mastering_min_nits = 0.0;
  double mastering_max_nits = 0.0;
};

/**
 * Commercial-grade Windows D3D11.1 HDR10 / scRGB Passthrough & Dolby Vision P5/P8 GPU Renderer:
 * - Zero-copy 10-bit P010 & 8-bit NV12 D3D11VA hardware decode integration.
 * - Direct Flip-Model IDXGISwapChain4 output to a click-through HostWindow behind Flutter:
 *     * HDR display: R10G10B10A2_UNORM + DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 + SetHDRMetaData
 *       (with automatic fallback to R16G16B16A16_FLOAT scRGB G10_NONE_P709), preserving 1:1 original
 *       nits & dynamic range without 8-bit clamping.
 *     * SDR display: B8G8R8A8_UNORM + G22_NONE_P709 with dynamic RPU L1/L2 & ITU-R BT.2446a/Spline
 *       tone-mapping.
 * - Full HLSL SM5.0 Dolby Vision Profile 5 (IPTPQc2 + 1D Polynomial LUT + 3D MMR chroma reshaping)
 *   and Dolby Vision Profile 8 (BT.2020 PQ + RPU reshaping + L1/L2 dynamic trim).
 * - Seamless fallback to DXGI Shared Handle (B8G8R8A8_UNORM) when no presentation HWND is attached.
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
  AVBufferRef* hw_device_ctx() const { return hw_device_ctx_; }

  bool set_presentation_hwnd(HWND present_hwnd, HWND monitor_hwnd);
  void set_viewport(int32_t width, int32_t height, dw_video_fit_mode_t fit_mode);
  void set_hdr_output_mode(dw_hdr_output_mode_t mode);
  void set_tone_map_curve(dw_tone_map_curve_t curve);
  bool is_swapchain_active() const;

  bool render_frame(
      const AVStream* stream,
      const AVFrame* frame,
      dw_hdr_format_t hdr_format,
      const StaticHdrMetadata& static_hdr,
      int64_t pts_us,
      dw_gpu_surface_info_t* out_info,
      HdrRenderTelemetry* out_telemetry);

  bool get_surface_info(dw_gpu_surface_info_t* out_info) const;
  HdrRenderTelemetry get_telemetry() const;

  int32_t capture_low_res_rgba(
      int32_t target_w,
      int32_t target_h,
      uint8_t* out_rgba,
      int32_t buf_bytes);

 private:
  bool compile_shaders_locked();
  void refresh_display_hdr_info_locked();
  bool ensure_swapchain_locked(int32_t width, int32_t height, bool want_hdr);
  bool ensure_shared_output_texture_locked(int32_t width, int32_t height);
  bool upload_or_bind_frame_srvs_locked(
      const AVFrame* frame,
      ID3D11ShaderResourceView** out_srv_y,
      ID3D11ShaderResourceView** out_srv_uv,
      float* out_p010_scale,
      float* out_uv_max_u,
      float* out_uv_max_v);
  bool ensure_rpu_lut_locked(const HdrDoviFrameParams& params);
  bool draw_quad_to_rtv_locked(
      ID3D11RenderTargetView* rtv,
      int32_t target_w,
      int32_t target_h,
      int32_t video_w,
      int32_t video_h,
      dw_video_fit_mode_t fit,
      ID3D11ShaderResourceView* srv_y,
      ID3D11ShaderResourceView* srv_uv,
      float p010_scale,
      float uv_max_u,
      float uv_max_v,
      const HdrDoviFrameParams& params,
      int32_t shader_output_mode,
      double effective_src_peak_nits,
      double effective_dst_peak_nits);
  void update_swapchain_hdr10_metadata_locked(const HdrDoviFrameParams& params);
  void release_surfaces_locked();
  void release_swapchain_locked();

  mutable std::mutex mu_;
  bool initialized_{false};

  AVBufferRef* hw_device_ctx_{nullptr};
  ID3D11Device* device_{nullptr};
  ID3D11DeviceContext* device_ctx_{nullptr};

  void (*d3d_lock_)(void*){nullptr};
  void (*d3d_unlock_)(void*){nullptr};
  void* d3d_lock_ctx_{nullptr};

  // Compiled HLSL SM5.0 pipeline objects
  ID3D11VertexShader* vs_{nullptr};
  ID3D11PixelShader* ps_{nullptr};
  ID3D11SamplerState* linear_sampler_{nullptr};
  ID3D11Buffer* cb_main_{nullptr};
  ID3D11Buffer* cb_mmr_{nullptr};
  ID3D11RasterizerState* raster_state_{nullptr};

  // 1024x1 RGBA16_UNORM Dolby Vision RPU 1D Reshaping LUT
  ID3D11Texture2D* rpu_lut_tex_{nullptr};
  ID3D11ShaderResourceView* rpu_lut_srv_{nullptr};
  uint64_t uploaded_rpu_sig_{0};

  // Zero-copy / 10-bit P010 & 8-bit NV12 input surface cache
  ID3D11Texture2D* shader_in_tex_{nullptr};
  ID3D11Texture2D* sw_upload_staging_{nullptr};
  ID3D11ShaderResourceView* shader_srv_y_{nullptr};
  ID3D11ShaderResourceView* shader_srv_uv_{nullptr};
  DXGI_FORMAT shader_in_fmt_{DXGI_FORMAT_UNKNOWN};
  int32_t shader_in_w_{0};
  int32_t shader_in_h_{0};
  int32_t last_video_w_{0};
  int32_t last_video_h_{0};
  float last_p010_scale_{1.0f};
  float last_uv_max_u_{1.0f};
  float last_uv_max_v_{1.0f};
  HdrDoviFrameParams last_frame_params_{};

  // Presentation HWND + Flip-Model IDXGISwapChain4 (10-bit PQ / 16-bit scRGB / 8-bit SDR)
  HWND present_hwnd_{nullptr};
  HWND monitor_hwnd_{nullptr};
  IDXGISwapChain1* swap_chain_{nullptr};
  IDXGISwapChain4* swap_chain4_{nullptr};
  ID3D11RenderTargetView* swap_rtv_{nullptr};
  DXGI_FORMAT swap_format_{DXGI_FORMAT_UNKNOWN};
  int32_t swap_w_{0};
  int32_t swap_h_{0};
  bool swap_is_hdr_pq_{false};
  bool swap_is_hdr_scrgb_{false};
  uint64_t last_hdr_meta_hash_{0};

  int32_t viewport_w_{0};
  int32_t viewport_h_{0};
  dw_video_fit_mode_t fit_mode_{DW_FIT_CONTAIN};
  dw_hdr_output_mode_t hdr_output_mode_{DW_HDR_OUTPUT_AUTO_PASSTHROUGH};
  dw_tone_map_curve_t tone_map_curve_{DW_TONEMAP_AUTO};

  // Monitor HDR telemetry
  HMONITOR cached_monitor_{nullptr};
  uint64_t last_monitor_probe_seq_{0};
  bool monitor_hdr_enabled_{false};
  double monitor_max_nits_{203.0};
  double monitor_min_nits_{0.05};
  double monitor_sdr_white_nits_{203.0};
  double smoothed_scene_peak_nits_{1000.0};

  // Fallback DXGI Shared Texture (when no presentation HWND is attached)
  ID3D11Texture2D* shared_output_tex_{nullptr};
  ID3D11RenderTargetView* shared_output_rtv_{nullptr};
  HANDLE shared_handle_{nullptr};
  int32_t out_w_{0};
  int32_t out_h_{0};

  // On-demand low-res capture textures (for AI danmaku mask)
  ID3D11Texture2D* cap_rt_tex_{nullptr};
  ID3D11RenderTargetView* cap_rt_rtv_{nullptr};
  ID3D11Texture2D* cap_staging_tex_{nullptr};
  int32_t cap_w_{0};
  int32_t cap_h_{0};

  HdrRenderTelemetry telemetry_{};
  int64_t last_pts_us_{0};
  uint64_t frame_seq_{0};
};

}  // namespace dongwen

#endif  // _WIN32

#endif  // DONGWEN_CORE_D3D11_VIDEO_RENDERER_HPP_
