#include "d3d11_video_renderer.hpp"

#ifdef _WIN32

#include <d3dcompiler.h>
#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

extern "C" {
#include <libavutil/hwcontext.h>
#include <libavutil/hwcontext_d3d11va.h>
}

#pragma comment(lib, "d3d11.lib")
#pragma comment(lib, "dxgi.lib")
#pragma comment(lib, "d3dcompiler.lib")
#pragma comment(lib, "user32.lib")

namespace dongwen {

namespace {

template <typename T>
void safe_release(T** ptr) {
  if (ptr && *ptr) {
    (*ptr)->Release();
    *ptr = nullptr;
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

// Strictly 16-byte aligned HLSL Constant Buffer for HDR10 / HLG / Dolby Vision P5 & P8
struct alignas(16) HdrMainCB {
  float ycc_offset_and_scale[4]; // xyz = ycc_offset, w = p010_scale
  float ycc_row0[4];             // xyz = row0, w = uv_max_u
  float ycc_row1[4];             // xyz = row1, w = uv_max_v
  float ycc_row2[4];             // xyz = row2, w = 0
  float lms_row0[4];             // xyz = linear_lms_to_bt2020 row0
  float lms_row1[4];             // xyz = linear_lms_to_bt2020 row1
  float lms_row2[4];             // xyz = linear_lms_to_bt2020 row2
  float peaks_nits[4];           // x = src_peak_nits, y = dst_peak_nits, z = sdr_white_nits, w = scene_avg_nits
  float dovi_trim[4];            // x = slope, y = offset, z = power, w = sat_gain
  int32_t flags0[4];             // x = input_full_range, y = reshape_active, z = eotf_mode, w = output_mode
  int32_t flags1[4];             // x = tone_map_curve, y = has_l2_trim, z = has_mmr_cb, w = has_mmr_cr
  int32_t flags2[4];             // x = mmr_cb_pieces, y = mmr_cr_pieces, z = source_is_hdr, w = passthrough_exact
};
static_assert(sizeof(HdrMainCB) == 192, "HdrMainCB must be 192 bytes (16-byte aligned)");

struct alignas(16) DoviMmrPieceHlsl {
  float header[4];     // x = pivot_low, y = pivot_high, z = constant, w = float(order)
  float coeff[6][4];   // 24 floats (indices 0..20 = 3 orders x 7 terms)
};
static_assert(sizeof(DoviMmrPieceHlsl) == 112, "DoviMmrPieceHlsl must be 112 bytes");

struct alignas(16) DoviMmrCB {
  DoviMmrPieceHlsl cb_pieces[8];
  DoviMmrPieceHlsl cr_pieces[8];
};
static_assert(sizeof(DoviMmrCB) == 1792, "DoviMmrCB must be 1792 bytes");

constexpr const char* kFullScreenQuadVsHlsl = R"HLSL(
cbuffer HdrMainCB : register(b0) {
  float4 ycc_offset_and_scale;
  float4 ycc_row0;
  float4 ycc_row1;
  float4 ycc_row2;
  float4 lms_row0;
  float4 lms_row1;
  float4 lms_row2;
  float4 peaks_nits;
  float4 dovi_trim;
  int4 flags0;
  int4 flags1;
  int4 flags2;
};

struct VSOut {
  float4 pos : SV_POSITION;
  float2 uv  : TEXCOORD0;
};

VSOut main(uint vid : SV_VertexID) {
  VSOut o;
  float2 grid = float2((vid << 1) & 2, vid & 2);
  o.pos = float4(grid * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
  o.uv = grid * float2(ycc_row0.w, ycc_row1.w);
  return o;
}
)HLSL";

constexpr const char* kHdrDoviPsHlsl = R"HLSL(
Texture2D<float>  tex_y       : register(t0);
Texture2D<float2> tex_uv      : register(t1);
Texture2D<float4> tex_rpu_lut : register(t2);
SamplerState      samp_lin    : register(s0);

cbuffer HdrMainCB : register(b0) {
  float4 ycc_offset_and_scale;
  float4 ycc_row0;
  float4 ycc_row1;
  float4 ycc_row2;
  float4 lms_row0;
  float4 lms_row1;
  float4 lms_row2;
  float4 peaks_nits;
  float4 dovi_trim;
  int4 flags0; // x=full_range, y=reshape, z=eotf(0=SDR,1=HLG,2=PQ), w=out(0=PQ10,1=scRGB16,2=SDR)
  int4 flags1; // x=curve(0=Auto,1=BT2446a,2=Spline,3=Hable,4=Reinhard), y=l2_trim, z=mmr_cb, w=mmr_cr
  int4 flags2; // x=mmr_cb_cnt, y=mmr_cr_cnt, z=src_is_hdr, w=passthrough_exact
};

struct MmrPiece {
  float4 header;   // x=low, y=high, z=const, w=order
  float4 coeff[6]; // 24 floats
};

cbuffer DoviMmrCB : register(b1) {
  MmrPiece mmr_cb[8];
  MmrPiece mmr_cr[8];
};

static const float PQ_M1 = 2610.0 / 16384.0;
static const float PQ_M2 = (2523.0 / 4096.0) * 128.0;
static const float PQ_C1 = 3424.0 / 4096.0;
static const float PQ_C2 = (2413.0 / 4096.0) * 32.0;
static const float PQ_C3 = (2392.0 / 4096.0) * 32.0;

float3 pq_eotf(float3 e) {
  e = saturate(e);
  float3 ep = pow(max(e, 1e-7), 1.0 / PQ_M2);
  float3 num = max(ep - PQ_C1, 0.0);
  float3 den = max(PQ_C2 - PQ_C3 * ep, 1e-6);
  return saturate(pow(num / den, 1.0 / PQ_M1));
}

float pq_oetf_1(float l) {
  float lm = pow(max(l, 0.0), PQ_M1);
  return pow((PQ_C1 + PQ_C2 * lm) / (1.0 + PQ_C3 * lm), PQ_M2);
}

float3 pq_oetf(float3 l) {
  l = saturate(l);
  float3 lm = pow(max(l, 1e-9), PQ_M1);
  return saturate(pow((PQ_C1 + PQ_C2 * lm) / (1.0 + PQ_C3 * lm), PQ_M2));
}

float3 hlg_eotf(float3 e) {
  e = saturate(e);
  const float a = 0.17883277;
  const float b = 1.0 - 4.0 * a;
  const float c = 0.5 - a * log(4.0 * a);
  float3 lo = (e * e) / 3.0;
  float3 hi = (exp((e - c) / a) + b) / 12.0;
  float3 scene = (e <= 0.5) ? lo : hi;
  float ys = max(1e-6, dot(scene, float3(0.2627, 0.6780, 0.0593)));
  return saturate(scene * (0.1 * pow(ys, 0.2))); // 1000 nits = 0.1 in 10k-nit scale
}

float3 bt2020_to_bt709(float3 c) {
  return float3(
    dot(float3( 1.6604910, -0.5876411, -0.0728499), c),
    dot(float3(-0.1245505,  1.1328999, -0.0083494), c),
    dot(float3(-0.0181508, -0.1005789,  1.1187297), c)
  );
}

float get_mmr_coeff(MmrPiece p, int idx) {
  float4 v = p.coeff[idx >> 2];
  int lane = idx & 3;
  if (lane == 0) return v.x;
  if (lane == 1) return v.y;
  if (lane == 2) return v.z;
  return v.w;
}

float eval_mmr_piece(MmrPiece p, float c0, float c1, float c2, float fallback_val) {
  int ord_max = (int)(p.header.w + 0.5);
  if (ord_max <= 0) return fallback_val;
  float acc = p.header.z;
  float c01 = c0 * c1;
  float c02 = c0 * c2;
  float c12 = c1 * c2;
  float c012 = c01 * c2;
  float base[7] = { c0, c1, c2, c01, c02, c12, c012 };
  float term[7] = { c0, c1, c2, c01, c02, c12, c012 };
  [unroll]
  for (int ord = 0; ord < 3; ++ord) {
    if (ord < ord_max) {
      [unroll]
      for (int k = 0; k < 7; ++k) {
        acc += get_mmr_coeff(p, ord * 7 + k) * term[k];
        term[k] *= base[k];
      }
    }
  }
  return saturate(acc);
}

float sample_rpu_1d(int ch, float x) {
  float u = (saturate(x) * 1023.0 + 0.5) / 1024.0;
  float4 s = tex_rpu_lut.SampleLevel(samp_lin, float2(u, 0.5), 0);
  return (ch == 0) ? s.r : ((ch == 1) ? s.g : s.b);
}

float hable_partial(float x) {
  const float A = 0.15, B = 0.50, C = 0.10, D = 0.20, E = 0.02, F = 0.30;
  return ((x * (A * x + C * B) + D * E) / (x * (A * x + B) + D * F)) - E / F;
}

float tone_map_scalar_nits(float lum_nits, float src_peak, float dst_peak, int curve) {
  if (lum_nits <= 0.0) return 0.0;
  src_peak = max(src_peak, dst_peak);
  if (src_peak <= dst_peak * 1.03) return min(lum_nits, dst_peak);

  if (curve == 2) {
    // Hermite Spline Knee: 1:1 exact original brightness below knee (70% of display peak)!
    float knee = dst_peak * 0.70;
    if (lum_nits <= knee) return lum_nits;
    float t = saturate((lum_nits - knee) / max(src_peak - knee, 1.0));
    // Smooth C1 cubic Hermite from (0, knee) with slope (src_peak-knee) down to (1, dst_peak) with slope 0
    float h00 = 2.0 * t * t * t - 3.0 * t * t + 1.0;
    float h10 = t * t * t - 2.0 * t * t + t;
    float h01 = -2.0 * t * t * t + 3.0 * t * t;
    float m0 = min(src_peak - knee, (dst_peak - knee) * 2.2);
    return clamp(h00 * knee + h10 * m0 + h01 * dst_peak, knee, dst_peak);
  }

  if (curve == 3) {
    // Hable Filmic normalized to dst_peak
    float x = (lum_nits / dst_peak) * 2.0;
    float w = (src_peak / dst_peak) * 2.0;
    return dst_peak * saturate(hable_partial(x) / max(hable_partial(w), 1e-4));
  }

  if (curve == 4) {
    // Extended Luminance Reinhard
    float l = lum_nits / dst_peak;
    float lw = src_peak / dst_peak;
    float mapped = (l * (1.0 + l / max(lw * lw, 1.0))) / (1.0 + l);
    return dst_peak * saturate(mapped);
  }

  // Default (0=Auto / 1=ITU-R BT.2446 Method A perceptual log-domain knee):
  // Preserves diffuse white (~203 nits) accurately while compressing HDR highlights smoothly.
  float rho_hdr = 1.0 + 32.0 * pow(src_peak / 10000.0, 1.0 / 2.4);
  float rho_sdr = 1.0 + 32.0 * pow(dst_peak / 10000.0, 1.0 / 2.4);
  float yn = pow(saturate(lum_nits / src_peak), 1.0 / 2.4);
  float yp = log(1.0 + (rho_hdr - 1.0) * yn) / max(log(rho_hdr), 1e-5);
  float yc = (yp <= 0.7399)
                 ? (1.0770 * yp)
                 : ((yp < 0.9909) ? (-1.1510 * yp * yp + 2.7811 * yp - 0.6302)
                                  : (0.5000 * yp + 0.5000));
  float y_sdr = (pow(rho_sdr, saturate(yc)) - 1.0) / max(rho_sdr - 1.0, 1e-5);
  return dst_peak * pow(saturate(y_sdr), 2.4);
}

float4 main(float4 sv_pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {
  float scale = ycc_offset_and_scale.w;
  float c0 = saturate(tex_y.Sample(samp_lin, uv) * scale);
  float2 c12 = saturate(tex_uv.Sample(samp_lin, uv) * scale);
  float c1 = c12.x;
  float c2 = c12.y;

  // Expand studio video range (16..235 / 64..940) only when not full-range and not RPU BL-reshaped
  if (flags0.x == 0 && flags0.y == 0) {
    c0 = saturate((c0 - (16.0 / 255.0)) * (255.0 / 219.0));
    c1 = saturate((c1 - (16.0 / 255.0)) * (255.0 / 224.0));
    c2 = saturate((c2 - (16.0 / 255.0)) * (255.0 / 224.0));
  }

  // Stage 1: Dolby Vision RPU Reshaping (1D Polynomial LUT + 3D Cross-Channel MMR)
  if (flags0.y != 0) {
    float r0 = sample_rpu_1d(0, c0);
    float r1 = sample_rpu_1d(1, c1);
    float r2 = sample_rpu_1d(2, c2);

    if (flags1.z != 0 && flags2.x > 0) {
      int chosen = 0;
      [unroll]
      for (int i = 0; i < 8; ++i) {
        if (i < flags2.x && c1 > mmr_cb[i].header.x) chosen = i;
      }
      r1 = eval_mmr_piece(mmr_cb[chosen], c0, c1, c2, r1);
    }
    if (flags1.w != 0 && flags2.y > 0) {
      int chosen = 0;
      [unroll]
      for (int i = 0; i < 8; ++i) {
        if (i < flags2.y && c2 > mmr_cr[i].header.x) chosen = i;
      }
      r2 = eval_mmr_piece(mmr_cr[chosen], c0, c1, c2, r2);
    }
    c0 = r0;
    c1 = r1;
    c2 = r2;
  }

  // Stage 2: YCbCr / Dolby IPT-PQ-c2 -> nonlinear RGB' / LMS'
  float3 v = float3(c0, c1, c2) - ycc_offset_and_scale.xyz;
  float3 nonlin = float3(
    dot(ycc_row0.xyz, v),
    dot(ycc_row1.xyz, v),
    dot(ycc_row2.xyz, v)
  );

  // Stage 3: EOTF Linearization (normalized 1.0 = 10,000 cd/m^2)
  float3 lin;
  if (flags0.z == 1) {
    lin = hlg_eotf(nonlin);
  } else if (flags0.z == 2) {
    lin = pq_eotf(nonlin);
  } else {
    float sdr_scale = peaks_nits.z / 10000.0;
    lin = pow(max(saturate(nonlin), 0.0), 2.2) * sdr_scale;
  }

  // Stage 4: Linear LMS -> Linear ITU-R BT.2020 RGB (1.0 = 10,000 nits)
  float3 bt2020 = max(0.0, float3(
    dot(lms_row0.xyz, lin),
    dot(lms_row1.xyz, lin),
    dot(lms_row2.xyz, lin)
  ));

  float src_peak = peaks_nits.x;
  float dst_peak = peaks_nits.y;
  int out_mode = flags0.w;

  // Stage 5A: True HDR10 ST.2084 PQ Passthrough Output (R10G10B10A2_UNORM + G2084_P2020)
  if (out_mode == 0) {
    if (flags2.z != 0 && flags2.w == 0 && src_peak > dst_peak * 1.05) {
      // Source peak exceeds monitor peak: keep 1:1 exact nits up to 75% monitor peak, soft-roll super-highlights
      float max_c = max(bt2020.r, max(bt2020.g, bt2020.b)) * 10000.0;
      if (max_c > dst_peak * 0.75) {
        float mapped = tone_map_scalar_nits(max_c, src_peak, dst_peak, 2);
        bt2020 *= (mapped / max(max_c, 1e-4));
      }
    }
    return float4(pq_oetf(bt2020), 1.0);
  }

  // Stage 5B: True 16-bit Linear scRGB HDR Passthrough Output (R16G16B16A16_FLOAT + G10_P709, 1.0 = 80 nits)
  if (out_mode == 1) {
    if (flags2.z != 0 && flags2.w == 0 && src_peak > dst_peak * 1.05) {
      float max_c = max(bt2020.r, max(bt2020.g, bt2020.b)) * 10000.0;
      if (max_c > dst_peak * 0.75) {
        float mapped = tone_map_scalar_nits(max_c, src_peak, dst_peak, 2);
        bt2020 *= (mapped / max(max_c, 1e-4));
      }
    }
    // Note: Do NOT clamp negative BT.709 values — scRGB FP16 encodes full wide-gamut BT.2020 via negative floats!
    float3 scrgb = bt2020_to_bt709(bt2020) * (10000.0 / 80.0);
    return float4(scrgb, 1.0);
  }

  // Stage 5C: SDR Display Output (Dynamic HDR/DV -> SDR Tone-Mapping + Dolby Vision L2 Trim)
  float3 bt709_lin;
  if (flags2.z != 0) {
    float lum = dot(bt2020, float3(0.2627, 0.6780, 0.0593)) * 10000.0;
    float max_rgb = max(bt2020.r, max(bt2020.g, bt2020.b)) * 10000.0;
    float anchor = lerp(lum, max_rgb, 0.35); // Hybrid luminance/maxRGB prevents hue shift & channel clipping
    float mapped_nits = tone_map_scalar_nits(anchor, src_peak, dst_peak, flags1.x);
    float gain = (anchor > 1e-4) ? (mapped_nits / anchor) : (dst_peak / max(src_peak, dst_peak));
    float3 mapped2020 = (bt2020 * 10000.0 * gain) / max(dst_peak, 80.0);

    // Apply Dolby Vision RPU Level 2 creative trim (slope / offset / power / saturation) when present
    if (flags1.y != 0) {
      float slope = clamp(1.0 + dovi_trim.x, 0.65, 1.45);
      float offs  = clamp(dovi_trim.y * 0.25, -0.12, 0.12);
      float power = clamp(1.0 + dovi_trim.z, 0.70, 1.40);
      float sat   = clamp(1.0 + dovi_trim.w, 0.75, 1.30);
      float3 pq_v = pow(max(saturate(mapped2020 * slope + offs), 0.0), power);
      float l_v = dot(pq_v, float3(0.2627, 0.6780, 0.0593));
      mapped2020 = saturate(lerp(l_v.xxx, pq_v, sat));
    }

    bt709_lin = saturate(bt2020_to_bt709(mapped2020));
  } else {
    float sdr_norm = max(peaks_nits.z / 10000.0, 1e-4);
    float3 norm_rgb = bt2020 / sdr_norm;
    bt709_lin = saturate(norm_rgb);
  }

  float3 srgb = pow(max(bt709_lin, 0.0), 1.0 / 2.2);
  return float4(saturate(srgb), 1.0);
}
)HLSL";

void compute_fitted_viewport(
    int32_t target_w,
    int32_t target_h,
    int32_t video_w,
    int32_t video_h,
    dw_video_fit_mode_t fit,
    D3D11_VIEWPORT* out_vp,
    D3D11_RECT* out_scissor) {
  out_scissor->left = 0;
  out_scissor->top = 0;
  out_scissor->right = target_w;
  out_scissor->bottom = target_h;

  out_vp->MinDepth = 0.0f;
  out_vp->MaxDepth = 1.0f;

  if (fit == DW_FIT_FILL || video_w <= 0 || video_h <= 0 || target_w <= 0 || target_h <= 0) {
    out_vp->TopLeftX = 0.0f;
    out_vp->TopLeftY = 0.0f;
    out_vp->Width = static_cast<FLOAT>(target_w);
    out_vp->Height = static_cast<FLOAT>(target_h);
    return;
  }

  const double sx = static_cast<double>(target_w) / static_cast<double>(video_w);
  const double sy = static_cast<double>(target_h) / static_cast<double>(video_h);
  double scale = std::min(sx, sy);
  if (fit == DW_FIT_COVER) {
    scale = std::max(sx, sy);
  } else if (fit == DW_FIT_WIDTH) {
    scale = sx;
  } else if (fit == DW_FIT_HEIGHT) {
    scale = sy;
  }

  const double draw_w = static_cast<double>(video_w) * scale;
  const double draw_h = static_cast<double>(video_h) * scale;
  out_vp->TopLeftX = static_cast<FLOAT>((static_cast<double>(target_w) - draw_w) * 0.5);
  out_vp->TopLeftY = static_cast<FLOAT>((static_cast<double>(target_h) - draw_h) * 0.5);
  out_vp->Width = static_cast<FLOAT>(draw_w);
  out_vp->Height = static_cast<FLOAT>(draw_h);
}

double query_windows_sdr_white_nits(HMONITOR hmon) {
  MONITORINFOEXW mi{};
  mi.cbSize = sizeof(mi);
  if (!hmon || !GetMonitorInfoW(hmon, &mi)) return 203.0;

  UINT32 num_paths = 0;
  UINT32 num_modes = 0;
  if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &num_paths, &num_modes) != ERROR_SUCCESS ||
      num_paths == 0) {
    return 203.0;
  }

  std::vector<DISPLAYCONFIG_PATH_INFO> paths(num_paths);
  std::vector<DISPLAYCONFIG_MODE_INFO> modes(num_modes);
  if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &num_paths, paths.data(), &num_modes, modes.data(), nullptr) !=
      ERROR_SUCCESS) {
    return 203.0;
  }

