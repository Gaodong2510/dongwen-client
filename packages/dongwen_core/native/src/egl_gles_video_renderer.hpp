#ifndef DONGWEN_CORE_EGL_GLES_VIDEO_RENDERER_HPP_
#define DONGWEN_CORE_EGL_GLES_VIDEO_RENDERER_HPP_

#ifdef __ANDROID__

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <android/native_window.h>

#include <cstdint>
#include <mutex>
#include <vector>

extern "C" {
#include <libavformat/avformat.h>
#include <libavutil/frame.h>
}

#include "dongwen_core.h"
#include "hdr_dovi_metadata.hpp"

namespace dongwen {

struct AndroidHdrTelemetry {
  bool hdr_passthrough_active = false;
  bool surface_active = false;
  double display_max_nits = 203.0;
  int32_t dovi_profile = 0;
  bool dovi_rpu_active = false;
  double max_cll_nits = 0.0;
  double max_fall_nits = 0.0;
};

/**
 * Commercial Android EGL + OpenGL ES 3.0 10-bit HDR10 / Dolby Vision P5 & P8 Renderer:
 * - Supports 10-bit RGBA1010102 + EGL_GL_COLORSPACE_BT2020_PQ_EXT + SMPTE ST.2086 / CTA-861.3
 *   SurfaceFlinger HWC original-brightness HDR passthrough on HDR-capable Android displays.
 * - Automatic fallback to 8-bit dynamic ITU-R BT.2446a / Hermite Spline / Hable / Reinhard +
 *   Dolby Vision RPU Level 2 trim tone-mapped output on SDR screens.
 * - Full GPU Dolby Vision Profile 5 (IPTPQc2 -> PQ EOTF -> LMS -> BT.2020) and Profile 8
 *   1024-entry 16-bit RPU 1D LUT + 3D MMR cross-channel chroma reshaping in GLSL ES 3.00.
 * - Hardware-accelerated low-res RGBA frame capture for Android AI anti-face Danmaku masking.
 */
class EglGlesVideoRenderer {
 public:
  EglGlesVideoRenderer() = default;
  ~EglGlesVideoRenderer();

  EglGlesVideoRenderer(const EglGlesVideoRenderer&) = delete;
  EglGlesVideoRenderer& operator=(const EglGlesVideoRenderer&) = delete;

  bool initialize();
  void shutdown();
  bool is_initialized() const { return initialized_; }

  bool set_native_window(ANativeWindow* window);
  void set_viewport(int32_t width, int32_t height, dw_video_fit_mode_t fit_mode);
  void set_display_hdr_capabilities(
      bool hdr_supported,
      double max_nits,
      double min_nits,
      double sdr_white_nits);
  void set_hdr_output_mode(dw_hdr_output_mode_t mode);
  void set_tone_map_curve(dw_tone_map_curve_t curve);
  bool is_surface_active() const;

  bool render_frame(
      const AVStream* stream,
      const AVFrame* frame,
      dw_hdr_format_t hdr_fmt,
      const StaticHdrMetadata& static_hdr,
      int64_t pts_us,
      AndroidHdrTelemetry* out_telemetry);

  AndroidHdrTelemetry get_telemetry() const;

  int32_t capture_low_res_rgba(
      int32_t target_w,
      int32_t target_h,
      uint8_t* out_rgba,
      int32_t buf_bytes);

 private:
  bool ensure_egl_surface_locked(bool want_hdr_pq);
  void destroy_egl_surface_locked();
  bool ensure_gl_resources_locked();
  void release_gl_resources_locked();
  void apply_hdr10_egl_metadata_locked(const HdrDoviFrameParams& fp);
  bool upload_yuv_textures_locked(
      const AVFrame* frame,
      int32_t* out_layout_mode,
      float* out_bit_divisor,
      int32_t* out_luma_tw,
      int32_t* out_luma_th,
      int32_t* out_chroma_tw,
      int32_t* out_chroma_th);

  mutable std::mutex mu_;
  bool initialized_ = false;

  EGLDisplay egl_display_ = EGL_NO_DISPLAY;
  EGLConfig egl_cfg_sdr_ = nullptr;
  EGLConfig egl_cfg_hdr10_ = nullptr;
  EGLContext egl_ctx_sdr_ = EGL_NO_CONTEXT;
  EGLContext egl_ctx_hdr10_ = EGL_NO_CONTEXT;
  EGLContext active_ctx_ = EGL_NO_CONTEXT;
  EGLSurface egl_surface_ = EGL_NO_SURFACE;
  EGLSurface pbuffer_surface_ = EGL_NO_SURFACE;
  bool has_bt2020_pq_ext_ = false;
  bool has_smpte2086_ext_ = false;
  bool has_cta861_3_ext_ = false;
  bool surface_is_hdr_pq_ = false;

  ANativeWindow* window_ = nullptr;
  int32_t viewport_w_ = 1920;
  int32_t viewport_h_ = 1080;
  dw_video_fit_mode_t fit_mode_ = DW_FIT_CONTAIN;

  bool display_hdr_supported_ = false;
  double display_max_nits_ = 203.0;
  double display_min_nits_ = 0.05;
  double display_sdr_white_nits_ = 203.0;
  dw_hdr_output_mode_t hdr_output_mode_ = DW_HDR_OUTPUT_AUTO_PASSTHROUGH;
  dw_tone_map_curve_t tone_map_curve_ = DW_TONEMAP_AUTO;
  uint64_t last_hdr_meta_hash_ = 0;
  uint64_t uploaded_rpu_sig_ = 0;

  // GLES 3.0 resources (owned per active context)
  GLuint program_ = 0;
  GLuint vao_ = 0;
  GLuint tex_y_ = 0;
  GLuint tex_u_ = 0;
  GLuint tex_v_ = 0;
  GLuint tex_rpu_ = 0;
  int32_t tex_y_w_ = 0;
  int32_t tex_y_h_ = 0;
  int32_t tex_c_w_ = 0;
  int32_t tex_c_h_ = 0;
  int32_t tex_bytes_per_sample_ = 0;
  int32_t tex_is_semiplanar_ = 0;

  // Low-res capture cache updated opportunistically or via FBO
  GLuint cap_fbo_ = 0;
  GLuint cap_tex_ = 0;
  int32_t cap_w_ = 0;
  int32_t cap_h_ = 0;
  std::vector<uint8_t> latest_lowres_rgba_;
  int32_t latest_lowres_w_ = 0;
  int32_t latest_lowres_h_ = 0;

  AndroidHdrTelemetry telemetry_{};
};

}  // namespace dongwen

#endif  // __ANDROID__

#endif  // DONGWEN_CORE_EGL_GLES_VIDEO_RENDERER_HPP_
