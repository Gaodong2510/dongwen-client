#ifndef DONGWEN_CORE_HDR_DOVI_METADATA_HPP_
#define DONGWEN_CORE_HDR_DOVI_METADATA_HPP_

#include <array>
#include <cstdint>

extern "C" {
#include <libavformat/avformat.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/frame.h>
}

#include "dongwen_core.h"

namespace dongwen {

/**
 * ST.2084 PQ EOTF / Inverse OETF utilities (1.0 linear = 10,000 cd/m^2).
 */
double st2084_pq_to_linear(double pq_norm);
double st2084_linear_to_pq(double lin_norm);
double dovi_pq12_to_nits(uint16_t pq12);

struct StaticHdrMetadata {
  double max_cll_nits = 0.0;
  double max_fall_nits = 0.0;
  double mastering_min_nits = 0.0;
  double mastering_max_nits = 0.0;
  // Mastering primaries in CIE 1931 xy (R, G, B, WhitePoint)
  float primaries_xy[8] = {0.708f, 0.292f, 0.170f, 0.797f, 0.131f, 0.046f, 0.3127f, 0.3290f};
  bool has_mastering = false;
  bool has_cll = false;
};

struct DoviMmrPieceGpu {
  float pivot_low = 0.0f;
  float pivot_high = 1.0f;
  int32_t order = 0;  // 0 = disabled (use 1D LUT), 1..3 = MMR order
  float constant = 0.0f;
  // 3 orders x 7 basis terms = 21 coefficients (padded to 24 floats for 16-byte HLSL alignment)
  float coeff[24] = {};
};

/**
 * Complete per-frame HDR10 / HLG / Dolby Vision P5 & P8 color pipeline descriptor.
 * Evaluated directly by D3D11 HLSL pixel shader and unit-tested cross-platform.
 */
struct HdrDoviFrameParams {
  dw_hdr_format_t hdr_format = DW_HDR_NONE;
  int32_t dovi_profile = 0;
  bool has_dovi_rpu = false;
  bool is_dovi_ipt_pq = false;  // True for Dolby Vision Profile 5 (IPTPQc2)
  bool input_full_range = false;

  // Dynamic & static luminance telemetry in cd/m^2 (nits)
  double source_min_nits = 0.005;
  double source_max_nits = 1000.0;
  double scene_max_nits = 0.0;   // RPU L1 max_pq or MaxCLL
  double scene_avg_nits = 0.0;   // RPU L1 avg_pq or MaxFALL

  // Dolby Vision Level 2 / Level 8 creative trim (normalized [-1, 1] adjustments)
  float trim_slope = 0.0f;
  float trim_offset = 0.0f;
  float trim_power = 0.0f;
  float trim_chroma_weight = 0.0f;
  float trim_saturation_gain = 0.0f;
  bool has_l2_trim = false;

  // Step 1 (before PQ linearization): nonlinear YCC / IPT -> RGB' / LMS'
  float ycc_offset[3] = {0.0f, 0.5f, 0.5f};
  float ycc_to_rgb_matrix[9] = {
      1.0f, 0.0f,     1.4746f,
      1.0f, -0.16455f, -0.57135f,
      1.0f, 1.8814f,  0.0f,
  };

  // Step 2 (after PQ linearization): linear LMS -> linear BT.2020 RGB (Identity for P8/HDR10)
  float linear_lms_to_bt2020[9] = {
      1.0f, 0.0f, 0.0f,
      0.0f, 1.0f, 0.0f,
      0.0f, 0.0f, 1.0f,
  };

  // 1024-entry 16-bit RGBA (R=ch0, G=ch1, B=ch2, A=65535) RPU Polynomial Reshaping 1D LUT
  bool reshape_active = false;
  uint64_t rpu_signature = 0;
  std::array<uint16_t, 1024 * 4> reshape_lut_rgba16{};

  // Optional 3D MMR pieces for Chroma Cb (channel 1) and Cr (channel 2), up to 8 pieces each
  bool has_mmr_cb = false;
  bool has_mmr_cr = false;
  int32_t mmr_cb_pieces = 0;
  int32_t mmr_cr_pieces = 0;
  std::array<DoviMmrPieceGpu, 8> mmr_cb{};
  std::array<DoviMmrPieceGpu, 8> mmr_cr{};
};

StaticHdrMetadata extract_static_hdr_metadata(const AVStream* stream, const AVFrame* frame = nullptr);

/**
 * Extracts full per-frame HDR10 / HLG / Dolby Vision P5 & P8 RPU reshaping curves,
 * IPTPQc2 matrices, and L1/L2/L6 dynamic brightness metadata.
 */
void build_hdr_dovi_frame_params(
    const AVStream* stream,
    const AVFrame* frame,
    dw_hdr_format_t hdr_format,
    const StaticHdrMetadata& static_hdr,
    double target_display_nits,
    HdrDoviFrameParams* out_params);

/**
 * CPU reference evaluator of the exact DV P5 / P8 / HDR10 pipeline for normalized YCbCr [0,1]^3 ->
 * linear BT.2020 RGB [0,1]^3 (where 1.0 = 10,000 nits). Used by unit tests to verify math accuracy.
 */
void evaluate_hdr_dovi_to_linear_bt2020_ref(
    const HdrDoviFrameParams& params,
    float y_norm,
    float cb_norm,
    float cr_norm,
    float out_bt2020_linear[3]);

}  // namespace dongwen

#endif  // DONGWEN_CORE_HDR_DOVI_METADATA_HPP_