  for (UINT32 i = 0; i < num_paths; ++i) {
    DISPLAYCONFIG_SOURCE_DEVICE_NAME src_name{};
    src_name.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
    src_name.header.size = sizeof(src_name);
    src_name.header.adapterId = paths[i].sourceInfo.adapterId;
    src_name.header.id = paths[i].sourceInfo.id;
    if (DisplayConfigGetDeviceInfo(&src_name.header) != ERROR_SUCCESS) continue;
    if ( std::wcscmp(src_name.viewGdiDeviceName, mi.szDevice) != 0 ) continue;

    DISPLAYCONFIG_SDR_WHITE_LEVEL white_lvl{};
    white_lvl.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SDR_WHITE_LEVEL;
    white_lvl.header.size = sizeof(white_lvl);
    white_lvl.header.adapterId = paths[i].targetInfo.adapterId;
    white_lvl.header.id = paths[i].targetInfo.id;
    if (DisplayConfigGetDeviceInfo(&white_lvl.header) == ERROR_SUCCESS &&
        white_lvl.SDRWhiteLevel > 0) {
      return std::clamp((static_cast<double>(white_lvl.SDRWhiteLevel) / 1000.0) * 80.0, 80.0, 480.0);
    }
  }
  return 203.0;
}

}  // namespace

