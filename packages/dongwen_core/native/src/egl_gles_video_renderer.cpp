#include "egl_gles_video_renderer.hpp"

#ifdef __ANDROID__

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string>

#ifndef WINDOW_FORMAT_RGBA_8888
#define WINDOW_FORMAT_RGBA_8888 1
#endif
#ifndef EGL_GL_COLORSPACE_KHR
#define EGL_GL_COLORSPACE_KHR 0x309D
#endif
#ifndef EGL_GL_COLORSPACE_BT2020_PQ_EXT
#define EGL_GL_COLORSPACE_BT2020_PQ_EXT 0x3340
#endif
#ifndef EGL_SMPTE2086_DISPLAY_PRIMARY_RX_EXT
#define EGL_SMPTE2086_DISPLAY_PRIMARY_RX_EXT 0x3341
#define EGL_SMPTE2086_DISPLAY_PRIMARY_RY_EXT 0x3342
#define EGL_SMPTE2086_DISPLAY_PRIMARY_GX_EXT 0x3343
#define EGL_SMPTE2086_DISPLAY_PRIMARY_GY_EXT 0x3344
#define EGL_SMPTE2086_DISPLAY_PRIMARY_BX_EXT 0x3345
#define EGL_SMPTE2086_DISPLAY_PRIMARY_BY_EXT 0x3346
#define EGL_SMPTE2086_WHITE_POINT_X_EXT 0x3347
#define EGL_SMPTE2086_WHITE_POINT_Y_EXT 0x3348
#define EGL_SMPTE2086_MAX_LUMINANCE_EXT 0x3349
#define EGL_SMPTE2086_MIN_LUMINANCE_EXT 0x334A
#define EGL_METADATA_SCALING_EXT 50000
#endif
#ifndef EGL_CTA861_3_MAX_CONTENT_LIGHT_LEVEL_EXT
#define EGL_CTA861_3_MAX_CONTENT_LIGHT_LEVEL_EXT 0x3360
#define EGL_CTA861_3_MAX_FRAME_AVERAGE_LEVEL_EXT 0x3361
#endif

