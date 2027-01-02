#include "dongwen_core_plugin.h"

#include <dwmapi.h>
#include <flutter/flutter_view.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <utility>
#include <variant>
#include <vector>

#ifdef DONGWEN_CORE_HAS_NATIVE
#include "dongwen_core.h"
#endif

#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "gdi32.lib")
#pragma comment(lib, "user32.lib")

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

constexpr const wchar_t kHdrHostClassName[] = L"DongwenCoreHdrHostWindow";

LRESULT CALLBACK HdrHostWndProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) noexcept {
  switch (msg) {
    case WM_NCHITTEST:
      return HTTRANSPARENT;
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_ERASEBKGND: {
      RECT rc{};
      if (GetClientRect(hwnd, &rc)) {
        FillRect(
            reinterpret_cast<HDC>(wparam),
            &rc,
            static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH)));
      }
      return 1;
    }
    case WM_PAINT: {
      PAINTSTRUCT ps{};
      HDC hdc = BeginPaint(hwnd, &ps);
      if (hdc) {
        FillRect(hdc, &ps.rcPaint, static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH)));
      }
      EndPaint(hwnd, &ps);
      return 0;
    }
    default:
      return DefWindowProcW(hwnd, msg, wparam, lparam);
  }
}

void EnsureHdrHostClassRegistered() {
  static std::once_flag once;
  std::call_once(once, []() {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = &HdrHostWndProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    wc.lpszClassName = kHdrHostClassName;
    RegisterClassExW(&wc);
  });
}

void SetDwmPerPixelSeeThrough(HWND top_hwnd, bool enable) {
  if (!top_hwnd || !IsWindow(top_hwnd)) return;
  if (enable) {
    HRGN empty_rgn = CreateRectRgn(0, 0, -1, -1);
    DWM_BLURBEHIND bb{};
    bb.dwFlags = DWM_BB_ENABLE | DWM_BB_BLURREGION;
    bb.fEnable = TRUE;
    bb.hRgnBlur = empty_rgn;
    DwmEnableBlurBehindWindow(top_hwnd, &bb);
    if (empty_rgn) DeleteObject(empty_rgn);
  } else {
    DWM_BLURBEHIND bb{};
    bb.dwFlags = DWM_BB_ENABLE;
    bb.fEnable = FALSE;
    DwmEnableBlurBehindWindow(top_hwnd, &bb);
  }
}