D3D11VideoRenderer::~D3D11VideoRenderer() { shutdown(); }

bool D3D11VideoRenderer::initialize() {
  std::lock_guard<std::mutex> lock(mu_);
  if (initialized_) return true;

  AVBufferRef* dev_ref = nullptr;
  if (av_hwdevice_ctx_create(&dev_ref, AV_HWDEVICE_TYPE_D3D11VA, nullptr, nullptr, 0) < 0 ||
      !dev_ref) {
    return false;
  }

  auto* hw_dev = reinterpret_cast<AVHWDeviceContext*>(dev_ref->data);
  auto* d3d = hw_dev ? static_cast<AVD3D11VADeviceContext*>(hw_dev->hwctx) : nullptr;
  if (!d3d || !d3d->device || !d3d->device_context) {
    av_buffer_unref(&dev_ref);
    return false;
  }

  IDXGIDevice* dxgi_dev = nullptr;
  IDXGIAdapter* adapter = nullptr;
  bool is_hardware_adapter = true;
  if (SUCCEEDED(d3d->device->QueryInterface(__uuidof(IDXGIDevice), reinterpret_cast<void**>(&dxgi_dev))) &&
      dxgi_dev) {
    if (SUCCEEDED(dxgi_dev->GetAdapter(&adapter)) && adapter) {
      DXGI_ADAPTER_DESC desc{};
      if (SUCCEEDED(adapter->GetDesc(&desc))) {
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

  ID3D10Multithread* mt = nullptr;
  if (SUCCEEDED(d3d->device->QueryInterface(__uuidof(ID3D10Multithread), reinterpret_cast<void**>(&mt))) &&
      mt) {
    mt->SetMultithreadProtected(TRUE);
    safe_release(&mt);
  }

  hw_device_ctx_ = dev_ref;
  device_ = d3d->device;
  device_ctx_ = d3d->device_context;
  d3d_lock_ = d3d->lock;
  d3d_unlock_ = d3d->unlock;
  d3d_lock_ctx_ = d3d->lock_ctx;

  {
    ScopedD3DLock d3d_guard(d3d_lock_, d3d_unlock_, d3d_lock_ctx_);
    if (!compile_shaders_locked()) {
      device_ = nullptr;
      device_ctx_ = nullptr;
      av_buffer_unref(&hw_device_ctx_);
      return false;
    }
  }

  refresh_display_hdr_info_locked();
  initialized_ = true;
  return true;
}

bool D3D11VideoRenderer::compile_shaders_locked() {
  ID3DBlob* vs_blob = nullptr;
  ID3DBlob* ps_blob = nullptr;
  ID3DBlob* err_blob = nullptr;

  const UINT flags = D3DCOMPILE_OPTIMIZATION_LEVEL3;
  HRESULT hr = D3DCompile(
      kFullScreenQuadVsHlsl,
      std::strlen(kFullScreenQuadVsHlsl),
      "dw_hdr_vs.hlsl",
      nullptr,
      nullptr,
      "main",
      "vs_5_0",
      flags,
      0,
      &vs_blob,
      &err_blob);
  safe_release(&err_blob);
  if (FAILED(hr) || !vs_blob) return false;

  hr = D3DCompile(
      kHdrDoviPsHlsl,
      std::strlen(kHdrDoviPsHlsl),
      "dw_hdr_dovi_ps.hlsl",
      nullptr,
      nullptr,
      "main",
      "ps_5_0",
      flags,
      0,
      &ps_blob,
      &err_blob);
  safe_release(&err_blob);
  if (FAILED(hr) || !ps_blob) {
    safe_release(&vs_blob);
    return false;
  }

  hr = device_->CreateVertexShader(vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), nullptr, &vs_);
  safe_release(&vs_blob);
  if (FAILED(hr) || !vs_) {
    safe_release(&ps_blob);
    return false;
  }

  hr = device_->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nullptr, &ps_);
  safe_release(&ps_blob);
  if (FAILED(hr) || !ps_) {
    safe_release(&vs_);
    return false;
  }

  D3D11_SAMPLER_DESC samp{};
  samp.Filter = D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT;
  samp.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
  samp.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
  samp.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
  samp.MaxLOD = D3D11_FLOAT32_MAX;
  if (FAILED(device_->CreateSamplerState(&samp, &linear_sampler_))) return false;

  D3D11_BUFFER_DESC cbd{};
  cbd.ByteWidth = sizeof(HdrMainCB);
  cbd.Usage = D3D11_USAGE_DYNAMIC;
  cbd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
  cbd.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
  if (FAILED(device_->CreateBuffer(&cbd, nullptr, &cb_main_))) return false;

  cbd.ByteWidth = sizeof(DoviMmrCB);
  if (FAILED(device_->CreateBuffer(&cbd, nullptr, &cb_mmr_))) return false;

  D3D11_RASTERIZER_DESC rs{};
  rs.FillMode = D3D11_FILL_SOLID;
  rs.CullMode = D3D11_CULL_NONE;
  rs.ScissorEnable = TRUE;
  rs.DepthClipEnable = TRUE;
  if (FAILED(device_->CreateRasterizerState(&rs, &raster_state_))) return false;

  // Create default 1024x1 identity RPU LUT texture so slot t2 is always valid
  D3D11_TEXTURE2D_DESC lut_desc{};
  lut_desc.Width = 1024;
  lut_desc.Height = 1;
  lut_desc.MipLevels = 1;
  lut_desc.ArraySize = 1;
  lut_desc.Format = DXGI_FORMAT_R16G16B16A16_UNORM;
  lut_desc.SampleDesc.Count = 1;
  lut_desc.Usage = D3D11_USAGE_DYNAMIC;
  lut_desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
  lut_desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
  if (FAILED(device_->CreateTexture2D(&lut_desc, nullptr, &rpu_lut_tex_))) return false;
  if (FAILED(device_->CreateShaderResourceView(rpu_lut_tex_, nullptr, &rpu_lut_srv_))) return false;

  return true;
}

void D3D11VideoRenderer::release_swapchain_locked() {
  safe_release(&swap_rtv_);
  safe_release(&swap_chain4_);
  safe_release(&swap_chain_);
  swap_format_ = DXGI_FORMAT_UNKNOWN;
  swap_w_ = 0;
  swap_h_ = 0;
  swap_is_hdr_pq_ = false;
  swap_is_hdr_scrgb_ = false;
  last_hdr_meta_hash_ = 0;
}

void D3D11VideoRenderer::release_surfaces_locked() {
  release_swapchain_locked();

  safe_release(&shared_output_rtv_);
  safe_release(&shared_output_tex_);
  shared_handle_ = nullptr;
  out_w_ = out_h_ = 0;

  safe_release(&shader_srv_y_);
  safe_release(&shader_srv_uv_);
  safe_release(&shader_in_tex_);
  safe_release(&sw_upload_staging_);
  shader_in_fmt_ = DXGI_FORMAT_UNKNOWN;
  shader_in_w_ = shader_in_h_ = 0;

  safe_release(&cap_rt_rtv_);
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
    safe_release(&rpu_lut_srv_);
    safe_release(&rpu_lut_tex_);
    safe_release(&raster_state_);
    safe_release(&cb_mmr_);
    safe_release(&cb_main_);
    safe_release(&linear_sampler_);
    safe_release(&ps_);
    safe_release(&vs_);
  }
  present_hwnd_ = nullptr;
  monitor_hwnd_ = nullptr;
  device_ = nullptr;
  device_ctx_ = nullptr;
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

bool D3D11VideoRenderer::set_presentation_hwnd(HWND present_hwnd, HWND monitor_hwnd) {
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_) return false;
  ScopedD3DLock d3d_guard(d3d_lock_, d3d_unlock_, d3d_lock_ctx_);
  if (present_hwnd_ != present_hwnd) {
    release_swapchain_locked();
    present_hwnd_ = present_hwnd;
  }
  monitor_hwnd_ = monitor_hwnd ? monitor_hwnd : present_hwnd;
  cached_monitor_ = nullptr;
  refresh_display_hdr_info_locked();

  if (present_hwnd_ && IsWindow(present_hwnd_)) {
    RECT rc{};
    if (GetClientRect(present_hwnd_, &rc)) {
      const int32_t cw = std::max<int32_t>(16, rc.right - rc.left);
      const int32_t ch = std::max<int32_t>(16, rc.bottom - rc.top);
      viewport_w_ = cw;
      viewport_h_ = ch;
      // Immediately allocate & present an opaque pitch-black DXGI Flip buffer so DWM never exposes the desktop during initial buffering!
      if (ensure_swapchain_locked(cw, ch, false) && swap_rtv_ && swap_chain_) {
        const FLOAT black[4] = {0.0f, 0.0f, 0.0f, 1.0f};
        device_ctx_->ClearRenderTargetView(swap_rtv_, black);
        swap_chain_->Present(0, 0);
      }
    }
    return true;
  }
  return present_hwnd == nullptr;
}

