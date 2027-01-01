#include "dongwen_core_plugin.h"

#include <flutter/standard_method_codec.h>

#include <atomic>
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

struct CpuFrameHolder {
  std::vector<uint8_t> pixels;
  int32_t width = 0;
  int32_t height = 0;
};

struct PlayerSession {
  dw_player_t* handle = nullptr;
  flutter::TextureRegistrar* registrar = nullptr;
  int64_t texture_id = -1;
  bool gpu_zero_copy = false;
  std::atomic<bool> closing{false};

  std::unique_ptr<flutter::TextureVariant> texture;
  FlutterDesktopGpuSurfaceDescriptor gpu_desc{};
  FlutterDesktopPixelBuffer cpu_pixel_buffer{};

  PlayerSession(dw_player_t* h, flutter::TextureRegistrar* reg, bool use_gpu)
      : handle(h), registrar(reg), gpu_zero_copy(use_gpu) {
    if (gpu_zero_copy) {
      texture = std::make_unique<flutter::TextureVariant>(
          flutter::GpuSurfaceTexture(
              kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
              [this](size_t, size_t) -> const FlutterDesktopGpuSurfaceDescriptor* {
                if (closing.load() || !handle) return nullptr;
                dw_gpu_surface_info_t info{};
                if (dw_player_get_gpu_surface(handle, &info) != 1 ||
                    !info.shared_handle || info.width <= 0 || info.height <= 0) {
                  return nullptr;
                }
                gpu_desc.struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
                gpu_desc.handle = info.shared_handle;
                gpu_desc.width = static_cast<size_t>(info.width);
                gpu_desc.height = static_cast<size_t>(info.height);
                gpu_desc.visible_width = static_cast<size_t>(info.width);
                gpu_desc.visible_height = static_cast<size_t>(info.height);
                gpu_desc.format = kFlutterDesktopPixelFormatBGRA8888;
                gpu_desc.release_callback = nullptr;
                gpu_desc.release_context = nullptr;
                return &gpu_desc;
              }));
    } else {
      // Headless / no-GPU fallback: on-demand copy inside Flutter's raster callback (zero polling thread).
      texture = std::make_unique<flutter::TextureVariant>(
          flutter::PixelBufferTexture(
              [this](size_t, size_t) -> const FlutterDesktopPixelBuffer* {
                if (closing.load() || !handle) return nullptr;
                dw_frame_view_t meta{};
                const int32_t probe = dw_player_copy_video_frame(handle, nullptr, 0, &meta);
                if (probe != -1 || meta.width <= 0 || meta.height <= 0) return nullptr;
                const size_t bytes =
                    static_cast<size_t>(meta.stride) * static_cast<size_t>(meta.height);
                auto* holder = new CpuFrameHolder();
                holder->pixels.resize(bytes);
                dw_frame_view_t copied{};
                if (dw_player_copy_video_frame(
                        handle, holder->pixels.data(), static_cast<int32_t>(bytes), &copied) != 1) {
                  delete holder;
                  return nullptr;
                }
                holder->width = copied.width;
                holder->height = copied.height;
                cpu_pixel_buffer.buffer = holder->pixels.data();
                cpu_pixel_buffer.width = static_cast<size_t>(holder->width);
                cpu_pixel_buffer.height = static_cast<size_t>(holder->height);
                cpu_pixel_buffer.release_context = holder;
                cpu_pixel_buffer.release_callback = [](void* ctx) {
                  delete static_cast<CpuFrameHolder*>(ctx);
                };
                return &cpu_pixel_buffer;
              }));
    }

    texture_id = registrar->RegisterTexture(texture.get());
    dw_player_set_frame_ready_callback(handle, &PlayerSession::OnFrameReady, this);
  }

  ~PlayerSession() {
    closing.store(true);
    if (handle) {
      dw_player_set_frame_ready_callback(handle, nullptr, nullptr);
      dw_player_close(handle);
      dw_player_destroy(handle);
      handle = nullptr;
    }
  }