HWND CreateHdrHostPopup(HWND top_hwnd, int32_t* out_w, int32_t* out_h) {
  if (!top_hwnd || !IsWindow(top_hwnd)) return nullptr;
  EnsureHdrHostClassRegistered();

  RECT rc{};
  GetClientRect(top_hwnd, &rc);
  POINT pt{0, 0};
  ClientToScreen(top_hwnd, &pt);
  const int32_t w = std::max<int32_t>(16, rc.right - rc.left);
  const int32_t h = std::max<int32_t>(16, rc.bottom - rc.top);

  // Unowned WS_POPUP so SetWindowPos(..., top_hwnd, ...) places it directly BEHIND Flutter's HWND!
  HWND host = CreateWindowExW(
      WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
      kHdrHostClassName,
      L"Dongwen HDR Surface",
      WS_POPUP,
      pt.x,
      pt.y,
      w,
      h,
      nullptr,
      nullptr,
      GetModuleHandleW(nullptr),
      nullptr);
  if (!host) return nullptr;

  if (!IsIconic(top_hwnd) && IsWindowVisible(top_hwnd)) {
    SetWindowPos(
        host,
        top_hwnd,
        pt.x,
        pt.y,
        w,
        h,
        SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_SHOWWINDOW);
  }
  if (out_w) *out_w = w;
  if (out_h) *out_h = h;
  return host;
}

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
  bool swapchain_passthrough = false;
  bool see_through_active = false;
  HWND top_hwnd = nullptr;
  HWND host_hwnd = nullptr;
  int32_t fit_mode = DW_FIT_CONTAIN;
  std::atomic<bool> closing{false};

  std::unique_ptr<flutter::TextureVariant> texture;
  FlutterDesktopGpuSurfaceDescriptor gpu_desc{};
  FlutterDesktopPixelBuffer cpu_pixel_buffer{};

  PlayerSession(
      dw_player_t* h,
      flutter::TextureRegistrar* reg,
      bool use_gpu,
      HWND owner_top_hwnd)
      : handle(h), registrar(reg), gpu_zero_copy(use_gpu), top_hwnd(owner_top_hwnd) {
    if (gpu_zero_copy && top_hwnd && IsWindow(top_hwnd)) {
      int32_t init_w = 0;
      int32_t init_h = 0;
      host_hwnd = CreateHdrHostPopup(top_hwnd, &init_w, &init_h);
      if (host_hwnd) {
        if (dw_player_set_presentation_hwnd(handle, host_hwnd, top_hwnd) == 0) {
          dw_player_set_viewport(handle, init_w, init_h, fit_mode);
          // Do NOT enable DWM see-through before the first video frame is decoded & presented!
          // Keeping top_hwnd opaque black during buffering prevents Windows desktop bleed-through.
          swapchain_passthrough = true;
        } else {
          DestroyWindow(host_hwnd);
          host_hwnd = nullptr;
        }
      }
    }

    if (!swapchain_passthrough) {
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

      if (registrar && texture) {
        texture_id = registrar->RegisterTexture(texture.get());
      }
      dw_player_set_frame_ready_callback(handle, &PlayerSession::OnFrameReady, this);
    }
  }

  void SyncHostWindow() {
    if (closing.load() || !swapchain_passthrough || !host_hwnd || !IsWindow(host_hwnd) ||
        !top_hwnd || !IsWindow(top_hwnd)) {
      return;
    }
    if (IsIconic(top_hwnd) || !IsWindowVisible(top_hwnd)) {
      ShowWindow(host_hwnd, SW_HIDE);
      return;
    }
    RECT rc{};
    if (!GetClientRect(top_hwnd, &rc)) return;
    POINT pt{0, 0};
    ClientToScreen(top_hwnd, &pt);
    const int32_t w = std::max<int32_t>(16, rc.right - rc.left);
    const int32_t h = std::max<int32_t>(16, rc.bottom - rc.top);

    SetWindowPos(
        host_hwnd,
        top_hwnd,
        pt.x,
        pt.y,
        w,
        h,
        SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_SHOWWINDOW);
    if (handle) {
      dw_player_set_viewport(handle, w, h, fit_mode);
    }
  }

  void UpdateSeeThroughOnUiThread(bool enable) {
    if (!swapchain_passthrough || !top_hwnd || !IsWindow(top_hwnd)) return;
    if (see_through_active == enable) return;
    see_through_active = enable;
    if (enable) {
      SyncHostWindow();
    }
    SetDwmPerPixelSeeThrough(top_hwnd, enable);
  }

  void EnsureZOrderOnUiThread() {
    if (closing.load() || !swapchain_passthrough || !host_hwnd || !top_hwnd ||
        !IsWindow(host_hwnd) || !IsWindow(top_hwnd) || IsIconic(top_hwnd)) {
      return;
    }
    if (GetWindow(top_hwnd, GW_HWNDNEXT) != host_hwnd) {
      SyncHostWindow();
    }
  }

  void DetachHostWindowOnUiThread() {
    if (see_through_active && top_hwnd && IsWindow(top_hwnd)) {
      SetDwmPerPixelSeeThrough(top_hwnd, false);
      see_through_active = false;
    }
    if (handle && swapchain_passthrough) {
      dw_player_set_presentation_hwnd(handle, nullptr, nullptr);
    }
    if (host_hwnd && IsWindow(host_hwnd)) {
      ShowWindow(host_hwnd, SW_HIDE);
      DestroyWindow(host_hwnd);
    }
    host_hwnd = nullptr;
    swapchain_passthrough = false;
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
    if (!self || self->closing.load() || self->swapchain_passthrough) return;
    if (self->registrar && self->texture_id >= 0) {
      self->registrar->MarkTextureFrameAvailable(self->texture_id);
    }
  }
};

#endif  // DONGWEN_CORE_HAS_NATIVE

}  // namespace

class DongwenCorePlugin::Impl {
 public:
  explicit Impl(flutter::PluginRegistrarWindows* registrar)
      : plugin_registrar_(registrar),
        registrar_(registrar ? registrar->texture_registrar() : nullptr) {
#ifdef DONGWEN_CORE_HAS_NATIVE
    if (plugin_registrar_) {
      window_proc_id_ = plugin_registrar_->RegisterTopLevelWindowProcDelegate(
          [this](HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) -> std::optional<LRESULT> {
            return this->OnTopLevelWindowProc(hwnd, message, wparam, lparam);
          });
    }
#endif
  }