void D3D11VideoRenderer::set_viewport(int32_t width, int32_t height, dw_video_fit_mode_t fit_mode) {
  std::lock_guard<std::mutex> lock(mu_);
  if (width > 0 && height > 0) {
    viewport_w_ = width;
    viewport_h_ = height;
  }
  fit_mode_ = fit_mode;
}

void D3D11VideoRenderer::set_hdr_output_mode(dw_hdr_output_mode_t mode) {
  std::lock_guard<std::mutex> lock(mu_);
  hdr_output_mode_ = mode;
}

void D3D11VideoRenderer::set_tone_map_curve(dw_tone_map_curve_t curve) {
  std::lock_guard<std::mutex> lock(mu_);
  tone_map_curve_ = curve;
}

bool D3D11VideoRenderer::is_swapchain_active() const {
  std::lock_guard<std::mutex> lock(mu_);
  return present_hwnd_ != nullptr && IsWindow(present_hwnd_);
}

void D3D11VideoRenderer::refresh_display_hdr_info_locked() {
  HWND ref_hwnd = monitor_hwnd_ ? monitor_hwnd_ : present_hwnd_;
  HMONITOR hmon = MonitorFromWindow(ref_hwnd, MONITOR_DEFAULTTOPRIMARY);
  if (hmon == cached_monitor_ && (frame_seq_ - last_monitor_probe_seq_) < 60 && cached_monitor_ != nullptr) {
    return;
  }
  cached_monitor_ = hmon;
  last_monitor_probe_seq_ = frame_seq_;

  bool hdr_on = false;
  double max_l = 203.0;
  double min_l = 0.05;

  IDXGIDevice* dxgi_dev = nullptr;
  IDXGIAdapter* adapter = nullptr;
  if (device_ &&
      SUCCEEDED(device_->QueryInterface(__uuidof(IDXGIDevice), reinterpret_cast<void**>(&dxgi_dev))) &&
      dxgi_dev) {
    if (SUCCEEDED(dxgi_dev->GetAdapter(&adapter)) && adapter) {
      for (UINT i = 0;; ++i) {
        IDXGIOutput* out = nullptr;
        if (adapter->EnumOutputs(i, &out) == DXGI_ERROR_NOT_FOUND || !out) break;
        DXGI_OUTPUT_DESC odesc{};
        if (SUCCEEDED(out->GetDesc(&odesc)) && (odesc.Monitor == hmon || i == 0)) {
          IDXGIOutput6* out6 = nullptr;
          if (SUCCEEDED(out->QueryInterface(__uuidof(IDXGIOutput6), reinterpret_cast<void**>(&out6))) &&
              out6) {
            DXGI_OUTPUT_DESC1 desc1{};
            if (SUCCEEDED(out6->GetDesc1(&desc1))) {
              const bool match_hdr =
                  (desc1.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020);
              hdr_on = match_hdr;
              if (desc1.MaxLuminance > 50.0f) {
                max_l = static_cast<double>(desc1.MaxLuminance);
              } else {
                max_l = match_hdr ? 1000.0 : 203.0;
              }
              if (desc1.MinLuminance > 0.0f) {
                min_l = static_cast<double>(desc1.MinLuminance);
              }
            }
            safe_release(&out6);
          }
          if (odesc.Monitor == hmon) {
            safe_release(&out);
            break;
          }
        }
        safe_release(&out);
      }
      safe_release(&adapter);
    }
    safe_release(&dxgi_dev);
  }

  monitor_hdr_enabled_ = hdr_on;
  monitor_max_nits_ = std::clamp(max_l, 80.0, 10000.0);
  monitor_min_nits_ = std::clamp(min_l, 0.0001, 10.0);
  monitor_sdr_white_nits_ = hdr_on ? query_windows_sdr_white_nits(hmon) : 203.0;
}

