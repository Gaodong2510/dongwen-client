#ifndef DONGWEN_CORE_HWACCEL_HPP_
#define DONGWEN_CORE_HWACCEL_HPP_

#include <string>
#include <vector>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
}

#include "dongwen_core.h"

namespace dongwen {

struct HwBackendChoice {
  AVHWDeviceType type = AV_HWDEVICE_TYPE_NONE;
  AVPixelFormat pix_fmt = AV_PIX_FMT_NONE;
  AVBufferRef* device_ctx = nullptr;
  std::string label;
  bool is_hardware = false;

  void release() {
    if (device_ctx) {
      av_buffer_unref(&device_ctx);
      device_ctx = nullptr;
    }
    type = AV_HWDEVICE_TYPE_NONE;
    pix_fmt = AV_PIX_FMT_NONE;
    label.clear();
    is_hardware = false;
  }
};

std::vector<AVHWDeviceType> preferred_hw_types_for_platform();
std::string probe_available_hw_backends();
HwBackendChoice try_init_hw_backend(
    const AVCodec* decoder,
    dw_hw_mode_t mode,
    AVBufferRef* shared_device_ctx = nullptr,
    AVHWDeviceType shared_device_type = AV_HWDEVICE_TYPE_NONE);

}  // namespace dongwen

#endif  // DONGWEN_CORE_HWACCEL_HPP_
