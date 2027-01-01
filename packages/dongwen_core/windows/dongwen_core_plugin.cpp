#include "dongwen_core_plugin.h"

#include <flutter/standard_method_codec.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <variant>
#include <vector>

#ifdef DONGWEN_CORE_HAS_NATIVE
#include "dongwen_core.h"
#endif

namespace dongwen_core_plugin {

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

std::string GetStringArg(const EncodableMap& map, const char* key, const std::string& fallback = "") {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* s = std::get_if<std::string>(&it->second)) return *s;
  return fallback;
}

int64_t GetInt64Arg(const EncodableMap& map, const char* key, int64_t fallback = 0) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* v32 = std::get_if<int32_t>(&it->second)) return static_cast<int64_t>(*v32);
  if (const auto* v64 = std::get_if<int64_t>(&it->second)) return *v64;
  return fallback;
}

int32_t GetInt32Arg(const EncodableMap& map, const char* key, int32_t fallback = 0) {
  return static_cast<int32_t>(GetInt64Arg(map, key, fallback));
}

double GetDoubleArg(const EncodableMap& map, const char* key, double fallback = 0.0) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* d = std::get_if<double>(&it->second)) return *d;
  if (const auto* v32 = std::get_if<int32_t>(&it->second)) return static_cast<double>(*v32);
  if (const auto* v64 = std::get_if<int64_t>(&it->second)) return static_cast<double>(*v64);
  return fallback;
}

bool GetBoolArg(const EncodableMap& map, const char* key, bool fallback = false) {
  auto it = map.find(EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* b = std::get_if<bool>(&it->second)) return *b;
  return fallback;
}

const EncodableMap* AsMap(const EncodableValue* val) {
  if (!val) return nullptr;
  return std::get_if<EncodableMap>(val);
}

#ifdef DONGWEN_CORE_HAS_NATIVE

struct FrameData {
  std::vector<uint8_t> pixels;
  int32_t width = 0;
  int32_t height = 0;
};

struct PlayerSession {
  dw_player_t* handle = nullptr;
  flutter::TextureRegistrar* registrar = nullptr;
  int64_t texture_id = -1;
  std::unique_ptr<flutter::TextureVariant> texture;
  FlutterDesktopPixelBuffer pixel_buffer{};

  std::mutex frame_mu;
  std::shared_ptr<FrameData> latest_frame;

  std::atomic<bool> stop_pump{false};
  std::thread pump_thread;

  PlayerSession(dw_player_t* h, flutter::TextureRegistrar* reg) : handle(h), registrar(reg) {
    texture = std::make_unique<flutter::TextureVariant>(
        flutter::PixelBufferTexture([this](size_t, size_t) -> const FlutterDesktopPixelBuffer* {
          std::lock_guard<std::mutex> lock(frame_mu);
          if (!latest_frame || latest_frame->pixels.empty() ||
              latest_frame->width <= 0 || latest_frame->height <= 0) {
            return nullptr;
          }
          auto* holder = new std::shared_ptr<FrameData>(latest_frame);
          pixel_buffer.buffer = (*holder)->pixels.data();
          pixel_buffer.width = static_cast<size_t>((*holder)->width);
          pixel_buffer.height = static_cast<size_t>((*holder)->height);
          pixel_buffer.release_context = holder;
          pixel_buffer.release_callback = [](void* ctx) {
            delete static_cast<std::shared_ptr<FrameData>*>(ctx);
          };
          return &pixel_buffer;
        }));
    texture_id = registrar->RegisterTexture(texture.get());
    pump_thread = std::thread(&PlayerSession::PumpLoop, this);
  }

  ~PlayerSession() {
    stop_pump.store(true);
    if (pump_thread.joinable()) pump_thread.join();
    if (registrar && texture_id >= 0) {
      registrar->UnregisterTexture(texture_id);
      texture_id = -1;
    }
    if (handle) {
      dw_player_close(handle);
      dw_player_destroy(handle);
      handle = nullptr;
    }
  }