bool D3D11VideoRenderer::ensure_swapchain_locked(int32_t width, int32_t height, bool want_hdr) {
  if (!present_hwnd_ || !IsWindow(present_hwnd_)) return false;
  const int32_t w = std::max<int32_t>(16, width);
  const int32_t h = std::max<int32_t>(16, height);

  const bool currently_hdr = swap_is_hdr_pq_ || swap_is_hdr_scrgb_;
  if (swap_chain_ && swap_rtv_ && currently_hdr == want_hdr) {
    if (swap_w_ == w && swap_h_ == h) return true;

    // Fast in-place SwapChain resize without tearing down HDR signaling
    safe_release(&swap_rtv_);
    if (SUCCEEDED(swap_chain_->ResizeBuffers(2, static_cast<UINT>(w), static_cast<UINT>(h), swap_format_, 0))) {
      ID3D11Texture2D* back_buf = nullptr;
      if (SUCCEEDED(swap_chain_->GetBuffer(0, __uuidof(ID3D11Texture2D), reinterpret_cast<void**>(&back_buf))) &&
          back_buf) {
        if (SUCCEEDED(device_->CreateRenderTargetView(back_buf, nullptr, &swap_rtv_))) {
          safe_release(&back_buf);
          swap_w_ = w;
          swap_h_ = h;
          return true;
        }
        safe_release(&back_buf);
      }
    }
  }

  release_swapchain_locked();

  IDXGIDevice* dxgi_dev = nullptr;
  IDXGIAdapter* adapter = nullptr;
  IDXGIFactory2* factory2 = nullptr;
  if (FAILED(device_->QueryInterface(__uuidof(IDXGIDevice), reinterpret_cast<void**>(&dxgi_dev))) || !dxgi_dev) {
    return false;
  }
  if (FAILED(dxgi_dev->GetAdapter(&adapter)) || !adapter) {
    safe_release(&dxgi_dev);
    return false;
  }
  const HRESULT f_hr = adapter->GetParent(__uuidof(IDXGIFactory2), reinterpret_cast<void**>(&factory2));
  safe_release(&adapter);
  safe_release(&dxgi_dev);
  if (FAILED(f_hr) || !factory2) return false;

  auto try_create_sc = [&](DXGI_FORMAT fmt, DXGI_COLOR_SPACE_TYPE cs, bool* out_cs_ok) -> bool {
    *out_cs_ok = false;
    DXGI_SWAP_CHAIN_DESC1 scd{};
    scd.Width = static_cast<UINT>(w);
    scd.Height = static_cast<UINT>(h);
    scd.Format = fmt;
    scd.Stereo = FALSE;
    scd.SampleDesc.Count = 1;
    scd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    scd.BufferCount = 2;
    scd.Scaling = DXGI_SCALING_STRETCH;
    scd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    scd.AlphaMode = DXGI_ALPHA_MODE_IGNORE;

    if (FAILED(factory2->CreateSwapChainForHwnd(device_, present_hwnd_, &scd, nullptr, nullptr, &swap_chain_)) ||
        !swap_chain_) {
      return false;
    }
    factory2->MakeWindowAssociation(present_hwnd_, DXGI_MWA_NO_ALT_ENTER);

    swap_chain_->QueryInterface(__uuidof(IDXGISwapChain4), reinterpret_cast<void**>(&swap_chain4_));
    if (swap_chain4_) {
      UINT cs_support = 0;
      if (SUCCEEDED(swap_chain4_->CheckColorSpaceSupport(cs, &cs_support)) &&
          (cs_support & DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT)) {
        if (SUCCEEDED(swap_chain4_->SetColorSpace1(cs))) {
          *out_cs_ok = true;
        }
      }
    }
    return true;
  };

  bool created = false;
  if (want_hdr) {
    // 1. Primary Commercial HDR10 Passthrough: 10-bit R10G10B10A2_UNORM + BT.2020 ST.2084 PQ
    bool cs_ok = false;
    if (try_create_sc(
            DXGI_FORMAT_R10G10B10A2_UNORM,
            DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020,
            &cs_ok) &&
        cs_ok) {
      swap_format_ = DXGI_FORMAT_R10G10B10A2_UNORM;
      swap_is_hdr_pq_ = true;
      created = true;
    } else {
      release_swapchain_locked();
      // 2. Secondary HDR Passthrough: 16-bit FP16 scRGB (G10_NONE_P709 linear wide-gamut)
      if (try_create_sc(
              DXGI_FORMAT_R16G16B16A16_FLOAT,
              DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709,
              &cs_ok) &&
          cs_ok) {
        swap_format_ = DXGI_FORMAT_R16G16B16A16_FLOAT;
        swap_is_hdr_scrgb_ = true;
        created = true;
      } else {
        release_swapchain_locked();
      }
    }
  }

  if (!created) {
    bool cs_ok = false;
    if (try_create_sc(
            DXGI_FORMAT_B8G8R8A8_UNORM,
            DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709,
            &cs_ok)) {
      swap_format_ = DXGI_FORMAT_B8G8R8A8_UNORM;
      created = true;
    }
  }

  safe_release(&factory2);
  if (!created || !swap_chain_) return false;

  ID3D11Texture2D* back_buf = nullptr;
  if (FAILED(swap_chain_->GetBuffer(0, __uuidof(ID3D11Texture2D), reinterpret_cast<void**>(&back_buf))) ||
      !back_buf) {
    release_swapchain_locked();
    return false;
  }
  const HRESULT rtv_hr = device_->CreateRenderTargetView(back_buf, nullptr, &swap_rtv_);
  safe_release(&back_buf);
  if (FAILED(rtv_hr) || !swap_rtv_) {
    release_swapchain_locked();
    return false;
  }

  swap_w_ = w;
  swap_h_ = h;
  return true;
}

void D3D11VideoRenderer::update_swapchain_hdr10_metadata_locked(const HdrDoviFrameParams& params) {
  if (!swap_chain4_ || !swap_is_hdr_pq_) return;

  const uint16_t max_master = static_cast<uint16_t>(std::clamp(params.source_max_nits, 100.0, 10000.0));
  const uint16_t min_master = static_cast<uint16_t>(std::clamp(params.source_min_nits * 10000.0, 1.0, 50000.0));
  const uint16_t max_cll = static_cast<uint16_t>(
      std::clamp(params.scene_max_nits > 0.0 ? params.scene_max_nits : params.source_max_nits, 0.0, 10000.0));
  const uint16_t max_fall = static_cast<uint16_t>(std::clamp(params.scene_avg_nits, 0.0, 10000.0));

  const uint64_t hash =
      (static_cast<uint64_t>(max_master) << 48) |
      (static_cast<uint64_t>(min_master) << 32) |
      (static_cast<uint64_t>(max_cll) << 16) |
      static_cast<uint64_t>(max_fall);
  if (hash == last_hdr_meta_hash_) return;
  last_hdr_meta_hash_ = hash;

  DXGI_HDR_METADATA_HDR10 meta{};
  // ITU-R BT.2020 primaries in 1/50000 units
  meta.RedPrimary[0] = 35400;   // 0.708
  meta.RedPrimary[1] = 14600;   // 0.292
  meta.GreenPrimary[0] = 8500;  // 0.170
  meta.GreenPrimary[1] = 39850; // 0.797
  meta.BluePrimary[0] = 6550;   // 0.131
  meta.BluePrimary[1] = 2300;   // 0.046
  meta.WhitePoint[0] = 15635;   // 0.3127
  meta.WhitePoint[1] = 16450;   // 0.3290
  meta.MaxMasteringLuminance = max_master;
  meta.MinMasteringLuminance = min_master;
  meta.MaxContentLightLevel = max_cll;
  meta.MaxFrameAverageLightLevel = max_fall;

  swap_chain4_->SetHDRMetaData(DXGI_HDR_METADATA_TYPE_HDR10, sizeof(meta), &meta);
}

bool D3D11VideoRenderer::ensure_shared_output_texture_locked(int32_t width, int32_t height) {
  if (shared_output_tex_ && shared_output_rtv_ && shared_handle_ &&
      out_w_ == width && out_h_ == height) {
    return true;
  }

  safe_release(&shared_output_rtv_);
  safe_release(&shared_output_tex_);
  shared_handle_ = nullptr;
  out_w_ = out_h_ = 0;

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
  if (FAILED(device_->CreateRenderTargetView(shared_output_tex_, nullptr, &shared_output_rtv_)) ||
      !shared_output_rtv_) {
    safe_release(&shared_output_tex_);
    return false;
  }

  IDXGIResource* res = nullptr;
  if (FAILED(shared_output_tex_->QueryInterface(__uuidof(IDXGIResource), reinterpret_cast<void**>(&res))) ||
      !res) {
    safe_release(&shared_output_rtv_);
    safe_release(&shared_output_tex_);
    return false;
  }
  const HRESULT hr = res->GetSharedHandle(&shared_handle_);
  safe_release(&res);
  if (FAILED(hr) || !shared_handle_) {
    safe_release(&shared_output_rtv_);
    safe_release(&shared_output_tex_);
    shared_handle_ = nullptr;
    return false;
  }

  out_w_ = width;
  out_h_ = height;
  return true;
}