  static void OnFrameReady(
      int32_t /*width*/,
      int32_t /*height*/,
      int64_t /*pts_us*/,
      uint64_t /*frame_seq*/,
      void* user_data) {
    auto* self = static_cast<PlayerSession*>(user_data);
    if (!self || self->closing.load()) return;
    if (self->registrar && self->texture_id >= 0) {
      self->registrar->MarkTextureFrameAvailable(self->texture_id);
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
    std::map<int64_t, std::shared_ptr<PlayerSession>> to_close;
    {
      std::lock_guard<std::mutex> lock(mu_);
      to_close.swap(sessions_);
    }
    for (auto& kv : to_close) {
      auto& s = kv.second;
      if (!s) continue;
      s->closing.store(true);
      if (s->handle) dw_player_set_frame_ready_callback(s->handle, nullptr, nullptr);
      if (registrar_ && s->texture_id >= 0) {
        registrar_->UnregisterTexture(s->texture_id);
        s->texture_id = -1;
      }
    }
    to_close.clear();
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
        // 0 = native resolution (full 4K/2K/1080p on GPU zero-copy).
        cfg.max_output_width = GetInt32Arg(*args, "maxOutputWidth", 0);
        cfg.max_output_height = GetInt32Arg(*args, "maxOutputHeight", 0);
      }
      dw_player_t* handle = dw_player_create(&cfg);
      if (!handle) {
        result->Error("create_failed", "Failed to create Dongwen Core instance");
        return;
      }
      dw_player_enable_native_audio(handle, 1);
      const bool gpu_ok = (dw_player_enable_gpu_surface(handle, 1) == 0);

      auto session = std::make_shared<PlayerSession>(handle, registrar_, gpu_ok);
      const int64_t tex_id = session->texture_id;
      int64_t id = 0;
      {
        std::lock_guard<std::mutex> lock(mu_);
        id = next_id_++;
        sessions_[id] = session;
      }

      char hw_buf[256]{};
      dw_core_probe_hw_backends(hw_buf, static_cast<int32_t>(sizeof(hw_buf)));

      EncodableMap out;
      out[EncodableValue("playerId")] = EncodableValue(id);
      out[EncodableValue("textureId")] = EncodableValue(tex_id);
      out[EncodableValue("gpuZeroCopy")] = EncodableValue(gpu_ok);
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

    if (method == "dispose") {
      std::shared_ptr<PlayerSession> session;
      {
        std::lock_guard<std::mutex> lock(mu_);
        auto it = sessions_.find(player_id);
        if (it != sessions_.end()) {
          session = std::move(it->second);
          sessions_.erase(it);
        }
      }
      if (session) {
        session->closing.store(true);
        if (session->handle) {
          dw_player_set_frame_ready_callback(session->handle, nullptr, nullptr);
        }
        const int64_t tex_id = session->texture_id;
        session->texture_id = -1;
        if (registrar_ && tex_id >= 0) {
          // Wait for raster thread to finish using the texture, then teardown threads off the UI thread.
          registrar_->UnregisterTexture(tex_id, [session]() mutable {
            std::thread([s = std::move(session)]() mutable { s.reset(); }).detach();
          });
        } else {
          std::thread([s = std::move(session)]() mutable { s.reset(); }).detach();
        }
      }
      result->Success(EncodableValue(true));
      return;
    }

    std::shared_ptr<PlayerSession> session;
    {
      std::lock_guard<std::mutex> lock(mu_);
      auto it = sessions_.find(player_id);
      if (it != sessions_.end()) session = it->second;
    }
    if (!session || !session->handle || session->closing.load()) {
      result->Error("not_found", "Dongwen Core player session not found");
      return;
    }

    if (method == "open") {
      const std::string uri = GetStringArg(*args, "uri");
      const std::string headers = GetStringArg(*args, "headers");
      const int64_t start_us = GetInt64Arg(*args, "startAtUs", 0);
      const bool auto_play = GetBoolArg(*args, "autoPlay", true);
      // Fully non-blocking async open — zero UI thread freeze!
      const int32_t rc = dw_player_open_async(
          session->handle,
          uri.c_str(),
          headers.empty() ? nullptr : headers.c_str(),
          start_us,
          auto_play ? 1 : 0);
      result->Success(EncodableValue(rc));
      return;
    }

    if (method == "close") {
      std::thread([s = session]() {
        if (s->handle) dw_player_close(s->handle);
      }).detach();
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
      snap[EncodableValue("activeSubtitle")] =
          EncodableValue(sub_len > 0 ? std::string(sub_buf) : std::string());

      bool video_info_changed = GetBoolArg(*args, "includeVideoInfo", false);
      bool include_tracks = GetBoolArg(*args, "includeTracks", false);

      EncodableList events_list;
      dw_event_t ev{};
      while (dw_player_poll_event(session->handle, &ev) == 1) {
        if (ev.type == DW_EVENT_VIDEO_INFO_CHANGED || ev.type == DW_EVENT_OPENED) {
          video_info_changed = true;
        }
        if (ev.type == DW_EVENT_TRACKS_CHANGED || ev.type == DW_EVENT_OPENED) {
          include_tracks = true;
        }
        EncodableMap em;
        em[EncodableValue("type")] = EncodableValue(ev.type);
        em[EncodableValue("code")] = EncodableValue(ev.code);
        em[EncodableValue("timestampUs")] = EncodableValue(ev.timestamp_us);
        em[EncodableValue("message")] = EncodableValue(std::string(ev.message));
        events_list.emplace_back(em);
      }
      snap[EncodableValue("events")] = EncodableValue(events_list);

      if (video_info_changed) {
        dw_video_info_t vi{};
        if (dw_player_get_video_info(session->handle, &vi) == 0 && vi.width > 0 && vi.height > 0) {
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
      }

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
  std::map<int64_t, std::shared_ptr<PlayerSession>> sessions_;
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
