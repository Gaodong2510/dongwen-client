#include "metal_edr_video_renderer.hpp"

#ifdef __APPLE__

#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <mutex>
#include <vector>

namespace dongwen {

namespace {

struct alignas(16) MetalHdrUniforms {
  float ycc_offset_and_scale[4]; // xyz = offset, w = p010_scale
  float ycc_row0[4];             // xyz = row0, w = layout_mode (0=biplanar, 1=triplanar)
  float ycc_row1[4];
  float ycc_row2[4];
  float lms_row0[4];
  float lms_row1[4];
  float lms_row2[4];
  float peaks_nits[4];           // x = src_peak, y = dst_peak, z = sdr_white(203), w = scene_avg
  float dovi_trim[4];            // x = slope, y = offset, z = power, w = sat
  int32_t flags0[4];             // x = full_range, y = reshape, z = eotf(0=SDR,1=HLG,2=PQ), w = out(1=EDR16F,2=SDR)
  int32_t flags1[4];             // x = curve, y = l2_trim, z = src_is_hdr, w = passthrough_exact
};

static NSString* const kMetalHdrDoviShaderSrc = @R"MSL(
#include <metal_stdlib>
using namespace metal;

struct MetalHdrUniforms {
  float4 ycc_offset_and_scale;
  float4 ycc_row0;
  float4 ycc_row1;
  float4 ycc_row2;
  float4 lms_row0;
  float4 lms_row1;
  float4 lms_row2;
  float4 peaks_nits;
  float4 dovi_trim;
  int4   flags0;
  int4   flags1;
};

struct VSOut {
  float4 pos [[position]];
  float2 uv;
};

vertex VSOut dw_hdr_vs(uint vid [[vertex_id]]) {
  VSOut o;
  float2 grid = float2(float((vid << 1) & 2), float(vid & 2));
  o.pos = float4(grid * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
  o.uv = grid;
  return o;
}

constant float PQ_M1 = 2610.0 / 16384.0;
constant float PQ_M2 = (2523.0 / 4096.0) * 128.0;
constant float PQ_C1 = 3424.0 / 4096.0;
constant float PQ_C2 = (2413.0 / 4096.0) * 32.0;
constant float PQ_C3 = (2392.0 / 4096.0) * 32.0;

inline float3 pq_eotf(float3 e) {
  e = saturate(e);
  float3 ep = pow(max(e, float3(1e-7)), float3(1.0 / PQ_M2));
  float3 num = max(ep - float3(PQ_C1), float3(0.0));
  float3 den = max(float3(PQ_C2) - PQ_C3 * ep, float3(1e-6));
  return saturate(pow(num / den, float3(1.0 / PQ_M1)));
}

inline float3 hlg_eotf(float3 e) {
  e = saturate(e);
  const float a = 0.17883277;
  const float b = 1.0 - 4.0 * a;
  const float c = 0.55991073;
  float3 lo = (e * e) / 3.0;
  float3 hi = (exp((e - float3(c)) / a) + float3(b)) / 12.0;
  float3 scene = select(hi, lo, e <= 0.5);
  float ys = max(1e-6, dot(scene, float3(0.2627, 0.6780, 0.0593)));
  return saturate(scene * (0.1 * pow(ys, 0.2)));
}

inline float3 bt2020_to_bt709(float3 c) {
  return float3(
    dot(float3( 1.6604910, -0.5876411, -0.0728499), c),
    dot(float3(-0.1245505,  1.1328999, -0.0083494), c),
    dot(float3(-0.0181508, -0.1005789,  1.1187297), c)
  );
}

inline float hable_partial(float x) {
  const float A = 0.15, B = 0.50, C = 0.10, D = 0.20, E = 0.02, F = 0.30;
  return ((x * (A * x + C * B) + D * E) / (x * (A * x + B) + D * F)) - E / F;
}

inline float tone_map_scalar_nits(float lum_nits, float src_peak, float dst_peak, int curve) {
  if (lum_nits <= 0.0) return 0.0;
  src_peak = max(src_peak, dst_peak);
  if (src_peak <= dst_peak * 1.03) return min(lum_nits, dst_peak);

  if (curve == 2) {
    float knee = dst_peak * 0.70;
    if (lum_nits <= knee) return lum_nits;
    float t = saturate((lum_nits - knee) / max(src_peak - knee, 1.0));
    float h00 = 2.0 * t * t * t - 3.0 * t * t + 1.0;
    float h10 = t * t * t - 2.0 * t * t + t;
    float h01 = -2.0 * t * t * t + 3.0 * t * t;
    float m0 = min(src_peak - knee, (dst_peak - knee) * 2.2);
    return clamp(h00 * knee + h10 * m0 + h01 * dst_peak, knee, dst_peak);
  }
  if (curve == 3) {
    float x = (lum_nits / dst_peak) * 2.0;
    float w = (src_peak / dst_peak) * 2.0;
    return dst_peak * saturate(hable_partial(x) / max(hable_partial(w), 1e-4));
  }
  if (curve == 4) {
    float l = lum_nits / dst_peak;
    float lw = src_peak / dst_peak;
    float mapped = (l * (1.0 + l / max(lw * lw, 1.0))) / (1.0 + l);
    return dst_peak * saturate(mapped);
  }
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

fragment float4 dw_hdr_dovi_fs(
    VSOut in [[stage_in]],
    texture2d<float> tex_y   [[texture(0)]],
    texture2d<float> tex_u   [[texture(1)]],
    texture2d<float> tex_v   [[texture(2)]],
    texture2d<float> tex_rpu [[texture(3)]],
    constant MetalHdrUniforms& u [[buffer(0)]]) {
  constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
  float scale = u.ycc_offset_and_scale.w;
  float c0 = saturate(tex_y.sample(s, in.uv).r * scale);
  float c1;
  float c2;
  if (u.ycc_row0.w < 0.5) {
    float2 uv_s = saturate(tex_u.sample(s, in.uv).rg * scale);
    c1 = uv_s.x;
    c2 = uv_s.y;
  } else {
    c1 = saturate(tex_u.sample(s, in.uv).r * scale);
    c2 = saturate(tex_v.sample(s, in.uv).r * scale);
  }

  if (u.flags0.x == 0 && u.flags0.y == 0) {
    c0 = saturate((c0 - (16.0 / 255.0)) * (255.0 / 219.0));
    c1 = saturate((c1 - (16.0 / 255.0)) * (255.0 / 224.0));
    c2 = saturate((c2 - (16.0 / 255.0)) * (255.0 / 224.0));
  }

  if (u.flags0.y != 0) {
    c0 = tex_rpu.sample(s, float2((c0 * 1023.0 + 0.5) / 1024.0, 0.5)).r;
    c1 = tex_rpu.sample(s, float2((c1 * 1023.0 + 0.5) / 1024.0, 0.5)).g;
    c2 = tex_rpu.sample(s, float2((c2 * 1023.0 + 0.5) / 1024.0, 0.5)).b;
  }

  float3 v = float3(c0, c1, c2) - u.ycc_offset_and_scale.xyz;
  float3 nonlin = float3(
    dot(u.ycc_row0.xyz, v),
    dot(u.ycc_row1.xyz, v),
    dot(u.ycc_row2.xyz, v)
  );

  float3 lin;
  if (u.flags0.z == 1) {
    lin = hlg_eotf(nonlin);
  } else if (u.flags0.z == 2) {
    lin = pq_eotf(nonlin);
  } else {
    float sdr_scale = u.peaks_nits.z / 10000.0;
    lin = pow(max(saturate(nonlin), float3(0.0)), float3(2.2)) * sdr_scale;
  }

  float3 bt2020 = max(float3(0.0), float3(
    dot(u.lms_row0.xyz, lin),
    dot(u.lms_row1.xyz, lin),
    dot(u.lms_row2.xyz, lin)
  ));

  float src_peak = u.peaks_nits.x;
  float dst_peak = u.peaks_nits.y;
  float sdr_white = max(u.peaks_nits.z, 100.0);

  // True Apple EDR Extended Linear ITU-R BT.2020 Output (.rgba16Float, 1.0 = sdr_white = 203 nits)
  if (u.flags0.w == 1) {
    if (u.flags1.z != 0 && u.flags1.w == 0 && src_peak > dst_peak * 1.05) {
      float max_c = max(bt2020.r, max(bt2020.g, bt2020.b)) * 10000.0;
      if (max_c > dst_peak * 0.75) {
        float mapped = tone_map_scalar_nits(max_c, src_peak, dst_peak, 2);
        bt2020 *= (mapped / max(max_c, 1e-4));
      }
    }
    float3 edr_bt2020 = bt2020 * (10000.0 / sdr_white);
    return float4(edr_bt2020, 1.0);
  }

  // Dynamic HDR/DV -> SDR Tone-Mapped Output
  float3 bt709_lin;
  if (u.flags1.z != 0) {
    float lum = dot(bt2020, float3(0.2627, 0.6780, 0.0593)) * 10000.0;
    float max_rgb = max(bt2020.r, max(bt2020.g, bt2020.b)) * 10000.0;
    float anchor = mix(lum, max_rgb, 0.35);
    float mapped_nits = tone_map_scalar_nits(anchor, src_peak, dst_peak, u.flags1.x);
    float gain = (anchor > 1e-4) ? (mapped_nits / anchor) : (dst_peak / max(src_peak, dst_peak));
    float3 mapped2020 = (bt2020 * 10000.0 * gain) / max(dst_peak, 80.0);

    if (u.flags1.y != 0) {
      float slope = clamp(1.0 + u.dovi_trim.x, 0.65, 1.45);
      float offs  = clamp(u.dovi_trim.y * 0.25, -0.12, 0.12);
      float power = clamp(1.0 + u.dovi_trim.z, 0.70, 1.40);
      float sat   = clamp(1.0 + u.dovi_trim.w, 0.75, 1.30);
      float3 pq_v = pow(max(saturate(mapped2020 * slope + offs), float3(0.0)), float3(power));
      float l_v = dot(pq_v, float3(0.2627, 0.6780, 0.0593));
      mapped2020 = saturate(mix(float3(l_v), pq_v, sat));
    }
    bt709_lin = saturate(bt2020_to_bt709(mapped2020));
  } else {
    float sdr_norm = max(sdr_white / 10000.0, 1e-4);
    bt709_lin = saturate(bt2020 / sdr_norm);
  }
  return float4(saturate(pow(max(bt709_lin, float3(0.0)), float3(1.0 / 2.2))), 1.0);
}
)MSL";

void compute_mtl_viewport(
    double target_w,
    double target_h,
    int32_t video_w,
    int32_t video_h,
    dw_video_fit_mode_t fit,
    MTLViewport* out_vp) {
  out_vp->znear = 0.0;
  out_vp->zfar = 1.0;
  if (fit == DW_FIT_FILL || video_w <= 0 || video_h <= 0 || target_w <= 0.0 || target_h <= 0.0) {
    out_vp->originX = 0.0;
    out_vp->originY = 0.0;
    out_vp->width = std::max(1.0, target_w);
    out_vp->height = std::max(1.0, target_h);
    return;
  }
  const double sx = target_w / static_cast<double>(video_w);
  const double sy = target_h / static_cast<double>(video_h);
  double scale = std::min(sx, sy);
  if (fit == DW_FIT_COVER) scale = std::max(sx, sy);
  else if (fit == DW_FIT_WIDTH) scale = sx;
  else if (fit == DW_FIT_HEIGHT) scale = sy;

  out_vp->width = static_cast<double>(video_w) * scale;
  out_vp->height = static_cast<double>(video_h) * scale;
  out_vp->originX = (target_w - out_vp->width) * 0.5;
  out_vp->originY = (target_h - out_vp->height) * 0.5;
}

}  // namespace

struct MetalEdrVideoRenderer::Impl {
  mutable std::mutex mu;
  bool initialized = false;