  void PumpLoop() {
    uint64_t last_seq = 0;
    std::vector<uint8_t> scratch;
    while (!stop_pump.load()) {
      dw_frame_view_t meta{};
      const int32_t probe = dw_player_copy_video_frame(handle, nullptr, 0, &meta);
      if (probe == -1 && meta.frame_seq > last_seq && meta.width > 0 && meta.height > 0) {
        const size_t bytes = static_cast<size_t>(meta.stride) * static_cast<size_t>(meta.height);
        scratch.resize(bytes);
        dw_frame_view_t copied{};
        if (dw_player_copy_video_frame(handle, scratch.data(), static_cast<int32_t>(bytes), &copied) == 1) {
          auto frame = std::make_shared<FrameData>();
          frame->width = copied.width;
          frame->height = copied.height;
          frame->pixels = scratch;
          {
            std::lock_guard<std::mutex> lock(frame_mu);
            latest_frame = std::move(frame);
          }
          last_seq = copied.frame_seq;
          if (registrar && texture_id >= 0) {
            registrar->MarkTextureFrameAvailable(texture_id);
          }
          continue;
        }
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(8));
    }
  }
};

#endif  // DONGWEN_CORE_HAS_NATIVE

}  // namespace

class DongwenCorePlugin::Impl {
 public:
  explicit Impl(flutter::TextureRegistrar* registrar) : registrar_(registrar) {}

  ~Impl() {
#ifdef DONGWEN_CORE_HAS_NATIVE
    std::lock_guard<std::mutex> lock(mu_);
    sessions_.clear();
#endif
  }

