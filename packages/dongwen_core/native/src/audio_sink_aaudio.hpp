#ifndef DONGWEN_CORE_AUDIO_SINK_AAUDIO_HPP_
#define DONGWEN_CORE_AUDIO_SINK_AAUDIO_HPP_

#ifdef __ANDROID__

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <thread>
#include <vector>

namespace dongwen {

/**
 * Low-latency Android native PCM S16LE audio output sink backed by AAudio
 * (dynamically loaded via libaaudio.so for minSdk 24 compatibility, with automatic
 * real-time pacing fallback if AAudio is unavailable on legacy API 24-25 devices).
 */
class AAudioSink {
 public:
  AAudioSink() = default;
  ~AAudioSink();

  AAudioSink(const AAudioSink&) = delete;
  AAudioSink& operator=(const AAudioSink&) = delete;

  bool start(int32_t sample_rate, int32_t channels);
  void stop();
  void flush();
  void set_paused(bool paused);

  void write_pcm(
      const int16_t* samples,
      int32_t frame_count,
      int32_t channels,
      int32_t sample_rate);

  int64_t buffered_duration_us() const;

  static void callback_adapter(
      const int16_t* pcm_samples,
      int32_t frame_count,
      int32_t channels,
      int32_t sample_rate,
      int64_t pts_us,
      void* user_data);

 private:
  int32_t on_audio_ready(void* audio_data, int32_t num_frames);
  static int32_t aaudio_data_cb(
      void* stream,
      void* user_data,
      void* audio_data,
      int32_t num_frames);
  static void aaudio_error_cb(
      void* stream,
      void* user_data,
      int32_t error);
  void reopen_worker();

  int32_t sample_rate_ = 48000;
  int32_t channels_ = 2;

  std::atomic<bool> running_{false};
  std::atomic<bool> paused_{false};
  std::atomic<bool> need_reopen_{false};

  void* aaudio_lib_ = nullptr;
  void* aaudio_stream_ = nullptr;

  mutable std::mutex ring_mu_;
  std::condition_variable ring_cv_;
  std::vector<int16_t> ring_;
  size_t ring_read_ = 0;
  size_t ring_write_ = 0;
  size_t ring_count_ = 0;  // in samples (frames * channels)
  uint64_t flush_gen_ = 0;

  std::thread watchdog_thread_;
};

}  // namespace dongwen

#endif  // __ANDROID__

#endif  // DONGWEN_CORE_AUDIO_SINK_AAUDIO_HPP_