  id<MTLDevice> device = nil;
  id<MTLCommandQueue> queue = nil;
  id<MTLRenderPipelineState> pipe_edr16 = nil;
  id<MTLRenderPipelineState> pipe_sdr8 = nil;
  id<MTLTexture> rpu_lut_tex = nil;
  id<MTLTexture> sw_tex_y = nil;
  id<MTLTexture> sw_tex_u = nil;
  id<MTLTexture> sw_tex_v = nil;
  MTLPixelFormat sw_fmt_y = MTLPixelFormatInvalid;
  MTLPixelFormat sw_fmt_c = MTLPixelFormatInvalid;
  int32_t sw_yw = 0, sw_yh = 0, sw_cw = 0, sw_ch = 0;

  CVMetalTextureCacheRef tex_cache = nullptr;
  __weak CAMetalLayer* metal_layer = nil;
  bool layer_configured_edr = false;
  bool layer_configured_once = false;
  uint64_t last_edr_meta_hash = 0;
  uint64_t uploaded_rpu_sig = 0;

  int32_t viewport_w = 1920;
  int32_t viewport_h = 1080;
  dw_video_fit_mode_t fit_mode = DW_FIT_CONTAIN;

  bool display_hdr_supported = true;
  double display_max_nits = 1000.0;
  double display_min_nits = 0.005;
  double display_sdr_white_nits = 203.0;
  dw_hdr_output_mode_t hdr_output_mode = DW_HDR_OUTPUT_AUTO_PASSTHROUGH;
  dw_tone_map_curve_t tone_map_curve = DW_TONEMAP_AUTO;

