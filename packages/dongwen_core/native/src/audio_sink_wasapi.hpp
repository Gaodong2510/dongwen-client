#ifndef DONGWEN_CORE_AUDIO_SINK_WASAPI_HPP_
#define DONGWEN_CORE_AUDIO_SINK_WASAPI_HPP_

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <thread>
#include <vector>

namespace dongwen {

/**
 * Commercial-grade Windows Event-Driven WASAPI shared-mode PCM audio sink.
 * - Uses AUDCLNT_STREAMFLAGS_EVENTCALLBACK (zero 5ms polling jitter).
 * - Linear-interpolation sample-rate matching to device mix format.
 * - Reports exact total output latency (ring buffer + WASAPI hardware padding)
 *   for +-10ms A/V sync precision.
 */
class WasapiAudioSink {
 public:
  WasapiAudioSink() = default;
  ~WasapiAudioSink();

  WasapiAudioSink(const WasapiAudioSink&) = delete;
  WasapiAudioSink& operator=(const WasapiAudioSink&) = delete;

  bool start(int32_t sample_rate, int32_t channels);
  void stop();
  void flush();
  void set_paused(bool paused);

  void push_pcm(const int16_t* pcm_samples, int32_t frame_count, int32_t channels);
  bool is_running() const { return running_.load(); }

  /**
   * Returns total audio latency in microseconds currently queued ahead of the speaker
   * (internal ring buffer + WASAPI device hardware buffer padding).
   */
  int64_t buffered_duration_us() const;

  static void callback_adapter(
      const int16_t* pcm_samples,
      int32_t frame_count,
      int32_t channels,
      int32_t sample_rate,
      int64_t pts_us,
      void* user_data);

 private:
  void render_thread_main();

  std::atomic<bool> running_{false};
  std::atomic<bool> stop_req_{false};
  std::atomic<bool> paused_{false};
  std::atomic<bool> flush_req_{false};

  int32_t in_sample_rate_{48000};
  int32_t in_channels_{2};
  std::atomic<int64_t> hw_padding_us_{0};

  mutable std::mutex ring_mu_;
  std::condition_variable ring_space_cv_;
  std::vector<int16_t> ring_;
  size_t read_pos_{0};
  size_t write_pos_{0};
  size_t count_{0};

  std::thread thread_;
};

}  // namespace dongwen

#endif  // DONGWEN_CORE_AUDIO_SINK_WASAPI_HPP_
