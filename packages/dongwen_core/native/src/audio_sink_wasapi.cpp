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

constexpr size_t kRingCapacitySamples = 48000u * 2u * 2u;  // 2s stereo @ 48kHz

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
  stop_req_.store(false);
  flush_req_.store(false);
  paused_.store(false);
  running_.store(true);
  thread_ = std::thread(&WasapiAudioSink::render_thread_main, this);
  return true;
}

void WasapiAudioSink::stop() {
  stop_req_.store(true);
  if (thread_.joinable()) {
    thread_.join();
  }
  running_.store(false);
}

void WasapiAudioSink::flush() {
  std::lock_guard<std::mutex> lock(ring_mu_);
  read_pos_ = 0;
  write_pos_ = 0;
  count_ = 0;
  flush_req_.store(true);
}

void WasapiAudioSink::set_paused(bool paused) { paused_.store(paused); }

void WasapiAudioSink::push_pcm(
    const int16_t* pcm_samples,
    int32_t frame_count,
    int32_t channels) {
  if (!running_.load() || !pcm_samples || frame_count <= 0 || channels <= 0) return;
  const size_t needed = static_cast<size_t>(frame_count) * static_cast<size_t>(in_channels_);

  // Back-pressure lightly so the decode thread doesn't race far ahead of WASAPI playback.
  while (!stop_req_.load()) {
    {
      std::lock_guard<std::mutex> lock(ring_mu_);
      if (ring_.size() - count_ >= needed) {
        for (int32_t i = 0; i < frame_count; ++i) {
          const int16_t l = pcm_samples[static_cast<size_t>(i) * channels];
          const int16_t r = (channels >= 2) ? pcm_samples[static_cast<size_t>(i) * channels + 1] : l;
          ring_[write_pos_] = l;
          write_pos_ = (write_pos_ + 1) % ring_.size();
          if (in_channels_ >= 2) {
            ring_[write_pos_] = r;
            write_pos_ = (write_pos_ + 1) % ring_.size();
          }
        }
        count_ += needed;
        return;
      }
    }
    if (paused_.load()) {
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
    } else {
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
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

  auto cleanup = [&]() {
    if (audio_client) audio_client->Stop();
    if (mix_fmt) CoTaskMemFree(mix_fmt);
    safe_release(&render_client);
    safe_release(&audio_client);
    safe_release(&device);
    safe_release(&enumerator);
    if (com_init) CoUninitialize();
    running_.store(false);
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

  // 100ms shared-mode buffer.
  const REFERENCE_TIME hns_buffer = 1000000;
  if (FAILED(audio_client->Initialize(
          AUDCLNT_SHAREMODE_SHARED, 0, hns_buffer, 0, mix_fmt, nullptr))) {
    cleanup();
    return;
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
  double src_accum = 0.0;
  int16_t last_l = 0;
  int16_t last_r = 0;

  while (!stop_req_.load()) {
    if (flush_req_.exchange(false)) {
      audio_client->Stop();
      audio_client->Reset();
      audio_client->Start();
      src_accum = 0.0;
      last_l = 0;
      last_r = 0;
    }

    UINT32 padding = 0;
    if (FAILED(audio_client->GetCurrentPadding(&padding))) {
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
      continue;
    }

    const UINT32 avail = (padding < buffer_frames) ? (buffer_frames - padding) : 0;
    if (avail == 0) {
      std::this_thread::sleep_for(std::chrono::milliseconds(4));
      continue;
    }

    BYTE* data = nullptr;
    if (FAILED(render_client->GetBuffer(avail, &data)) || !data) {
      std::this_thread::sleep_for(std::chrono::milliseconds(4));
      continue;
    }

    const bool paused = paused_.load();
    if (paused) {
      std::memset(data, 0, static_cast<size_t>(avail) * static_cast<size_t>(out_block_align));
      render_client->ReleaseBuffer(avail, AUDCLNT_BUFFERFLAGS_SILENT);
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
      continue;
    }

    {
      std::lock_guard<std::mutex> lock(ring_mu_);
      for (UINT32 f = 0; f < avail; ++f) {
        if (rate_ratio == 1.0) {
          if (count_ >= static_cast<size_t>(in_channels_)) {
            last_l = ring_[read_pos_];
            read_pos_ = (read_pos_ + 1) % ring_.size();
            if (in_channels_ >= 2) {
              last_r = ring_[read_pos_];
              read_pos_ = (read_pos_ + 1) % ring_.size();
            } else {
              last_r = last_l;
            }
            count_ -= static_cast<size_t>(in_channels_);
          } else {
            last_l = 0;
            last_r = 0;
          }
        } else {
          while (src_accum >= 1.0) {
            src_accum -= 1.0;
            if (count_ >= static_cast<size_t>(in_channels_)) {
              last_l = ring_[read_pos_];
              read_pos_ = (read_pos_ + 1) % ring_.size();
              if (in_channels_ >= 2) {
                last_r = ring_[read_pos_];
                read_pos_ = (read_pos_ + 1) % ring_.size();
              } else {
                last_r = last_l;
              }
              count_ -= static_cast<size_t>(in_channels_);
            } else {
              last_l = 0;
              last_r = 0;
            }
          }
          src_accum += rate_ratio;
        }

        write_frame_to_mix_buffer(
            data + static_cast<size_t>(f) * static_cast<size_t>(out_block_align),
            out_ch, out_is_float, out_bits,
            static_cast<float>(last_l) / 32768.0f,
            static_cast<float>(last_r) / 32768.0f);
      }
    }

    render_client->ReleaseBuffer(avail, 0);
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }

  cleanup();
}

}  // namespace dongwen

#endif  // _WIN32
