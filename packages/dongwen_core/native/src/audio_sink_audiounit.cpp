#include "audio_sink_audiounit.hpp"

#ifdef __APPLE__

#include <TargetConditionals.h>

#include <algorithm>
#include <chrono>
#include <cstring>

namespace dongwen {

AudioUnitSink::~AudioUnitSink() { stop(); }

bool AudioUnitSink::start(int32_t sample_rate, int32_t channels) {
  stop();
  sample_rate_ = sample_rate > 0 ? sample_rate : 48000;
  channels_ = std::clamp<int32_t>(channels, 1, 2);

  AudioComponentDescription desc{};
  desc.componentType = kAudioUnitType_Output;
#if TARGET_OS_IPHONE
  desc.componentSubType = kAudioUnitSubType_RemoteIO;
#else
  desc.componentSubType = kAudioUnitSubType_DefaultOutput;
#endif
  desc.componentManufacturer = kAudioUnitManufacturer_Apple;

  AudioComponent comp = AudioComponentFindNext(nullptr, &desc);
  if (!comp) return false;
  if (AudioComponentInstanceNew(comp, &audio_unit_) != noErr || !audio_unit_) {
    audio_unit_ = nullptr;
    return false;
  }

  UInt32 enable_io = 1;
  AudioUnitSetProperty(
      audio_unit_,
      kAudioOutputUnitProperty_EnableIO,
      kAudioUnitScope_Output,
      0,
      &enable_io,
      sizeof(enable_io));

  AudioStreamBasicDescription fmt{};
  fmt.mSampleRate = static_cast<Float64>(sample_rate_);
  fmt.mFormatID = kAudioFormatLinearPCM;
  fmt.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
  fmt.mFramesPerPacket = 1;
  fmt.mChannelsPerFrame = static_cast<UInt32>(channels_);
  fmt.mBitsPerChannel = 16;
  fmt.mBytesPerFrame = static_cast<UInt32>(channels_ * sizeof(int16_t));
  fmt.mBytesPerPacket = fmt.mBytesPerFrame;

  if (AudioUnitSetProperty(
          audio_unit_,
          kAudioUnitProperty_StreamFormat,
          kAudioUnitScope_Input,
          0,
          &fmt,
          sizeof(fmt)) != noErr) {
    AudioComponentInstanceDispose(audio_unit_);
    audio_unit_ = nullptr;
    return false;
  }

  AURenderCallbackStruct cb{};
  cb.inputProc = &AudioUnitSink::render_cb;
  cb.inputProcRefCon = this;
  if (AudioUnitSetProperty(
          audio_unit_,
          kAudioUnitProperty_SetRenderCallback,
          kAudioUnitScope_Input,
          0,
          &cb,
          sizeof(cb)) != noErr) {
    AudioComponentInstanceDispose(audio_unit_);
    audio_unit_ = nullptr;
    return false;
  }

  const size_t cap_frames = static_cast<size_t>(sample_rate_ / 4);
  {
    std::lock_guard<std::mutex> lock(ring_mu_);
    ring_.assign(std::max<size_t>(4096, cap_frames) * static_cast<size_t>(channels_), 0);
    ring_read_ = ring_write_ = ring_count_ = 0;
    flush_gen_ = 0;
  }

  if (AudioUnitInitialize(audio_unit_) != noErr) {
    AudioComponentInstanceDispose(audio_unit_);
    audio_unit_ = nullptr;
    return false;
  }

  running_.store(true);
  if (AudioOutputUnitStart(audio_unit_) != noErr) {
    running_.store(false);
    AudioUnitUninitialize(audio_unit_);
    AudioComponentInstanceDispose(audio_unit_);
    audio_unit_ = nullptr;
    return false;
  }
  return true;
}

void AudioUnitSink::stop() {
  if (!running_.exchange(false) && !audio_unit_) return;
  ring_cv_.notify_all();
  if (audio_unit_) {
    AudioOutputUnitStop(audio_unit_);
    AudioUnitUninitialize(audio_unit_);
    AudioComponentInstanceDispose(audio_unit_);
    audio_unit_ = nullptr;
  }
  std::lock_guard<std::mutex> lock(ring_mu_);
  ring_.clear();
  ring_read_ = ring_write_ = ring_count_ = 0;
}

void AudioUnitSink::flush() {
  std::lock_guard<std::mutex> lock(ring_mu_);
  ring_read_ = ring_write_ = ring_count_ = 0;
  ++flush_gen_;
  ring_cv_.notify_all();
}

void AudioUnitSink::set_paused(bool paused) {
  paused_.store(paused);
  ring_cv_.notify_all();
}

OSStatus AudioUnitSink::render_cb(
    void* in_ref_con,
    AudioUnitRenderActionFlags* io_action_flags,
    const AudioTimeStamp* /*in_time_stamp*/,
    UInt32 /*in_bus_number*/,
    UInt32 in_number_frames,
    AudioBufferList* io_data) {
  auto* self = static_cast<AudioUnitSink*>(in_ref_con);
  if (!self || !io_data || io_data->mNumberBuffers == 0) return noErr;
  const OSStatus st = self->on_render(in_number_frames, io_data);
  if (self->paused_.load() && io_action_flags) {
    *io_action_flags |= kAudioUnitRenderAction_OutputIsSilence;
  }
  return st;
}

OSStatus AudioUnitSink::on_render(UInt32 num_frames, AudioBufferList* io_data) {
  AudioBuffer& buf = io_data->mBuffers[0];
  if (!buf.mData || buf.mDataByteSize == 0) return noErr;
  auto* out = static_cast<int16_t*>(buf.mData);
  const size_t total_samples =
      std::min<size_t>(static_cast<size_t>(num_frames) * static_cast<size_t>(channels_),
                       buf.mDataByteSize / sizeof(int16_t));

  if (!running_.load() || paused_.load()) {
    std::memset(buf.mData, 0, buf.mDataByteSize);
    return noErr;
  }

  std::unique_lock<std::mutex> lock(ring_mu_);
  const size_t avail = std::min(total_samples, ring_count_);
  const size_t cap = ring_.size();
  size_t copied = 0;
  while (copied < avail && cap > 0) {
    const size_t chunk = std::min(avail - copied, cap - ring_read_);
    std::memcpy(out + copied, ring_.data() + ring_read_, chunk * sizeof(int16_t));
    ring_read_ = (ring_read_ + chunk) % cap;
    copied += chunk;
  }
  ring_count_ -= copied;
  if (copied < total_samples) {
    std::memset(out + copied, 0, (total_samples - copied) * sizeof(int16_t));
  }
  lock.unlock();
  ring_cv_.notify_all();
  return noErr;
}

void AudioUnitSink::write_pcm(
    const int16_t* samples,
    int32_t frame_count,
    int32_t channels,
    int32_t /*sample_rate*/) {
  if (!running_.load() || !samples || frame_count <= 0 || channels != channels_) return;
  const size_t total = static_cast<size_t>(frame_count) * static_cast<size_t>(channels);
  size_t written = 0;

  std::unique_lock<std::mutex> lock(ring_mu_);
  const uint64_t start_gen = flush_gen_;
  while (written < total && running_.load() && start_gen == flush_gen_) {
    const size_t cap = ring_.size();
    if (cap == 0) break;
    const size_t space = cap - ring_count_;
    if (space == 0) {
      ring_cv_.wait_for(lock, std::chrono::milliseconds(15));
      continue;
    }
    const size_t to_write = std::min(total - written, space);
    size_t chunk_done = 0;
    while (chunk_done < to_write) {
      const size_t contig = std::min(to_write - chunk_done, cap - ring_write_);
      std::memcpy(ring_.data() + ring_write_, samples + written + chunk_done, contig * sizeof(int16_t));
      ring_write_ = (ring_write_ + contig) % cap;
      chunk_done += contig;
    }
    ring_count_ += to_write;
    written += to_write;
  }
}

int64_t AudioUnitSink::buffered_duration_us() const {
  if (!running_.load() || sample_rate_ <= 0 || channels_ <= 0) return 0;
  size_t samples = 0;
  {
    std::lock_guard<std::mutex> lock(ring_mu_);
    samples = ring_count_;
  }
  const int64_t frames = static_cast<int64_t>(samples / static_cast<size_t>(channels_));
  return ((frames * 1000000LL) / sample_rate_) + 15000LL;
}

void AudioUnitSink::callback_adapter(
    const int16_t* pcm_samples,
    int32_t frame_count,
    int32_t channels,
    int32_t sample_rate,
    int64_t /*pts_us*/,
    void* user_data) {
  auto* self = static_cast<AudioUnitSink*>(user_data);
  if (!self) return;
  self->write_pcm(pcm_samples, frame_count, channels, sample_rate);
}

}  // namespace dongwen

#endif  // __APPLE__