  AppleEdrTelemetry telemetry{};
};

MetalEdrVideoRenderer::MetalEdrVideoRenderer() : impl_(std::make_unique<Impl>()) {}
MetalEdrVideoRenderer::~MetalEdrVideoRenderer() { shutdown(); }

bool MetalEdrVideoRenderer::is_initialized() const {
  std::lock_guard<std::mutex> lock(impl_->mu);
  return impl_->initialized;
}

bool MetalEdrVideoRenderer::initialize() {
  @autoreleasepool {
    std::lock_guard<std::mutex> lock(impl_->mu);
    if (impl_->initialized) return true;

    impl_->device = MTLCreateSystemDefaultDevice();
    if (!impl_->device) return false;
    impl_->queue = [impl_->device newCommandQueue];
    if (!impl_->queue) return false;

    NSError* err = nil;
    id<MTLLibrary> lib = [impl_->device newLibraryWithSource:kMetalHdrDoviShaderSrc options:nil error:&err];
    if (!lib) return false;
    id<MTLFunction> fn_vs = [lib newFunctionWithName:@"dw_hdr_vs"];
    id<MTLFunction> fn_fs = [lib newFunctionWithName:@"dw_hdr_dovi_fs"];
    if (!fn_vs || !fn_fs) return false;

    auto make_pipe = [&](MTLPixelFormat fmt) -> id<MTLRenderPipelineState> {
      MTLRenderPipelineDescriptor* pd = [[MTLRenderPipelineDescriptor alloc] init];
      pd.vertexFunction = fn_vs;
      pd.fragmentFunction = fn_fs;
      pd.colorAttachments[0].pixelFormat = fmt;
      return [impl_->device newRenderPipelineStateWithDescriptor:pd error:nil];
    };

    impl_->pipe_edr16 = make_pipe(MTLPixelFormatRGBA16Float);
    impl_->pipe_sdr8 = make_pipe(MTLPixelFormatBGRA8Unorm);
    if (!impl_->pipe_edr16 || !impl_->pipe_sdr8) return false;

    MTLTextureDescriptor* lut_desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Unorm
                                                           width:1024
                                                          height:1
                                                       mipmapped:NO];
    lut_desc.usage = MTLTextureUsageShaderRead;
    impl_->rpu_lut_tex = [impl_->device newTextureWithDescriptor:lut_desc];
    if (!impl_->rpu_lut_tex) return false;

    std::vector<uint16_t> ident(1024 * 4, 65535u);
    for (int i = 0; i < 1024; ++i) {
      const uint16_t v = static_cast<uint16_t>((i * 65535) / 1023);
      ident[i * 4 + 0] = v;
      ident[i * 4 + 1] = v;
      ident[i * 4 + 2] = v;
    }
    [impl_->rpu_lut_tex replaceRegion:MTLRegionMake2D(0, 0, 1024, 1)
                          mipmapLevel:0
                            withBytes:ident.data()
                          bytesPerRow:1024 * 8];

    CVMetalTextureCacheCreate(kCFAllocatorDefault, nullptr, impl_->device, nullptr, &impl_->tex_cache);
    impl_->initialized = true;
    return true;
  }
}

void MetalEdrVideoRenderer::shutdown() {
  @autoreleasepool {
    std::lock_guard<std::mutex> lock(impl_->mu);
    if (!impl_->initialized) return;
    if (impl_->tex_cache) {
      CVMetalTextureCacheFlush(impl_->tex_cache, 0);
      CFRelease(impl_->tex_cache);
      impl_->tex_cache = nullptr;
    }
    impl_->sw_tex_y = nil;
    impl_->sw_tex_u = nil;
    impl_->sw_tex_v = nil;
    impl_->rpu_lut_tex = nil;
    impl_->pipe_edr16 = nil;
    impl_->pipe_sdr8 = nil;
    impl_->queue = nil;
    impl_->device = nil;
    impl_->metal_layer = nil;
    impl_->uploaded_rpu_sig = 0;
    impl_->initialized = false;
  }
}

bool MetalEdrVideoRenderer::set_metal_layer(void* ca_metal_layer) {
  @autoreleasepool {
    std::lock_guard<std::mutex> lock(impl_->mu);
    if (!impl_->initialized) return false;
    CAMetalLayer* layer = (__bridge CAMetalLayer*)ca_metal_layer;
    impl_->metal_layer = layer;
    impl_->layer_configured_once = false;
    impl_->last_edr_meta_hash = 0;
    if (layer) {
      layer.device = impl_->device;
      layer.framebufferOnly = YES;
      layer.opaque = YES;
      const CGSize ds = layer.drawableSize;
      if (ds.width > 1.0 && ds.height > 1.0) {
        impl_->viewport_w = static_cast<int32_t>(ds.width);
        impl_->viewport_h = static_cast<int32_t>(ds.height);
      }
      // Present an immediate pitch-black drawable so view transition has zero flash
      id<CAMetalDrawable> drawable = [layer nextDrawable];
      if (drawable) {
        MTLRenderPassDescriptor* rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = drawable.texture;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
        id<MTLCommandBuffer> cmd = [impl_->queue commandBuffer];
        id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
        [enc endEncoding];
        [cmd presentDrawable:drawable];
        [cmd commit];
      }
    }
    impl_->telemetry.layer_active = (layer != nil);
    return true;
  }
}

void MetalEdrVideoRenderer::set_viewport(int32_t width, int32_t height, dw_video_fit_mode_t fit_mode) {
  std::lock_guard<std::mutex> lock(impl_->mu);
  if (width > 0 && height > 0) {
    impl_->viewport_w = width;
    impl_->viewport_h = height;
  }
  impl_->fit_mode = fit_mode;
}

void MetalEdrVideoRenderer::set_display_hdr_capabilities(
    bool hdr_supported,
    double max_nits,
    double min_nits,
    double sdr_white_nits) {
  std::lock_guard<std::mutex> lock(impl_->mu);
  impl_->display_hdr_supported = hdr_supported;
  if (max_nits > 50.0) impl_->display_max_nits = std::clamp(max_nits, 80.0, 10000.0);
  if (min_nits > 0.0) impl_->display_min_nits = std::clamp(min_nits, 0.0001, 10.0);
  if (sdr_white_nits > 50.0) impl_->display_sdr_white_nits = std::clamp(sdr_white_nits, 80.0, 500.0);
  impl_->telemetry.display_max_nits = impl_->display_max_nits;
}

void MetalEdrVideoRenderer::set_hdr_output_mode(dw_hdr_output_mode_t mode) {
  std::lock_guard<std::mutex> lock(impl_->mu);
  impl_->hdr_output_mode = mode;
}

void MetalEdrVideoRenderer::set_tone_map_curve(dw_tone_map_curve_t curve) {
  std::lock_guard<std::mutex> lock(impl_->mu);
  impl_->tone_map_curve = curve;
}

bool MetalEdrVideoRenderer::is_layer_active() const {
  std::lock_guard<std::mutex> lock(impl_->mu);
  CAMetalLayer* layer = impl_->metal_layer;
  return layer != nil;
}

AppleEdrTelemetry MetalEdrVideoRenderer::get_telemetry() const {
  std::lock_guard<std::mutex> lock(impl_->mu);
  return impl_->telemetry;
}

bool MetalEdrVideoRenderer::render_frame(
    const AVStream* stream,
    const AVFrame* frame,
    dw_hdr_format_t hdr_fmt,
    const StaticHdrMetadata& static_hdr,
    int64_t /*pts_us*/,
    AppleEdrTelemetry* out_telemetry) {
  @autoreleasepool {
    std::lock_guard<std::mutex> lock(impl_->mu);
    CAMetalLayer* layer = impl_->metal_layer;
    if (!impl_->initialized || !layer || !frame) return false;

    const bool src_is_hdr = (hdr_fmt != DW_HDR_NONE);
    const bool want_edr =
        (impl_->hdr_output_mode == DW_HDR_OUTPUT_FORCE_PASSTHROUGH) ||
        (impl_->hdr_output_mode == DW_HDR_OUTPUT_AUTO_PASSTHROUGH && impl_->display_hdr_supported && src_is_hdr);

    if (!impl_->layer_configured_once || impl_->layer_configured_edr != want_edr) {
      if (want_edr) {
        layer.wantsExtendedDynamicRangeContent = YES;
        layer.pixelFormat = MTLPixelFormatRGBA16Float;
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearITUR_2020);
        if (cs) {
          layer.colorspace = cs;
          CGColorSpaceRelease(cs);
        }
      } else {
        layer.wantsExtendedDynamicRangeContent = NO;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (cs) {
          layer.colorspace = cs;
          CGColorSpaceRelease(cs);
        }
        if (@available(iOS 16.0, macOS 13.0, *)) {
          layer.EDRMetadata = nil;
        }
      }
      impl_->layer_configured_edr = want_edr;
      impl_->layer_configured_once = true;
      impl_->last_edr_meta_hash = 0;
    }

    HdrDoviFrameParams fp{};
    const double dst_peak = want_edr ? std::max(impl_->display_max_nits, 800.0) : 203.0;
    build_hdr_dovi_frame_params(stream, frame, hdr_fmt, static_hdr, dst_peak, &fp);

    if (want_edr) {
      if (@available(iOS 16.0, macOS 13.0, *)) {
        const float max_l = static_cast<float>(
            std::clamp(fp.scene_max_nits > 0.0 ? fp.scene_max_nits : fp.source_max_nits, 203.0, 10000.0));
        const float min_l = static_cast<float>(std::clamp(fp.source_min_nits, 0.0001, 5.0));
        const uint64_t mhash = static_cast<uint64_t>(max_l * 10.0f);
        if (mhash != impl_->last_edr_meta_hash) {
          impl_->last_edr_meta_hash = mhash;
          layer.EDRMetadata =
              [CAEDRMetadata HDR10MetadataWithMinLuminance:min_l
                                              maxLuminance:max_l
                                        opticalOutputScale:static_cast<float>(impl_->display_sdr_white_nits)];
        }
      }
    }

    id<MTLTexture> tex_y = nil;
    id<MTLTexture> tex_u = nil;
    id<MTLTexture> tex_v = nil;
    CVMetalTextureRef cv_y = nullptr;
    CVMetalTextureRef cv_uv = nullptr;
    float p010_scale = 1.0f;
    float layout_mode = 0.0f;  // 0 = biplanar, 1 = triplanar

    if (frame->format == AV_PIX_FMT_VIDEOTOOLBOX && frame->data[3] && impl_->tex_cache) {
      CVPixelBufferRef pix = reinterpret_cast<CVPixelBufferRef>(frame->data[3]);
      const OSType pfmt = CVPixelBufferGetPixelFormatType(pix);
      const bool is_10bit =
          (pfmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
           pfmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
           pfmt == 'x422');
      const MTLPixelFormat fmt_y = is_10bit ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm;
      const MTLPixelFormat fmt_uv = is_10bit ? MTLPixelFormatRG16Unorm : MTLPixelFormatRG8Unorm;
      const size_t yw = CVPixelBufferGetWidthOfPlane(pix, 0);
      const size_t yh = CVPixelBufferGetHeightOfPlane(pix, 0);
      const size_t uvw = CVPixelBufferGetWidthOfPlane(pix, 1);
      const size_t uvh = CVPixelBufferGetHeightOfPlane(pix, 1);

      if (CVMetalTextureCacheCreateTextureFromImage(
              kCFAllocatorDefault, impl_->tex_cache, pix, nullptr, fmt_y, yw, yh, 0, &cv_y) == kCVReturnSuccess &&
          CVMetalTextureCacheCreateTextureFromImage(
              kCFAllocatorDefault, impl_->tex_cache, pix, nullptr, fmt_uv, uvw, uvh, 1, &cv_uv) == kCVReturnSuccess) {
        tex_y = CVMetalTextureGetTexture(cv_y);
        tex_u = CVMetalTextureGetTexture(cv_uv);
        tex_v = tex_u;
        p010_scale = is_10bit ? (65535.0f / 65472.0f) : 1.0f;
        layout_mode = 0.0f;
      }
    }

    if (!tex_y) {
      const auto fmt = static_cast<AVPixelFormat>(frame->format);
      MTLPixelFormat fy = MTLPixelFormatInvalid;
      MTLPixelFormat fc = MTLPixelFormatInvalid;
      bool semi = false;
      int cdiv_x = 2, cdiv_y = 2;
      if (fmt == AV_PIX_FMT_YUV420P || fmt == AV_PIX_FMT_YUVJ420P) {
        fy = fc = MTLPixelFormatR8Unorm;
      } else if (fmt == AV_PIX_FMT_NV12) {
        fy = MTLPixelFormatR8Unorm;
        fc = MTLPixelFormatRG8Unorm;
        semi = true;
      } else if (fmt == AV_PIX_FMT_YUV420P10LE) {
        fy = fc = MTLPixelFormatR16Unorm;
        p010_scale = 65535.0f / 1023.0f;
      } else if (fmt == AV_PIX_FMT_YUV422P10LE) {
        fy = fc = MTLPixelFormatR16Unorm;
        cdiv_y = 1;
        p010_scale = 65535.0f / 1023.0f;
      } else if (fmt == AV_PIX_FMT_P010LE) {
        fy = MTLPixelFormatR16Unorm;
        fc = MTLPixelFormatRG16Unorm;
        semi = true;
        p010_scale = 65535.0f / 65472.0f;
      }
      if (fy == MTLPixelFormatInvalid || !frame->data[0] || !frame->data[1]) {
        if (cv_y) CFRelease(cv_y);
        if (cv_uv) CFRelease(cv_uv);
        return false;
      }

      const int32_t yw = frame->width;
      const int32_t yh = frame->height;
      const int32_t cw = (frame->width + cdiv_x - 1) / cdiv_x;
      const int32_t ch = (frame->height + cdiv_y - 1) / cdiv_y;

      if (!impl_->sw_tex_y || impl_->sw_fmt_y != fy || impl_->sw_fmt_c != fc ||
          impl_->sw_yw != yw || impl_->sw_yh != yh || impl_->sw_cw != cw || impl_->sw_ch != ch) {
        auto alloc_t = [&](MTLPixelFormat pf, int32_t w, int32_t h) {
          MTLTextureDescriptor* d =
              [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf width:w height:h mipmapped:NO];
          d.usage = MTLTextureUsageShaderRead;
          return [impl_->device newTextureWithDescriptor:d];
        };
        impl_->sw_tex_y = alloc_t(fy, yw, yh);
        impl_->sw_tex_u = alloc_t(fc, cw, ch);
        impl_->sw_tex_v = semi ? impl_->sw_tex_u : alloc_t(fc, cw, ch);
        impl_->sw_fmt_y = fy;
        impl_->sw_fmt_c = fc;
        impl_->sw_yw = yw;
        impl_->sw_yh = yh;
        impl_->sw_cw = cw;
        impl_->sw_ch = ch;
      }

      [impl_->sw_tex_y replaceRegion:MTLRegionMake2D(0, 0, yw, yh)
                         mipmapLevel:0
                           withBytes:frame->data[0]
                         bytesPerRow:frame->linesize[0]];
      [impl_->sw_tex_u replaceRegion:MTLRegionMake2D(0, 0, cw, ch)
                         mipmapLevel:0
                           withBytes:frame->data[1]
                         bytesPerRow:frame->linesize[1]];
      if (!semi && frame->data[2]) {
        [impl_->sw_tex_v replaceRegion:MTLRegionMake2D(0, 0, cw, ch)
                           mipmapLevel:0
                             withBytes:frame->data[2]
                           bytesPerRow:frame->linesize[2]];
      }
      tex_y = impl_->sw_tex_y;
      tex_u = impl_->sw_tex_u;
      tex_v = impl_->sw_tex_v;
      layout_mode = semi ? 0.0f : 1.0f;
    }

    if (fp.reshape_active && (fp.rpu_signature == 0 || fp.rpu_signature != impl_->uploaded_rpu_sig)) {
      [impl_->rpu_lut_tex replaceRegion:MTLRegionMake2D(0, 0, 1024, 1)
                            mipmapLevel:0
                              withBytes:fp.reshape_lut_rgba16.data()
                            bytesPerRow:1024 * 8];
      impl_->uploaded_rpu_sig = fp.rpu_signature;
    }

    id<CAMetalDrawable> drawable = [layer nextDrawable];
    if (!drawable) {
      if (cv_y) CFRelease(cv_y);
      if (cv_uv) CFRelease(cv_uv);
      return false;
    }

    int32_t eotf_mode = 0;
    if (fp.hdr_format == DW_HDR_HLG) {
      eotf_mode = 1;
    } else if (fp.hdr_format != DW_HDR_NONE) {
      eotf_mode = 2;
    }

    MetalHdrUniforms u{};
    u.ycc_offset_and_scale[0] = fp.ycc_offset[0];
    u.ycc_offset_and_scale[1] = fp.ycc_offset[1];
    u.ycc_offset_and_scale[2] = fp.ycc_offset[2];
    u.ycc_offset_and_scale[3] = p010_scale;
    u.ycc_row0[0] = fp.ycc_to_rgb_matrix[0];
    u.ycc_row0[1] = fp.ycc_to_rgb_matrix[1];
    u.ycc_row0[2] = fp.ycc_to_rgb_matrix[2];
    u.ycc_row0[3] = layout_mode;
    u.ycc_row1[0] = fp.ycc_to_rgb_matrix[3];
    u.ycc_row1[1] = fp.ycc_to_rgb_matrix[4];
    u.ycc_row1[2] = fp.ycc_to_rgb_matrix[5];
    u.ycc_row2[0] = fp.ycc_to_rgb_matrix[6];
    u.ycc_row2[1] = fp.ycc_to_rgb_matrix[7];
    u.ycc_row2[2] = fp.ycc_to_rgb_matrix[8];

    u.lms_row0[0] = fp.linear_lms_to_bt2020[0];
    u.lms_row0[1] = fp.linear_lms_to_bt2020[1];
    u.lms_row0[2] = fp.linear_lms_to_bt2020[2];
    u.lms_row1[0] = fp.linear_lms_to_bt2020[3];
    u.lms_row1[1] = fp.linear_lms_to_bt2020[4];
    u.lms_row1[2] = fp.linear_lms_to_bt2020[5];
    u.lms_row2[0] = fp.linear_lms_to_bt2020[6];
    u.lms_row2[1] = fp.linear_lms_to_bt2020[7];
    u.lms_row2[2] = fp.linear_lms_to_bt2020[8];

    u.peaks_nits[0] = static_cast<float>(
        std::max(fp.scene_max_nits > 0.0 ? fp.scene_max_nits : fp.source_max_nits, 203.0));
    u.peaks_nits[1] = static_cast<float>(dst_peak);
    u.peaks_nits[2] = static_cast<float>(impl_->display_sdr_white_nits);
    u.peaks_nits[3] = static_cast<float>(fp.scene_avg_nits);

    u.dovi_trim[0] = fp.trim_slope;
    u.dovi_trim[1] = fp.trim_offset;
    u.dovi_trim[2] = fp.trim_power;
    u.dovi_trim[3] = fp.trim_saturation_gain;

    u.flags0[0] = fp.input_full_range ? 1 : 0;
    u.flags0[1] = fp.reshape_active ? 1 : 0;
    u.flags0[2] = eotf_mode;
    u.flags0[3] = want_edr ? 1 : 2;

    u.flags1[0] = static_cast<int32_t>(impl_->tone_map_curve);
    u.flags1[1] = fp.has_l2_trim ? 1 : 0;
    u.flags1[2] = src_is_hdr ? 1 : 0;
    u.flags1[3] = (impl_->hdr_output_mode == DW_HDR_OUTPUT_FORCE_PASSTHROUGH) ? 1 : 0;

    MTLRenderPassDescriptor* rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = drawable.texture;
    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);

