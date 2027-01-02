#include "audio_sink_aaudio.hpp"

#ifdef __ANDROID__

#include <dlfcn.h>

#include <algorithm>
#include <chrono>
#include <cstring>

namespace dongwen {

namespace {

constexpr int32_t kAAudioFormatPcmI16 = 1;
constexpr int32_t kAAudioDirectionOutput = 0;
constexpr int32_t kAAudioPerformanceLowLatency = 12;
constexpr int32_t kAAudioUsageMedia = 1;
constexpr int32_t kAAudioCallbackContinue = 0;
constexpr int32_t kAAudioCallbackStop = 1;

using FnCreateBuilder = int32_t (*)(void**);
using FnBuilderDelete = int32_t (*)(void*);
using FnBuilderSetInt32 = void (*)(void*, int32_t);
using FnBuilderSetDataCb = void (*)(void*, int32_t (*)(void*, void*, void*, int32_t), void*);
using FnBuilderSetErrorCb = void (*)(void*, void (*)(void*, void*, int32_t), void*);
using FnBuilderOpenStream = int32_t (*)(void*, void**);
using FnStreamAction = int32_t (*)(void*);

struct AAudioApi {
  FnCreateBuilder create_builder = nullptr;
  FnBuilderDelete delete_builder = nullptr;
  FnBuilderSetInt32 set_direction = nullptr;
  FnBuilderSetInt32 set_sample_rate = nullptr;
  FnBuilderSetInt32 set_channel_count = nullptr;
  FnBuilderSetInt32 set_format = nullptr;
  FnBuilderSetInt32 set_perf_mode = nullptr;
  FnBuilderSetInt32 set_usage = nullptr;
  FnBuilderSetDataCb set_data_cb = nullptr;
  FnBuilderSetErrorCb set_error_cb = nullptr;
  FnBuilderOpenStream open_stream = nullptr;
  FnStreamAction request_start = nullptr;
  FnStreamAction request_pause = nullptr;
  FnStreamAction request_flush = nullptr;
  FnStreamAction request_stop = nullptr;
  FnStreamAction close_stream = nullptr;