  ~Impl() {
#ifdef DONGWEN_CORE_HAS_NATIVE
    if (plugin_registrar_ && window_proc_id_ >= 0) {
      plugin_registrar_->UnregisterTopLevelWindowProcDelegate(window_proc_id_);
      window_proc_id_ = -1;
    }
    HWND top = GetTopLevelHwnd();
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
      s->DetachHostWindowOnUiThread();
      if (registrar_ && s->texture_id >= 0) {
        registrar_->UnregisterTexture(s->texture_id);
        s->texture_id = -1;
      }
    }
    if (top) SetDwmPerPixelSeeThrough(top, false);
    to_close.clear();
#endif
  }

#ifdef DONGWEN_CORE_HAS_NATIVE
  HWND GetTopLevelHwnd() const {
    if (!plugin_registrar_ || !plugin_registrar_->GetView()) return nullptr;
    HWND view_hwnd = plugin_registrar_->GetView()->GetNativeWindow();
    if (!view_hwnd) return nullptr;
    HWND root = GetAncestor(view_hwnd, GA_ROOT);
    return root ? root : view_hwnd;
  }

  std::optional<LRESULT> OnTopLevelWindowProc(
      HWND /*hwnd*/,
      UINT message,
      WPARAM /*wparam*/,
      LPARAM /*lparam*/) {
    switch (message) {
      case WM_MOVE:
      case WM_SIZE:
      case WM_EXITSIZEMOVE:
      case WM_WINDOWPOSCHANGED:
      case WM_ACTIVATE:
      case WM_NCACTIVATE:
      case WM_SETFOCUS:
      case WM_SHOWWINDOW:
      case WM_DISPLAYCHANGE:
      case WM_DPICHANGED: {
        std::vector<std::shared_ptr<PlayerSession>> active;
        {
          std::lock_guard<std::mutex> lock(mu_);
          active.reserve(sessions_.size());
          for (auto& kv : sessions_) {
            if (kv.second) active.push_back(kv.second);
          }
        }
        for (auto& s : active) {
          s->SyncHostWindow();
        }
        break;
      }
      default:
        break;
    }
    return std::nullopt;
  }