    id<MTLCommandBuffer> cmd = [impl_->queue commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
    [enc setRenderPipelineState:(want_edr ? impl_->pipe_edr16 : impl_->pipe_sdr8)];

    MTLViewport vp{};
    compute_mtl_viewport(
        static_cast<double>(drawable.texture.width),
        static_cast<double>(drawable.texture.height),
        frame->width,
        frame->height,
        impl_->fit_mode,
        &vp);
    [enc setViewport:vp];

    [enc setFragmentTexture:tex_y atIndex:0];
    [enc setFragmentTexture:tex_u atIndex:1];
    [enc setFragmentTexture:tex_v atIndex:2];
    [enc setFragmentTexture:impl_->rpu_lut_tex atIndex:3];
    [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];

    [cmd presentDrawable:drawable];
    [cmd commit];

    if (cv_y) CFRelease(cv_y);
    if (cv_uv) CFRelease(cv_uv);

    impl_->telemetry.hdr_passthrough_active = want_edr;
    impl_->telemetry.layer_active = true;
    impl_->telemetry.display_max_nits = impl_->display_max_nits;
    impl_->telemetry.dovi_profile = fp.dovi_profile;
    impl_->telemetry.dovi_rpu_active = fp.has_dovi_rpu;
    impl_->telemetry.max_cll_nits = fp.scene_max_nits > 0.0 ? fp.scene_max_nits : fp.source_max_nits;
    impl_->telemetry.max_fall_nits = fp.scene_avg_nits;
    if (out_telemetry) *out_telemetry = impl_->telemetry;
    return true;
  }
}

}  // namespace dongwen

#endif  // __APPLE__