namespace dongwen {

namespace {

bool has_egl_ext(const char* exts, const char* needle) {
  if (!exts || !needle) return false;
  const std::string s(exts);
  const std::string n(needle);
  size_t pos = 0;
  while ((pos = s.find(n, pos)) != std::string::npos) {
    const bool start_ok = (pos == 0 || s[pos - 1] == ' ');
    const size_t end = pos + n.size();
    const bool end_ok = (end == s.size() || s[end] == ' ');
    if (start_ok && end_ok) return true;
    pos = end;
  }
  return false;
}

class ScopedEglBind {
 public:
  ScopedEglBind(EGLDisplay dpy, EGLSurface surf, EGLContext ctx)
      : dpy_(dpy), ok_(false) {
    if (dpy_ != EGL_NO_DISPLAY && surf != EGL_NO_SURFACE && ctx != EGL_NO_CONTEXT) {
      ok_ = (eglMakeCurrent(dpy_, surf, surf, ctx) == EGL_TRUE);
    }
  }
  ~ScopedEglBind() {
    if (ok_ && dpy_ != EGL_NO_DISPLAY) {
      eglMakeCurrent(dpy_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }
  }
  bool ok() const { return ok_; }

 private:
  EGLDisplay dpy_;
  bool ok_;
};

constexpr const char* kGles3Vs = R"GLSL(#version 300 es
precision highp float;
uniform vec2 u_uv_limit;
out vec2 v_uv;

void main() {
  vec2 grid = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
  gl_Position = vec4(grid * vec2(2.0, -2.0) + vec2(-1.0, 1.0), 0.0, 1.0);
  v_uv = grid * u_uv_limit;
}
)GLSL";

constexpr const char* kGles3HdrDoviFs = R"GLSL(#version 300 es
precision highp float;
precision highp int;

in vec2 v_uv;
out vec4 fragColor;

uniform sampler2D u_tex_y;
uniform sampler2D u_tex_u;
uniform sampler2D u_tex_v;
uniform sampler2D u_tex_rpu;

// x: 0=8bit_planar, 1=8bit_nv12, 2=16bit_planar(RG8), 3=16bit_p010_semiplanar(RGBA8)
uniform int   u_layout_mode;
uniform float u_bit_divisor;
uniform vec2  u_luma_size;
uniform vec2  u_chroma_size;

uniform vec3  u_ycc_offset;
uniform mat3  u_ycc_to_nonlin; // columns loaded via transpose=GL_TRUE from row-major
uniform mat3  u_lms_to_bt2020;
uniform vec4  u_peaks_nits;    // x=src_peak, y=dst_peak, z=sdr_white, w=scene_avg
uniform vec4  u_dovi_trim;     // x=slope, y=offset, z=power, w=sat
uniform ivec4 u_flags0;        // x=full_range, y=reshape, z=eotf(0=SDR,1=HLG,2=PQ), w=out(0=PQ10,2=SDR)
uniform ivec4 u_flags1;        // x=curve, y=has_l2_trim, z=src_is_hdr, w=passthrough_exact

const float PQ_M1 = 2610.0 / 16384.0;
const float PQ_M2 = (2523.0 / 4096.0) * 128.0;
const float PQ_C1 = 3424.0 / 4096.0;
const float PQ_C2 = (2413.0 / 4096.0) * 32.0;
const float PQ_C3 = (2392.0 / 4096.0) * 32.0;

float decode_u16_rg(vec2 rg) {
  return clamp((rg.y * 65280.0 + rg.x * 255.0) / u_bit_divisor, 0.0, 1.0);
}

vec2 decode_u16_rgba(vec4 rgba) {
  float u = clamp((rgba.y * 65280.0 + rgba.x * 255.0) / u_bit_divisor, 0.0, 1.0);
  float v = clamp((rgba.w * 65280.0 + rgba.z * 255.0) / u_bit_divisor, 0.0, 1.0);
  return vec2(u, v);
}

float sample_u16_planar(sampler2D tex, vec2 uv, vec2 tsize) {
  vec2 pos = uv * tsize - 0.5;
  vec2 f = fract(pos);
  ivec2 base = ivec2(floor(pos));
  ivec2 max_c = ivec2(tsize) - ivec2(1);
  ivec2 p00 = clamp(base, ivec2(0), max_c);
  ivec2 p10 = clamp(base + ivec2(1, 0), ivec2(0), max_c);
  ivec2 p01 = clamp(base + ivec2(0, 1), ivec2(0), max_c);
  ivec2 p11 = clamp(base + ivec2(1, 1), ivec2(0), max_c);
  float v00 = decode_u16_rg(texelFetch(tex, p00, 0).xy);
  float v10 = decode_u16_rg(texelFetch(tex, p10, 0).xy);
  float v01 = decode_u16_rg(texelFetch(tex, p01, 0).xy);
  float v11 = decode_u16_rg(texelFetch(tex, p11, 0).xy);
  return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

vec2 sample_u16_semiplanar(sampler2D tex, vec2 uv, vec2 tsize) {
  vec2 pos = uv * tsize - 0.5;
  vec2 f = fract(pos);
  ivec2 base = ivec2(floor(pos));
  ivec2 max_c = ivec2(tsize) - ivec2(1);
  ivec2 p00 = clamp(base, ivec2(0), max_c);
  ivec2 p10 = clamp(base + ivec2(1, 0), ivec2(0), max_c);
  ivec2 p01 = clamp(base + ivec2(0, 1), ivec2(0), max_c);
  ivec2 p11 = clamp(base + ivec2(1, 1), ivec2(0), max_c);
  vec2 v00 = decode_u16_rgba(texelFetch(tex, p00, 0));
  vec2 v10 = decode_u16_rgba(texelFetch(tex, p10, 0));
  vec2 v01 = decode_u16_rgba(texelFetch(tex, p01, 0));
  vec2 v11 = decode_u16_rgba(texelFetch(tex, p11, 0));
  return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

vec3 pq_eotf(vec3 e) {
  e = clamp(e, 0.0, 1.0);
  vec3 ep = pow(max(e, vec3(1e-7)), vec3(1.0 / PQ_M2));
  vec3 num = max(ep - vec3(PQ_C1), vec3(0.0));
  vec3 den = max(vec3(PQ_C2) - PQ_C3 * ep, vec3(1e-6));
  return clamp(pow(num / den, vec3(1.0 / PQ_M1)), 0.0, 1.0);
}

vec3 pq_oetf(vec3 l) {
  l = clamp(l, 0.0, 1.0);
  vec3 lm = pow(max(l, vec3(1e-9)), vec3(PQ_M1));
  return clamp(pow((vec3(PQ_C1) + PQ_C2 * lm) / (vec3(1.0) + PQ_C3 * lm), vec3(PQ_M2)), 0.0, 1.0);
}

vec3 hlg_eotf(vec3 e) {
  e = clamp(e, 0.0, 1.0);
  const float a = 0.17883277;
  const float b = 1.0 - 4.0 * a;
  const float c = 0.55991073;
  vec3 lo = (e * e) / 3.0;
  vec3 hi = (exp((e - vec3(c)) / a) + vec3(b)) / 12.0;
  vec3 scene = mix(hi, lo, lessThanEqual(e, vec3(0.5)));
  float ys = max(1e-6, dot(scene, vec3(0.2627, 0.6780, 0.0593)));
  return clamp(scene * (0.1 * pow(ys, 0.2)), 0.0, 1.0);
}

vec3 bt2020_to_bt709(vec3 c) {
  return vec3(
    dot(vec3( 1.6604910, -0.5876411, -0.0728499), c),
    dot(vec3(-0.1245505,  1.1328999, -0.0083494), c),
    dot(vec3(-0.0181508, -0.1005789,  1.1187297), c)
  );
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
    float knee = dst_peak * 0.70;
    if (lum_nits <= knee) return lum_nits;
    float t = clamp((lum_nits - knee) / max(src_peak - knee, 1.0), 0.0, 1.0);
    float h00 = 2.0 * t * t * t - 3.0 * t * t + 1.0;
    float h10 = t * t * t - 2.0 * t * t + t;
    float h01 = -2.0 * t * t * t + 3.0 * t * t;
    float m0 = min(src_peak - knee, (dst_peak - knee) * 2.2);
    return clamp(h00 * knee + h10 * m0 + h01 * dst_peak, knee, dst_peak);
  }
  if (curve == 3) {
    float x = (lum_nits / dst_peak) * 2.0;
    float w = (src_peak / dst_peak) * 2.0;
    return dst_peak * clamp(hable_partial(x) / max(hable_partial(w), 1e-4), 0.0, 1.0);
  }
  if (curve == 4) {
    float l = lum_nits / dst_peak;
    float lw = src_peak / dst_peak;
    float mapped = (l * (1.0 + l / max(lw * lw, 1.0))) / (1.0 + l);
    return dst_peak * clamp(mapped, 0.0, 1.0);
  }
  float rho_hdr = 1.0 + 32.0 * pow(src_peak / 10000.0, 1.0 / 2.4);
  float rho_sdr = 1.0 + 32.0 * pow(dst_peak / 10000.0, 1.0 / 2.4);
  float yn = pow(clamp(lum_nits / src_peak, 0.0, 1.0), 1.0 / 2.4);
  float yp = log(1.0 + (rho_hdr - 1.0) * yn) / max(log(rho_hdr), 1e-5);
  float yc = (yp <= 0.7399)
                 ? (1.0770 * yp)
                 : ((yp < 0.9909) ? (-1.1510 * yp * yp + 2.7811 * yp - 0.6302)
                                  : (0.5000 * yp + 0.5000));
  float y_sdr = (pow(rho_sdr, clamp(yc, 0.0, 1.0)) - 1.0) / max(rho_sdr - 1.0, 1e-5);
  return dst_peak * pow(clamp(y_sdr, 0.0, 1.0), 2.4);
}

void main() {
  float c0;
  float c1;
  float c2;
  if (u_layout_mode == 0) {
    c0 = texture(u_tex_y, v_uv).r;
    c1 = texture(u_tex_u, v_uv).r;
    c2 = texture(u_tex_v, v_uv).r;
  } else if (u_layout_mode == 1) {
    c0 = texture(u_tex_y, v_uv).r;
    vec2 uv_s = texture(u_tex_u, v_uv).rg;
    c1 = uv_s.r;
    c2 = uv_s.g;
  } else if (u_layout_mode == 2) {
    c0 = sample_u16_planar(u_tex_y, v_uv, u_luma_size);
    c1 = sample_u16_planar(u_tex_u, v_uv, u_chroma_size);
    c2 = sample_u16_planar(u_tex_v, v_uv, u_chroma_size);
  } else {
    c0 = sample_u16_planar(u_tex_y, v_uv, u_luma_size);
    vec2 uv_s = sample_u16_semiplanar(u_tex_u, v_uv, u_chroma_size);
    c1 = uv_s.x;
    c2 = uv_s.y;
  }

  if (u_flags0.x == 0 && u_flags0.y == 0) {
    c0 = clamp((c0 - (16.0 / 255.0)) * (255.0 / 219.0), 0.0, 1.0);
    c1 = clamp((c1 - (16.0 / 255.0)) * (255.0 / 224.0), 0.0, 1.0);
    c2 = clamp((c2 - (16.0 / 255.0)) * (255.0 / 224.0), 0.0, 1.0);
  }

  if (u_flags0.y != 0) {
    c0 = texture(u_tex_rpu, vec2((clamp(c0, 0.0, 1.0) * 1023.0 + 0.5) / 1024.0, 0.5)).r;
    c1 = texture(u_tex_rpu, vec2((clamp(c1, 0.0, 1.0) * 1023.0 + 0.5) / 1024.0, 0.5)).g;
    c2 = texture(u_tex_rpu, vec2((clamp(c2, 0.0, 1.0) * 1023.0 + 0.5) / 1024.0, 0.5)).b;
  }

  vec3 v = vec3(c0, c1, c2) - u_ycc_offset;
  vec3 nonlin = u_ycc_to_nonlin * v;

  vec3 lin;
  if (u_flags0.z == 1) {
    lin = hlg_eotf(nonlin);
  } else if (u_flags0.z == 2) {
    lin = pq_eotf(nonlin);
  } else {
    float sdr_scale = u_peaks_nits.z / 10000.0;
    lin = pow(max(clamp(nonlin, 0.0, 1.0), vec3(0.0)), vec3(2.2)) * sdr_scale;
  }

  vec3 bt2020 = max(vec3(0.0), u_lms_to_bt2020 * lin);
  float src_peak = u_peaks_nits.x;
  float dst_peak = u_peaks_nits.y;

  // True 10-bit BT.2020 ST.2084 PQ HDR SurfaceFlinger Passthrough
  if (u_flags0.w == 0) {
    if (u_flags1.z != 0 && u_flags1.w == 0 && src_peak > dst_peak * 1.05) {
      float max_c = max(bt2020.r, max(bt2020.g, bt2020.b)) * 10000.0;
      if (max_c > dst_peak * 0.75) {
        float mapped = tone_map_scalar_nits(max_c, src_peak, dst_peak, 2);
        bt2020 *= (mapped / max(max_c, 1e-4));
      }
    }
    fragColor = vec4(pq_oetf(bt2020), 1.0);
    return;
  }

  // Dynamic HDR/DV -> SDR Tone-Mapping
  vec3 bt709_lin;
  if (u_flags1.z != 0) {
    float lum = dot(bt2020, vec3(0.2627, 0.6780, 0.0593)) * 10000.0;
    float max_rgb = max(bt2020.r, max(bt2020.g, bt2020.b)) * 10000.0;
    float anchor = mix(lum, max_rgb, 0.35);
    float mapped_nits = tone_map_scalar_nits(anchor, src_peak, dst_peak, u_flags1.x);
    float gain = (anchor > 1e-4) ? (mapped_nits / anchor) : (dst_peak / max(src_peak, dst_peak));
    vec3 mapped2020 = (bt2020 * 10000.0 * gain) / max(dst_peak, 80.0);

    if (u_flags1.y != 0) {
      float slope = clamp(1.0 + u_dovi_trim.x, 0.65, 1.45);
      float offs  = clamp(u_dovi_trim.y * 0.25, -0.12, 0.12);
      float power = clamp(1.0 + u_dovi_trim.z, 0.70, 1.40);
      float sat   = clamp(1.0 + u_dovi_trim.w, 0.75, 1.30);
      vec3 pq_v = pow(max(clamp(mapped2020 * slope + offs, 0.0, 1.0), vec3(0.0)), vec3(power));
      float l_v = dot(pq_v, vec3(0.2627, 0.6780, 0.0593));
      mapped2020 = clamp(mix(vec3(l_v), pq_v, sat), 0.0, 1.0);
    }
    bt709_lin = clamp(bt2020_to_bt709(mapped2020), 0.0, 1.0);
  } else {
    float sdr_norm = max(u_peaks_nits.z / 10000.0, 1e-4);
    bt709_lin = clamp(bt2020 / sdr_norm, 0.0, 1.0);
  }

  fragColor = vec4(clamp(pow(max(bt709_lin, vec3(0.0)), vec3(1.0 / 2.2)), 0.0, 1.0), 1.0);
}
)GLSL";

GLuint compile_gl_shader(GLenum type, const char* src) {
  GLuint sh = glCreateShader(type);
  if (!sh) return 0;
  glShaderSource(sh, 1, &src, nullptr);
  glCompileShader(sh);
  GLint ok = GL_FALSE;
  glGetShaderiv(sh, GL_COMPILE_STATUS, &ok);
  if (ok != GL_TRUE) {
    glDeleteShader(sh);
    return 0;
  }
  return sh;
}

void compute_gl_viewport(
    int32_t target_w,
    int32_t target_h,
    int32_t video_w,
    int32_t video_h,
    dw_video_fit_mode_t fit,
    GLint* out_x,
    GLint* out_y,
    GLsizei* out_w,
    GLsizei* out_h) {
  if (fit == DW_FIT_FILL || video_w <= 0 || video_h <= 0 || target_w <= 0 || target_h <= 0) {
    *out_x = 0;
    *out_y = 0;
    *out_w = std::max<int32_t>(1, target_w);
    *out_h = std::max<int32_t>(1, target_h);
    return;
  }
  const double sx = static_cast<double>(target_w) / static_cast<double>(video_w);
  const double sy = static_cast<double>(target_h) / static_cast<double>(video_h);
  double scale = std::min(sx, sy);
  if (fit == DW_FIT_COVER) scale = std::max(sx, sy);
  else if (fit == DW_FIT_WIDTH) scale = sx;
  else if (fit == DW_FIT_HEIGHT) scale = sy;

  const int32_t dw = std::max<int32_t>(1, static_cast<int32_t>(std::llround(video_w * scale)));
  const int32_t dh = std::max<int32_t>(1, static_cast<int32_t>(std::llround(video_h * scale)));
  *out_x = (target_w - dw) / 2;
  *out_y = (target_h - dh) / 2;
  *out_w = dw;
  *out_h = dh;
}

}  // namespace

EglGlesVideoRenderer::~EglGlesVideoRenderer() { shutdown(); }

bool EglGlesVideoRenderer::initialize() {
  std::lock_guard<std::mutex> lock(mu_);
  if (initialized_) return true;

  egl_display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
  if (egl_display_ == EGL_NO_DISPLAY) return false;
  EGLint major = 0;
  EGLint minor = 0;
  if (eglInitialize(egl_display_, &major, &minor) != EGL_TRUE) {
    egl_display_ = EGL_NO_DISPLAY;
    return false;
  }

  const char* exts = eglQueryString(egl_display_, EGL_EXTENSIONS);
  has_bt2020_pq_ext_ = has_egl_ext(exts, "EGL_EXT_gl_colorspace_bt2020_pq");
  has_smpte2086_ext_ = has_egl_ext(exts, "EGL_EXT_surface_SMPTE2086_metadata");
  has_cta861_3_ext_ = has_egl_ext(exts, "EGL_EXT_surface_CTA861_3_metadata");

  const EGLint sdr_attribs[] = {
      EGL_SURFACE_TYPE, EGL_WINDOW_BIT | EGL_PBUFFER_BIT,
      EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
      EGL_RED_SIZE, 8,
      EGL_GREEN_SIZE, 8,
      EGL_BLUE_SIZE, 8,
      EGL_ALPHA_SIZE, 8,
      EGL_NONE};
  EGLint num_cfg = 0;
  if (eglChooseConfig(egl_display_, sdr_attribs, &egl_cfg_sdr_, 1, &num_cfg) != EGL_TRUE || num_cfg <= 0) {
    return false;
  }

  const EGLint hdr10_attribs[] = {
      EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
      EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
      EGL_RED_SIZE, 10,
      EGL_GREEN_SIZE, 10,
      EGL_BLUE_SIZE, 10,
      EGL_ALPHA_SIZE, 2,
      EGL_NONE};
  EGLConfig hdr_candidates[8]{};
  EGLint num_hdr = 0;
  if (eglChooseConfig(egl_display_, hdr10_attribs, hdr_candidates, 8, &num_hdr) == EGL_TRUE && num_hdr > 0) {
    for (int i = 0; i < num_hdr; ++i) {
      EGLint r = 0, g = 0, b = 0, a = 0;
      eglGetConfigAttrib(egl_display_, hdr_candidates[i], EGL_RED_SIZE, &r);
      eglGetConfigAttrib(egl_display_, hdr_candidates[i], EGL_GREEN_SIZE, &g);
      eglGetConfigAttrib(egl_display_, hdr_candidates[i], EGL_BLUE_SIZE, &b);
      eglGetConfigAttrib(egl_display_, hdr_candidates[i], EGL_ALPHA_SIZE, &a);
      if (r == 10 && g == 10 && b == 10 && a == 2) {
        egl_cfg_hdr10_ = hdr_candidates[i];
        break;
      }
    }
  }

  const EGLint ctx_attribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
  egl_ctx_sdr_ = eglCreateContext(egl_display_, egl_cfg_sdr_, EGL_NO_CONTEXT, ctx_attribs);
  if (egl_ctx_sdr_ == EGL_NO_CONTEXT) return false;

  if (egl_cfg_hdr10_) {
    egl_ctx_hdr10_ = eglCreateContext(egl_display_, egl_cfg_hdr10_, EGL_NO_CONTEXT, ctx_attribs);
  }

  const EGLint pb_attribs[] = {EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE};
  pbuffer_surface_ = eglCreatePbufferSurface(egl_display_, egl_cfg_sdr_, pb_attribs);

  initialized_ = true;
  return true;
}

void EglGlesVideoRenderer::destroy_egl_surface_locked() {
  if (egl_surface_ != EGL_NO_SURFACE && active_ctx_ != EGL_NO_CONTEXT) {
    ScopedEglBind bind(egl_display_, egl_surface_, active_ctx_);
    if (bind.ok()) {
      release_gl_resources_locked();
    }
  }
  if (egl_surface_ != EGL_NO_SURFACE && egl_display_ != EGL_NO_DISPLAY) {
    eglDestroySurface(egl_display_, egl_surface_);
    egl_surface_ = EGL_NO_SURFACE;
  }
  active_ctx_ = EGL_NO_CONTEXT;
  surface_is_hdr_pq_ = false;
  last_hdr_meta_hash_ = 0;
}

void EglGlesVideoRenderer::shutdown() {
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_) return;
  destroy_egl_surface_locked();
  if (pbuffer_surface_ != EGL_NO_SURFACE) {
    eglDestroySurface(egl_display_, pbuffer_surface_);
    pbuffer_surface_ = EGL_NO_SURFACE;
  }
  if (egl_ctx_hdr10_ != EGL_NO_CONTEXT) {
    eglDestroyContext(egl_display_, egl_ctx_hdr10_);
    egl_ctx_hdr10_ = EGL_NO_CONTEXT;
  }
  if (egl_ctx_sdr_ != EGL_NO_CONTEXT) {
    eglDestroyContext(egl_display_, egl_ctx_sdr_);
    egl_ctx_sdr_ = EGL_NO_CONTEXT;
  }
  if (window_) {
    ANativeWindow_release(window_);
    window_ = nullptr;
  }
  if (egl_display_ != EGL_NO_DISPLAY) {
    eglTerminate(egl_display_);
    egl_display_ = EGL_NO_DISPLAY;
  }
  initialized_ = false;
}

