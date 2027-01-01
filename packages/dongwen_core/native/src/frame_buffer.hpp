#ifndef DONGWEN_CORE_FRAME_BUFFER_HPP_
#define DONGWEN_CORE_FRAME_BUFFER_HPP_

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <vector>

#include "dongwen_core.h"

namespace dongwen {

/**
 * Thread-safe RGBA8888 latest-frame slot.
 * Provides:
 *  - Full-resolution copy for Flutter Texture / host renderer preview.
 *  - Fast bilinear/area box-sampled low-res RGBA snapshot for AI danmaku mask.
 */
class FrameBuffer {
 public:
  void store(const uint8_t* src, int32_t src_stride, int32_t width, int32_t height, int64_t pts_us) {
    if (!src || width <= 0 || height <= 0 || src_stride < width * 4) return;
    std::lock_guard<std::mutex> lock(mu_);
    const int32_t dst_stride = width * 4;
    const size_t needed = static_cast<size_t>(dst_stride) * static_cast<size_t>(height);
    if (pixels_.size() != needed) {
      pixels_.resize(needed);
    }
    if (src_stride == dst_stride) {
      std::memcpy(pixels_.data(), src, needed);
    } else {
      for (int32_t y = 0; y < height; ++y) {
        std::memcpy(
            pixels_.data() + static_cast<size_t>(y) * dst_stride,
            src + static_cast<size_t>(y) * src_stride,
            static_cast<size_t>(dst_stride));
      }
    }
    width_ = width;
    height_ = height;
    stride_ = dst_stride;
    pts_us_ = pts_us;
    ++seq_;
  }

  void clear() {
    std::lock_guard<std::mutex> lock(mu_);
    pixels_.clear();
    width_ = 0;
    height_ = 0;
    stride_ = 0;
    pts_us_ = 0;
  }

  int32_t copy_full(uint8_t* out_rgba, int32_t buf_bytes, dw_frame_view_t* out_meta) const {
    std::lock_guard<std::mutex> lock(mu_);
    if (pixels_.empty() || width_ <= 0 || height_ <= 0) return 0;
    const int32_t needed = static_cast<int32_t>(pixels_.size());
    if (out_meta) {
      out_meta->data = out_rgba;
      out_meta->width = width_;
      out_meta->height = height_;
      out_meta->stride = stride_;
      out_meta->pts_us = pts_us_;
      out_meta->frame_seq = seq_;
    }
    if (!out_rgba || buf_bytes < needed) return -1;
    std::memcpy(out_rgba, pixels_.data(), static_cast<size_t>(needed));
    return 1;
  }

  int32_t capture_low_res(int32_t tw, int32_t th, uint8_t* out_rgba, int32_t buf_bytes) const {
    if (tw <= 0 || th <= 0 || !out_rgba) return -1;
    const int64_t needed = static_cast<int64_t>(tw) * static_cast<int64_t>(th) * 4;
    if (buf_bytes < needed) return -2;

    std::lock_guard<std::mutex> lock(mu_);
    if (pixels_.empty() || width_ <= 0 || height_ <= 0) return 0;

    for (int32_t y = 0; y < th; ++y) {
      const int32_t sy = std::min(height_ - 1, (y * height_) / th);
      const uint8_t* src_row = pixels_.data() + static_cast<size_t>(sy) * stride_;
      uint8_t* dst_row = out_rgba + static_cast<size_t>(y) * tw * 4;
      for (int32_t x = 0; x < tw; ++x) {
        const int32_t sx = std::min(width_ - 1, (x * width_) / tw);
        const uint8_t* sp = src_row + static_cast<size_t>(sx) * 4;
        uint8_t* dp = dst_row + static_cast<size_t>(x) * 4;
        dp[0] = sp[0];
        dp[1] = sp[1];
        dp[2] = sp[2];
        dp[3] = 255;
      }
    }
    return 1;
  }

  uint64_t seq() const {
    std::lock_guard<std::mutex> lock(mu_);
    return seq_;
  }

 private:
  mutable std::mutex mu_;
  std::vector<uint8_t> pixels_;
  int32_t width_{0};
  int32_t height_{0};
  int32_t stride_{0};
  int64_t pts_us_{0};
  uint64_t seq_{0};
};

}  // namespace dongwen

#endif  // DONGWEN_CORE_FRAME_BUFFER_HPP_
