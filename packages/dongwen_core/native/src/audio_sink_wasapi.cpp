#include "audio_sink_wasapi.hpp"

#ifdef _WIN32

#include <windows.h>
#include <audioclient.h>
#include <mmdeviceapi.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>

#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "uuid.lib")

namespace dongwen {

namespace {

// 400ms stereo ring buffer @ 48kHz — low latency for snappy seek & accurate clock while preventing underruns.
constexpr size_t kRingCapacitySamples = 48000u * 2u / 5u * 2u;  // 76,800 samples = 400ms stereo

template <typename T>
void safe_release(T** ptr) {
  if (ptr && *ptr) {
    (*ptr)->Release();
    *ptr = nullptr;
  }
}

void write_frame_to_mix_buffer(
    uint8_t* dst,
    int32_t out_channels,
    bool out_is_float,
    int32_t out_bits,
    float left,
    float right) {
  const float l = std::clamp(left, -1.0f, 1.0f);
  const float r = std::clamp(right, -1.0f, 1.0f);

  if (out_is_float && out_bits == 32) {
    float* f = reinterpret_cast<float*>(dst);
    for (int32_t c = 0; c < out_channels; ++c) {
      f[c] = (c == 0) ? l : (c == 1 ? r : 0.0f);
    }
  } else if (!out_is_float && out_bits == 16) {
    int16_t* s = reinterpret_cast<int16_t*>(dst);
    for (int32_t c = 0; c < out_channels; ++c) {
      const float v = (c == 0) ? l : (c == 1 ? r : 0.0f);
      s[c] = static_cast<int16_t>(std::lrint(v * 32767.0f));
    }
  } else if (!out_is_float && out_bits == 32) {
    int32_t* s = reinterpret_cast<int32_t*>(dst);
    for (int32_t c = 0; c < out_channels; ++c) {
      const float v = (c == 0) ? l : (c == 1 ? r : 0.0f);
      s[c] = static_cast<int32_t>(std::llround(static_cast<double>(v) * 2147483647.0));
    }
  } else {
    const size_t frame_bytes = static_cast<size_t>(out_channels) * (out_bits / 8);
    std::memset(dst, 0, frame_bytes);
  }
}

}  // namespace

WasapiAudioSink::~WasapiAudioSink() { stop(); }

bool WasapiAudioSink::start(int32_t sample_rate, int32_t channels) {
  stop();
  in_sample_rate_ = sample_rate > 0 ? sample_rate : 48000;
  in_channels_ = channels > 0 ? channels : 2;
  {
    std::lock_guard<std::mutex> lock(ring_mu_);
    ring_.assign(kRingCapacitySamples, 0);
    read_pos_ = 0;
    write_pos_ = 0;
    count_ = 0;
  }
  hw_padding_us_.store(0);
  stop_req_.store(false);
  flush_req_.store(false);
  paused_.store(false);
  running_.store(true);
  thread_ = std::thread(&WasapiAudioSink::render_thread_main, this);
  return true;
}

void WasapiAudioSink::stop() {
  stop_req_.store(true);
  ring_space_cv_.notify_all();
  if (thread_.joinable()) {
    thread_.join();
  }
  running_.store(false);
  hw_padding_us_.store(0);
}

void WasapiAudioSink::flush() {
  {
    std::lock_guard<std::mutex> lock(ring_mu_);
    read_pos_ = 0;
    write_pos_ = 0;
    count_ = 0;
    flush_req_.store(true);
  }
  hw_padding_us_.store(0);
  ring_space_cv_.notify_all();
}

void WasapiAudioSink::set_paused(bool paused) {
  paused_.store(paused);
  ring_space_cv_.notify_all();
}

int64_t WasapiAudioSink::buffered_duration_us() const {
  size_t queued_samples = 0;
  {
    std::lock_guard<std::mutex> lock(ring_mu_);
    queued_samples = count_;
  }
  const int64_t ch = std::max<int64_t>(1, in_channels_);
  const int64_t rate = std::max<int64_t>(8000, in_sample_rate_);
  const int64_t ring_frames = static_cast<int64_t>(queued_samples) / ch;
  const int64_t ring_us = (ring_frames * 1000000LL) / rate;
  return ring_us + hw_padding_us_.load();
}

void WasapiAudioSink::push_pcm(
    const int16_t* pcm_samples,
    int32_t frame_count,
    int32_t channels) {
  if (!running_.load() || !pcm_samples || frame_count <= 0 || channels <= 0) return;

  size_t offset_frames = 0;
  while (offset_frames < static_cast<size_t>(frame_count) && !stop_req_.load()) {
    std::unique_lock<std::mutex> lock(ring_mu_);
    ring_space_cv_.wait_for(lock, std::chrono::milliseconds(15), [this] {
      return stop_req_.load() || flush_req_.load() ||
             (ring_.size() - count_ >= static_cast<size_t>(in_channels_));
    });
    if (stop_req_.load()) return;

    const size_t free_frames = (ring_.size() - count_) / static_cast<size_t>(in_channels_);
    if (free_frames == 0) continue;

    const size_t to_write =
        std::min(free_frames, static_cast<size_t>(frame_count) - offset_frames);
    for (size_t i = 0; i < to_write; ++i) {
      const size_t src_idx = (offset_frames + i) * static_cast<size_t>(channels);
      const int16_t l = pcm_samples[src_idx];
      const int16_t r = (channels >= 2) ? pcm_samples[src_idx + 1] : l;
      ring_[write_pos_] = l;
      write_pos_ = (write_pos_ + 1) % ring_.size();
      if (in_channels_ >= 2) {
        ring_[write_pos_] = r;
        write_pos_ = (write_pos_ + 1) % ring_.size();
      }
    }
    count_ += to_write * static_cast<size_t>(in_channels_);
    offset_frames += to_write;
  }
}

void WasapiAudioSink::callback_adapter(
    const int16_t* pcm_samples,
    int32_t frame_count,
    int32_t channels,
    int32_t /*sample_rate*/,
    int64_t /*pts_us*/,
    void* user_data) {
  auto* self = static_cast<WasapiAudioSink*>(user_data);
  if (!self) return;
  self->push_pcm(pcm_samples, frame_count, channels);
}

void WasapiAudioSink::render_thread_main() {
  const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool com_init = SUCCEEDED(com_hr);

  IMMDeviceEnumerator* enumerator = nullptr;
  IMMDevice* device = nullptr;
  IAudioClient* audio_client = nullptr;
  IAudioRenderClient* render_client = nullptr;
  WAVEFORMATEX* mix_fmt = nullptr;
  HANDLE buffer_event = nullptr;

  auto cleanup = [&]() {
    if (audio_client) audio_client->Stop();
    if (buffer_event) CloseHandle(buffer_event);
    if (mix_fmt) CoTaskMemFree(mix_fmt);
    safe_release(&render_client);
    safe_release(&audio_client);
    safe_release(&device);
    safe_release(&enumerator);
    if (com_init) CoUninitialize();
    hw_padding_us_.store(0);
    running_.store(false);
    ring_space_cv_.notify_all();
  };

  if (FAILED(CoCreateInstance(
          __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
          __uuidof(IMMDeviceEnumerator), reinterpret_cast<void**>(&enumerator)))) {
    cleanup();
    return;
  }

  if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device))) {
    cleanup();
    return;
  }

  if (FAILED(device->Activate(
          __uuidof(IAudioClient), CLSCTX_ALL, nullptr,
          reinterpret_cast<void**>(&audio_client)))) {
    cleanup();
    return;
  }

  if (FAILED(audio_client->GetMixFormat(&mix_fmt)) || !mix_fmt) {
    cleanup();
    return;
  }

  bool out_is_float = (mix_fmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT);
  if (mix_fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
      mix_fmt->cbSize >= (sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX))) {
    const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(mix_fmt);
    out_is_float = IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT) != 0;
  }

  const int32_t out_ch = std::max<int32_t>(1, mix_fmt->nChannels);
  const int32_t out_rate = std::max<int32_t>(8000, static_cast<int32_t>(mix_fmt->nSamplesPerSec));
  const int32_t out_bits = mix_fmt->wBitsPerSample;
  const int32_t out_block_align = mix_fmt->nBlockAlign;

  // Prefer Event-Driven WASAPI (low latency, zero polling jitter); fall back to shared timer if driver rejects it.
  bool event_driven = false;
  REFERENCE_TIME default_period = 0;
  REFERENCE_TIME min_period = 0;
  audio_client->GetDevicePeriod(&default_period, &min_period);
  const REFERENCE_TIME hns_buffer = (default_period > 0) ? (default_period * 4) : 400000;  // ~40ms

  buffer_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (buffer_event &&
      SUCCEEDED(audio_client->Initialize(
          AUDCLNT_SHAREMODE_SHARED,
          AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
          hns_buffer, 0, mix_fmt, nullptr)) &&
      SUCCEEDED(audio_client->SetEventHandle(buffer_event))) {
    event_driven = true;
  } else {
    if (buffer_event) {
      CloseHandle(buffer_event);
      buffer_event = nullptr;
    }
    safe_release(&audio_client);
    if (FAILED(device->Activate(
            __uuidof(IAudioClient), CLSCTX_ALL, nullptr,
            reinterpret_cast<void**>(&audio_client))) ||
        FAILED(audio_client->Initialize(
            AUDCLNT_SHAREMODE_SHARED, 0, 800000, 0, mix_fmt, nullptr))) {
      cleanup();
      return;
    }
  }

  UINT32 buffer_frames = 0;
  if (FAILED(audio_client->GetBufferSize(&buffer_frames)) || buffer_frames == 0) {
    cleanup();
    return;
  }

  if (FAILED(audio_client->GetService(
          __uuidof(IAudioRenderClient), reinterpret_cast<void**>(&render_client)))) {
    cleanup();
    return;
  }

  if (FAILED(audio_client->Start())) {
    cleanup();
    return;
  }

  const double rate_ratio = static_cast<double>(in_sample_rate_) / static_cast<double>(out_rate);
  double src_pos = 0.0;
  float prev_l = 0.0f;
  float prev_r = 0.0f;
  float next_l = 0.0f;
  float next_r = 0.0f;

  auto pop_one_frame_locked = [&](float* out_l, float* out_r) -> bool {
    if (count_ < static_cast<size_t>(in_channels_)) {
      *out_l = 0.0f;
      *out_r = 0.0f;
      return false;
    }
    const int16_t il = ring_[read_pos_];
    read_pos_ = (read_pos_ + 1) % ring_.size();
    int16_t ir = il;
    if (in_channels_ >= 2) {
      ir = ring_[read_pos_];
      read_pos_ = (read_pos_ + 1) % ring_.size();
    }
    count_ -= static_cast<size_t>(in_channels_);
    *out_l = static_cast<float>(il) / 32768.0f;
    *out_r = static_cast<float>(ir) / 32768.0f;
    return true;
  };

  while (!stop_req_.load()) {
    if (event_driven) {
      WaitForSingleObject(buffer_event, 20);
    }
    if (stop_req_.load()) break;

    if (flush_req_.exchange(false)) {
      audio_client->Stop();
      audio_client->Reset();
      audio_client->Start();
      src_pos = 0.0;
      prev_l = prev_r = next_l = next_r = 0.0f;
      hw_padding_us_.store(0);
    }

    UINT32 padding = 0;
    if (FAILED(audio_client->GetCurrentPadding(&padding))) {
      if (!event_driven) std::this_thread::sleep_for(std::chrono::milliseconds(5));
      continue;
    }

    hw_padding_us_.store((static_cast<int64_t>(padding) * 1000000LL) / out_rate);

    const UINT32 avail = (padding < buffer_frames) ? (buffer_frames - padding) : 0;
    if (avail == 0) {
      if (!event_driven) std::this_thread::sleep_for(std::chrono::milliseconds(4));
      continue;
    }

    BYTE* data = nullptr;
    if (FAILED(render_client->GetBuffer(avail, &data)) || !data) {
      if (!event_driven) std::this_thread::sleep_for(std::chrono::milliseconds(4));
      continue;
    }

    if (paused_.load()) {
      std::memset(data, 0, static_cast<size_t>(avail) * static_cast<size_t>(out_block_align));
      render_client->ReleaseBuffer(avail, AUDCLNT_BUFFERFLAGS_SILENT);
      if (!event_driven) std::this_thread::sleep_for(std::chrono::milliseconds(10));
      continue;
    }

    bool consumed_any = false;
    {
      std::lock_guard<std::mutex> lock(ring_mu_);
      for (UINT32 f = 0; f < avail; ++f) {
        float l = 0.0f;
        float r = 0.0f;
        if (std::abs(rate_ratio - 1.0) < 1e-6) {
          if (pop_one_frame_locked(&l, &r)) consumed_any = true;
        } else {
          while (src_pos >= 1.0) {
            src_pos -= 1.0;
            prev_l = next_l;
            prev_r = next_r;
            if (pop_one_frame_locked(&next_l, &next_r)) consumed_any = true;
          }
          const float frac = static_cast<float>(src_pos);
          l = prev_l + (next_l - prev_l) * frac;
          r = prev_r + (next_r - prev_r) * frac;
          src_pos += rate_ratio;
        }

        write_frame_to_mix_buffer(
            data + static_cast<size_t>(f) * static_cast<size_t>(out_block_align),
            out_ch, out_is_float, out_bits, l, r);
      }
    }

    render_client->ReleaseBuffer(avail, 0);
    if (consumed_any) {
      ring_space_cv_.notify_one();
    }
    if (!event_driven) {
      std::this_thread::sleep_for(std::chrono::milliseconds(4));
    }
  }

  cleanup();
}

}  // namespace dongwen

#endif  // _WIN32