bool EglGlesVideoRenderer::set_native_window(ANativeWindow* window) {
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_) return false;
  if (window_ == window) return true;

  destroy_egl_surface_locked();
  if (window_) {
    ANativeWindow_release(window_);
    window_ = nullptr;
  }
  if (window) {
    ANativeWindow_acquire(window);
    window_ = window;
    viewport_w_ = std::max<int32_t>(16, ANativeWindow_getWidth(window_));
    viewport_h_ = std::max<int32_t>(16, ANativeWindow_getHeight(window_));
    // Immediately present pitch-black initial buffer so SurfaceView has zero uninitialized flash
    if (ensure_egl_surface_locked(false)) {
      ScopedEglBind bind(egl_display_, egl_surface_, active_ctx_);
      if (bind.ok()) {
        glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        eglSwapBuffers(egl_display_, egl_surface_);
      }
    }
  }
  telemetry_.surface_active = (window_ != nullptr);
  return true;
}

void EglGlesVideoRenderer::set_viewport(int32_t width, int32_t height, dw_video_fit_mode_t fit_mode) {
  std::lock_guard<std::mutex> lock(mu_);
  if (width > 0 && height > 0) {
    viewport_w_ = width;
    viewport_h_ = height;
  }
  fit_mode_ = fit_mode;
}

