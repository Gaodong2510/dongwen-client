#include "hwaccel.hpp"

#include <algorithm>
#include <sstream>

namespace dongwen {

namespace {

bool is_type_in_ffmpeg(AVHWDeviceType candidate) {
  AVHWDeviceType t = AV_HWDEVICE_TYPE_NONE;
  while ((t = av_hwdevice_iterate_types(t)) != AV_HWDEVICE_TYPE_NONE) {
    if (t == candidate) return true;
  }
  return false;
}

AVPixelFormat find_hw_pix_fmt(const AVCodec* decoder, AVHWDeviceType type) {
  if (!decoder || type == AV_HWDEVICE_TYPE_NONE) return AV_PIX_FMT_NONE;
  for (int i = 0;; ++i) {
    const AVCodecHWConfig* cfg = avcodec_get_hw_config(decoder, i);
    if (!cfg) break;
    if ((cfg->methods & AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX) &&
        cfg->device_type == type) {
      return cfg->pix_fmt;
    }
  }
  return AV_PIX_FMT_NONE;
}

}  // namespace

std::vector<AVHWDeviceType> preferred_hw_types_for_platform() {
  std::vector<AVHWDeviceType> order;
#if defined(__APPLE__)
  order.push_back(AV_HWDEVICE_TYPE_VIDEOTOOLBOX);
#elif defined(__ANDROID__)
  // Note: On Android, EglGlesVideoRenderer owns the ANativeWindow via 10-bit BT.2020 PQ EGLSurface
  // to execute Dolby Vision P5 (IPTPQc2) & P8 RPU shaders; opaque Surface-bound AV_PIX_FMT_MEDIACODEC
  // cannot share the same ANativeWindow with EGL, so we use multi-threaded ARM64 NEON + GPU EGL shader.
#elif defined(_WIN32)
  order.push_back(AV_HWDEVICE_TYPE_D3D11VA);
  order.push_back(AV_HWDEVICE_TYPE_DXVA2);
  order.push_back(AV_HWDEVICE_TYPE_CUDA);
#else
  order.push_back(AV_HWDEVICE_TYPE_VAAPI);
  order.push_back(AV_HWDEVICE_TYPE_CUDA);
  order.push_back(AV_HWDEVICE_TYPE_VULKAN);
#endif
  return order;
}

std::string probe_available_hw_backends() {
  std::ostringstream oss;
  bool first = true;
  AVHWDeviceType t = AV_HWDEVICE_TYPE_NONE;
  while ((t = av_hwdevice_iterate_types(t)) != AV_HWDEVICE_TYPE_NONE) {
    const char* name = av_hwdevice_get_type_name(t);
    if (!name) continue;
    if (!first) oss << ",";
    oss << name;
    first = false;
  }
  return oss.str();
}

HwBackendChoice try_init_hw_backend(
    const AVCodec* decoder,
    dw_hw_mode_t mode,
    AVBufferRef* shared_device_ctx,
    AVHWDeviceType shared_device_type) {
  HwBackendChoice choice;
  if (!decoder || mode == DW_HW_FORCE_SW) {
    return choice;
  }

  // Prefer zero-copy shared GPU device (e.g. D3D11VA device owned by D3D11VideoRenderer).
  if (shared_device_ctx && shared_device_type != AV_HWDEVICE_TYPE_NONE) {
    const AVPixelFormat hw_fmt = find_hw_pix_fmt(decoder, shared_device_type);
    if (hw_fmt != AV_PIX_FMT_NONE) {
      AVBufferRef* ref = av_buffer_ref(shared_device_ctx);
      if (ref) {
        const char* name = av_hwdevice_get_type_name(shared_device_type);
        choice.type = shared_device_type;
        choice.pix_fmt = hw_fmt;
        choice.device_ctx = ref;
        choice.label = name ? name : "gpu";
        choice.is_hardware = true;
        return choice;
      }
    }
  }

  for (AVHWDeviceType candidate : preferred_hw_types_for_platform()) {
    if (!is_type_in_ffmpeg(candidate)) continue;
    const AVPixelFormat hw_fmt = find_hw_pix_fmt(decoder, candidate);
    if (hw_fmt == AV_PIX_FMT_NONE) continue;

    AVBufferRef* dev = nullptr;
    if (av_hwdevice_ctx_create(&dev, candidate, nullptr, nullptr, 0) == 0 && dev) {
      const char* name = av_hwdevice_get_type_name(candidate);
      choice.type = candidate;
      choice.pix_fmt = hw_fmt;
      choice.device_ctx = dev;
      choice.label = name ? name : "hwaccel";
      choice.is_hardware = true;
      return choice;
    }
  }
  return choice;
}

}  // namespace dongwen