bool D3D11VideoRenderer::upload_or_bind_frame_srvs_locked(
    const AVFrame* frame,
    ID3D11ShaderResourceView** out_srv_y,
    ID3D11ShaderResourceView** out_srv_uv,
    float* out_p010_scale,
    float* out_uv_max_u,
    float* out_uv_max_v) {
  *out_srv_y = nullptr;
  *out_srv_uv = nullptr;
  *out_p010_scale = 1.0f;
  *out_uv_max_u = 1.0f;
  *out_uv_max_v = 1.0f;

  auto ensure_shader_in_surface = [&](DXGI_FORMAT fmt, int32_t tex_w, int32_t tex_h, bool need_staging) -> bool {
    if (!shader_in_tex_ || !shader_srv_y_ || !shader_srv_uv_ ||
        shader_in_fmt_ != fmt || shader_in_w_ != tex_w || shader_in_h_ != tex_h) {
      safe_release(&shader_srv_y_);
      safe_release(&shader_srv_uv_);
      safe_release(&shader_in_tex_);
      safe_release(&sw_upload_staging_);
      shader_in_fmt_ = DXGI_FORMAT_UNKNOWN;
      shader_in_w_ = shader_in_h_ = 0;

      D3D11_TEXTURE2D_DESC td{};
      td.Width = static_cast<UINT>(tex_w);
      td.Height = static_cast<UINT>(tex_h);
      td.MipLevels = 1;
      td.ArraySize = 1;
      td.Format = fmt;
      td.SampleDesc.Count = 1;
      td.Usage = D3D11_USAGE_DEFAULT;
      td.BindFlags = D3D11_BIND_SHADER_RESOURCE;
      if (FAILED(device_->CreateTexture2D(&td, nullptr, &shader_in_tex_))) return false;

      const bool is_16 = (fmt == DXGI_FORMAT_P010 || fmt == DXGI_FORMAT_P016);
      D3D11_SHADER_RESOURCE_VIEW_DESC sd_y{};
      sd_y.Format = is_16 ? DXGI_FORMAT_R16_UNORM : DXGI_FORMAT_R8_UNORM;
      sd_y.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
      sd_y.Texture2D.MipLevels = 1;
      if (FAILED(device_->CreateShaderResourceView(shader_in_tex_, &sd_y, &shader_srv_y_))) {
        safe_release(&shader_in_tex_);
        return false;
      }

      D3D11_SHADER_RESOURCE_VIEW_DESC sd_uv{};
      sd_uv.Format = is_16 ? DXGI_FORMAT_R16G16_UNORM : DXGI_FORMAT_R8G8_UNORM;
      sd_uv.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
      sd_uv.Texture2D.MipLevels = 1;
      if (FAILED(device_->CreateShaderResourceView(shader_in_tex_, &sd_uv, &shader_srv_uv_))) {
        safe_release(&shader_srv_y_);
        safe_release(&shader_in_tex_);
        return false;
      }

      shader_in_fmt_ = fmt;
      shader_in_w_ = tex_w;
      shader_in_h_ = tex_h;
    }

    if (need_staging && !sw_upload_staging_) {
      D3D11_TEXTURE2D_DESC stg{};
      stg.Width = static_cast<UINT>(tex_w);
      stg.Height = static_cast<UINT>(tex_h);
      stg.MipLevels = 1;
      stg.ArraySize = 1;
      stg.Format = fmt;
      stg.SampleDesc.Count = 1;
      stg.Usage = D3D11_USAGE_STAGING;
      stg.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
      if (FAILED(device_->CreateTexture2D(&stg, nullptr, &sw_upload_staging_))) return false;
    }
    return true;
  };

  // Path 1: Zero-CPU D3D11VA Hardware Decoded NV12 / 10-bit P010 / P016 texture array slice!
  if (frame->format == AV_PIX_FMT_D3D11 && frame->data[0]) {
    auto* in_tex = reinterpret_cast<ID3D11Texture2D*>(frame->data[0]);
    const UINT slice = static_cast<UINT>(reinterpret_cast<intptr_t>(frame->data[1]));
    D3D11_TEXTURE2D_DESC in_desc{};
    in_tex->GetDesc(&in_desc);

    if (in_desc.Format != DXGI_FORMAT_NV12 &&
        in_desc.Format != DXGI_FORMAT_P010 &&
        in_desc.Format != DXGI_FORMAT_P016) {
      return false;
    }

    const int32_t tex_w = static_cast<int32_t>(in_desc.Width);
    const int32_t tex_h = static_cast<int32_t>(in_desc.Height);
    if (!ensure_shader_in_surface(in_desc.Format, tex_w, tex_h, false)) return false;

    // Pure GPU-VRAM subresource copy (0% CPU, ~0.05ms on 4K P010, immune to BIND_DECODER-only drivers)
    device_ctx_->CopySubresourceRegion(shader_in_tex_, 0, 0, 0, 0, in_tex, slice, nullptr);

    *out_srv_y = shader_srv_y_;
    *out_srv_uv = shader_srv_uv_;
    *out_p010_scale = (in_desc.Format == DXGI_FORMAT_P010) ? (65535.0f / 65472.0f) : 1.0f;
    *out_uv_max_u = static_cast<float>(frame->width) / static_cast<float>(tex_w);
    *out_uv_max_v = static_cast<float>(frame->height) / static_cast<float>(tex_h);
    return true;
  }

  // Path 2: Software-decoded 10-bit (YUV420P10LE / P010LE) or 8-bit (YUV420P / YUVJ420P / NV12)
  const auto av_fmt = static_cast<AVPixelFormat>(frame->format);
  const int32_t w = frame->width & ~1;
  const int32_t h = frame->height & ~1;
  if (w <= 0 || h <= 0) return false;

  if (av_fmt == AV_PIX_FMT_P010LE || av_fmt == AV_PIX_FMT_YUV420P10LE) {
    if (!ensure_shader_in_surface(DXGI_FORMAT_P010, w, h, true)) return false;
    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (FAILED(device_ctx_->Map(sw_upload_staging_, 0, D3D11_MAP_WRITE, 0, &mapped)) || !mapped.pData) {
      return false;
    }
    auto* dst_base = static_cast<uint8_t*>(mapped.pData);
    const size_t pitch = mapped.RowPitch;

    if (av_fmt == AV_PIX_FMT_P010LE) {
      for (int32_t y = 0; y < h; ++y) {
        std::memcpy(
            dst_base + static_cast<size_t>(y) * pitch,
            frame->data[0] + static_cast<size_t>(y) * frame->linesize[0],
            static_cast<size_t>(w) * 2);
      }
      uint8_t* dst_uv = dst_base + static_cast<size_t>(h) * pitch;
      for (int32_t y = 0; y < h / 2; ++y) {
        std::memcpy(
            dst_uv + static_cast<size_t>(y) * pitch,
            frame->data[1] + static_cast<size_t>(y) * frame->linesize[1],
            static_cast<size_t>(w) * 2);
      }
    } else {
      // YUV420P10LE -> shift 10-bit low bits left by 6 into P010 MSB layout!
      for (int32_t y = 0; y < h; ++y) {
        const auto* src_y = reinterpret_cast<const uint16_t*>(
            frame->data[0] + static_cast<size_t>(y) * frame->linesize[0]);
        auto* dst_y = reinterpret_cast<uint16_t*>(dst_base + static_cast<size_t>(y) * pitch);
        for (int32_t x = 0; x < w; ++x) {
          dst_y[x] = static_cast<uint16_t>((src_y[x] & 0x03FFu) << 6);
        }
      }
      uint8_t* dst_uv_base = dst_base + static_cast<size_t>(h) * pitch;
      const int32_t uv_w = w / 2;
      for (int32_t y = 0; y < h / 2; ++y) {
        const auto* src_u = reinterpret_cast<const uint16_t*>(
            frame->data[1] + static_cast<size_t>(y) * frame->linesize[1]);
        const auto* src_v = reinterpret_cast<const uint16_t*>(
            frame->data[2] + static_cast<size_t>(y) * frame->linesize[2]);
        auto* dst_uv = reinterpret_cast<uint16_t*>(dst_uv_base + static_cast<size_t>(y) * pitch);
        for (int32_t x = 0; x < uv_w; ++x) {
          dst_uv[x * 2 + 0] = static_cast<uint16_t>((src_u[x] & 0x03FFu) << 6);
          dst_uv[x * 2 + 1] = static_cast<uint16_t>((src_v[x] & 0x03FFu) << 6);
        }
      }
    }

    device_ctx_->Unmap(sw_upload_staging_, 0);
    device_ctx_->CopyResource(shader_in_tex_, sw_upload_staging_);
    *out_srv_y = shader_srv_y_;
    *out_srv_uv = shader_srv_uv_;
    *out_p010_scale = 65535.0f / 65472.0f;
    return true;
  }

  if (av_fmt == AV_PIX_FMT_NV12 || av_fmt == AV_PIX_FMT_YUV420P || av_fmt == AV_PIX_FMT_YUVJ420P) {
    if (!ensure_shader_in_surface(DXGI_FORMAT_NV12, w, h, true)) return false;
    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (FAILED(device_ctx_->Map(sw_upload_staging_, 0, D3D11_MAP_WRITE, 0, &mapped)) || !mapped.pData) {
      return false;
    }
    auto* dst_base = static_cast<uint8_t*>(mapped.pData);
    const size_t pitch = mapped.RowPitch;

    for (int32_t y = 0; y < h; ++y) {
      std::memcpy(
          dst_base + static_cast<size_t>(y) * pitch,
          frame->data[0] + static_cast<size_t>(y) * frame->linesize[0],
          static_cast<size_t>(w));
    }
    uint8_t* dst_uv = dst_base + static_cast<size_t>(h) * pitch;
    if (av_fmt == AV_PIX_FMT_NV12) {
      for (int32_t y = 0; y < h / 2; ++y) {
        std::memcpy(
            dst_uv + static_cast<size_t>(y) * pitch,
            frame->data[1] + static_cast<size_t>(y) * frame->linesize[1],
            static_cast<size_t>(w));
      }
    } else {
      const int32_t uv_w = w / 2;
      for (int32_t y = 0; y < h / 2; ++y) {
        const uint8_t* u_row = frame->data[1] + static_cast<size_t>(y) * frame->linesize[1];
        const uint8_t* v_row = frame->data[2] + static_cast<size_t>(y) * frame->linesize[2];
        uint8_t* d_row = dst_uv + static_cast<size_t>(y) * pitch;
        for (int32_t x = 0; x < uv_w; ++x) {
          d_row[x * 2 + 0] = u_row[x];
          d_row[x * 2 + 1] = v_row[x];
        }
      }
    }

    device_ctx_->Unmap(sw_upload_staging_, 0);
    device_ctx_->CopyResource(shader_in_tex_, sw_upload_staging_);
    *out_srv_y = shader_srv_y_;
    *out_srv_uv = shader_srv_uv_;
    *out_p010_scale = 1.0f;
    return true;
  }

  return false;
}