void EglGlesVideoRenderer::set_display_hdr_capabilities(
    bool hdr_supported,
    double max_nits,
    double min_nits,
    double sdr_white_nits) {
  std::lock_guard<std::mutex> lock(mu_);
  display_hdr_supported_ = hdr_supported;
  if (max_nits > 50.0) display_max_nits_ = std::clamp(max_nits, 80.0, 10000.0);
  if (min_nits > 0.0) display_min_nits_ = std::clamp(min_nits, 0.0001, 10.0);
  if (sdr_white_nits > 50.0) display_sdr_white_nits_ = std::clamp(sdr_white_nits, 80.0, 500.0);
  telemetry_.display_max_nits = display_max_nits_;
}

void EglGlesVideoRenderer::set_hdr_output_mode(dw_hdr_output_mode_t mode) {
  std::lock_guard<std::mutex> lock(mu_);
  hdr_output_mode_ = mode;
}

void EglGlesVideoRenderer::set_tone_map_curve(dw_tone_map_curve_t curve) {
  std::lock_guard<std::mutex> lock(mu_);
  tone_map_curve_ = curve;
}

bool EglGlesVideoRenderer::is_surface_active() const {
  std::lock_guard<std::mutex> lock(mu_);
  return window_ != nullptr;
}

AndroidHdrTelemetry EglGlesVideoRenderer::get_telemetry() const {
  std::lock_guard<std::mutex> lock(mu_);
  return telemetry_;
}

