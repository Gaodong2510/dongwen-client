#ifndef DONGWEN_CORE_AUDIO_SINK_AUDIOUNIT_HPP_
#define DONGWEN_CORE_AUDIO_SINK_AUDIOUNIT_HPP_

#ifdef __APPLE__

#include <AudioToolbox/AudioToolbox.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <vector>

namespace dongwen {

/**
 * Low-latency Apple CoreAudio / AudioUnit (RemoteIO on iOS, DefaultOutput on macOS)
 * PCM S16LE stereo audio output sink with exact hardware latency reporting for MediaClock.
 */
class AudioUnitSink {
 public:
  AudioUnitSink() = default;
  ~AudioUnitSink();

  AudioUnitSink(const AudioUnitSink&) = delete;
  AudioUnitSink& operator=(const AudioUnitSink&) = delete;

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
  static OSStatus render_cb(
      void* in_ref_con,
      AudioUnitRenderActionFlags* io_action_flags,
      const AudioTimeStamp* in_time_stamp,
      UInt32 in_bus_number,
      UInt32 in_number_frames,
      AudioBufferList* io_data);

  OSStatus on_render(UInt32 num_frames, AudioBufferList* io_data);

  int32_t sample_rate_ = 48000;
  int32_t channels_ = 2;
  AudioComponentInstance audio_unit_ = nullptr;
  std::atomic<bool> running_{false};
  std::atomic<bool> paused_{false};

  mutable std::mutex ring_mu_;
  std::condition_variable ring_cv_;
  std::vector<int16_t> ring_;
  size_t ring_read_ = 0;
  size_t ring_write_ = 0;
  size_t ring_count_ = 0;
  uint64_t flush_gen_ = 0;
};

}  // namespace dongwen

#endif  // __APPLE__

#endif  // DONGWEN_CORE_AUDIO_SINK_AUDIOUNIT_HPP_
