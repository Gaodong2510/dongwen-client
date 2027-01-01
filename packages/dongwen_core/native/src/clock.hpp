#ifndef DONGWEN_CORE_CLOCK_HPP_
#define DONGWEN_CORE_CLOCK_HPP_

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <mutex>

namespace dongwen {

/**
 * Master A/V synchronization clock.
 * - Supports audio-master updates or monotonic wall-clock fallback.
 * - Honors pause/resume and variable playback rate (0.25x .. 4.0x).
 * - Uses serial/epoch counters so seeks reset drift cleanly.
 */
class MediaClock {
 public:
  using Steady = std::chrono::steady_clock;

  MediaClock() { reset(0, 0); }

  void reset(int64_t pts_us, uint64_t serial) {
    std::lock_guard<std::mutex> lock(mu_);
    base_pts_us_ = std::max<int64_t>(0, pts_us);
    anchor_ = Steady::now();
    serial_ = serial;
    has_audio_sync_ = false;
  }

  void set_paused(bool paused) {
    std::lock_guard<std::mutex> lock(mu_);
    if (paused_ == paused) return;
    if (paused) {
      base_pts_us_ = current_locked_us();
    } else {
      anchor_ = Steady::now();
    }
    paused_ = paused;
  }

  bool is_paused() const {
    std::lock_guard<std::mutex> lock(mu_);
    return paused_;
  }

  void set_rate(double rate) {
    std::lock_guard<std::mutex> lock(mu_);
    const double clamped = std::clamp(rate, 0.25, 4.0);
    if (!paused_) {
      base_pts_us_ = current_locked_us();
      anchor_ = Steady::now();
    }
    rate_ = clamped;
  }

  double rate() const {
    std::lock_guard<std::mutex> lock(mu_);
    return rate_;
  }

  void update_audio_pts(int64_t pts_us, uint64_t serial) {
    std::lock_guard<std::mutex> lock(mu_);
    if (paused_ || serial != serial_) return;
    base_pts_us_ = std::max<int64_t>(0, pts_us);
    anchor_ = Steady::now();
    has_audio_sync_ = true;
  }

  void update_video_fallback(int64_t pts_us, uint64_t serial) {
    std::lock_guard<std::mutex> lock(mu_);
    if (paused_ || serial != serial_ || has_audio_sync_) return;
    base_pts_us_ = std::max<int64_t>(0, pts_us);
    anchor_ = Steady::now();
  }

  int64_t now_us() const {
    std::lock_guard<std::mutex> lock(mu_);
    return current_locked_us();
  }

  uint64_t serial() const {
    std::lock_guard<std::mutex> lock(mu_);
    return serial_;
  }

 private:
  int64_t current_locked_us() const {
    if (paused_) return base_pts_us_;
    const auto elapsed = std::chrono::duration_cast<std::chrono::microseconds>(
                             Steady::now() - anchor_)
                             .count();
    const double scaled = static_cast<double>(elapsed) * rate_;
    return std::max<int64_t>(0, base_pts_us_ + static_cast<int64_t>(scaled));
  }

  mutable std::mutex mu_;
  Steady::time_point anchor_{};
  int64_t base_pts_us_{0};
  double rate_{1.0};
  uint64_t serial_{0};
  bool paused_{true};
  bool has_audio_sync_{false};
};

}  // namespace dongwen

#endif  // DONGWEN_CORE_CLOCK_HPP_