bool EglGlesVideoRenderer::ensure_egl_surface_locked(bool want_hdr_pq) {
  if (!window_ || egl_display_ == EGL_NO_DISPLAY) return false;
  const bool can_hdr =
      want_hdr_pq && has_bt2020_pq_ext_ && egl_cfg_hdr10_ != nullptr && egl_ctx_hdr10_ != EGL_NO_CONTEXT;

  if (egl_surface_ != EGL_NO_SURFACE && surface_is_hdr_pq_ == can_hdr) {
    return true;
  }

  destroy_egl_surface_locked();

  if (can_hdr) {
    // WINDOW_FORMAT_RGBA_1010102 = 0x2b (AHARDWAREBUFFER_FORMAT_R10G10B10A2_UNORM)
    ANativeWindow_setBuffersGeometry(window_, 0, 0, 0x2b);
    const EGLint surf_attribs[] = {
        EGL_GL_COLORSPACE_KHR, EGL_GL_COLORSPACE_BT2020_PQ_EXT,
        EGL_NONE};
    egl_surface_ = eglCreateWindowSurface(egl_display_, egl_cfg_hdr10_, window_, surf_attribs);
    if (egl_surface_ != EGL_NO_SURFACE) {
      active_ctx_ = egl_ctx_hdr10_;
      surface_is_hdr_pq_ = true;
      return true;
    }
  }

  ANativeWindow_setBuffersGeometry(window_, 0, 0, WINDOW_FORMAT_RGBA_8888);
  egl_surface_ = eglCreateWindowSurface(egl_display_, egl_cfg_sdr_, window_, nullptr);
  if (egl_surface_ != EGL_NO_SURFACE) {
    active_ctx_ = egl_ctx_sdr_;
    surface_is_hdr_pq_ = false;
    return true;
  }
  return false;
}

void EglGlesVideoRenderer::apply_hdr10_egl_metadata_locked(const HdrDoviFrameParams& fp) {
  if (!surface_is_hdr_pq_ || egl_surface_ == EGL_NO_SURFACE) return;
  const uint16_t max_m = static_cast<uint16_t>(std::clamp(fp.source_max_nits, 100.0, 10000.0));
  const uint16_t max_c = static_cast<uint16_t>(
      std::clamp(fp.scene_max_nits > 0.0 ? fp.scene_max_nits : fp.source_max_nits, 0.0, 10000.0));
  const uint16_t max_f = static_cast<uint16_t>(std::clamp(fp.scene_avg_nits, 0.0, 10000.0));
  const uint64_t h = (static_cast<uint64_t>(max_m) << 32) | (static_cast<uint64_t>(max_c) << 16) | max_f;
  if (h == last_hdr_meta_hash_) return;
  last_hdr_meta_hash_ = h;

  if (has_smpte2086_ext_) {
    eglSurfaceAttrib(egl_display_, egl_surface_, EGL_SMPTE2086_DISPLAY_PRIMARY_RX_EXT, 35400);
    eglSurfaceAttrib(egl_display_, egl_surface_, EGL_SMPTE2086_DISPLAY_PRIMARY_RY_EXT, 14600);
    eglSurfaceAttrib(egl_display_, egl_surface_, EGL_SMPTE2086_DISPLAY_PRIMARY_GX_EXT, 8500);
    eglSurfaceAttrib(egl_display_, egl_surface_, EGL_SMPTE2086_DISPLAY_PRIMARY_GY_EXT, 39850);
    eglSurfaceAttrib(egl_display_, egl_surface_, EGL_SMPTE2086_DISPLAY_PRIMARY_BX_EXT, 6550);
    eglSurfaceAttrib(egl_display_, egl_surface_, EGL_SMPTE2086_DISPLAY_PRIMARY_BY_EXT, 2300);
    eglSurfaceAttrib(egl_display_, egl_surface_, EGL_SMPTE2086_WHITE_POINT_X_EXT, 15635);
    eglSurfaceAttrib(egl_display_, egl_surface_, EGL_SMPTE2086_WHITE_POINT_Y_EXT, 16450);
    eglSurfaceAttrib(
        egl_display_, egl_surface_, EGL_SMPTE2086_MAX_LUMINANCE_EXT, static_cast<EGLint>(max_m) * EGL_METADATA_SCALING_EXT);
    eglSurfaceAttrib(
        egl_display_, egl_surface_, EGL_SMPTE2086_MIN_LUMINANCE_EXT,
        static_cast<EGLint>(std::clamp(fp.source_min_nits * EGL_METADATA_SCALING_EXT, 1.0, 50000.0)));
  }
  if (has_cta861_3_ext_) {
    eglSurfaceAttrib(
        egl_display_, egl_surface_, EGL_CTA861_3_MAX_CONTENT_LIGHT_LEVEL_EXT,
        static_cast<EGLint>(max_c) * EGL_METADATA_SCALING_EXT);
    eglSurfaceAttrib(
        egl_display_, egl_surface_, EGL_CTA861_3_MAX_FRAME_AVERAGE_LEVEL_EXT,
        static_cast<EGLint>(max_f) * EGL_METADATA_SCALING_EXT);
  }
}

void EglGlesVideoRenderer::release_gl_resources_locked() {
  if (cap_fbo_) {
    glDeleteFramebuffers(1, &cap_fbo_);
    cap_fbo_ = 0;
  }
  if (cap_tex_) {
    glDeleteTextures(1, &cap_tex_);
    cap_tex_ = 0;
  }
  cap_w_ = cap_h_ = 0;

  GLuint texs[4] = {tex_y_, tex_u_, tex_v_, tex_rpu_};
  for (GLuint t : texs) {
    if (t) glDeleteTextures(1, &t);
  }
  tex_y_ = tex_u_ = tex_v_ = tex_rpu_ = 0;
  tex_y_w_ = tex_y_h_ = tex_c_w_ = tex_c_h_ = 0;
  tex_bytes_per_sample_ = 0;
  tex_is_semiplanar_ = 0;
  uploaded_rpu_sig_ = 0;

  if (vao_) {
    glDeleteVertexArrays(1, &vao_);
    vao_ = 0;
  }
  if (program_) {
    glDeleteProgram(program_);
    program_ = 0;
  }
}