#endif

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
        cfg.max_output_width = GetInt32Arg(*args, "maxOutputWidth", 0);
        cfg.max_output_height = GetInt32Arg(*args, "maxOutputHeight", 0);
        cfg.hdr_output_mode = GetInt32Arg(*args, "hdrOutputMode", DW_HDR_OUTPUT_AUTO_PASSTHROUGH);
        cfg.tone_map_curve = GetInt32Arg(*args, "toneMapCurve", DW_TONEMAP_AUTO);
      }
      dw_player_t* handle = dw_player_create(&cfg);
      if (!handle) {
        result->Error("create_failed", "Failed to create Dongwen Core instance");
        return;
      }
      dw_player_enable_native_audio(handle, 1);
      const bool gpu_ok = (dw_player_enable_gpu_surface(handle, 1) == 0);

      HWND top_hwnd = GetTopLevelHwnd();
      auto session = std::make_shared<PlayerSession>(handle, registrar_, gpu_ok, top_hwnd);
      const int64_t tex_id = session->texture_id;
      const bool swapchain_ok = session->swapchain_passthrough;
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
      out[EncodableValue("swapchainPassthrough")] = EncodableValue(swapchain_ok);
      out[EncodableValue("requiresSeeThrough")] = EncodableValue(swapchain_ok);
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
      bool any_remaining_swapchain = false;
      {
        std::lock_guard<std::mutex> lock(mu_);
        auto it = sessions_.find(player_id);
        if (it != sessions_.end()) {
          session = std::move(it->second);
          sessions_.erase(it);
        }
        for (const auto& kv : sessions_) {
          if (kv.second && kv.second->swapchain_passthrough) {
            any_remaining_swapchain = true;
            break;
          }
        }
      }
      if (session) {
        session->closing.store(true);
        if (session->handle) {
          dw_player_set_frame_ready_callback(session->handle, nullptr, nullptr);
        }
        HWND top_hwnd = session->top_hwnd;
        session->DetachHostWindowOnUiThread();
        if (!any_remaining_swapchain && top_hwnd) {
          SetDwmPerPixelSeeThrough(top_hwnd, false);
        }

        const int64_t tex_id = session->texture_id;
        session->texture_id = -1;
        if (registrar_ && tex_id >= 0) {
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
      session->UpdateSeeThroughOnUiThread(false);
      session->SyncHostWindow();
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
      session->UpdateSeeThroughOnUiThread(false);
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
    if (method == "setHdrOutputMode") {
      result->Success(EncodableValue(dw_player_set_hdr_output_mode(
          session->handle, GetInt32Arg(*args, "hdrOutputMode", DW_HDR_OUTPUT_AUTO_PASSTHROUGH))));
      return;
    }
    if (method == "setToneMapCurve") {
      result->Success(EncodableValue(dw_player_set_tone_map_curve(
          session->handle, GetInt32Arg(*args, "toneMapCurve", DW_TONEMAP_AUTO))));
      return;
    }
    if (method == "setFitMode") {
      session->fit_mode = std::clamp(GetInt32Arg(*args, "fitMode", DW_FIT_CONTAIN), 0, 4);
      session->SyncHostWindow();
      result->Success(EncodableValue(0));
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
    if (method == "selectTitle") {
      result->Success(EncodableValue(dw_player_select_title(
          session->handle, GetInt32Arg(*args, "titleIndex", 0))));
      return;
    }

    if (method == "pollSnapshot") {
      const bool has_first_frame = (dw_player_has_first_frame(session->handle) != 0);
      session->UpdateSeeThroughOnUiThread(has_first_frame);
      if (has_first_frame) {
        session->EnsureZOrderOnUiThread();
      }

      EncodableMap snap;
      snap[EncodableValue("state")] = EncodableValue(dw_player_get_state(session->handle));
      snap[EncodableValue("hasFirstFrame")] = EncodableValue(has_first_frame);
      snap[EncodableValue("positionUs")] = EncodableValue(dw_player_get_position_us(session->handle));
      snap[EncodableValue("durationUs")] = EncodableValue(dw_player_get_duration_us(session->handle));
      snap[EncodableValue("bufferedUs")] = EncodableValue(dw_player_get_buffered_us(session->handle));
      snap[EncodableValue("activeTitle")] = EncodableValue(dw_player_get_active_title(session->handle));

      char sub_buf[2048]{};
      const int32_t sub_len = dw_player_get_active_subtitle(
          session->handle, sub_buf, static_cast<int32_t>(sizeof(sub_buf)));
      snap[EncodableValue("activeSubtitle")] =
          EncodableValue(sub_len > 0 ? std::string(sub_buf) : std::string());

      const uint64_t client_bmp_seq =
          static_cast<uint64_t>(std::max<int64_t>(0, GetInt64Arg(*args, "lastSubtitleBitmapSeq", 0)));
      dw_subtitle_bitmap_t bmp_meta{};
      const int32_t bmp_probe =
          dw_player_copy_active_subtitle_bitmap(session->handle, nullptr, 0, &bmp_meta);
      if (bmp_probe == 0 || bmp_meta.bitmap_seq == 0 || bmp_meta.width <= 0 || bmp_meta.height <= 0) {
        snap[EncodableValue("subtitleBitmapSeq")] = EncodableValue(static_cast<int64_t>(0));
      } else {
        snap[EncodableValue("subtitleBitmapSeq")] =
            EncodableValue(static_cast<int64_t>(bmp_meta.bitmap_seq));
        if (bmp_meta.bitmap_seq != client_bmp_seq) {
          const size_t rgba_bytes =
              static_cast<size_t>(bmp_meta.width) * static_cast<size_t>(bmp_meta.height) * 4u;
          if (rgba_bytes > 0 && rgba_bytes <= 32u * 1024u * 1024u) {
            std::vector<uint8_t> rgba(rgba_bytes);
            if (dw_player_copy_active_subtitle_bitmap(
                    session->handle,
                    rgba.data(),
                    static_cast<int32_t>(rgba_bytes),
                    &bmp_meta) == 1) {
              EncodableMap bm;
              bm[EncodableValue("seq")] = EncodableValue(static_cast<int64_t>(bmp_meta.bitmap_seq));
              bm[EncodableValue("canvasWidth")] = EncodableValue(bmp_meta.canvas_width);
              bm[EncodableValue("canvasHeight")] = EncodableValue(bmp_meta.canvas_height);
              bm[EncodableValue("x")] = EncodableValue(bmp_meta.x);
              bm[EncodableValue("y")] = EncodableValue(bmp_meta.y);
              bm[EncodableValue("width")] = EncodableValue(bmp_meta.width);
              bm[EncodableValue("height")] = EncodableValue(bmp_meta.height);
              bm[EncodableValue("rgba")] = EncodableValue(rgba);
              snap[EncodableValue("subtitleBitmap")] = EncodableValue(bm);
            }
          }
        }
      }

      bool video_info_changed = GetBoolArg(*args, "includeVideoInfo", false);
      bool include_tracks = GetBoolArg(*args, "includeTracks", false);
      bool include_titles = GetBoolArg(*args, "includeTitles", false);
      bool include_chapters = GetBoolArg(*args, "includeChapters", false);

      EncodableList events_list;
      dw_event_t ev{};
      while (dw_player_poll_event(session->handle, &ev) == 1) {
        if (ev.type == DW_EVENT_VIDEO_INFO_CHANGED || ev.type == DW_EVENT_OPENED) {
          video_info_changed = true;
        }
        if (ev.type == DW_EVENT_TRACKS_CHANGED || ev.type == DW_EVENT_OPENED) {
          include_tracks = true;
        }
        if (ev.type == DW_EVENT_TITLES_CHANGED || ev.type == DW_EVENT_OPENED) {
          include_titles = true;
        }
        if (ev.type == DW_EVENT_CHAPTERS_CHANGED || ev.type == DW_EVENT_OPENED) {
          include_chapters = true;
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
          vi_map[EncodableValue("maxCllNits")] = EncodableValue(vi.max_cll_nits);
          vi_map[EncodableValue("maxFallNits")] = EncodableValue(vi.max_fall_nits);
          vi_map[EncodableValue("masteringMinNits")] = EncodableValue(vi.mastering_min_nits);
          vi_map[EncodableValue("masteringMaxNits")] = EncodableValue(vi.mastering_max_nits);
          vi_map[EncodableValue("displayMaxNits")] = EncodableValue(vi.display_max_nits);
          vi_map[EncodableValue("hdrPassthroughActive")] = EncodableValue(vi.hdr_passthrough_active != 0);
          vi_map[EncodableValue("doviProfile")] = EncodableValue(vi.dovi_profile);
          vi_map[EncodableValue("doviRpuActive")] = EncodableValue(vi.dovi_rpu_active != 0);
          vi_map[EncodableValue("isIsoDisc")] = EncodableValue(vi.is_iso_disc != 0);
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

      if (include_titles) {
        EncodableList titles_list;
        const int32_t count = dw_player_get_title_count(session->handle);
        for (int32_t i = 0; i < count; ++i) {
          dw_title_info_t ti{};
          if (dw_player_get_title_info(session->handle, i, &ti) != 0) continue;
          EncodableMap tm;
          tm[EncodableValue("index")] = EncodableValue(ti.index);
          tm[EncodableValue("playlistId")] = EncodableValue(ti.playlist_id);
          tm[EncodableValue("durationUs")] = EncodableValue(ti.duration_us);
          tm[EncodableValue("sizeBytes")] = EncodableValue(static_cast<int64_t>(ti.size_bytes));
          tm[EncodableValue("chapterCount")] = EncodableValue(ti.chapter_count);
          tm[EncodableValue("clipCount")] = EncodableValue(ti.clip_count);
          tm[EncodableValue("name")] = EncodableValue(std::string(ti.name));
          titles_list.emplace_back(tm);
        }
        snap[EncodableValue("titles")] = EncodableValue(titles_list);
      }

      if (include_chapters) {
        EncodableList chapters_list;
        const int32_t count = dw_player_get_chapter_count(session->handle);
        for (int32_t i = 0; i < count; ++i) {
          dw_chapter_info_t ci{};
          if (dw_player_get_chapter_info(session->handle, i, &ci) != 0) continue;
          EncodableMap cm;
          cm[EncodableValue("index")] = EncodableValue(ci.index);
          cm[EncodableValue("startUs")] = EncodableValue(ci.start_us);
          cm[EncodableValue("endUs")] = EncodableValue(ci.end_us);
          cm[EncodableValue("title")] = EncodableValue(std::string(ci.title));
          chapters_list.emplace_back(cm);
        }
        snap[EncodableValue("chapters")] = EncodableValue(chapters_list);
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
  flutter::PluginRegistrarWindows* plugin_registrar_ = nullptr;
  flutter::TextureRegistrar* registrar_ = nullptr;
#ifdef DONGWEN_CORE_HAS_NATIVE
  int window_proc_id_ = -1;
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

  auto plugin = std::make_unique<DongwenCorePlugin>(registrar);
  channel->SetMethodCallHandler(
      [plugin_pointer = plugin.get()](const auto& call, auto result) {
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });
  registrar->AddPlugin(std::move(plugin));
}

DongwenCorePlugin::DongwenCorePlugin(flutter::PluginRegistrarWindows* registrar)
    : impl_(std::make_unique<Impl>(registrar)) {}

DongwenCorePlugin::~DongwenCorePlugin() = default;

void DongwenCorePlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  impl_->Handle(method_call, std::move(result));
}

}  // namespace dongwen_core_plugin