  void Handle(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    const std::string& method = call.method_name();

    if (method == "isAvailable") {
#ifdef DONGWEN_CORE_HAS_NATIVE
      result->Success(EncodableValue(true));
#else
      result->Success(EncodableValue(false));
#endif
      return;
    }

#ifndef DONGWEN_CORE_HAS_NATIVE
    result->Error("unavailable", "dongwen_core native library was not linked in this build");
    return;
#else
    const EncodableMap* args = AsMap(call.arguments());

    if (method == "create") {
      dw_config_t cfg{};
      dw_config_init_default(&cfg);
      if (args) {
        cfg.hw_mode = GetInt32Arg(*args, "hwMode", DW_HW_AUTO);
        cfg.buffer_budget_mb = GetInt32Arg(*args, "bufferBudgetMb", 64);
        cfg.max_output_width = GetInt32Arg(*args, "maxOutputWidth", 1920);
        cfg.max_output_height = GetInt32Arg(*args, "maxOutputHeight", 1080);
      }
      dw_player_t* handle = dw_player_create(&cfg);
      if (!handle) {
        result->Error("create_failed", "Failed to create Dongwen Core instance");
        return;
      }
      dw_player_enable_native_audio(handle, 1);

      auto session = std::make_unique<PlayerSession>(handle, registrar_);
      const int64_t tex_id = session->texture_id;
      int64_t id = 0;
      {
        std::lock_guard<std::mutex> lock(mu_);
        id = next_id_++;
        sessions_[id] = std::move(session);
      }

      char hw_buf[256]{};
      dw_core_probe_hw_backends(hw_buf, static_cast<int32_t>(sizeof(hw_buf)));

      EncodableMap out;
      out[EncodableValue("playerId")] = EncodableValue(id);
      out[EncodableValue("textureId")] = EncodableValue(tex_id);
      out[EncodableValue("version")] = EncodableValue(std::string(dw_core_version_string()));
      out[EncodableValue("hwBackends")] = EncodableValue(std::string(hw_buf));
      result->Success(EncodableValue(out));
      return;
    }

    if (!args) {
      result->Error("invalid_args", "Arguments map required");
      return;
    }
    const int64_t player_id = GetInt64Arg(*args, "playerId", -1);
    PlayerSession* session = nullptr;
    {
      std::lock_guard<std::mutex> lock(mu_);
      auto it = sessions_.find(player_id);
      if (it != sessions_.end()) session = it->second.get();
    }

    if (method == "dispose") {
      std::lock_guard<std::mutex> lock(mu_);
      sessions_.erase(player_id);
      result->Success(EncodableValue(true));
      return;
    }

    if (!session || !session->handle) {
      result->Error("not_found", "Dongwen Core player session not found");
      return;
    }

    if (method == "open") {
      const std::string uri = GetStringArg(*args, "uri");
      const std::string headers = GetStringArg(*args, "headers");
      const int64_t start_us = GetInt64Arg(*args, "startAtUs", 0);
      const bool auto_play = GetBoolArg(*args, "autoPlay", true);
      const int32_t rc = dw_player_open(
          session->handle,
          uri.c_str(),
          headers.empty() ? nullptr : headers.c_str(),
          start_us,
          auto_play ? 1 : 0);
      result->Success(EncodableValue(rc));
      return;
    }

    if (method == "close") {
      dw_player_close(session->handle);
      result->Success(EncodableValue(true));
      return;
    }
    if (method == "play") {
      result->Success(EncodableValue(dw_player_play(session->handle)));
      return;
    }
    if (method == "pause") {
      result->Success(EncodableValue(dw_player_pause(session->handle)));
      return;
    }
    if (method == "seek") {
      result->Success(EncodableValue(dw_player_seek(session->handle, GetInt64Arg(*args, "positionUs", 0))));
      return;
    }
    if (method == "setRate") {
      result->Success(EncodableValue(dw_player_set_rate(session->handle, GetDoubleArg(*args, "rate", 1.0))));
      return;
    }
    if (method == "setVolume") {
      result->Success(EncodableValue(dw_player_set_volume(session->handle, GetDoubleArg(*args, "volume", 100.0))));
      return;
    }
    if (method == "setHwMode") {
      result->Success(EncodableValue(dw_player_set_hw_mode(session->handle, GetInt32Arg(*args, "hwMode", 0))));
      return;
    }
    if (method == "setSubtitleDelay") {
      result->Success(EncodableValue(dw_player_set_subtitle_delay(session->handle, GetDoubleArg(*args, "delaySec", 0.0))));
      return;
    }
    if (method == "selectTrack") {
      result->Success(EncodableValue(dw_player_select_track(
          session->handle,
          GetInt32Arg(*args, "trackType", DW_TRACK_SUBTITLE),
          GetInt32Arg(*args, "streamIndex", -1))));
      return;
    }

    if (method == "pollSnapshot") {
      EncodableMap snap;
      snap[EncodableValue("state")] = EncodableValue(dw_player_get_state(session->handle));
      snap[EncodableValue("positionUs")] = EncodableValue(dw_player_get_position_us(session->handle));
      snap[EncodableValue("durationUs")] = EncodableValue(dw_player_get_duration_us(session->handle));
      snap[EncodableValue("bufferedUs")] = EncodableValue(dw_player_get_buffered_us(session->handle));

      char sub_buf[1024]{};
      const int32_t sub_len = dw_player_get_active_subtitle(
          session->handle, sub_buf, static_cast<int32_t>(sizeof(sub_buf)));
      snap[EncodableValue("activeSubtitle")] = EncodableValue(sub_len > 0 ? std::string(sub_buf) : std::string());

      dw_video_info_t vi{};
      if (dw_player_get_video_info(session->handle, &vi) == 0) {
        EncodableMap vi_map;
        vi_map[EncodableValue("width")] = EncodableValue(vi.width);
        vi_map[EncodableValue("height")] = EncodableValue(vi.height);
        vi_map[EncodableValue("frameRate")] = EncodableValue(vi.frame_rate);
        vi_map[EncodableValue("bitDepth")] = EncodableValue(vi.bit_depth);
        vi_map[EncodableValue("hdrFormat")] = EncodableValue(vi.hdr_format);
        vi_map[EncodableValue("isSoftwareDecode")] = EncodableValue(vi.is_software_decode != 0);
        vi_map[EncodableValue("colorInfo")] = EncodableValue(std::string(vi.color_info));
        vi_map[EncodableValue("decoderLabel")] = EncodableValue(std::string(vi.decoder_label));
        vi_map[EncodableValue("pipelineLabel")] = EncodableValue(std::string(vi.pipeline_label));
        snap[EncodableValue("videoInfo")] = EncodableValue(vi_map);
      }

      EncodableList events_list;
      dw_event_t ev{};
      while (dw_player_poll_event(session->handle, &ev) == 1) {
        EncodableMap em;
        em[EncodableValue("type")] = EncodableValue(ev.type);
        em[EncodableValue("code")] = EncodableValue(ev.code);
        em[EncodableValue("timestampUs")] = EncodableValue(ev.timestamp_us);
        em[EncodableValue("message")] = EncodableValue(std::string(ev.message));
        events_list.emplace_back(em);
      }
      snap[EncodableValue("events")] = EncodableValue(events_list);

      const bool include_tracks = GetBoolArg(*args, "includeTracks", false);
      if (include_tracks) {
        EncodableList tracks_list;
        const int32_t count = dw_player_get_track_count(session->handle);
        for (int32_t i = 0; i < count; ++i) {
          dw_track_info_t ti{};
          if (dw_player_get_track_info(session->handle, i, &ti) != 0) continue;
          EncodableMap tm;
          tm[EncodableValue("streamIndex")] = EncodableValue(ti.stream_index);
          tm[EncodableValue("type")] = EncodableValue(ti.type);
          tm[EncodableValue("title")] = EncodableValue(std::string(ti.title));
          tm[EncodableValue("language")] = EncodableValue(std::string(ti.language));
          tm[EncodableValue("codec")] = EncodableValue(std::string(ti.codec));
          tm[EncodableValue("channels")] = EncodableValue(ti.channels);
          tm[EncodableValue("sampleRate")] = EncodableValue(ti.sample_rate);
          tm[EncodableValue("width")] = EncodableValue(ti.width);
          tm[EncodableValue("height")] = EncodableValue(ti.height);
          tm[EncodableValue("bitDepth")] = EncodableValue(ti.bit_depth);
          tm[EncodableValue("isDefault")] = EncodableValue(ti.is_default != 0);
          tm[EncodableValue("isBitmap")] = EncodableValue(ti.is_bitmap != 0);
          tracks_list.emplace_back(tm);
        }
        snap[EncodableValue("tracks")] = EncodableValue(tracks_list);
      }

      result->Success(EncodableValue(snap));
      return;
    }

    if (method == "captureLowResRgba") {
      const int32_t w = GetInt32Arg(*args, "width", 256);
      const int32_t h = GetInt32Arg(*args, "height", 144);
      const int64_t bytes = static_cast<int64_t>(w) * static_cast<int64_t>(h) * 4;
      if (w <= 0 || h <= 0 || bytes <= 0) {
        result->Success(EncodableValue());
        return;
      }
      std::vector<uint8_t> rgba(static_cast<size_t>(bytes));
      const int32_t rc = dw_player_capture_low_res_rgba(
          session->handle, w, h, rgba.data(), static_cast<int32_t>(bytes));
      if (rc == 1) {
        result->Success(EncodableValue(rgba));
      } else {
        result->Success(EncodableValue());
      }
      return;
    }

    result->NotImplemented();
#endif  // DONGWEN_CORE_HAS_NATIVE
  }

 private:
  flutter::TextureRegistrar* registrar_ = nullptr;
#ifdef DONGWEN_CORE_HAS_NATIVE
  std::mutex mu_;
  int64_t next_id_ = 1;
  std::map<int64_t, std::unique_ptr<PlayerSession>> sessions_;
#endif
};

void DongwenCorePlugin::RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      registrar->messenger(),
      "dongwen_core/player",
      &flutter::StandardMethodCodec::GetInstance());

  auto plugin = std::make_unique<DongwenCorePlugin>(registrar->texture_registrar());
  channel->SetMethodCallHandler(
      [plugin_pointer = plugin.get()](const auto& call, auto result) {
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });
  registrar->AddPlugin(std::move(plugin));
}

DongwenCorePlugin::DongwenCorePlugin(flutter::TextureRegistrar* texture_registrar)
    : impl_(std::make_unique<Impl>(texture_registrar)) {}

DongwenCorePlugin::~DongwenCorePlugin() = default;

void DongwenCorePlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  impl_->Handle(method_call, std::move(result));
}

}  // namespace dongwen_core_plugin