bool EglGlesVideoRenderer::ensure_gl_resources_locked() {
  if (program_ != 0 && vao_ != 0 && tex_rpu_ != 0) return true;

  GLuint vs = compile_gl_shader(GL_VERTEX_SHADER, kGles3Vs);
  GLuint fs = compile_gl_shader(GL_FRAGMENT_SHADER, kGles3HdrDoviFs);
  if (!vs || !fs) {
    if (vs) glDeleteShader(vs);
    if (fs) glDeleteShader(fs);
    return false;
  }

  program_ = glCreateProgram();
  glAttachShader(program_, vs);
  glAttachShader(program_, fs);
  glLinkProgram(program_);
  glDeleteShader(vs);
  glDeleteShader(fs);

  GLint linked = GL_FALSE;
  glGetProgramiv(program_, GL_LINK_STATUS, &linked);
  if (linked != GL_TRUE) {
    glDeleteProgram(program_);
    program_ = 0;
    return false;
  }

  glGenVertexArrays(1, &vao_);

  auto init_tex = [](GLuint* t, GLint filter) {
    glGenTextures(1, t);
    glBindTexture(GL_TEXTURE_2D, *t);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, filter);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, filter);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  };
  init_tex(&tex_y_, GL_LINEAR);
  init_tex(&tex_u_, GL_LINEAR);
  init_tex(&tex_v_, GL_LINEAR);
  init_tex(&tex_rpu_, GL_LINEAR);

  // Allocate 1024x1 RGBA16F RPU LUT texture (core linear-filterable in GLES 3.0)
  std::vector<float> ident_lut(1024 * 4, 0.0f);
  for (int i = 0; i < 1024; ++i) {
    const float v = static_cast<float>(i) / 1023.0f;
    ident_lut[i * 4 + 0] = v;
    ident_lut[i * 4 + 1] = v;
    ident_lut[i * 4 + 2] = v;
    ident_lut[i * 4 + 3] = 1.0f;
  }
  glBindTexture(GL_TEXTURE_2D, tex_rpu_);
  glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, 1024, 1, 0, GL_RGBA, GL_FLOAT, ident_lut.data());

  return true;
}

bool EglGlesVideoRenderer::upload_yuv_textures_locked(
    const AVFrame* frame,
    int32_t* out_layout_mode,
    float* out_bit_divisor,
    int32_t* out_luma_tw,
    int32_t* out_luma_th,
    int32_t* out_chroma_tw,
    int32_t* out_chroma_th) {
  if (!frame || !frame->data[0] || !frame->data[1]) return false;

  const auto fmt = static_cast<AVPixelFormat>(frame->format);
  int32_t bytes_per_sample = 1;
  bool semiplanar = false;
  int32_t chroma_div_x = 2;
  int32_t chroma_div_y = 2;
  float bit_divisor = 255.0f;

  switch (fmt) {
    case AV_PIX_FMT_YUV420P:
    case AV_PIX_FMT_YUVJ420P:
      bytes_per_sample = 1;
      semiplanar = false;
      break;
    case AV_PIX_FMT_YUV422P:
    case AV_PIX_FMT_YUVJ422P:
      bytes_per_sample = 1;
      semiplanar = false;
      chroma_div_y = 1;
      break;
    case AV_PIX_FMT_YUV444P:
    case AV_PIX_FMT_YUVJ444P:
      bytes_per_sample = 1;
      semiplanar = false;
      chroma_div_x = 1;
      chroma_div_y = 1;
      break;
    case AV_PIX_FMT_NV12:
      bytes_per_sample = 1;
      semiplanar = true;
      break;
    case AV_PIX_FMT_YUV420P10LE:
      bytes_per_sample = 2;
      semiplanar = false;
      bit_divisor = 1023.0f;
      break;
    case AV_PIX_FMT_YUV422P10LE:
      bytes_per_sample = 2;
      semiplanar = false;
      chroma_div_y = 1;
      bit_divisor = 1023.0f;
      break;
    case AV_PIX_FMT_YUV444P10LE:
      bytes_per_sample = 2;
      semiplanar = false;
      chroma_div_x = 1;
      chroma_div_y = 1;
      bit_divisor = 1023.0f;
      break;
    case AV_PIX_FMT_YUV420P12LE:
      bytes_per_sample = 2;
      semiplanar = false;
      bit_divisor = 4095.0f;
      break;
    case AV_PIX_FMT_P010LE:
      bytes_per_sample = 2;
      semiplanar = true;
      bit_divisor = 65472.0f;
      break;
    case AV_PIX_FMT_P016LE:
      bytes_per_sample = 2;
      semiplanar = true;
      bit_divisor = 65535.0f;
      break;
    default:
      return false;
  }

  if (!semiplanar && !frame->data[2]) return false;

  const int32_t y_w = frame->width;
  const int32_t y_h = frame->height;
  const int32_t c_w = (frame->width + chroma_div_x - 1) / chroma_div_x;
  const int32_t c_h = (frame->height + chroma_div_y - 1) / chroma_div_y;

  const GLint filter = (bytes_per_sample == 1) ? GL_LINEAR : GL_NEAREST;
  if (tex_y_w_ != y_w || tex_y_h_ != y_h || tex_c_w_ != c_w || tex_c_h_ != c_h ||
      tex_bytes_per_sample_ != bytes_per_sample || tex_is_semiplanar_ != (semiplanar ? 1 : 0)) {
    auto alloc_plane = [&](GLuint tex, GLint internal_fmt, GLenum format, int32_t w, int32_t h) {
      glBindTexture(GL_TEXTURE_2D, tex);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, filter);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, filter);
      glTexImage2D(GL_TEXTURE_2D, 0, internal_fmt, w, h, 0, format, GL_UNSIGNED_BYTE, nullptr);
    };

    if (bytes_per_sample == 1) {
      alloc_plane(tex_y_, GL_R8, GL_RED, y_w, y_h);
      if (semiplanar) {
        alloc_plane(tex_u_, GL_RG8, GL_RG, c_w, c_h);
      } else {
        alloc_plane(tex_u_, GL_R8, GL_RED, c_w, c_h);
        alloc_plane(tex_v_, GL_R8, GL_RED, c_w, c_h);
      }
    } else {
      alloc_plane(tex_y_, GL_RG8, GL_RG, y_w, y_h);
      if (semiplanar) {
        alloc_plane(tex_u_, GL_RGBA8, GL_RGBA, c_w, c_h);
      } else {
        alloc_plane(tex_u_, GL_RG8, GL_RG, c_w, c_h);
        alloc_plane(tex_v_, GL_RG8, GL_RG, c_w, c_h);
      }
    }
    tex_y_w_ = y_w;
    tex_y_h_ = y_h;
    tex_c_w_ = c_w;
    tex_c_h_ = c_h;
    tex_bytes_per_sample_ = bytes_per_sample;
    tex_is_semiplanar_ = semiplanar ? 1 : 0;
  }

  glPixelStorei(GL_UNPACK_ALIGNMENT, 1);

  auto upload_plane = [](GLuint tex, GLenum format, int32_t texel_bytes, int32_t w, int32_t h,
                         int32_t stride_bytes, const uint8_t* ptr) {
    glBindTexture(GL_TEXTURE_2D, tex);
    glPixelStorei(GL_UNPACK_ROW_LENGTH, stride_bytes / texel_bytes);
    glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, h, format, GL_UNSIGNED_BYTE, ptr);
  };

  if (bytes_per_sample == 1) {
    upload_plane(tex_y_, GL_RED, 1, y_w, y_h, frame->linesize[0], frame->data[0]);
    if (semiplanar) {
      upload_plane(tex_u_, GL_RG, 2, c_w, c_h, frame->linesize[1], frame->data[1]);
      *out_layout_mode = 1;
    } else {
      upload_plane(tex_u_, GL_RED, 1, c_w, c_h, frame->linesize[1], frame->data[1]);
      upload_plane(tex_v_, GL_RED, 1, c_w, c_h, frame->linesize[2], frame->data[2]);
      *out_layout_mode = 0;
    }
  } else {
    upload_plane(tex_y_, GL_RG, 2, y_w, y_h, frame->linesize[0], frame->data[0]);
    if (semiplanar) {
      upload_plane(tex_u_, GL_RGBA, 4, c_w, c_h, frame->linesize[1], frame->data[1]);
      *out_layout_mode = 3;
    } else {
      upload_plane(tex_u_, GL_RG, 2, c_w, c_h, frame->linesize[1], frame->data[1]);
      upload_plane(tex_v_, GL_RG, 2, c_w, c_h, frame->linesize[2], frame->data[2]);
      *out_layout_mode = 2;
    }
  }
  glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);

  *out_bit_divisor = bit_divisor;
  *out_luma_tw = y_w;
  *out_luma_th = y_h;
  *out_chroma_tw = c_w;
  *out_chroma_th = c_h;
  return true;
}

