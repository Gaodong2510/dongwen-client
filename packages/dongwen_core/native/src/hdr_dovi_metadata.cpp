#include "hdr_dovi_metadata.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

extern "C" {
#include <libavcodec/packet.h>
#include <libavutil/mastering_display_metadata.h>
}

namespace dongwen {

namespace {

constexpr double kPqM1 = 2610.0 / 16384.0;          // 0.1593017578125
constexpr double kPqM2 = (2523.0 / 4096.0) * 128.0; // 78.84375
constexpr double kPqC1 = 3424.0 / 4096.0;           // 0.8359375
constexpr double kPqC2 = (2413.0 / 4096.0) * 32.0;  // 18.8515625
constexpr double kPqC3 = (2392.0 / 4096.0) * 32.0;  // 18.6875

// Crosstalk-free Hunt-Pointer-Estevez LMS -> ITU-R BT.2020 linear RGB matrix
// (See ITU-R BT.2100 ICtCp & FFmpeg libavutil/dovi_meta.h AVDOVIColorMetadata specification).
constexpr float kHpeLmsToBt2020[9] = {
     3.0644188f, -2.1659768f,  0.1015582f,
    -0.6561211f,  1.7855412f, -0.1294375f,
     0.0173632f, -0.0472515f,  1.0300425f,
};

// Canonical Dolby Vision Profile 5 IPTPQc2 -> LMS' matrix & 2%-crosstalk inverse fallback
// (Used when a DV P5 stream lacks per-frame AVDOVIColorMetadata side data).
constexpr float kDefaultDvP5IptToLmsPq[9] = {
    1.0f,  0.0975689f,  0.2052264f,
    1.0f, -0.1138768f,  0.1332174f,
    1.0f,  0.0326151f, -0.6768873f,
};

constexpr float kDefaultDvP5CrosstalkInv[9] = {
     1.031250f, -0.015625f, -0.015625f,
    -0.015625f,  1.031250f, -0.015625f,
    -0.015625f, -0.015625f,  1.031250f,
};

void mat3_mul(const float a[9], const float b[9], float out[9]) {
  float r[9]{};
  for (int row = 0; row < 3; ++row) {
    for (int col = 0; col < 3; ++col) {
      r[row * 3 + col] =
          a[row * 3 + 0] * b[0 * 3 + col] +
          a[row * 3 + 1] * b[1 * 3 + col] +
          a[row * 3 + 2] * b[2 * 3 + col];
    }
  }
  std::memcpy(out, r, sizeof(r));
}

void mat3_vec3(const float m[9], const float v[3], float out[3]) {
  const float x = v[0], y = v[1], z = v[2];
  out[0] = m[0] * x + m[1] * y + m[2] * z;
  out[1] = m[3] * x + m[4] * y + m[5] * z;
  out[2] = m[6] * x + m[7] * y + m[8] * z;
}

void fill_ycbcr_matrix(bool bt2020, float out_m[9], float out_off[3]) {
  out_off[0] = 0.0f;
  out_off[1] = 0.5f;
  out_off[2] = 0.5f;
  if (bt2020) {
    // ITU-R BT.2020 non-constant luminance YCbCr -> RGB
    const float m[9] = {
        1.0f,  0.0f,       1.474600f,
        1.0f, -0.164553f, -0.571353f,
        1.0f,  1.881400f,  0.0f,
    };
    std::memcpy(out_m, m, sizeof(m));
  } else {
    // ITU-R BT.709 YCbCr -> RGB
    const float m[9] = {
        1.0f,  0.0f,       1.574800f,
        1.0f, -0.187324f, -0.468124f,
        1.0f,  1.855600f,  0.0f,
    };
    std::memcpy(out_m, m, sizeof(m));
  }
}

uint64_t fnv1a_mix(uint64_t h, uint64_t val) {
  h ^= val;
  h *= 1099511628211ULL;
  return h;
}

double eval_poly_curve_1d(
    const AVDOVIReshapingCurve& curve,
    double pivot_norm_denom,
    double coef_denom,
    double x) {
  if (curve.num_pivots < 2) return std::clamp(x, 0.0, 1.0);
  const int num_pieces = std::min<int>(AV_DOVI_MAX_PIECES, static_cast<int>(curve.num_pivots) - 1);
  if (num_pieces <= 0) return std::clamp(x, 0.0, 1.0);

  const double first_p = static_cast<double>(curve.pivots[0]) / pivot_norm_denom;
  const double last_p = static_cast<double>(curve.pivots[num_pieces]) / pivot_norm_denom;
  const double xc = std::clamp(x, first_p, last_p);

  int piece = 0;
  for (int i = 0; i < num_pieces; ++i) {
    const double hi = static_cast<double>(curve.pivots[i + 1]) / pivot_norm_denom;
    piece = i;
    if (xc <= hi || i == num_pieces - 1) break;
  }

  if (curve.mapping_idc[piece] != AV_DOVI_MAPPING_POLYNOMIAL) {
    return std::clamp(x, 0.0, 1.0);
  }

  const double c0 = static_cast<double>(curve.poly_coef[piece][0]) / coef_denom;
  const double c1 = static_cast<double>(curve.poly_coef[piece][1]) / coef_denom;
  const double c2 = (curve.poly_order[piece] >= 2)
                        ? (static_cast<double>(curve.poly_coef[piece][2]) / coef_denom)
                        : 0.0;
  const double y = c0 + c1 * xc + c2 * xc * xc;
  return std::clamp(y, 0.0, 1.0);
}

void extract_mmr_pieces(
    const AVDOVIReshapingCurve& curve,
    double pivot_norm_denom,
    double coef_denom,
    bool* out_has_mmr,
    int32_t* out_count,
    std::array<DoviMmrPieceGpu, 8>* out_pieces) {
  *out_has_mmr = false;
  *out_count = 0;
  if (curve.num_pivots < 2) return;
  const int num_pieces = std::min<int>(8, static_cast<int>(curve.num_pivots) - 1);
  *out_count = num_pieces;

  for (int i = 0; i < num_pieces; ++i) {
    DoviMmrPieceGpu dst{};
    dst.pivot_low = static_cast<float>(static_cast<double>(curve.pivots[i]) / pivot_norm_denom);
    dst.pivot_high = static_cast<float>(static_cast<double>(curve.pivots[i + 1]) / pivot_norm_denom);
    if (curve.mapping_idc[i] == AV_DOVI_MAPPING_MMR && curve.mmr_order[i] >= 1) {
      *out_has_mmr = true;
      dst.order = std::min<int32_t>(3, static_cast<int32_t>(curve.mmr_order[i]));
      dst.constant = static_cast<float>(static_cast<double>(curve.mmr_constant[i]) / coef_denom);
      for (int ord = 0; ord < dst.order; ++ord) {
        for (int k = 0; k < 7; ++k) {
          dst.coeff[ord * 7 + k] =
              static_cast<float>(static_cast<double>(curve.mmr_coef[i][ord][k]) / coef_denom);
        }
      }
    }
    (*out_pieces)[static_cast<size_t>(i)] = dst;
  }
}

float eval_mmr_channel(
    const std::array<DoviMmrPieceGpu, 8>& pieces,
    int32_t count,
    float x_self,
    float c0,
    float c1,
    float c2,
    float lut_fallback) {
  if (count <= 0) return lut_fallback;
  int idx = 0;
  for (int i = 0; i < count; ++i) {
    idx = i;
    if (x_self <= pieces[static_cast<size_t>(i)].pivot_high || i == count - 1) break;
  }
  const DoviMmrPieceGpu& p = pieces[static_cast<size_t>(idx)];
  if (p.order <= 0) return lut_fallback;

  double acc = p.constant;
  const double v0 = c0, v1 = c1, v2 = c2;
  const double v01 = v0 * v1, v02 = v0 * v2, v12 = v1 * v2, v012 = v01 * v2;
  double t[7] = {v0, v1, v2, v01, v02, v12, v012};
  const double base[7] = {v0, v1, v2, v01, v02, v12, v012};

  for (int ord = 0; ord < p.order; ++ord) {
    for (int k = 0; k < 7; ++k) {
      acc += static_cast<double>(p.coeff[ord * 7 + k]) * t[k];
      t[k] *= base[k];
    }
  }
  return static_cast<float>(std::clamp(acc, 0.0, 1.0));
}

}  // namespace

double st2084_pq_to_linear(double pq_norm) {
  const double e = std::clamp(pq_norm, 0.0, 1.0);
  if (e <= 0.0) return 0.0;
  const double ep = std::pow(e, 1.0 / kPqM2);
  const double num = std::max(0.0, ep - kPqC1);
  const double den = std::max(1e-9, kPqC2 - kPqC3 * ep);
  return std::clamp(std::pow(num / den, 1.0 / kPqM1), 0.0, 1.0);
}

double st2084_linear_to_pq(double lin_norm) {
  const double l = std::clamp(lin_norm, 0.0, 1.0);
  if (l <= 0.0) return 0.0;
  const double lm = std::pow(l, kPqM1);
  const double num = kPqC1 + kPqC2 * lm;
  const double den = 1.0 + kPqC3 * lm;
  return std::clamp(std::pow(num / den, kPqM2), 0.0, 1.0);
}

double dovi_pq12_to_nits(uint16_t pq12) {
  const double norm = std::clamp(static_cast<double>(pq12) / 4095.0, 0.0, 1.0);
  return st2084_pq_to_linear(norm) * 10000.0;
}

StaticHdrMetadata extract_static_hdr_metadata(const AVStream* stream, const AVFrame* frame) {
  StaticHdrMetadata out{};

  auto apply_mdm = [&](const AVMasteringDisplayMetadata* mdm) {
    if (!mdm) return;
    if (mdm->has_luminance) {
      const double min_l = av_q2d(mdm->min_luminance);
      const double max_l = av_q2d(mdm->max_luminance);
      if (max_l > 1.0) {
        out.mastering_min_nits = std::max(0.0, min_l);
        out.mastering_max_nits = max_l;
        out.has_mastering = true;
      }
    }
    if (mdm->has_primaries) {
      for (int i = 0; i < 3; ++i) {
        out.primaries_xy[i * 2 + 0] = static_cast<float>(av_q2d(mdm->display_primaries[i][0]));
        out.primaries_xy[i * 2 + 1] = static_cast<float>(av_q2d(mdm->display_primaries[i][1]));
      }
      out.primaries_xy[6] = static_cast<float>(av_q2d(mdm->white_point[0]));
      out.primaries_xy[7] = static_cast<float>(av_q2d(mdm->white_point[1]));
    }
  };

  auto apply_cll = [&](const AVContentLightMetadata* cll) {
    if (!cll) return;
    if (cll->MaxCLL > 0 || cll->MaxFALL > 0) {
      if (cll->MaxCLL > 0) out.max_cll_nits = static_cast<double>(cll->MaxCLL);
      if (cll->MaxFALL > 0) out.max_fall_nits = static_cast<double>(cll->MaxFALL);
      out.has_cll = true;
    }
  };

  if (stream && stream->codecpar) {
    const AVCodecParameters* par = stream->codecpar;
    const AVPacketSideData* sd_mdm = av_packet_side_data_get(
        par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_MASTERING_DISPLAY_METADATA);
    if (sd_mdm && sd_mdm->data && sd_mdm->size >= sizeof(AVMasteringDisplayMetadata)) {
      apply_mdm(reinterpret_cast<const AVMasteringDisplayMetadata*>(sd_mdm->data));
    }
    const AVPacketSideData* sd_cll = av_packet_side_data_get(
        par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_CONTENT_LIGHT_LEVEL);
    if (sd_cll && sd_cll->data && sd_cll->size >= sizeof(AVContentLightMetadata)) {
      apply_cll(reinterpret_cast<const AVContentLightMetadata*>(sd_cll->data));
    }
  }

  if (frame) {
    if (const AVFrameSideData* f_mdm =
            av_frame_get_side_data(frame, AV_FRAME_DATA_MASTERING_DISPLAY_METADATA)) {
      apply_mdm(reinterpret_cast<const AVMasteringDisplayMetadata*>(f_mdm->data));
    }
    if (const AVFrameSideData* f_cll =
            av_frame_get_side_data(frame, AV_FRAME_DATA_CONTENT_LIGHT_LEVEL)) {
      apply_cll(reinterpret_cast<const AVContentLightMetadata*>(f_cll->data));
    }
  }

  return out;
}

void build_hdr_dovi_frame_params(
    const AVStream* stream,
    const AVFrame* frame,
    dw_hdr_format_t hdr_format,
    const StaticHdrMetadata& static_hdr,
    double target_display_nits,
    HdrDoviFrameParams* out_params) {
  if (!out_params) return;
  HdrDoviFrameParams p{};
  p.hdr_format = hdr_format;
  p.input_full_range = (frame && frame->color_range == AVCOL_RANGE_JPEG);

  if (hdr_format == DW_HDR_DOVI_P5) p.dovi_profile = 5;
  else if (hdr_format == DW_HDR_DOVI_P7) p.dovi_profile = 7;
  else if (hdr_format == DW_HDR_DOVI_P8) p.dovi_profile = 8;

  const bool is_bt2020 =
      (hdr_format != DW_HDR_NONE) ||
      (frame && frame->color_primaries == AVCOL_PRI_BT2020) ||
      (stream && stream->codecpar && stream->codecpar->color_primaries == AVCOL_PRI_BT2020);
  fill_ycbcr_matrix(is_bt2020, p.ycc_to_rgb_matrix, p.ycc_offset);

  if (static_hdr.has_mastering) {
    p.source_min_nits = std::max(0.0001, static_hdr.mastering_min_nits);
    p.source_max_nits = std::clamp(static_hdr.mastering_max_nits, 100.0, 10000.0);
  }
  if (static_hdr.has_cll) {
    p.scene_max_nits = static_hdr.max_cll_nits;
    p.scene_avg_nits = static_hdr.max_fall_nits;
  }

  // Default DV Profile 5 canonical IPTPQc2 matrices (overridden below if RPU color metadata exists).
  if (hdr_format == DW_HDR_DOVI_P5) {
    p.is_dovi_ipt_pq = true;
    p.input_full_range = true;
    p.ycc_offset[0] = 0.0f;
    p.ycc_offset[1] = 0.5f;
    p.ycc_offset[2] = 0.5f;
    std::memcpy(p.ycc_to_rgb_matrix, kDefaultDvP5IptToLmsPq, sizeof(kDefaultDvP5IptToLmsPq));
    mat3_mul(kHpeLmsToBt2020, kDefaultDvP5CrosstalkInv, p.linear_lms_to_bt2020);
  }

  const AVFrameSideData* dovi_sd =
      frame ? av_frame_get_side_data(frame, AV_FRAME_DATA_DOVI_METADATA) : nullptr;
  if (dovi_sd && dovi_sd->data) {
    const auto* dovi = reinterpret_cast<const AVDOVIMetadata*>(dovi_sd->data);
    const AVDOVIRpuDataHeader* hdr = av_dovi_get_header(dovi);
    const AVDOVIDataMapping* mapping = av_dovi_get_mapping(dovi);
    const AVDOVIColorMetadata* color = av_dovi_get_color(dovi);

    p.has_dovi_rpu = true;
    if (hdr) {
      if (hdr->vdr_rpu_profile > 0) {
        p.dovi_profile = static_cast<int32_t>(hdr->vdr_rpu_profile);
      }
      if (hdr->bl_video_full_range_flag) {
        p.input_full_range = true;
      }
    }

    if (color) {
      if (color->source_max_pq > 0) {
        p.source_max_nits = std::clamp(dovi_pq12_to_nits(color->source_max_pq), 100.0, 10000.0);
      }
      if (color->source_min_pq > 0) {
        p.source_min_nits = std::clamp(dovi_pq12_to_nits(color->source_min_pq), 0.0001, 10.0);
      }

      // signal_color_space == 2 indicates Dolby IPT-PQ-c2 (Profile 5)
      if (color->signal_color_space == 2 || p.dovi_profile == 5 || hdr_format == DW_HDR_DOVI_P5) {
        p.is_dovi_ipt_pq = true;
        p.hdr_format = DW_HDR_DOVI_P5;
        if (color->signal_full_range_flag == 1) p.input_full_range = true;

        float ycc_m[9]{};
        float lms_m[9]{};
        double norm_sum = 0.0;
        double lms_sum = 0.0;
        for (int i = 0; i < 9; ++i) {
          ycc_m[i] = static_cast<float>(av_q2d(color->ycc_to_rgb_matrix[i]));
          lms_m[i] = static_cast<float>(av_q2d(color->rgb_to_lms_matrix[i]));
          norm_sum += std::abs(ycc_m[i]);
          lms_sum += std::abs(lms_m[i]);
        }
        if (norm_sum > 0.1) {
          std::memcpy(p.ycc_to_rgb_matrix, ycc_m, sizeof(ycc_m));
          for (int i = 0; i < 3; ++i) {
            p.ycc_offset[i] = static_cast<float>(av_q2d(color->ycc_to_rgb_offset[i]));
          }
        }
        if (lms_sum > 0.1) {
          mat3_mul(kHpeLmsToBt2020, lms_m, p.linear_lms_to_bt2020);
        } else {
          mat3_mul(kHpeLmsToBt2020, kDefaultDvP5CrosstalkInv, p.linear_lms_to_bt2020);
        }
      }
    }

    // Parse dynamic RPU DM extension blocks (Level 1 per-frame PQ, Level 6 static CLL, Level 2/8 trim)
    double best_l2_dist = 1e18;
    const double tgt_nits = std::clamp(target_display_nits, 80.0, 10000.0);
    for (int i = 0; i < dovi->num_ext_blocks; ++i) {
      const AVDOVIDmData* ext = av_dovi_get_ext(dovi, i);
      if (!ext) continue;
      if (ext->level == 1) {
        if (ext->l1.max_pq > 0) p.scene_max_nits = dovi_pq12_to_nits(ext->l1.max_pq);
        if (ext->l1.avg_pq > 0) p.scene_avg_nits = dovi_pq12_to_nits(ext->l1.avg_pq);
      } else if (ext->level == 6) {
        if (p.source_max_nits <= 1000.0 && ext->l6.max_luminance > 0) {
          p.source_max_nits = static_cast<double>(ext->l6.max_luminance);
        }
        if (p.scene_max_nits <= 0.0 && ext->l6.max_cll > 0) {
          p.scene_max_nits = static_cast<double>(ext->l6.max_cll);
        }
        if (p.scene_avg_nits <= 0.0 && ext->l6.max_fall > 0) {
          p.scene_avg_nits = static_cast<double>(ext->l6.max_fall);
        }
      } else if (ext->level == 2) {
        const double l2_nits = dovi_pq12_to_nits(ext->l2.target_max_pq);
        const double dist = std::abs(std::log2(std::max(50.0, l2_nits)) - std::log2(tgt_nits));
        if (dist < best_l2_dist) {
          best_l2_dist = dist;
          // Dolby Level 2 neutral code is 2048 (in 12-bit [0..4095])
          p.trim_slope = static_cast<float>((static_cast<int>(ext->l2.trim_slope) - 2048) / 4096.0);
          p.trim_offset = static_cast<float>((static_cast<int>(ext->l2.trim_offset) - 2048) / 4096.0);
          p.trim_power = static_cast<float>((static_cast<int>(ext->l2.trim_power) - 2048) / 4096.0);
          p.trim_chroma_weight =
              static_cast<float>((static_cast<int>(ext->l2.trim_chroma_weight) - 2048) / 4096.0);
          p.trim_saturation_gain =
              static_cast<float>((static_cast<int>(ext->l2.trim_saturation_gain) - 2048) / 4096.0);
          p.has_l2_trim = true;
        }
      }
    }

    // Build 1024-sample RPU reshaping LUT + optional 3D MMR chroma descriptors
    if (hdr && mapping) {
      const int bl_bits = (hdr->bl_bit_depth >= 8 && hdr->bl_bit_depth <= 16)
                              ? static_cast<int>(hdr->bl_bit_depth)
                              : 10;
      const double pivot_denom = static_cast<double>((1u << bl_bits) - 1u);
      const int log2_denom = (hdr->coef_log2_denom > 0 && hdr->coef_log2_denom <= 30)
                                 ? static_cast<int>(hdr->coef_log2_denom)
                                 : 23;
      const double coef_denom = static_cast<double>(1ULL << log2_denom);

      bool any_curve = false;
      uint64_t sig = 14695981039346656037ULL;
      sig = fnv1a_mix(sig, static_cast<uint64_t>(bl_bits));
      sig = fnv1a_mix(sig, static_cast<uint64_t>(log2_denom));
      for (int c = 0; c < 3; ++c) {
        const auto& cv = mapping->curves[c];
        if (cv.num_pivots >= 2) any_curve = true;
        sig = fnv1a_mix(sig, cv.num_pivots);
        const int np = std::min<int>(AV_DOVI_MAX_PIECES, std::max<int>(0, cv.num_pivots - 1));
        for (int i = 0; i <= np; ++i) sig = fnv1a_mix(sig, cv.pivots[i]);
        for (int i = 0; i < np; ++i) {
          sig = fnv1a_mix(sig, static_cast<uint64_t>(cv.mapping_idc[i]));
          sig = fnv1a_mix(sig, static_cast<uint64_t>(cv.poly_coef[i][0]));
          sig = fnv1a_mix(sig, static_cast<uint64_t>(cv.poly_coef[i][1]));
          sig = fnv1a_mix(sig, static_cast<uint64_t>(cv.poly_coef[i][2]));
          sig = fnv1a_mix(sig, static_cast<uint64_t>(cv.mmr_constant[i]));
        }
      }

      if (any_curve) {
        p.reshape_active = true;
        p.rpu_signature = sig;
        for (int s = 0; s < 1024; ++s) {
          const double x = static_cast<double>(s) / 1023.0;
          for (int c = 0; c < 3; ++c) {
            const double y = eval_poly_curve_1d(mapping->curves[c], pivot_denom, coef_denom, x);
            p.reshape_lut_rgba16[static_cast<size_t>(s * 4 + c)] =
                static_cast<uint16_t>(std::llround(y * 65535.0));
          }
          p.reshape_lut_rgba16[static_cast<size_t>(s * 4 + 3)] = 65535u;
        }

        extract_mmr_pieces(
            mapping->curves[1], pivot_denom, coef_denom,
            &p.has_mmr_cb, &p.mmr_cb_pieces, &p.mmr_cb);
        extract_mmr_pieces(
            mapping->curves[2], pivot_denom, coef_denom,
            &p.has_mmr_cr, &p.mmr_cr_pieces, &p.mmr_cr);
      }
    }
  }

  if (p.scene_max_nits <= 0.0 && p.hdr_format != DW_HDR_NONE) {
    p.scene_max_nits = p.source_max_nits;
  }

  *out_params = p;
}

void evaluate_hdr_dovi_to_linear_bt2020_ref(
    const HdrDoviFrameParams& params,
    float y_norm,
    float cb_norm,
    float cr_norm,
    float out_bt2020_linear[3]) {
  float c0 = std::clamp(y_norm, 0.0f, 1.0f);
  float c1 = std::clamp(cb_norm, 0.0f, 1.0f);
  float c2 = std::clamp(cr_norm, 0.0f, 1.0f);

  // Studio video range (16..235 / 64..940) -> [0, 1] only when not already full-range or RPU BL-mapped.
  if (!params.input_full_range && !params.reshape_active) {
    c0 = std::clamp((c0 - (16.0f / 255.0f)) * (255.0f / 219.0f), 0.0f, 1.0f);
    c1 = std::clamp((c1 - (16.0f / 255.0f)) * (255.0f / 224.0f), 0.0f, 1.0f);
    c2 = std::clamp((c2 - (16.0f / 255.0f)) * (255.0f / 224.0f), 0.0f, 1.0f);
  }

  // RPU reshaping (1D Polynomial LUT + 3D cross-channel MMR for Cb/Cr)
  if (params.reshape_active) {
    auto sample_lut = [&](int ch, float x) -> float {
      const float pos = std::clamp(x, 0.0f, 1.0f) * 1023.0f;
      const int idx0 = std::clamp(static_cast<int>(pos), 0, 1023);
      const int idx1 = std::min(1023, idx0 + 1);
      const float frac = pos - static_cast<float>(idx0);
      const float v0 = static_cast<float>(params.reshape_lut_rgba16[static_cast<size_t>(idx0 * 4 + ch)]) / 65535.0f;
      const float v1 = static_cast<float>(params.reshape_lut_rgba16[static_cast<size_t>(idx1 * 4 + ch)]) / 65535.0f;
      return v0 + (v1 - v0) * frac;
    };

    const float r0 = sample_lut(0, c0);
    float r1 = sample_lut(1, c1);
    float r2 = sample_lut(2, c2);
    if (params.has_mmr_cb) {
      r1 = eval_mmr_channel(params.mmr_cb, params.mmr_cb_pieces, c1, c0, c1, c2, r1);
    }
    if (params.has_mmr_cr) {
      r2 = eval_mmr_channel(params.mmr_cr, params.mmr_cr_pieces, c2, c0, c1, c2, r2);
    }
    c0 = r0;
    c1 = r1;
    c2 = r2;
  }

  const float shifted[3] = {
      c0 - params.ycc_offset[0],
      c1 - params.ycc_offset[1],
      c2 - params.ycc_offset[2],
  };

  float nonlin_rgb_or_lms[3]{};
  mat3_vec3(params.ycc_to_rgb_matrix, shifted, nonlin_rgb_or_lms);

  float lin_lms_or_rgb[3]{};
  if (params.hdr_format == DW_HDR_HLG) {
    // ITU-R BT.2100 HLG OETF^-1 -> OOTF normalized to 1000 nits peak (0.1 in 10,000-nit PQ scale)
    constexpr double a = 0.17883277;
    constexpr double b = 1.0 - 4.0 * a;
    constexpr double c = 0.5599107295296615;  // 0.5 - a * ln(4 * a) per ITU-R BT.2100
    double scene[3]{};
    for (int i = 0; i < 3; ++i) {
      const double e = std::clamp(static_cast<double>(nonlin_rgb_or_lms[i]), 0.0, 1.0);
      scene[i] = (e <= 0.5) ? ((e * e) / 3.0) : ((std::exp((e - c) / a) + b) / 12.0);
    }
    const double ys = std::max(1e-6, 0.2627 * scene[0] + 0.6780 * scene[1] + 0.0593 * scene[2]);
    const double ootf_gain = 0.1 * std::pow(ys, 0.2);  // 1000 nits / 10000 nits = 0.1
    for (int i = 0; i < 3; ++i) {
      lin_lms_or_rgb[i] = static_cast<float>(std::clamp(scene[i] * ootf_gain, 0.0, 1.0));
    }
  } else if (params.hdr_format == DW_HDR_NONE) {
    // SDR BT.1886 / Gamma 2.2 -> normalized 100 nits = 0.01 in 10,000-nit scale
    for (int i = 0; i < 3; ++i) {
      const double e = std::clamp(static_cast<double>(nonlin_rgb_or_lms[i]), 0.0, 1.0);
      lin_lms_or_rgb[i] = static_cast<float>(std::pow(e, 2.2) * (100.0 / 10000.0));
    }
  } else {
    // HDR10 / HDR10+ / DV P5 / DV P7 / DV P8 -> ST.2084 PQ EOTF
    for (int i = 0; i < 3; ++i) {
      lin_lms_or_rgb[i] = static_cast<float>(st2084_pq_to_linear(nonlin_rgb_or_lms[i]));
    }
  }

  float bt2020[3]{};
  mat3_vec3(params.linear_lms_to_bt2020, lin_lms_or_rgb, bt2020);
  for (int i = 0; i < 3; ++i) {
    out_bt2020_linear[i] = std::clamp(bt2020[i], 0.0f, 1.0f);
  }
}

}  // namespace dongwen