bool D3D11VideoRenderer::ensure_rpu_lut_locked(const HdrDoviFrameParams& params) {
  if (!params.reshape_active || !rpu_lut_tex_) return true;
  if (params.rpu_signature != 0 && params.rpu_signature == uploaded_rpu_sig_) {
    return true;
  }

  D3D11_MAPPED_SUBRESOURCE mapped{};
  if (FAILED(device_ctx_->Map(rpu_lut_tex_, 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped)) || !mapped.pData) {
    return false;
  }
  std::memcpy(mapped.pData, params.reshape_lut_rgba16.data(), 1024 * 4 * sizeof(uint16_t));
  device_ctx_->Unmap(rpu_lut_tex_, 0);
  uploaded_rpu_sig_ = params.rpu_signature;
  return true;
}

bool D3D11VideoRenderer::draw_quad_to_rtv_locked(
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
    double effective_dst_peak_nits) {
  if (!rtv || !vs_ || !ps_ || !cb_main_ || !cb_mmr_ || !srv_y || !srv_uv) return false;

  if (!ensure_rpu_lut_locked(params)) return false;

  // Populate main constant buffer
  HdrMainCB cb{};
  cb.ycc_offset_and_scale[0] = params.ycc_offset[0];
  cb.ycc_offset_and_scale[1] = params.ycc_offset[1];
  cb.ycc_offset_and_scale[2] = params.ycc_offset[2];
  cb.ycc_offset_and_scale[3] = p010_scale;

  cb.ycc_row0[0] = params.ycc_to_rgb_matrix[0];
  cb.ycc_row0[1] = params.ycc_to_rgb_matrix[1];
  cb.ycc_row0[2] = params.ycc_to_rgb_matrix[2];
  cb.ycc_row0[3] = uv_max_u;

  cb.ycc_row1[0] = params.ycc_to_rgb_matrix[3];
  cb.ycc_row1[1] = params.ycc_to_rgb_matrix[4];
  cb.ycc_row1[2] = params.ycc_to_rgb_matrix[5];
  cb.ycc_row1[3] = uv_max_v;

  cb.ycc_row2[0] = params.ycc_to_rgb_matrix[6];
  cb.ycc_row2[1] = params.ycc_to_rgb_matrix[7];
  cb.ycc_row2[2] = params.ycc_to_rgb_matrix[8];
  cb.ycc_row2[3] = 0.0f;

  cb.lms_row0[0] = params.linear_lms_to_bt2020[0];
  cb.lms_row0[1] = params.linear_lms_to_bt2020[1];
  cb.lms_row0[2] = params.linear_lms_to_bt2020[2];

  cb.lms_row1[0] = params.linear_lms_to_bt2020[3];
  cb.lms_row1[1] = params.linear_lms_to_bt2020[4];
  cb.lms_row1[2] = params.linear_lms_to_bt2020[5];

  cb.lms_row2[0] = params.linear_lms_to_bt2020[6];
  cb.lms_row2[1] = params.linear_lms_to_bt2020[7];
  cb.lms_row2[2] = params.linear_lms_to_bt2020[8];

  cb.peaks_nits[0] = static_cast<float>(effective_src_peak_nits);
  cb.peaks_nits[1] = static_cast<float>(effective_dst_peak_nits);
  cb.peaks_nits[2] = static_cast<float>(monitor_sdr_white_nits_);
  cb.peaks_nits[3] = static_cast<float>(params.scene_avg_nits);

  cb.dovi_trim[0] = params.trim_slope;
  cb.dovi_trim[1] = params.trim_offset;
  cb.dovi_trim[2] = params.trim_power;
  cb.dovi_trim[3] = params.trim_saturation_gain;

  int32_t eotf_mode = 0; // SDR
  if (params.hdr_format == DW_HDR_HLG) {
    eotf_mode = 1;
  } else if (params.hdr_format != DW_HDR_NONE) {
    eotf_mode = 2; // PQ ST.2084
  }

  cb.flags0[0] = params.input_full_range ? 1 : 0;
  cb.flags0[1] = params.reshape_active ? 1 : 0;
  cb.flags0[2] = eotf_mode;
  cb.flags0[3] = shader_output_mode;

  cb.flags1[0] = static_cast<int32_t>(tone_map_curve_);
  cb.flags1[1] = params.has_l2_trim ? 1 : 0;
  cb.flags1[2] = params.has_mmr_cb ? 1 : 0;
  cb.flags1[3] = params.has_mmr_cr ? 1 : 0;

  cb.flags2[0] = params.mmr_cb_pieces;
  cb.flags2[1] = params.mmr_cr_pieces;
  cb.flags2[2] = (params.hdr_format != DW_HDR_NONE) ? 1 : 0;
  cb.flags2[3] = (hdr_output_mode_ == DW_HDR_OUTPUT_FORCE_PASSTHROUGH) ? 1 : 0;

  D3D11_MAPPED_SUBRESOURCE mapped_cb{};
  if (FAILED(device_ctx_->Map(cb_main_, 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped_cb)) || !mapped_cb.pData) {
    return false;
  }
  std::memcpy(mapped_cb.pData, &cb, sizeof(cb));
  device_ctx_->Unmap(cb_main_, 0);

  if (params.has_mmr_cb || params.has_mmr_cr) {
    DoviMmrCB mmr_cb{};
    for (size_t i = 0; i < 8; ++i) {
      const auto& scb = params.mmr_cb[i];
      mmr_cb.cb_pieces[i].header[0] = scb.pivot_low;
      mmr_cb.cb_pieces[i].header[1] = scb.pivot_high;
      mmr_cb.cb_pieces[i].header[2] = scb.constant;
      mmr_cb.cb_pieces[i].header[3] = static_cast<float>(scb.order);
      std::memcpy(mmr_cb.cb_pieces[i].coeff, scb.coeff, sizeof(scb.coeff));

      const auto& scr = params.mmr_cr[i];
      mmr_cb.cr_pieces[i].header[0] = scr.pivot_low;
      mmr_cb.cr_pieces[i].header[1] = scr.pivot_high;
      mmr_cb.cr_pieces[i].header[2] = scr.constant;
      mmr_cb.cr_pieces[i].header[3] = static_cast<float>(scr.order);
      std::memcpy(mmr_cb.cr_pieces[i].coeff, scr.coeff, sizeof(scr.coeff));
    }
    D3D11_MAPPED_SUBRESOURCE mapped_mmr{};
    if (SUCCEEDED(device_ctx_->Map(cb_mmr_, 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped_mmr)) && mapped_mmr.pData) {
      std::memcpy(mapped_mmr.pData, &mmr_cb, sizeof(mmr_cb));
      device_ctx_->Unmap(cb_mmr_, 0);
    }
  }

  // Clear letterbox / pillarbox bars to pure black (0 nits in PQ, scRGB, and SDR alike!)
  const FLOAT clear_black[4] = {0.0f, 0.0f, 0.0f, 1.0f};
  device_ctx_->ClearRenderTargetView(rtv, clear_black);

  D3D11_VIEWPORT vp{};
  D3D11_RECT scissor{};
  compute_fitted_viewport(target_w, target_h, video_w, video_h, fit, &vp, &scissor);

  device_ctx_->OMSetRenderTargets(1, &rtv, nullptr);
  device_ctx_->RSSetState(raster_state_);
  device_ctx_->RSSetViewports(1, &vp);
  device_ctx_->RSSetScissorRects(1, &scissor);

  device_ctx_->IASetInputLayout(nullptr);
  device_ctx_->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);

  device_ctx_->VSSetShader(vs_, nullptr, 0);
  device_ctx_->VSSetConstantBuffers(0, 1, &cb_main_);

  device_ctx_->PSSetShader(ps_, nullptr, 0);
  ID3D11Buffer* ps_cbs[2] = {cb_main_, cb_mmr_};
  device_ctx_->PSSetConstantBuffers(0, 2, ps_cbs);
  ID3D11ShaderResourceView* srvs[3] = {srv_y, srv_uv, rpu_lut_srv_};
  device_ctx_->PSSetShaderResources(0, 3, srvs);
  device_ctx_->PSSetSamplers(0, 1, &linear_sampler_);

  device_ctx_->Draw(3, 0);

  // Unbind SRVs & RTV cleanly so decoder / staging copies never hazard-conflict
  ID3D11ShaderResourceView* null_srvs[3] = {nullptr, nullptr, nullptr};
  device_ctx_->PSSetShaderResources(0, 3, null_srvs);
  ID3D11RenderTargetView* null_rtv[1] = {nullptr};
  device_ctx_->OMSetRenderTargets(1, null_rtv, nullptr);

  return true;
}