bool EglGlesVideoRenderer::render_frame(
    const AVStream* stream,
    const AVFrame* frame,
    dw_hdr_format_t hdr_fmt,
    const StaticHdrMetadata& static_hdr,
    int64_t /*pts_us*/,
    AndroidHdrTelemetry* out_telemetry) {
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_ || !window_ || !frame) return false;

  const bool src_is_hdr = (hdr_fmt != DW_HDR_NONE);
  const bool want_hdr =
      (hdr_output_mode_ == DW_HDR_OUTPUT_FORCE_PASSTHROUGH) ||
      (hdr_output_mode_ == DW_HDR_OUTPUT_AUTO_PASSTHROUGH && display_hdr_supported_ && src_is_hdr);

  if (!ensure_egl_surface_locked(want_hdr)) return false;

  ScopedEglBind bind(egl_display_, egl_surface_, active_ctx_);
  if (!bind.ok()) return false;
  if (!ensure_gl_resources_locked()) return false;

  HdrDoviFrameParams fp{};
  const double target_peak = surface_is_hdr_pq_ ? std::max(display_max_nits_, 1000.0) : 203.0;
  build_hdr_dovi_frame_params(stream, frame, hdr_fmt, static_hdr, target_peak, &fp);

  if (surface_is_hdr_pq_) {
    apply_hdr10_egl_metadata_locked(fp);
  }

  int32_t layout_mode = 0;
  float bit_div = 255.0f;
  int32_t yw = 0, yh = 0, cw = 0, ch = 0;
  if (!upload_yuv_textures_locked(frame, &layout_mode, &bit_div, &yw, &yh, &cw, &ch)) {
    return false;
  }

  if (fp.reshape_active && (fp.rpu_signature == 0 || fp.rpu_signature != uploaded_rpu_sig_)) {
    float lut_f[1024 * 4];
    for (int i = 0; i < 1024; ++i) {
      lut_f[i * 4 + 0] = static_cast<float>(fp.reshape_lut_rgba16[i * 4 + 0]) / 65535.0f;
      lut_f[i * 4 + 1] = static_cast<float>(fp.reshape_lut_rgba16[i * 4 + 1]) / 65535.0f;
      lut_f[i * 4 + 2] = static_cast<float>(fp.reshape_lut_rgba16[i * 4 + 2]) / 65535.0f;
      lut_f[i * 4 + 3] = 1.0f;
    }
    glBindTexture(GL_TEXTURE_2D, tex_rpu_);
    glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 1024, 1, GL_RGBA, GL_FLOAT, lut_f);
    uploaded_rpu_sig_ = fp.rpu_signature;
  }

  EGLint surf_w = viewport_w_;
  EGLint surf_h = viewport_h_;
  eglQuerySurface(egl_display_, egl_surface_, EGL_WIDTH, &surf_w);
  eglQuerySurface(egl_display_, egl_surface_, EGL_HEIGHT, &surf_h);
  if (surf_w <= 0) surf_w = viewport_w_;
  if (surf_h <= 0) surf_h = viewport_h_;

  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  glDisable(GL_SCISSOR_TEST);
  glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
  glClear(GL_COLOR_BUFFER_BIT);

  GLint vx = 0, vy = 0;
  GLsizei vw = surf_w, vh = surf_h;
  compute_gl_viewport(surf_w, surf_h, frame->width, frame->height, fit_mode_, &vx, &vy, &vw, &vh);
  glViewport(vx, vy, vw, vh);

  glUseProgram(program_);
  glUniform2f(glGetUniformLocation(program_, "u_uv_limit"), 1.0f, 1.0f);
  glUniform1i(glGetUniformLocation(program_, "u_layout_mode"), layout_mode);
  glUniform1f(glGetUniformLocation(program_, "u_bit_divisor"), bit_div);
  glUniform2f(glGetUniformLocation(program_, "u_luma_size"), static_cast<float>(yw), static_cast<float>(yh));
  glUniform2f(glGetUniformLocation(program_, "u_chroma_size"), static_cast<float>(cw), static_cast<float>(ch));
  glUniform3fv(glGetUniformLocation(program_, "u_ycc_offset"), 1, fp.ycc_offset);

  // Convert row-major 3x3 to column-major for GLSL ES
  auto set_mat3_row_major = [&](const char* name, const float m[9]) {
    const float col[9] = {
        m[0], m[3], m[6],
        m[1], m[4], m[7],
        m[2], m[5], m[8]};
    glUniformMatrix3fv(glGetUniformLocation(program_, name), 1, GL_FALSE, col);
  };
  set_mat3_row_major("u_ycc_to_nonlin", fp.ycc_to_rgb_matrix);
  set_mat3_row_major("u_lms_to_bt2020", fp.linear_lms_to_bt2020);

  int32_t eotf_mode = 0;
  if (fp.hdr_format == DW_HDR_HLG) {
    eotf_mode = 1;
  } else if (fp.hdr_format != DW_HDR_NONE) {
    eotf_mode = 2;
  }

  const float src_peak = static_cast<float>(
      std::max(fp.scene_max_nits > 0.0 ? fp.scene_max_nits : fp.source_max_nits, 203.0));
  const float dst_peak = static_cast<float>(surface_is_hdr_pq_ ? std::max(display_max_nits_, 600.0) : 203.0);
  glUniform4f(
      glGetUniformLocation(program_, "u_peaks_nits"),
      src_peak,
      dst_peak,
      static_cast<float>(display_sdr_white_nits_),
      static_cast<float>(fp.scene_avg_nits));
  glUniform4f(
      glGetUniformLocation(program_, "u_dovi_trim"),
      fp.trim_slope,
      fp.trim_offset,
      fp.trim_power,
      fp.trim_saturation_gain);
  glUniform4i(
      glGetUniformLocation(program_, "u_flags0"),
      fp.input_full_range ? 1 : 0,
      fp.reshape_active ? 1 : 0,
      eotf_mode,
      surface_is_hdr_pq_ ? 0 : 2);
  glUniform4i(
      glGetUniformLocation(program_, "u_flags1"),
      static_cast<int32_t>(tone_map_curve_),
      fp.has_l2_trim ? 1 : 0,
      src_is_hdr ? 1 : 0,
      (hdr_output_mode_ == DW_HDR_OUTPUT_FORCE_PASSTHROUGH) ? 1 : 0);

  glActiveTexture(GL_TEXTURE0);
  glBindTexture(GL_TEXTURE_2D, tex_y_);
  glUniform1i(glGetUniformLocation(program_, "u_tex_y"), 0);

  glActiveTexture(GL_TEXTURE1);
  glBindTexture(GL_TEXTURE_2D, tex_u_);
  glUniform1i(glGetUniformLocation(program_, "u_tex_u"), 1);

  glActiveTexture(GL_TEXTURE2);
  glBindTexture(GL_TEXTURE_2D, tex_v_);
  glUniform1i(glGetUniformLocation(program_, "u_tex_v"), 2);

  glActiveTexture(GL_TEXTURE3);
  glBindTexture(GL_TEXTURE_2D, tex_rpu_);
  glUniform1i(glGetUniformLocation(program_, "u_tex_rpu"), 3);

  glBindVertexArray(vao_);
  glDrawArrays(GL_TRIANGLES, 0, 3);

  // Also update low-res SDR FBO cache when requested by AI Danmaku anti-face engine
  if (cap_w_ > 0 && cap_h_ > 0 && cap_fbo_ != 0) {
    glBindFramebuffer(GL_FRAMEBUFFER, cap_fbo_);
    glViewport(0, 0, cap_w_, cap_h_);
    glUniform4i(
        glGetUniformLocation(program_, "u_flags0"),
        fp.input_full_range ? 1 : 0,
        fp.reshape_active ? 1 : 0,
        eotf_mode,
        2);  // SDR output for AI person segmentation model
    glDrawArrays(GL_TRIANGLES, 0, 3);
    const size_t cap_bytes = static_cast<size_t>(cap_w_) * static_cast<size_t>(cap_h_) * 4u;
    latest_lowres_rgba_.resize(cap_bytes);
    glReadPixels(0, 0, cap_w_, cap_h_, GL_RGBA, GL_UNSIGNED_BYTE, latest_lowres_rgba_.data());
    latest_lowres_w_ = cap_w_;
    latest_lowres_h_ = cap_h_;
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
  }

  glBindVertexArray(0);
  eglSwapBuffers(egl_display_, egl_surface_);

  telemetry_.hdr_passthrough_active = surface_is_hdr_pq_;
  telemetry_.surface_active = true;
  telemetry_.display_max_nits = display_max_nits_;
  telemetry_.dovi_profile = fp.dovi_profile;
  telemetry_.dovi_rpu_active = fp.has_dovi_rpu;
  telemetry_.max_cll_nits = fp.scene_max_nits > 0.0 ? fp.scene_max_nits : fp.source_max_nits;
  telemetry_.max_fall_nits = fp.scene_avg_nits;
  if (out_telemetry) *out_telemetry = telemetry_;
  return true;
}

