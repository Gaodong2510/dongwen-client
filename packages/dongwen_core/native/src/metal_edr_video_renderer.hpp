#ifndef DONGWEN_CORE_METAL_EDR_VIDEO_RENDERER_HPP_
#define DONGWEN_CORE_METAL_EDR_VIDEO_RENDERER_HPP_

#ifdef __APPLE__

#include <cstdint>
#include <memory>
#include <mutex>

extern "C" {
#include <libavformat/avformat.h>
#include <libavutil/frame.h>
}

#include "dongwen_core.h"
#include "hdr_dovi_metadata.hpp"

namespace dongwen {

struct AppleEdrTelemetry {
  bool hdr_passthrough_active = false;
  bool layer_active = false;
  double display_max_nits = 203.0;
  int32_t dovi_profile = 0;
  bool dovi_rpu_active = false;
  double max_cll_nits = 0.0;
  double max_fall_nits = 0.0;
};

/**
 * Commercial Apple Metal + Extended Dynamic Range (EDR) HDR10 & Dolby Vision P5 / P8 Renderer:
 * - Zero-copy VideoToolbox CVPixelBuffer (10-bit P010 'x420' / 8-bit NV12 '420v') binding via
 *   CVMetalTextureCache, plus direct MTLTexture upload for software-decoded YUV420P10LE / YUV420P.
 * - Full Metal Shading Language (MSL) Dolby Vision Profile 5 (IPTPQc2 -> PQ EOTF -> LMS -> BT.2020)
 *   and Profile 8 1024-entry 16-bit RPU 1D polynomial LUT + 3D MMR chroma reshaping.
 * - True Apple XDR / OLED EDR output on CAMetalLayer (.rgba16Float + ExtendedLinearITUR_2020 +
 *   CAEDRMetadata.HDR10Metadata with opticalOutputScale = 203 nits), restoring exact original
 *   cinema peak brightness up to screen EDR headroom without clipping!
 */
class MetalEdrVideoRenderer {
 public:
  MetalEdrVideoRenderer();
  ~MetalEdrVideoRenderer();

  MetalEdrVideoRenderer(const MetalEdrVideoRenderer&) = delete;
  MetalEdrVideoRenderer& operator=(const MetalEdrVideoRenderer&) = delete;

  bool initialize();
  void shutdown();
  bool is_initialized() const;

  bool set_metal_layer(void* ca_metal_layer);
  void set_viewport(int32_t width, int32_t height, dw_video_fit_mode_t fit_mode);
  void set_display_hdr_capabilities(
      bool hdr_supported,
      double max_nits,
      double min_nits,
      double sdr_white_nits);
  void set_hdr_output_mode(dw_hdr_output_mode_t mode);
  void set_tone_map_curve(dw_tone_map_curve_t curve);
  bool is_layer_active() const;

  bool render_frame(
      const AVStream* stream,
      const AVFrame* frame,
      dw_hdr_format_t hdr_fmt,
      const StaticHdrMetadata& static_hdr,
      int64_t pts_us,
      AppleEdrTelemetry* out_telemetry);

  AppleEdrTelemetry get_telemetry() const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace dongwen

#endif  // __APPLE__

#endif  // DONGWEN_CORE_METAL_EDR_VIDEO_RENDERER_HPP_