  bool load(void* lib) {
    if (!lib) return false;
    create_builder = reinterpret_cast<FnCreateBuilder>(dlsym(lib, "AAudio_createStreamBuilder"));
    delete_builder = reinterpret_cast<FnBuilderDelete>(dlsym(lib, "AAudioStreamBuilder_delete"));
    set_direction = reinterpret_cast<FnBuilderSetInt32>(dlsym(lib, "AAudioStreamBuilder_setDirection"));
    set_sample_rate = reinterpret_cast<FnBuilderSetInt32>(dlsym(lib, "AAudioStreamBuilder_setSampleRate"));
    set_channel_count = reinterpret_cast<FnBuilderSetInt32>(dlsym(lib, "AAudioStreamBuilder_setChannelCount"));
    set_format = reinterpret_cast<FnBuilderSetInt32>(dlsym(lib, "AAudioStreamBuilder_setFormat"));
    set_perf_mode = reinterpret_cast<FnBuilderSetInt32>(dlsym(lib, "AAudioStreamBuilder_setPerformanceMode"));
    set_usage = reinterpret_cast<FnBuilderSetInt32>(dlsym(lib, "AAudioStreamBuilder_setUsage"));
    set_data_cb = reinterpret_cast<FnBuilderSetDataCb>(dlsym(lib, "AAudioStreamBuilder_setDataCallback"));
    set_error_cb = reinterpret_cast<FnBuilderSetErrorCb>(dlsym(lib, "AAudioStreamBuilder_setErrorCallback"));
    open_stream = reinterpret_cast<FnBuilderOpenStream>(dlsym(lib, "AAudioStreamBuilder_openStream"));
    request_start = reinterpret_cast<FnStreamAction>(dlsym(lib, "AAudioStream_requestStart"));
    request_pause = reinterpret_cast<FnStreamAction>(dlsym(lib, "AAudioStream_requestPause"));
    request_flush = reinterpret_cast<FnStreamAction>(dlsym(lib, "AAudioStream_requestFlush"));
    request_stop = reinterpret_cast<FnStreamAction>(dlsym(lib, "AAudioStream_requestStop"));
    close_stream = reinterpret_cast<FnStreamAction>(dlsym(lib, "AAudioStream_close"));
    return create_builder && delete_builder && set_sample_rate && set_channel_count &&
           set_format && set_data_cb && open_stream && request_start && close_stream;
  }
};

void* open_aaudio_stream(
    const AAudioApi& api,
    int32_t sample_rate,
    int32_t channels,
    int32_t (*data_cb)(void*, void*, void*, int32_t),
    void (*err_cb)(void*, void*, int32_t),
    void* user) {
  void* builder = nullptr;
  if (api.create_builder(&builder) != 0 || !builder) return nullptr;
  if (api.set_direction) api.set_direction(builder, kAAudioDirectionOutput);
  api.set_sample_rate(builder, sample_rate);
  api.set_channel_count(builder, channels);
  api.set_format(builder, kAAudioFormatPcmI16);
  if (api.set_perf_mode) api.set_perf_mode(builder, kAAudioPerformanceLowLatency);
  if (api.set_usage) api.set_usage(builder, kAAudioUsageMedia);
  api.set_data_cb(builder, data_cb, user);
  if (api.set_error_cb && err_cb) api.set_error_cb(builder, err_cb, user);

  void* stream = nullptr;
  const int32_t rc = api.open_stream(builder, &stream);
  api.delete_builder(builder);
  if (rc != 0 || !stream) return nullptr;
  if (api.request_start(stream) != 0) {
    api.close_stream(stream);
    return nullptr;
  }
  return stream;
}

}  // namespace

AAudioSink::~AAudioSink() { stop(); }

bool AAudioSink::start(int32_t sample_rate, int32_t channels) {
  stop();
  sample_rate_ = sample_rate > 0 ? sample_rate : 48000;
  channels_ = std::clamp<int32_t>(channels, 1, 8);

  // ~240ms ring buffer capacity
  const size_t cap_frames = static_cast<size_t>(sample_rate_ / 4);
  {
    std::lock_guard<std::mutex> lock(ring_mu_);
    ring_.assign(std::max<size_t>(4096, cap_frames) * static_cast<size_t>(channels_), 0);
    ring_read_ = 0;
    ring_write_ = 0;
    ring_count_ = 0;
    flush_gen_ = 0;
  }

  running_.store(true);
  need_reopen_.store(false);

  aaudio_lib_ = dlopen("libaaudio.so", RTLD_NOW | RTLD_LOCAL);
  AAudioApi api;
  if (aaudio_lib_ && api.load(aaudio_lib_)) {
    aaudio_stream_ = open_aaudio_stream(
        api, sample_rate_, channels_, &AAudioSink::aaudio_data_cb, &AAudioSink::aaudio_error_cb, this);
  }

  watchdog_thread_ = std::thread(&AAudioSink::reopen_worker, this);
  return true;
}

void AAudioSink::stop() {
  if (!running_.exchange(false)) return;
  ring_cv_.notify_all();
  if (watchdog_thread_.joinable()) {
    watchdog_thread_.join();
  }
  if (aaudio_lib_ && aaudio_stream_) {
    AAudioApi api;
    if (api.load(aaudio_lib_)) {
      if (api.request_stop) api.request_stop(aaudio_stream_);
      api.close_stream(aaudio_stream_);
    }
    aaudio_stream_ = nullptr;
  }
  if (aaudio_lib_) {
    dlclose(aaudio_lib_);
    aaudio_lib_ = nullptr;
  }
  std::lock_guard<std::mutex> lock(ring_mu_);
  ring_.clear();
  ring_read_ = ring_write_ = ring_count_ = 0;
}

void AAudioSink::flush() {
  std::lock_guard<std::mutex> lock(ring_mu_);
  ring_read_ = 0;
  ring_write_ = 0;
  ring_count_ = 0;
  ++flush_gen_;
  ring_cv_.notify_all();
}

void AAudioSink::set_paused(bool paused) {
  paused_.store(paused);
  ring_cv_.notify_all();
}

int32_t AAudioSink::aaudio_data_cb(
    void* /*stream*/,
    void* user_data,
    void* audio_data,
    int32_t num_frames) {
  auto* self = static_cast<AAudioSink*>(user_data);
  if (!self) return kAAudioCallbackStop;
  return self->on_audio_ready(audio_data, num_frames);
}

void AAudioSink::aaudio_error_cb(
    void* /*stream*/,
    void* user_data,
    int32_t /*error*/) {
  auto* self = static_cast<AAudioSink*>(user_data);
  if (!self || !self->running_.load()) return;
  // Route change (Bluetooth headset connect/disconnect): trigger background stream reopen
  self->need_reopen_.store(true);
}

int32_t AAudioSink::on_audio_ready(void* audio_data, int32_t num_frames) {
  if (!running_.load()) return kAAudioCallbackStop;
  auto* out = static_cast<int16_t*>(audio_data);
  const size_t total_samples =
      static_cast<size_t>(std::max<int32_t>(0, num_frames)) * static_cast<size_t>(channels_);
  if (total_samples == 0) return kAAudioCallbackContinue;

  if (paused_.load()) {
    std::memset(out, 0, total_samples * sizeof(int16_t));
    return kAAudioCallbackContinue;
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
  return kAAudioCallbackContinue;
}

void AAudioSink::reopen_worker() {
  while (running_.load()) {
    if (aaudio_stream_ == nullptr) {
      // Legacy API 24-25 fallback pacing when libaaudio.so is absent
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
      if (!paused_.load()) {
        const size_t drain_samples =
            static_cast<size_t>((sample_rate_ / 100) * channels_);
        std::lock_guard<std::mutex> lock(ring_mu_);
        const size_t take = std::min(drain_samples, ring_count_);
        if (ring_.size() > 0 && take > 0) {
          ring_read_ = (ring_read_ + take) % ring_.size();
          ring_count_ -= take;
        }
      }
      ring_cv_.notify_all();
      continue;
    }

    if (need_reopen_.exchange(false) && aaudio_lib_) {
      AAudioApi api;
      if (api.load(aaudio_lib_)) {
        if (aaudio_stream_) {
          if (api.request_stop) api.request_stop(aaudio_stream_);
          api.close_stream(aaudio_stream_);
          aaudio_stream_ = nullptr;
        }
        aaudio_stream_ = open_aaudio_stream(
            api, sample_rate_, channels_, &AAudioSink::aaudio_data_cb, &AAudioSink::aaudio_error_cb, this);
      }
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(40));
  }
}

void AAudioSink::write_pcm(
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

int64_t AAudioSink::buffered_duration_us() const {
  if (!running_.load() || sample_rate_ <= 0 || channels_ <= 0) return 0;
  size_t samples = 0;
  {
    std::lock_guard<std::mutex> lock(ring_mu_);
    samples = ring_count_;
  }
  const int64_t frames = static_cast<int64_t>(samples / static_cast<size_t>(channels_));
  // Include ~18ms hardware mixer pipeline latency
  const int64_t ring_us = (frames * 1000000LL) / sample_rate_;
  return ring_us + (aaudio_stream_ ? 18000LL : 0LL);
}

void AAudioSink::callback_adapter(
    const int16_t* pcm_samples,
    int32_t frame_count,
    int32_t channels,
    int32_t sample_rate,
    int64_t /*pts_us*/,
    void* user_data) {
  auto* self = static_cast<AAudioSink*>(user_data);
  if (!self) return;
  self->write_pcm(pcm_samples, frame_count, channels, sample_rate);
}

}  // namespace dongwen

#endif  // __ANDROID__