bool D3D11VideoRenderer::render_frame(
    const AVStream* stream,
    const AVFrame* frame,
    dw_hdr_format_t hdr_format,
    const StaticHdrMetadata& static_hdr,
    int64_t pts_us,
    dw_gpu_surface_info_t* out_info,
    HdrRenderTelemetry* out_telemetry) {
  if (!frame || frame->width <= 0 || frame->height <= 0) return false;
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_) return false;

  ScopedD3DLock d3d_guard(d3d_lock_, d3d_unlock_, d3d_lock_ctx_);

  refresh_display_hdr_info_locked();

  HdrDoviFrameParams params{};
  build_hdr_dovi_frame_params(
      stream, frame, hdr_format, static_hdr, monitor_max_nits_, &params);

  // Asymmetric EMA for RPU L1 scene max luminance: instant jump up on bright cuts, smooth 12-frame decay
  const double raw_peak =
      (params.scene_max_nits > 80.0) ? params.scene_max_nits : params.source_max_nits;
  if (frame_seq_ == 0 || raw_peak >= smoothed_scene_peak_nits_) {
    smoothed_scene_peak_nits_ = raw_peak;
  } else {
    smoothed_scene_peak_nits_ = smoothed_scene_peak_nits_ * 0.90 + raw_peak * 0.10;
  }

  ID3D11ShaderResourceView* srv_y = nullptr;
  ID3D11ShaderResourceView* srv_uv = nullptr;
  float p010_scale = 1.0f;
  float uv_max_u = 1.0f;
  float uv_max_v = 1.0f;
  if (!upload_or_bind_frame_srvs_locked(
          frame, &srv_y, &srv_uv, &p010_scale, &uv_max_u, &uv_max_v)) {
    return false;
  }

  last_video_w_ = frame->width;
  last_video_h_ = frame->height;
  last_p010_scale_ = p010_scale;
  last_uv_max_u_ = uv_max_u;
  last_uv_max_v_ = uv_max_v;
  last_frame_params_ = params;

  const bool source_is_hdr = (params.hdr_format != DW_HDR_NONE);
  const bool use_swapchain = (present_hwnd_ != nullptr && IsWindow(present_hwnd_));

  bool rendered = false;
  bool active_hdr_passthrough = false;

  if (use_swapchain) {
    int32_t vp_w = viewport_w_;
    int32_t vp_h = viewport_h_;
    if (vp_w <= 0 || vp_h <= 0) {
      RECT rc{};
      if (GetClientRect(present_hwnd_, &rc)) {
        vp_w = rc.right - rc.left;
        vp_h = rc.bottom - rc.top;
      }
    }
    vp_w = std::max<int32_t>(16, vp_w);
    vp_h = std::max<int32_t>(16, vp_h);

    const bool want_hdr =
        source_is_hdr &&
        (hdr_output_mode_ == DW_HDR_OUTPUT_FORCE_PASSTHROUGH ||
         (hdr_output_mode_ == DW_HDR_OUTPUT_AUTO_PASSTHROUGH && monitor_hdr_enabled_));

    if (ensure_swapchain_locked(vp_w, vp_h, want_hdr)) {
      int32_t shader_out_mode = 2; // SDR sRGB
      double dst_peak = 203.0;
      if (swap_is_hdr_pq_) {
        shader_out_mode = 0; // 10-bit ST.2084 PQ BT.2020 Direct Passthrough
        dst_peak = monitor_hdr_enabled_ ? monitor_max_nits_ : 1000.0;
        active_hdr_passthrough = true;
        update_swapchain_hdr10_metadata_locked(params);
      } else if (swap_is_hdr_scrgb_) {
        shader_out_mode = 1; // 16-bit FP16 scRGB Direct Passthrough
        dst_peak = monitor_hdr_enabled_ ? monitor_max_nits_ : 1000.0;
        active_hdr_passthrough = true;
      }

      if (draw_quad_to_rtv_locked(
              swap_rtv_,
              swap_w_,
              swap_h_,
              frame->width,
              frame->height,
              fit_mode_,
              srv_y,
              srv_uv,
              p010_scale,
              uv_max_u,
              uv_max_v,
              params,
              shader_out_mode,
              smoothed_scene_peak_nits_,
              dst_peak)) {
        rendered = SUCCEEDED(swap_chain_->Present(0, 0));
      }
    }
  }

  // Fallback path (headless / GpuSurfaceTexture mode when no presentation HWND is attached)
  if (!rendered && !use_swapchain) {
    if (ensure_shared_output_texture_locked(frame->width, frame->height)) {
      rendered = draw_quad_to_rtv_locked(
          shared_output_rtv_,
          out_w_,
          out_h_,
          frame->width,
          frame->height,
          DW_FIT_FILL,
          srv_y,
          srv_uv,
          p010_scale,
          uv_max_u,
          uv_max_v,
          params,
          /*shader_output_mode=*/2,
          smoothed_scene_peak_nits_,
          203.0);
      if (rendered) {
        device_ctx_->Flush();
      }
    }
  }

  if (!rendered) return false;

  last_pts_us_ = pts_us;
  ++frame_seq_;

  telemetry_.display_max_nits = monitor_max_nits_;
  telemetry_.sdr_white_nits = monitor_sdr_white_nits_;
  telemetry_.monitor_hdr_enabled = monitor_hdr_enabled_;
  telemetry_.hdr_passthrough_active = active_hdr_passthrough;
  telemetry_.swapchain_active = use_swapchain;
  telemetry_.dovi_rpu_active = params.has_dovi_rpu;
  telemetry_.dovi_profile = params.dovi_profile;
  telemetry_.max_cll_nits = params.scene_max_nits;
  telemetry_.max_fall_nits = params.scene_avg_nits;
  telemetry_.mastering_min_nits = params.source_min_nits;
  telemetry_.mastering_max_nits = params.source_max_nits;

  if (out_telemetry) *out_telemetry = telemetry_;
  if (out_info) {
    out_info->shared_handle = shared_handle_;
    out_info->width = frame->width;
    out_info->height = frame->height;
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

HdrRenderTelemetry D3D11VideoRenderer::get_telemetry() const {
  std::lock_guard<std::mutex> lock(mu_);
  return telemetry_;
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
  if (!initialized_ || !shader_srv_y_ || !shader_srv_uv_ || frame_seq_ == 0 ||
      last_video_w_ <= 0 || last_video_h_ <= 0) {
    return 0;
  }

  ScopedD3DLock d3d_guard(d3d_lock_, d3d_unlock_, d3d_lock_ctx_);

  if (!cap_rt_tex_ || !cap_rt_rtv_ || !cap_staging_tex_ ||
      cap_w_ != target_w || cap_h_ != target_h) {
    safe_release(&cap_rt_rtv_);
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
    if (FAILED(device_->CreateRenderTargetView(cap_rt_tex_, nullptr, &cap_rt_rtv_))) {
      safe_release(&cap_rt_tex_);
      return -3;
    }

    D3D11_TEXTURE2D_DESC stg_desc = rt_desc;
    stg_desc.Usage = D3D11_USAGE_STAGING;
    stg_desc.BindFlags = 0;
    stg_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    if (FAILED(device_->CreateTexture2D(&stg_desc, nullptr, &cap_staging_tex_))) {
      safe_release(&cap_rt_rtv_);
      safe_release(&cap_rt_tex_);
      return -3;
    }
    cap_w_ = target_w;
    cap_h_ = target_h;
  }

  // Render current HDR/DV/SDR frame directly at low resolution (e.g. 160x90) in SDR mode!
  if (!draw_quad_to_rtv_locked(
          cap_rt_rtv_,
          target_w,
          target_h,
          last_video_w_,
          last_video_h_,
          DW_FIT_FILL,
          shader_srv_y_,
          shader_srv_uv_,
          last_p010_scale_,
          last_uv_max_u_,
          last_uv_max_v_,
          last_frame_params_,
          /*shader_output_mode=*/2,
          smoothed_scene_peak_nits_,
          203.0)) {
    return -4;
  }

  device_ctx_->CopyResource(cap_staging_tex_, cap_rt_tex_);
  D3D11_MAPPED_SUBRESOURCE mapped{};
  if (FAILED(device_ctx_->Map(cap_staging_tex_, 0, D3D11_MAP_READ, 0, &mapped)) || !mapped.pData) {
    return -5;
  }
  for (int32_t y = 0; y < target_h; ++y) {
    const uint8_t* src = static_cast<const uint8_t*>(mapped.pData) + static_cast<size_t>(y) * mapped.RowPitch;
    uint8_t* dst = out_rgba + static_cast<size_t>(y) * target_w * 4;
    for (int32_t x = 0; x < target_w; ++x) {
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