int32_t EglGlesVideoRenderer::capture_low_res_rgba(
    int32_t target_w,
    int32_t target_h,
    uint8_t* out_rgba,
    int32_t buf_bytes) {
  if (target_w <= 0 || target_h <= 0 || !out_rgba || buf_bytes < target_w * target_h * 4) {
    return -1;
  }
  std::lock_guard<std::mutex> lock(mu_);
  if (!initialized_ || egl_surface_ == EGL_NO_SURFACE || active_ctx_ == EGL_NO_CONTEXT) {
    return 0;
  }

  if (cap_w_ != target_w || cap_h_ != target_h || cap_fbo_ == 0) {
    ScopedEglBind bind(egl_display_, egl_surface_, active_ctx_);
    if (bind.ok()) {
      if (cap_fbo_) glDeleteFramebuffers(1, &cap_fbo_);
      if (cap_tex_) glDeleteTextures(1, &cap_tex_);
      glGenTextures(1, &cap_tex_);
      glBindTexture(GL_TEXTURE_2D, cap_tex_);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
      glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, target_w, target_h, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
      glGenFramebuffers(1, &cap_fbo_);
      glBindFramebuffer(GL_FRAMEBUFFER, cap_fbo_);
      glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, cap_tex_, 0);
      glBindFramebuffer(GL_FRAMEBUFFER, 0);
      cap_w_ = target_w;
      cap_h_ = target_h;
    }
  }

  const size_t needed = static_cast<size_t>(target_w) * static_cast<size_t>(target_h) * 4u;
  if (latest_lowres_w_ == target_w && latest_lowres_h_ == target_h &&
      latest_lowres_rgba_.size() == needed) {
    // Flip GL bottom-up rows to top-down RGBA8888
    const size_t row_bytes = static_cast<size_t>(target_w) * 4u;
    for (int32_t y = 0; y < target_h; ++y) {
      std::memcpy(
          out_rgba + static_cast<size_t>(y) * row_bytes,
          latest_lowres_rgba_.data() + static_cast<size_t>(target_h - 1 - y) * row_bytes,
          row_bytes);
    }
    return 1;
  }
  return 0;
}

}  // namespace dongwen

#endif  // __ANDROID__
