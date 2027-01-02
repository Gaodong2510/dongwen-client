#include "player_engine.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <sstream>

extern "C" {
#include <libavutil/channel_layout.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libavutil/time.h>
}

#include "audio_tempo.hpp"
#include "media_info.hpp"
#include "subtitle_parser.hpp"

namespace dongwen {

namespace {

int64_t steady_ms() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

int64_t to_us(int64_t ts, AVRational tb) {
  if (ts == AV_NOPTS_VALUE || tb.den <= 0) return -1;
  return av_rescale_q(ts, tb, AVRational{1, 1000000});
}

std::string av_err_string(int err) {
  char buf[AV_ERROR_MAX_STRING_SIZE]{};
  av_strerror(err, buf, sizeof(buf));
  return std::string(buf);
}

void parse_headers_into_avdict(const char* headers_crlf, AVDictionary** opts) {
  if (!headers_crlf || headers_crlf[0] == '\0') return;
  av_dict_set(opts, "headers", headers_crlf, 0);
}

int64_t clamp_nonneg(int64_t v) { return v > 0 ? v : 0; }

AVPixelFormat normalize_legacy_pix_fmt(AVPixelFormat fmt) {
  switch (fmt) {
    case AV_PIX_FMT_YUVJ420P:
      return AV_PIX_FMT_YUV420P;
    case AV_PIX_FMT_YUVJ422P:
      return AV_PIX_FMT_YUV422P;
    case AV_PIX_FMT_YUVJ444P:
      return AV_PIX_FMT_YUV444P;
    case AV_PIX_FMT_YUVJ440P:
      return AV_PIX_FMT_YUV440P;
    default:
      return fmt;
  }
}

void compute_output_dims(int src_w, int src_h, int max_w, int max_h, int* out_w, int* out_h) {
  int w = src_w;
  int h = src_h;
  if (max_w > 0 && w > max_w) {
    h = static_cast<int>(std::llround(static_cast<double>(h) * max_w / w));
    w = max_w;
  }
  if (max_h > 0 && h > max_h) {
    w = static_cast<int>(std::llround(static_cast<double>(w) * max_h / h));
    h = max_h;
  }
  w = std::max(2, w & ~1);
  h = std::max(2, h & ~1);
  *out_w = w;
  *out_h = h;
}

}  // namespace

PlayerEngine::PlayerEngine(const dw_config_t& cfg) : config_(cfg) {
  if (config_.buffer_budget_mb <= 0) config_.buffer_budget_mb = 64;
  if (config_.audio_sample_rate <= 0) config_.audio_sample_rate = 48000;
  if (config_.audio_channels <= 0) config_.audio_channels = 2;
  if (config_.open_timeout_sec <= 0.0) config_.open_timeout_sec = 15.0;
  hw_mode_.store(config_.hw_mode);
  hdr_output_mode_.store(config_.hdr_output_mode);
  tone_map_curve_.store(config_.tone_map_curve);

  const size_t total_bytes = static_cast<size_t>(config_.buffer_budget_mb) * 1024u * 1024u;
  video_q_.set_max_bytes(std::max<size_t>(4u * 1024u * 1024u, (total_bytes * 7) / 10));
  audio_q_.set_max_bytes(std::max<size_t>(1u * 1024u * 1024u, (total_bytes * 2) / 10));
  sub_q_.set_max_bytes(std::max<size_t>(512u * 1024u, total_bytes / 10));

  cmd_thread_ = std::thread(&PlayerEngine::cmd_loop, this);
}

PlayerEngine::~PlayerEngine() {
  open_gen_.fetch_add(1);
  abort_req_.store(true);
  cmd_quit_.store(true);
  cmd_cv_.notify_all();
  if (cmd_thread_.joinable()) cmd_thread_.join();

  close();
  {
    std::lock_guard<std::mutex> cl(sub_cache_mu_);
    clear_subtitle_packet_cache_locked();
  }
#ifdef _WIN32
  wasapi_sink_.stop();
  if (d3d11_renderer_) {
    d3d11_renderer_->shutdown();
    d3d11_renderer_.reset();
  }
#elif defined(__ANDROID__)
  aaudio_sink_.stop();
  if (egl_renderer_) {
    egl_renderer_->shutdown();
    egl_renderer_.reset();
  }
#elif defined(__APPLE__)
  audiounit_sink_.stop();
  if (metal_renderer_) {
    metal_renderer_->shutdown();
    metal_renderer_.reset();
  }
#endif
}

int PlayerEngine::interrupt_callback(void* opaque) {
  auto* self = static_cast<PlayerEngine*>(opaque);
  if (!self) return 0;
  if (self->abort_req_.load() || self->quit_req_.load()) {
    return 1;
  }
  const int64_t deadline = self->open_deadline_ms_.load();
  if (deadline > 0 && steady_ms() > deadline) {
    return 1;
  }
  return 0;
}

void PlayerEngine::set_audio_callback(dw_audio_pcm_callback_t cb, void* user_data) {
  std::lock_guard<std::mutex> lock(audio_cb_mu_);
  audio_cb_ = cb;
  audio_cb_user_ = user_data;
  native_audio_enabled_ = false;
}

void PlayerEngine::set_frame_ready_callback(dw_frame_ready_callback_t cb, void* user_data) {
  std::lock_guard<std::mutex> lock(frame_cb_mu_);
  frame_cb_ = cb;
  frame_cb_user_ = user_data;
}

void PlayerEngine::notify_frame_ready(int32_t w, int32_t h, int64_t pts_us, uint64_t seq) {
  dw_frame_ready_callback_t cb = nullptr;
  void* user = nullptr;
  {
    std::lock_guard<std::mutex> lock(frame_cb_mu_);
    cb = frame_cb_;
    user = frame_cb_user_;
  }
  if (cb) {
    cb(w, h, pts_us, seq, user);
  }
}

int32_t PlayerEngine::enable_native_audio(bool enable) {
#ifdef _WIN32
  if (enable) {
    const int32_t rate = config_.audio_sample_rate > 0 ? config_.audio_sample_rate : 48000;
    const int32_t ch = config_.audio_channels > 0 ? config_.audio_channels : 2;
    if (!wasapi_sink_.start(rate, ch)) return -1;
    wasapi_sink_.set_paused(paused_.load());
    std::lock_guard<std::mutex> lock(audio_cb_mu_);
    audio_cb_ = &WasapiAudioSink::callback_adapter;
    audio_cb_user_ = &wasapi_sink_;
    native_audio_enabled_ = true;
    return 0;
  } else {
    {
      std::lock_guard<std::mutex> lock(audio_cb_mu_);
      if (native_audio_enabled_) {
        audio_cb_ = nullptr;
        audio_cb_user_ = nullptr;
        native_audio_enabled_ = false;
      }
    }
    wasapi_sink_.stop();
    return 0;
  }
#elif defined(__ANDROID__)
  if (enable) {
    const int32_t rate = config_.audio_sample_rate > 0 ? config_.audio_sample_rate : 48000;
    const int32_t ch = config_.audio_channels > 0 ? config_.audio_channels : 2;
    if (!aaudio_sink_.start(rate, ch)) return -1;
    aaudio_sink_.set_paused(paused_.load());
    std::lock_guard<std::mutex> lock(audio_cb_mu_);
    audio_cb_ = &AAudioSink::callback_adapter;
    audio_cb_user_ = &aaudio_sink_;
    native_audio_enabled_ = true;
    return 0;
  } else {
    {
      std::lock_guard<std::mutex> lock(audio_cb_mu_);
      if (native_audio_enabled_) {
        audio_cb_ = nullptr;
        audio_cb_user_ = nullptr;
        native_audio_enabled_ = false;
      }
    }
    aaudio_sink_.stop();
    return 0;
  }
#elif defined(__APPLE__)
  if (enable) {
    const int32_t rate = config_.audio_sample_rate > 0 ? config_.audio_sample_rate : 48000;
    const int32_t ch = config_.audio_channels > 0 ? config_.audio_channels : 2;
    if (!audiounit_sink_.start(rate, ch)) return -1;
    audiounit_sink_.set_paused(paused_.load());
    std::lock_guard<std::mutex> lock(audio_cb_mu_);
    audio_cb_ = &AudioUnitSink::callback_adapter;
    audio_cb_user_ = &audiounit_sink_;
    native_audio_enabled_ = true;
    return 0;
  } else {
    {
      std::lock_guard<std::mutex> lock(audio_cb_mu_);
      if (native_audio_enabled_) {
        audio_cb_ = nullptr;
        audio_cb_user_ = nullptr;
        native_audio_enabled_ = false;
      }
    }
    audiounit_sink_.stop();
    return 0;
  }
#else
  (void)enable;
  return -1;
#endif
}

int32_t PlayerEngine::enable_gpu_surface(bool enable) {
#ifdef _WIN32
  if (enable) {
    if (!d3d11_renderer_) {
      auto renderer = std::make_unique<D3D11VideoRenderer>();
      if (!renderer->initialize()) {
        gpu_surface_enabled_.store(false);
        return -1;
      }
      renderer->set_hdr_output_mode(static_cast<dw_hdr_output_mode_t>(hdr_output_mode_.load()));
      renderer->set_tone_map_curve(static_cast<dw_tone_map_curve_t>(tone_map_curve_.load()));
      d3d11_renderer_ = std::move(renderer);
    }
    gpu_surface_enabled_.store(d3d11_renderer_->is_initialized());
    return gpu_surface_enabled_.load() ? 0 : -1;
  } else {
    gpu_surface_enabled_.store(false);
    return 0;
  }
#elif defined(__ANDROID__)
  if (enable) {
    if (!egl_renderer_) {
      auto renderer = std::make_unique<EglGlesVideoRenderer>();
      if (!renderer->initialize()) {
        gpu_surface_enabled_.store(false);
        return -1;
      }
      renderer->set_display_hdr_capabilities(
          display_hdr_supported_.load(),
          display_max_nits_.load(),
          display_min_nits_.load(),
          display_sdr_white_nits_.load());
      renderer->set_hdr_output_mode(static_cast<dw_hdr_output_mode_t>(hdr_output_mode_.load()));
      renderer->set_tone_map_curve(static_cast<dw_tone_map_curve_t>(tone_map_curve_.load()));
      egl_renderer_ = std::move(renderer);
    }
    gpu_surface_enabled_.store(egl_renderer_->is_initialized());
    return gpu_surface_enabled_.load() ? 0 : -1;
  } else {
    gpu_surface_enabled_.store(false);
    return 0;
  }
#elif defined(__APPLE__)
  if (enable) {
    if (!metal_renderer_) {
      auto renderer = std::make_unique<MetalEdrVideoRenderer>();
      if (!renderer->initialize()) {
        gpu_surface_enabled_.store(false);
        return -1;
      }
      renderer->set_display_hdr_capabilities(
          display_hdr_supported_.load(),
          display_max_nits_.load(),
          display_min_nits_.load(),
          display_sdr_white_nits_.load());
      renderer->set_hdr_output_mode(static_cast<dw_hdr_output_mode_t>(hdr_output_mode_.load()));
      renderer->set_tone_map_curve(static_cast<dw_tone_map_curve_t>(tone_map_curve_.load()));
      metal_renderer_ = std::move(renderer);
    }
    gpu_surface_enabled_.store(metal_renderer_->is_initialized());
    return gpu_surface_enabled_.load() ? 0 : -1;
  } else {
    gpu_surface_enabled_.store(false);
    return 0;
  }
#else
  (void)enable;
  gpu_surface_enabled_.store(false);
  return -1;
#endif
}

int32_t PlayerEngine::get_gpu_surface(dw_gpu_surface_info_t* out_info) const {
  if (!out_info) return -1;
#ifdef _WIN32
  if (!gpu_surface_enabled_.load() || !d3d11_renderer_) return -1;
  return d3d11_renderer_->get_surface_info(out_info) ? 1 : 0;
#else
  return -1;
#endif
}

int32_t PlayerEngine::set_presentation_hwnd(void* hwnd, void* monitor_hwnd) {
#ifdef _WIN32
  if (!d3d11_renderer_) {
    if (enable_gpu_surface(true) != 0) return -1;
  }
  if (!d3d11_renderer_) return -1;
  const bool ok = d3d11_renderer_->set_presentation_hwnd(
      static_cast<HWND>(hwnd), static_cast<HWND>(monitor_hwnd));
  return ok ? 0 : -1;
#elif defined(__ANDROID__)
  (void)monitor_hwnd;
  if (!egl_renderer_) {
    if (enable_gpu_surface(true) != 0) return -1;
  }
  if (!egl_renderer_) return -1;
  const bool ok = egl_renderer_->set_native_window(static_cast<ANativeWindow*>(hwnd));
  return ok ? 0 : -1;
#elif defined(__APPLE__)
  (void)monitor_hwnd;
  if (!metal_renderer_) {
    if (enable_gpu_surface(true) != 0) return -1;
  }
  if (!metal_renderer_) return -1;
  const bool ok = metal_renderer_->set_metal_layer(hwnd);
  return ok ? 0 : -1;
#else
  (void)hwnd;
  (void)monitor_hwnd;
  return -1;
#endif
}

int32_t PlayerEngine::set_viewport(int32_t width, int32_t height, int32_t fit_mode) {
#ifdef _WIN32
  if (!d3d11_renderer_) return -1;
  const auto fit = static_cast<dw_video_fit_mode_t>(std::clamp(fit_mode, 0, 4));
  d3d11_renderer_->set_viewport(width, height, fit);
  return 0;
#elif defined(__ANDROID__)
  if (!egl_renderer_) return -1;
  const auto fit = static_cast<dw_video_fit_mode_t>(std::clamp(fit_mode, 0, 4));
  egl_renderer_->set_viewport(width, height, fit);
  return 0;
#elif defined(__APPLE__)
  if (!metal_renderer_) return -1;
  const auto fit = static_cast<dw_video_fit_mode_t>(std::clamp(fit_mode, 0, 4));
  metal_renderer_->set_viewport(width, height, fit);
  return 0;
#else
  (void)width;
  (void)height;
  (void)fit_mode;
  return 0;
#endif
}

int32_t PlayerEngine::is_swapchain_active() const {
#ifdef _WIN32
  if (!gpu_surface_enabled_.load() || !d3d11_renderer_) return 0;
  return d3d11_renderer_->is_swapchain_active() ? 1 : 0;
#elif defined(__ANDROID__)
  if (!gpu_surface_enabled_.load() || !egl_renderer_) return 0;
  return egl_renderer_->is_surface_active() ? 1 : 0;
#elif defined(__APPLE__)
  if (!gpu_surface_enabled_.load() || !metal_renderer_) return 0;
  return metal_renderer_->is_layer_active() ? 1 : 0;
#else
  return 0;
#endif
}

int32_t PlayerEngine::set_display_hdr_capabilities(
    bool hdr_supported,
    double max_nits,
    double min_nits,
    double sdr_white_nits) {
  display_hdr_supported_.store(hdr_supported);
  if (max_nits > 50.0) display_max_nits_.store(std::clamp(max_nits, 80.0, 10000.0));
  if (min_nits > 0.0) display_min_nits_.store(std::clamp(min_nits, 0.0001, 10.0));
  if (sdr_white_nits > 50.0) display_sdr_white_nits_.store(std::clamp(sdr_white_nits, 80.0, 500.0));
#ifdef __ANDROID__
  if (egl_renderer_) {
    egl_renderer_->set_display_hdr_capabilities(
        hdr_supported, display_max_nits_.load(), display_min_nits_.load(), display_sdr_white_nits_.load());
  }
#elif defined(__APPLE__)
  if (metal_renderer_) {
    metal_renderer_->set_display_hdr_capabilities(
        hdr_supported, display_max_nits_.load(), display_min_nits_.load(), display_sdr_white_nits_.load());
  }
#endif
  events_.push(DW_EVENT_VIDEO_INFO_CHANGED, 0, clock_.now_us(), "");
  return 0;
}

int32_t PlayerEngine::set_hdr_output_mode(int32_t hdr_output_mode) {
  const int32_t clamped = std::clamp(hdr_output_mode, 0, 2);
  hdr_output_mode_.store(clamped);
#ifdef _WIN32
  if (d3d11_renderer_) {
    d3d11_renderer_->set_hdr_output_mode(static_cast<dw_hdr_output_mode_t>(clamped));
  }
#elif defined(__ANDROID__)
  if (egl_renderer_) {
    egl_renderer_->set_hdr_output_mode(static_cast<dw_hdr_output_mode_t>(clamped));
  }
#elif defined(__APPLE__)
  if (metal_renderer_) {
    metal_renderer_->set_hdr_output_mode(static_cast<dw_hdr_output_mode_t>(clamped));
  }
#endif
  events_.push(DW_EVENT_VIDEO_INFO_CHANGED, 0, clock_.now_us(), "");
  return 0;
}

int32_t PlayerEngine::set_tone_map_curve(int32_t tone_map_curve) {
  const int32_t clamped = std::clamp(tone_map_curve, 0, 4);
  tone_map_curve_.store(clamped);
#ifdef _WIN32
  if (d3d11_renderer_) {
    d3d11_renderer_->set_tone_map_curve(static_cast<dw_tone_map_curve_t>(clamped));
  }
#elif defined(__ANDROID__)
  if (egl_renderer_) {
    egl_renderer_->set_tone_map_curve(static_cast<dw_tone_map_curve_t>(clamped));
  }
#elif defined(__APPLE__)
  if (metal_renderer_) {
    metal_renderer_->set_tone_map_curve(static_cast<dw_tone_map_curve_t>(clamped));
  }
#endif
  events_.push(DW_EVENT_VIDEO_INFO_CHANGED, 0, clock_.now_us(), "");
  return 0;
}

void PlayerEngine::set_state(dw_state_t next, const std::string& msg) {
  const dw_state_t prev = state_.exchange(next);
  if (prev != next || !msg.empty()) {
    events_.push(DW_EVENT_STATE_CHANGED, static_cast<int32_t>(next), clock_.now_us(), msg);
  }
}

void PlayerEngine::cmd_loop() {
  while (!cmd_quit_.load()) {
    OpenCommand cmd;
    {
      std::unique_lock<std::mutex> lock(cmd_mu_);
      cmd_cv_.wait(lock, [this] { return cmd_quit_.load() || !cmd_q_.empty(); });
      if (cmd_quit_.load()) break;
      cmd = std::move(cmd_q_.back());
      cmd_q_.clear();
    }
    if (cmd.gen != open_gen_.load()) continue;
    if (cmd.is_close) {
      close();
    } else {
      open_internal(
          cmd.uri.c_str(),
          cmd.headers.empty() ? nullptr : cmd.headers.c_str(),
          cmd.start_at_us,
          cmd.auto_play,
          cmd.iso_title_index,
          cmd.is_title_switch,
          cmd.gen);
    }
  }
}

int32_t PlayerEngine::open_async(
    const char* uri,
    const char* headers_crlf,
    int64_t start_at_us,
    int32_t auto_play) {
  if (!uri || uri[0] == '\0') {
    events_.push(DW_EVENT_FATAL_ERROR, -1, 0, "Empty media URI");
    set_state(DW_STATE_ERROR, "Empty media URI");
    return -1;
  }
  const uint64_t gen = open_gen_.fetch_add(1) + 1;
  abort_req_.store(true);
  set_state(DW_STATE_OPENING, uri);
  {
    std::lock_guard<std::mutex> lock(cmd_mu_);
    cmd_q_.clear();
    OpenCommand cmd;
    cmd.gen = gen;
    cmd.uri = uri;
    if (headers_crlf) cmd.headers = headers_crlf;
    cmd.start_at_us = start_at_us;
    cmd.auto_play = auto_play;
    cmd.iso_title_index = 0;
    cmd.is_title_switch = false;
    cmd_q_.push_back(std::move(cmd));
  }
  cmd_cv_.notify_one();
  return 0;
}

int32_t PlayerEngine::open(
    const char* uri,
    const char* headers_crlf,
    int64_t start_at_us,
    int32_t auto_play) {
  const uint64_t gen = open_gen_.fetch_add(1) + 1;
  return open_internal(uri, headers_crlf, start_at_us, auto_play, 0, false, gen);
}

int32_t PlayerEngine::select_title(int32_t title_index) {
  if (!is_iso_session_.load()) return -1;
  {
    std::lock_guard<std::mutex> il(info_mu_);
    if (title_index < 0 || static_cast<size_t>(title_index) >= titles_.size()) {
      return -2;
    }
  }
  std::string uri_copy;
  std::string hdr_copy;
  {
    std::lock_guard<std::mutex> il(info_mu_);
    uri_copy = current_uri_;
    hdr_copy = current_headers_;
  }
  if (uri_copy.empty()) return -3;

  const uint64_t gen = open_gen_.fetch_add(1) + 1;
  abort_req_.store(true);
  set_state(DW_STATE_OPENING, "Switching Blu-ray ISO Title");
  {
    std::lock_guard<std::mutex> lock(cmd_mu_);
    cmd_q_.clear();
    OpenCommand cmd;
    cmd.gen = gen;
    cmd.uri = std::move(uri_copy);
    cmd.headers = std::move(hdr_copy);
    cmd.start_at_us = 0;
    cmd.auto_play = paused_.load() ? 0 : 1;
    cmd.iso_title_index = title_index;
    cmd.is_title_switch = true;
    cmd_q_.push_back(std::move(cmd));
  }
  cmd_cv_.notify_one();
  return 0;
}

int32_t PlayerEngine::open_internal(
    const char* uri,
    const char* headers_crlf,
    int64_t start_at_us,
    int32_t auto_play,
    int32_t requested_title_index,
    bool reuse_open_iso,
    uint64_t expected_gen) {
  if (!uri || uri[0] == '\0') {
    events_.push(DW_EVENT_FATAL_ERROR, -1, 0, "Empty media URI");
    set_state(DW_STATE_ERROR, "Empty media URI");
    return -1;
  }

  std::lock_guard<std::mutex> api_lock(api_mu_);
  if (expected_gen != open_gen_.load() || cmd_quit_.load()) {
    return 0;
  }

  const bool is_iso = is_iso_media_uri(uri);
  const bool can_reuse_iso =
      is_iso && reuse_open_iso && iso_disc_ && iso_disc_->is_open() && current_uri_ == uri;

  stop_session_locked(/*close_iso_disc=*/!can_reuse_iso);

  {
    std::lock_guard<std::mutex> il(info_mu_);
    current_uri_ = uri;
    current_headers_ = headers_crlf ? headers_crlf : "";
  }

  abort_req_.store(false);
  quit_req_.store(false);
  seek_req_.store(false);
  video_eof_.store(false);
  audio_eof_.store(false);
  first_frame_rendered_.store(false);
  hdr_format_.store(DW_HDR_NONE);
  stream_start_offset_us_.store(0);
  events_.clear();
  frame_buf_.clear();
  {
    std::lock_guard<std::mutex> sl(sub_mu_);
    active_sub_text_.clear();
    active_text_cues_.clear();
    pending_subs_.clear();
    active_sub_bitmap_ = BitmapSubtitleCue{};
    pending_bitmap_subs_.clear();
  }
  {
    std::lock_guard<std::mutex> cl(sub_cache_mu_);
    clear_subtitle_packet_cache_locked();
  }

  video_seek_floor_us_.store(clamp_nonneg(start_at_us));
  audio_seek_floor_us_.store(clamp_nonneg(start_at_us));
  set_state(DW_STATE_OPENING, uri);

  const int64_t timeout_ms = static_cast<int64_t>(std::max(1.0, config_.open_timeout_sec) * 1000.0);
  open_deadline_ms_.store(steady_ms() + timeout_ms);

  int64_t iso_mpls_duration_us = 0;
  std::vector<dw_chapter_info_t> iso_chapters;

  if (is_iso) {
    if (!can_reuse_iso) {
      iso_disc_ = std::make_unique<IsoBlurayDisc>();
      std::string iso_err;
      AVIOInterruptCB icb{&PlayerEngine::interrupt_callback, this};
      if (!iso_disc_->open(uri, headers_crlf, icb, &iso_err)) {
        open_deadline_ms_.store(0);
        iso_disc_.reset();
        if (expected_gen != open_gen_.load() || cmd_quit_.load()) return 0;
        const std::string err = iso_err.empty() ? "无法解析 ISO 蓝光原盘结构" : iso_err;
        set_state(DW_STATE_ERROR, err);
        events_.push(DW_EVENT_FATAL_ERROR, -10, 0, err);
        return -10;
      }

      std::vector<dw_title_info_t> parsed_titles;
      parsed_titles.reserve(iso_disc_->titles().size());
      for (const auto& t : iso_disc_->titles()) {
        dw_title_info_t ti{};
        ti.index = t.index;
        ti.playlist_id = t.playlist_id;
        ti.duration_us = t.duration_us;
        ti.size_bytes = t.total_bytes;
        ti.chapter_count = static_cast<int32_t>(t.chapters.size());
        ti.clip_count = static_cast<int32_t>(t.clips.size());
        std::snprintf(ti.name, sizeof(ti.name), "%s", t.name.c_str());
        parsed_titles.push_back(ti);
      }
      {
        std::lock_guard<std::mutex> il(info_mu_);
        titles_ = std::move(parsed_titles);
      }
    }

    const auto& all_titles = iso_disc_->titles();
    if (all_titles.empty()) {
      open_deadline_ms_.store(0);
      stop_session_locked(true);
      set_state(DW_STATE_ERROR, "ISO 原盘未包含可播放标题");
      events_.push(DW_EVENT_FATAL_ERROR, -11, 0, "ISO 原盘未包含可播放标题");
      return -11;
    }

    const int32_t chosen_title = std::clamp<int32_t>(
        requested_title_index, 0, static_cast<int32_t>(all_titles.size()) - 1);
    active_title_idx_.store(chosen_title);
    is_iso_session_.store(true);

    const IsoTitle& active_t = all_titles[static_cast<size_t>(chosen_title)];
    iso_mpls_duration_us = active_t.duration_us;
    iso_chapters.reserve(active_t.chapters.size());
    for (const auto& ch : active_t.chapters) {
      dw_chapter_info_t ci{};
      ci.index = ch.index;
      ci.start_us = ch.start_us;
      ci.end_us = ch.end_us;
      std::snprintf(ci.title, sizeof(ci.title), "%s", ch.title.c_str());
      iso_chapters.push_back(ci);
    }

    iso_title_avio_ = iso_disc_->create_title_avio(chosen_title);
    if (!iso_title_avio_) {
      open_deadline_ms_.store(0);
      stop_session_locked(true);
      set_state(DW_STATE_ERROR, "无法创建 ISO 标题流读取器");
      events_.push(DW_EVENT_FATAL_ERROR, -12, 0, "无法创建 ISO 标题流读取器");
      return -12;
    }
  } else {
    is_iso_session_.store(false);
    active_title_idx_.store(0);
    std::lock_guard<std::mutex> il(info_mu_);
    titles_.clear();
  }

  AVFormatContext* fmt = avformat_alloc_context();
  if (!fmt) {
    open_deadline_ms_.store(0);
    stop_session_locked(true);
    set_state(DW_STATE_ERROR, "Failed to allocate AVFormatContext");
    events_.push(DW_EVENT_FATAL_ERROR, -2, 0, "Failed to allocate AVFormatContext");
    return -2;
  }

  fmt->interrupt_callback.callback = &PlayerEngine::interrupt_callback;
  fmt->interrupt_callback.opaque = this;

  int ret = -1;
  if (is_iso && iso_title_avio_) {
    fmt->pb = iso_title_avio_;
    fmt->flags |= AVFMT_FLAG_CUSTOM_IO;

    bool is_vob = false;
    if (iso_disc_ && !iso_disc_->titles().empty()) {
      const auto& clips = iso_disc_->titles()[static_cast<size_t>(active_title_idx_.load())].clips;
      if (!clips.empty()) {
        const std::string& cid = clips[0].clip_id;
        if (cid.size() >= 4) {
          const std::string ext = cid.substr(cid.size() - 4);
          is_vob = (ext == ".vob" || ext == ".VOB");
        }
      }
    }

    const AVInputFormat* mpegts_fmt = is_vob ? nullptr : av_find_input_format("mpegts");
    ret = avformat_open_input(&fmt, nullptr, mpegts_fmt, nullptr);
    if (ret < 0 && mpegts_fmt != nullptr) {
      // Retry with auto-probe if stream was MPEG-PS / VOB inside ISO
      avio_seek(iso_title_avio_, 0, SEEK_SET);
      fmt = avformat_alloc_context();
      if (fmt) {
        fmt->interrupt_callback.callback = &PlayerEngine::interrupt_callback;
        fmt->interrupt_callback.opaque = this;
        fmt->pb = iso_title_avio_;
        fmt->flags |= AVFMT_FLAG_CUSTOM_IO;
        ret = avformat_open_input(&fmt, nullptr, nullptr, nullptr);
      }
    }
  } else {
    AVDictionary* opts = nullptr;
    av_dict_set(&opts, "reconnect", "1", 0);
    av_dict_set(&opts, "reconnect_streamed", "1", 0);
    av_dict_set(&opts, "reconnect_delay_max", "5", 0);
    av_dict_set(&opts, "rw_timeout", "15000000", 0);
    parse_headers_into_avdict(headers_crlf, &opts);
    ret = avformat_open_input(&fmt, uri, nullptr, &opts);
    av_dict_free(&opts);
  }

  if (ret < 0 || !fmt) {
    open_deadline_ms_.store(0);
    IsoBlurayDisc::close_title_avio(&iso_title_avio_);
    if (expected_gen != open_gen_.load() || cmd_quit_.load()) {
      return 0;
    }
    const std::string err = "Open failed: " + av_err_string(ret);
    set_state(DW_STATE_ERROR, err);
    events_.push(DW_EVENT_FATAL_ERROR, ret, 0, err);
    return ret;
  }

  ret = avformat_find_stream_info(fmt, nullptr);
  open_deadline_ms_.store(0);
  if (ret < 0) {
    if (iso_title_avio_) fmt->pb = nullptr;
    avformat_close_input(&fmt);
    IsoBlurayDisc::close_title_avio(&iso_title_avio_);
    if (expected_gen != open_gen_.load() || cmd_quit_.load()) {
      return 0;
    }
    const std::string err = "Stream probe failed: " + av_err_string(ret);
    set_state(DW_STATE_ERROR, err);
    events_.push(DW_EVENT_FATAL_ERROR, ret, 0, err);
    return ret;
  }

  if (expected_gen != open_gen_.load() || cmd_quit_.load()) {
    if (iso_title_avio_) fmt->pb = nullptr;
    avformat_close_input(&fmt);
    IsoBlurayDisc::close_title_avio(&iso_title_avio_);
    return 0;
  }

  fmt_ctx_ = fmt;

  const int64_t start_offset_us =
      (fmt->start_time != AV_NOPTS_VALUE && fmt->start_time > 0)
          ? av_rescale_q(fmt->start_time, AV_TIME_BASE_Q, AVRational{1, 1000000})
          : 0;
  stream_start_offset_us_.store(start_offset_us);

  int64_t dur = (fmt->duration != AV_NOPTS_VALUE && fmt->duration > 0)
                    ? av_rescale_q(fmt->duration, AV_TIME_BASE_Q, AVRational{1, 1000000})
                    : 0;
  if (is_iso && iso_mpls_duration_us > 0) {
    dur = iso_mpls_duration_us;
  }
  duration_us_.store(dur);

  std::vector<dw_track_info_t> extracted = extract_tracks(fmt);
  std::vector<dw_chapter_info_t> extracted_chapters =
      is_iso ? std::move(iso_chapters) : extract_chapters(fmt, start_offset_us);

  int32_t v_idx = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
  int32_t a_idx = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, v_idx, nullptr, 0);
  int32_t s_idx = -1;
  for (const auto& t : extracted) {
    if (t.type == DW_TRACK_SUBTITLE && t.is_default) {
      s_idx = t.stream_index;
      break;
    }
  }
  if (s_idx < 0) {
    for (const auto& t : extracted) {
      if (t.type != DW_TRACK_SUBTITLE) continue;
      const std::string lang(t.language);
      const std::string title(t.title);
      if (lang.find("zh") != std::string::npos || lang.find("chi") != std::string::npos ||
          lang.find("zho") != std::string::npos || lang.find("chs") != std::string::npos ||
          lang.find("cht") != std::string::npos || title.find("简") != std::string::npos ||
          title.find("繁") != std::string::npos || title.find("中") != std::string::npos) {
        s_idx = t.stream_index;
        break;
      }
    }
  }
  if (v_idx < 0 && a_idx < 0) {
    stop_session_locked(true);
    const std::string err = "No playable video or audio streams found";
    set_state(DW_STATE_ERROR, err);
    events_.push(DW_EVENT_FATAL_ERROR, -3, 0, err);
    return -3;
  }

  if (v_idx >= 0) {
    video_tb_ = fmt->streams[v_idx]->time_base;
    static_hdr_meta_ = extract_static_hdr_metadata(fmt->streams[v_idx], nullptr);
  } else {
    static_hdr_meta_ = StaticHdrMetadata{};
  }
  if (a_idx >= 0) audio_tb_ = fmt->streams[a_idx]->time_base;
  if (s_idx >= 0) sub_tb_ = fmt->streams[s_idx]->time_base;

  video_stream_idx_.store(v_idx);
  audio_stream_idx_.store(a_idx);
  sub_stream_idx_.store(s_idx);
  has_video_stream_.store(v_idx >= 0);
  has_audio_stream_.store(a_idx >= 0);

  int32_t num_tracks = 0;
  int32_t num_titles = 0;
  int32_t num_chapters = 0;
  {
    std::lock_guard<std::mutex> il(info_mu_);
    tracks_ = std::move(extracted);
    chapters_ = std::move(extracted_chapters);
    video_info_ = dw_video_info_t{};
    num_tracks = static_cast<int32_t>(tracks_.size());
    num_titles = static_cast<int32_t>(titles_.size());
    num_chapters = static_cast<int32_t>(chapters_.size());
  }
  events_.push(DW_EVENT_TRACKS_CHANGED, num_tracks, 0, "");
  events_.push(DW_EVENT_TITLES_CHANGED, num_titles, 0, "");
  events_.push(DW_EVENT_CHAPTERS_CHANGED, num_chapters, 0, "");

  if (v_idx >= 0) {
    std::lock_guard<std::mutex> vl(video_dec_mu_);
    const bool allow_hw = hw_mode_.load() != DW_HW_FORCE_SW;
    if (!open_decoder_for_stream(v_idx, AVMEDIA_TYPE_VIDEO, &video_ctx_, &video_hw_, allow_hw)) {
      stop_session_locked(true);
      const std::string err = "Failed to open video decoder";
      set_state(DW_STATE_ERROR, err);
      events_.push(DW_EVENT_FATAL_ERROR, -4, 0, err);
      return -4;
    }
    const bool zero_copy = gpu_surface_enabled_.load() && video_hw_.is_hardware;
    std::lock_guard<std::mutex> il(info_mu_);
    update_video_info_locked(fmt->streams[v_idx], video_ctx_, video_hw_, nullptr, zero_copy);
  }

  if (a_idx >= 0) {
    std::lock_guard<std::mutex> al(audio_dec_mu_);
    if (!open_decoder_for_stream(a_idx, AVMEDIA_TYPE_AUDIO, &audio_ctx_, nullptr, false)) {
      events_.push(DW_EVENT_WARNING, -5, 0, "Audio decoder unavailable; continuing muted");
      has_audio_stream_.store(false);
      audio_stream_idx_.store(-1);
    }
  }

  if (s_idx >= 0) {
    std::lock_guard<std::mutex> sl(sub_dec_mu_);
    if (!open_decoder_for_stream(s_idx, AVMEDIA_TYPE_SUBTITLE, &sub_ctx_, nullptr, false)) {
      events_.push(DW_EVENT_WARNING, -6, 0, "Default subtitle decoder unavailable");
      sub_stream_idx_.store(-1);
    }
  }
  events_.push(DW_EVENT_VIDEO_INFO_CHANGED, 0, 0, "");

  const int64_t initial_pts = clamp_nonneg(start_at_us);
  if (initial_pts > 0) {
    const int64_t stream_target_us = initial_pts + stream_start_offset_us_.load();
    const int64_t seek_ts = av_rescale_q(stream_target_us, AVRational{1, 1000000}, AV_TIME_BASE_Q);
    if (av_seek_frame(fmt_ctx_, -1, seek_ts, AVSEEK_FLAG_BACKWARD) < 0 &&
        is_iso && dur > 0 && iso_disc_) {
      const auto& t = iso_disc_->titles()[static_cast<size_t>(active_title_idx_.load())];
      int64_t byte_pos = static_cast<int64_t>(
          (static_cast<double>(initial_pts) / static_cast<double>(dur)) *
          static_cast<double>(t.total_bytes));
      byte_pos -= (byte_pos % 192);
      av_seek_frame(fmt_ctx_, -1, std::max<int64_t>(0, byte_pos), AVSEEK_FLAG_BYTE);
      video_seek_floor_us_.store(0);
      audio_seek_floor_us_.store(0);
    }
  }

  video_q_.reset_abort();
  audio_q_.reset_abort();
  sub_q_.reset_abort();
  video_q_.flush(false);
  audio_q_.flush(false);
  sub_q_.flush(false);

  const uint64_t serial = playback_serial_.fetch_add(1) + 1;
  clock_.reset(initial_pts, serial);

  const bool should_play = auto_play != 0;
  paused_.store(!should_play);
  clock_.set_paused(!should_play);
#ifdef _WIN32
  if (native_audio_enabled_) {
    wasapi_sink_.flush();
    wasapi_sink_.set_paused(!should_play);
  }
#elif defined(__ANDROID__)
  if (native_audio_enabled_) {
    aaudio_sink_.flush();
    aaudio_sink_.set_paused(!should_play);
  }
#elif defined(__APPLE__)
  if (native_audio_enabled_) {
    audiounit_sink_.flush();
    audiounit_sink_.set_paused(!should_play);
  }
#endif
  events_.push(DW_EVENT_OPENED, 0, initial_pts, "");
  set_state(should_play ? DW_STATE_PLAYING : DW_STATE_PAUSED);

  start_threads();
  return 0;
}

bool PlayerEngine::open_decoder_for_stream(
    int32_t stream_index,
    AVMediaType media_type,
    AVCodecContext** out_ctx,
    HwBackendChoice* out_hw,
    bool allow_hw) {
  if (!fmt_ctx_ || stream_index < 0 ||
      static_cast<unsigned int>(stream_index) >= fmt_ctx_->nb_streams) {
    return false;
  }

  AVStream* st = fmt_ctx_->streams[stream_index];
  const AVCodec* decoder = avcodec_find_decoder(st->codecpar->codec_id);
  if (!decoder) return false;

  AVCodecContext* ctx = avcodec_alloc_context3(decoder);
  if (!ctx) return false;

  if (avcodec_parameters_to_context(ctx, st->codecpar) < 0) {
    avcodec_free_context(&ctx);
    return false;
  }
  ctx->pkt_timebase = st->time_base;

  if (media_type == AVMEDIA_TYPE_VIDEO) {
    ctx->thread_count = 0;
    if (allow_hw && out_hw) {
      AVBufferRef* shared_dev = nullptr;
      AVHWDeviceType shared_type = AV_HWDEVICE_TYPE_NONE;
#ifdef _WIN32
      if (gpu_surface_enabled_.load() && d3d11_renderer_ && d3d11_renderer_->hw_device_ctx()) {
        shared_dev = d3d11_renderer_->hw_device_ctx();
        shared_type = AV_HWDEVICE_TYPE_D3D11VA;
      }
#endif
      *out_hw = try_init_hw_backend(
          decoder, static_cast<dw_hw_mode_t>(hw_mode_.load()), shared_dev, shared_type);
      if (out_hw->is_hardware && out_hw->device_ctx) {
        ctx->hw_device_ctx = av_buffer_ref(out_hw->device_ctx);
      }
    }
  }

  int err = avcodec_open2(ctx, decoder, nullptr);
  if (err < 0 && out_hw && out_hw->is_hardware) {
    out_hw->release();
    if (ctx->hw_device_ctx) av_buffer_unref(&ctx->hw_device_ctx);
    err = avcodec_open2(ctx, decoder, nullptr);
    events_.push(DW_EVENT_WARNING, err, 0, "HW decode init failed; fell back to software");
  }
  if (err < 0) {
    if (out_hw) out_hw->release();
    avcodec_free_context(&ctx);
    return false;
  }

  *out_ctx = ctx;
  return true;
}

void PlayerEngine::update_video_info_locked(
    const AVStream* vstream,
    const AVCodecContext* vctx,
    const HwBackendChoice& hw,
    const AVFrame* frame,
    bool gpu_zero_copy) {
  if (!vstream || !vstream->codecpar) return;
  const AVCodecParameters* par = vstream->codecpar;

  video_info_.width = (frame && frame->width > 0) ? frame->width : par->width;
  video_info_.height = (frame && frame->height > 0) ? frame->height : par->height;
  video_info_.frame_rate = compute_stream_fps(vstream);
  video_info_.bit_depth = detect_bit_depth(par);

  const dw_hdr_format_t hdr = detect_hdr_format(vstream, frame);
  hdr_format_.store(static_cast<int32_t>(hdr));
  video_info_.hdr_format = static_cast<int32_t>(hdr);
  video_info_.is_software_decode = hw.is_hardware ? 0 : 1;
  video_info_.is_iso_disc = is_iso_session_.load() ? 1 : 0;

  const StaticHdrMetadata shdr = extract_static_hdr_metadata(vstream, frame);
  HdrDoviFrameParams fp{};
  build_hdr_dovi_frame_params(vstream, frame, hdr, shdr, 1000.0, &fp);

  video_info_.dovi_profile = fp.dovi_profile;
  video_info_.dovi_rpu_active = fp.has_dovi_rpu ? 1 : 0;
  video_info_.mastering_min_nits = shdr.has_mastering ? shdr.mastering_min_nits : fp.source_min_nits;
  video_info_.mastering_max_nits = shdr.has_mastering ? shdr.mastering_max_nits : fp.source_max_nits;
  video_info_.max_cll_nits = fp.scene_max_nits > 0.0 ? fp.scene_max_nits : shdr.max_cll_nits;
  video_info_.max_fall_nits = fp.scene_avg_nits > 0.0 ? fp.scene_avg_nits : shdr.max_fall_nits;

  bool hdr_passthrough = display_hdr_supported_.load() && video_info_.hdr_format != DW_HDR_NONE &&
                         hdr_output_mode_.load() != DW_HDR_OUTPUT_FORCE_TONEMAP;
  bool swapchain = false;
  double disp_nits = display_max_nits_.load();
#ifdef _WIN32
  if (gpu_surface_enabled_.load() && d3d11_renderer_) {
    const HdrRenderTelemetry tel = d3d11_renderer_->get_telemetry();
    hdr_passthrough = tel.hdr_passthrough_active;
    swapchain = tel.swapchain_active;
    disp_nits = tel.display_max_nits;
    if (tel.dovi_rpu_active) video_info_.dovi_rpu_active = 1;
    if (tel.dovi_profile > 0) video_info_.dovi_profile = tel.dovi_profile;
    if (tel.max_cll_nits > 0.0) video_info_.max_cll_nits = tel.max_cll_nits;
    if (tel.max_fall_nits > 0.0) video_info_.max_fall_nits = tel.max_fall_nits;
  }
#elif defined(__ANDROID__)
  if (gpu_surface_enabled_.load() && egl_renderer_) {
    const AndroidHdrTelemetry tel = egl_renderer_->get_telemetry();
    hdr_passthrough = tel.hdr_passthrough_active;
    swapchain = tel.surface_active;
    disp_nits = tel.display_max_nits;
    if (tel.dovi_rpu_active) video_info_.dovi_rpu_active = 1;
    if (tel.dovi_profile > 0) video_info_.dovi_profile = tel.dovi_profile;
    if (tel.max_cll_nits > 0.0) video_info_.max_cll_nits = tel.max_cll_nits;
    if (tel.max_fall_nits > 0.0) video_info_.max_fall_nits = tel.max_fall_nits;
  }
#elif defined(__APPLE__)
  if (gpu_surface_enabled_.load() && metal_renderer_) {
    const AppleEdrTelemetry tel = metal_renderer_->get_telemetry();
    hdr_passthrough = tel.hdr_passthrough_active;
    swapchain = tel.layer_active;
    disp_nits = tel.display_max_nits;
    if (tel.dovi_rpu_active) video_info_.dovi_rpu_active = 1;
    if (tel.dovi_profile > 0) video_info_.dovi_profile = tel.dovi_profile;
    if (tel.max_cll_nits > 0.0) video_info_.max_cll_nits = tel.max_cll_nits;
    if (tel.max_fall_nits > 0.0) video_info_.max_fall_nits = tel.max_fall_nits;
  }
#endif
  video_info_.hdr_passthrough_active = hdr_passthrough ? 1 : 0;
  video_info_.display_max_nits = disp_nits;

  std::string color = format_hdr_label(
      static_cast<dw_hdr_format_t>(video_info_.hdr_format), video_info_.bit_depth);
  if (video_info_.dovi_rpu_active) {
    color += " · RPU";
  }
  if (hdr_passthrough) {
    color += " · HDR直通";
  }
  std::snprintf(video_info_.color_info, sizeof(video_info_.color_info), "%s", color.c_str());

  const char* codec_name = (vctx && vctx->codec && vctx->codec->name)
                               ? vctx->codec->name
                               : avcodec_get_name(par->codec_id);
  std::snprintf(video_info_.decoder_label, sizeof(video_info_.decoder_label), "%s", codec_name);

  if (hw.is_hardware && gpu_zero_copy && hdr_passthrough) {
    std::snprintf(
        video_info_.pipeline_label,
        sizeof(video_info_.pipeline_label),
        "Dongwen Core 3.0 · %s 10-bit HDR Direct",
        hw.label.c_str());
  } else if (hw.is_hardware && gpu_zero_copy) {
    std::snprintf(
        video_info_.pipeline_label,
        sizeof(video_info_.pipeline_label),
        "Dongwen Core 3.0 · %s %s",
        hw.label.c_str(),
        swapchain ? "Direct SwapChain" : "GPU Zero-Copy");
  } else if (hw.is_hardware) {
    std::snprintf(
        video_info_.pipeline_label,
        sizeof(video_info_.pipeline_label),
        "Dongwen Core 3.0 · %s HW",
        hw.label.c_str());
  } else if (gpu_surface_enabled_.load()) {
    std::snprintf(
        video_info_.pipeline_label,
        sizeof(video_info_.pipeline_label),
        "Dongwen Core 3.0 · SW + GPU Shader");
  } else {
    std::snprintf(
        video_info_.pipeline_label,
        sizeof(video_info_.pipeline_label),
        "Dongwen Core 3.0 · SW");
  }
}

void PlayerEngine::start_threads() {
  demux_thread_ = std::thread(&PlayerEngine::demux_loop, this);
  if (video_stream_idx_.load() >= 0) {
    video_thread_ = std::thread(&PlayerEngine::video_loop, this);
  }
  if (audio_stream_idx_.load() >= 0) {
    audio_thread_ = std::thread(&PlayerEngine::audio_loop, this);
  }
  sub_thread_ = std::thread(&PlayerEngine::subtitle_loop, this);
}

void PlayerEngine::stop_threads() {
  quit_req_.store(true);
  abort_req_.store(true);
  video_q_.abort();
  audio_q_.abort();
  sub_q_.abort();
  pause_cv_.notify_all();
#ifdef _WIN32
  if (native_audio_enabled_) wasapi_sink_.flush();
#elif defined(__ANDROID__)
  if (native_audio_enabled_) aaudio_sink_.flush();
#elif defined(__APPLE__)
  if (native_audio_enabled_) audiounit_sink_.flush();
#endif

  if (demux_thread_.joinable()) demux_thread_.join();
  if (video_thread_.joinable()) video_thread_.join();
  if (audio_thread_.joinable()) audio_thread_.join();
  if (sub_thread_.joinable()) sub_thread_.join();
}

void PlayerEngine::stop_session_locked(bool close_iso_disc) {
  stop_threads();

  {
    std::lock_guard<std::mutex> vl(video_dec_mu_);
    if (video_ctx_) avcodec_free_context(&video_ctx_);
    video_hw_.release();
  }
  {
    std::lock_guard<std::mutex> al(audio_dec_mu_);
    if (audio_ctx_) avcodec_free_context(&audio_ctx_);
  }
  {
    std::lock_guard<std::mutex> sl(sub_dec_mu_);
    if (sub_ctx_) avcodec_free_context(&sub_ctx_);
  }

  video_q_.clear();
  audio_q_.clear();
  sub_q_.clear();
  {
    std::lock_guard<std::mutex> cl(sub_cache_mu_);
    clear_subtitle_packet_cache_locked();
  }

  if (fmt_ctx_) {
    if (iso_title_avio_) {
      fmt_ctx_->pb = nullptr;
    }
    avformat_close_input(&fmt_ctx_);
  }
  IsoBlurayDisc::close_title_avio(&iso_title_avio_);

  if (close_iso_disc) {
    iso_disc_.reset();
    is_iso_session_.store(false);
    active_title_idx_.store(0);
  }

  duration_us_.store(0);
  stream_start_offset_us_.store(0);
  video_stream_idx_.store(-1);
  audio_stream_idx_.store(-1);
  sub_stream_idx_.store(-1);
  has_video_stream_.store(false);
  has_audio_stream_.store(false);
}

void PlayerEngine::close() {
  open_gen_.fetch_add(1);
  abort_req_.store(true);
  std::lock_guard<std::mutex> api_lock(api_mu_);
  stop_session_locked(true);
  frame_buf_.clear();
  {
    std::lock_guard<std::mutex> il(info_mu_);
    tracks_.clear();
    titles_.clear();
    chapters_.clear();
    current_uri_.clear();
    current_headers_.clear();
    video_info_ = dw_video_info_t{};
  }
  {
    std::lock_guard<std::mutex> sl(sub_mu_);
    active_sub_text_.clear();
    active_text_cues_.clear();
    pending_subs_.clear();
    active_sub_bitmap_ = BitmapSubtitleCue{};
    pending_bitmap_subs_.clear();
  }
  first_frame_rendered_.store(false);
  set_state(DW_STATE_IDLE);
}

int32_t PlayerEngine::play() {
  if (!fmt_ctx_) return -1;
  paused_.store(false);
  clock_.set_paused(false);
#ifdef _WIN32
  if (native_audio_enabled_) wasapi_sink_.set_paused(false);
#elif defined(__ANDROID__)
  if (native_audio_enabled_) aaudio_sink_.set_paused(false);
#elif defined(__APPLE__)
  if (native_audio_enabled_) audiounit_sink_.set_paused(false);
#endif
  pause_cv_.notify_all();
  if (state_.load() == DW_STATE_PAUSED || state_.load() == DW_STATE_BUFFERING) {
    set_state(DW_STATE_PLAYING);
  }
  return 0;
}

int32_t PlayerEngine::pause() {
  if (!fmt_ctx_) return -1;
  paused_.store(true);
  clock_.set_paused(true);
#ifdef _WIN32
  if (native_audio_enabled_) wasapi_sink_.set_paused(true);
#elif defined(__ANDROID__)
  if (native_audio_enabled_) aaudio_sink_.set_paused(true);
#elif defined(__APPLE__)
  if (native_audio_enabled_) audiounit_sink_.set_paused(true);
#endif
  pause_cv_.notify_all();
  if (state_.load() == DW_STATE_PLAYING || state_.load() == DW_STATE_BUFFERING) {
    set_state(DW_STATE_PAUSED);
  }
  return 0;
}

int32_t PlayerEngine::seek(int64_t position_us) {
  if (!fmt_ctx_) return -1;
  const int64_t dur = duration_us_.load();
  int64_t target = clamp_nonneg(position_us);
  if (dur > 0 && target > dur) target = dur;

  seek_target_us_.store(target);
  video_seek_floor_us_.store(target);
  audio_seek_floor_us_.store(target);
  seek_req_.store(true);
  video_eof_.store(false);
  audio_eof_.store(false);

  const uint64_t serial = playback_serial_.fetch_add(1) + 1;
  clock_.reset(target, serial);
  video_q_.flush(true);
  audio_q_.flush(true);
  sub_q_.flush(true);
#ifdef _WIN32
  if (native_audio_enabled_) wasapi_sink_.flush();
#elif defined(__ANDROID__)
  if (native_audio_enabled_) aaudio_sink_.flush();
#elif defined(__APPLE__)
  if (native_audio_enabled_) audiounit_sink_.flush();
#endif

  {
    std::lock_guard<std::mutex> sl(sub_mu_);
    pending_subs_.clear();
    active_text_cues_.clear();
    pending_bitmap_subs_.clear();
    if (!active_sub_text_.empty()) {
      active_sub_text_.clear();
      events_.push(DW_EVENT_SUBTITLE_UPDATED, 0, target, "");
    }
    if (active_sub_bitmap_.seq != 0) {
      active_sub_bitmap_ = BitmapSubtitleCue{};
      events_.push(DW_EVENT_SUBTITLE_BITMAP_UPDATED, 0, target, "");
    }
  }

  set_state(DW_STATE_SEEKING);
  pause_cv_.notify_all();
  return 0;
}

int32_t PlayerEngine::set_rate(double rate) {
  clock_.set_rate(rate);
  pause_cv_.notify_all();
  return 0;
}

int32_t PlayerEngine::set_volume(double volume_0_to_100) {
  volume_.store(std::clamp(volume_0_to_100, 0.0, 100.0) / 100.0);
  return 0;
}

int32_t PlayerEngine::set_hw_mode(int32_t hw_mode) {
  hw_mode_.store(hw_mode);
  return 0;
}

int32_t PlayerEngine::set_subtitle_delay(double delay_sec) {
  subtitle_delay_sec_.store(std::clamp(delay_sec, -30.0, 30.0));
  sync_subtitle_clock(clock_.now_us());
  return 0;
}

void PlayerEngine::clear_subtitle_packet_cache_locked() {
  for (auto& item : sub_pkt_cache_) {
    if (item.pkt) av_packet_free(&item.pkt);
  }
  sub_pkt_cache_.clear();
  sub_pkt_cache_bytes_ = 0;
}

bool PlayerEngine::replay_cached_subtitle_packets(int32_t stream_index, int64_t around_pts_us) {
  std::vector<AVPacket*> to_push;
  {
    std::lock_guard<std::mutex> cl(sub_cache_mu_);
    if (sub_pkt_cache_.empty()) return false;
    const int64_t min_pts_us = std::max<int64_t>(0, around_pts_us - 20000000);
    for (const auto& item : sub_pkt_cache_) {
      if (item.stream_index != stream_index || !item.pkt) continue;
      if (item.pts_us >= min_pts_us) {
        AVPacket* clone = av_packet_clone(item.pkt);
        if (clone) to_push.push_back(clone);
      }
    }
  }
  const uint64_t serial = sub_q_.serial();
  for (AVPacket* p : to_push) {
    sub_q_.push_packet(p, serial, false);
    av_packet_free(&p);
  }
  return !to_push.empty();
}

int32_t PlayerEngine::select_track(int32_t track_type, int32_t stream_index) {
  if (!fmt_ctx_) return -1;

  if (track_type == DW_TRACK_SUBTITLE) {
    if (stream_index < 0) {
      sub_stream_idx_.store(-1);
      sub_q_.flush(true);
      std::lock_guard<std::mutex> sl(sub_mu_);
      active_sub_text_.clear();
      active_text_cues_.clear();
      pending_subs_.clear();
      active_sub_bitmap_ = BitmapSubtitleCue{};
      pending_bitmap_subs_.clear();
      events_.push(DW_EVENT_SUBTITLE_UPDATED, 0, clock_.now_us(), "");
      events_.push(DW_EVENT_SUBTITLE_BITMAP_UPDATED, 0, clock_.now_us(), "");
      return 0;
    }

    if (static_cast<unsigned int>(stream_index) >= fmt_ctx_->nb_streams ||
        fmt_ctx_->streams[stream_index]->codecpar->codec_type != AVMEDIA_TYPE_SUBTITLE) {
      return -2;
    }

    const int32_t prev_idx = sub_stream_idx_.load();
    if (prev_idx == stream_index && sub_ctx_ != nullptr) {
      sync_subtitle_clock(clock_.now_us());
      return 0;
    }

    {
      std::lock_guard<std::mutex> dl(sub_dec_mu_);
      AVCodecContext* new_ctx = nullptr;
      if (!open_decoder_for_stream(stream_index, AVMEDIA_TYPE_SUBTITLE, &new_ctx, nullptr, false)) {
        return -3;
      }
      if (sub_ctx_) avcodec_free_context(&sub_ctx_);
      sub_ctx_ = new_ctx;
      sub_tb_ = fmt_ctx_->streams[stream_index]->time_base;
      sub_stream_idx_.store(stream_index);
      sub_q_.flush(true);
    }
    {
      std::lock_guard<std::mutex> sl(sub_mu_);
      active_sub_text_.clear();
      active_text_cues_.clear();
      pending_subs_.clear();
      active_sub_bitmap_ = BitmapSubtitleCue{};
      pending_bitmap_subs_.clear();
    }
    const int64_t now_us = clock_.now_us();
    events_.push(DW_EVENT_SUBTITLE_UPDATED, 0, now_us, "");
    events_.push(DW_EVENT_SUBTITLE_BITMAP_UPDATED, 0, now_us, "");

    // Instant 0ms track switch from our bounded multi-stream subtitle packet cache!
    replay_cached_subtitle_packets(stream_index, now_us);
    return 0;
  }

  if (track_type == DW_TRACK_AUDIO) {
    if (stream_index < 0 ||
        static_cast<unsigned int>(stream_index) >= fmt_ctx_->nb_streams ||
        fmt_ctx_->streams[stream_index]->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) {
      return -2;
    }
    {
      std::lock_guard<std::mutex> dl(audio_dec_mu_);
      AVCodecContext* new_ctx = nullptr;
      if (!open_decoder_for_stream(stream_index, AVMEDIA_TYPE_AUDIO, &new_ctx, nullptr, false)) {
        return -3;
      }
      if (audio_ctx_) avcodec_free_context(&audio_ctx_);
      audio_ctx_ = new_ctx;
      audio_tb_ = fmt_ctx_->streams[stream_index]->time_base;
      audio_stream_idx_.store(stream_index);
      has_audio_stream_.store(true);
      audio_q_.flush(true);
    }
    seek(clock_.now_us());
    return 0;
  }

  return -4;
}

int32_t PlayerEngine::title_count() const {
  std::lock_guard<std::mutex> il(info_mu_);
  return static_cast<int32_t>(titles_.size());
}

int32_t PlayerEngine::title_info(int32_t index, dw_title_info_t* out_info) const {
  if (!out_info) return -1;
  std::lock_guard<std::mutex> il(info_mu_);
  if (index < 0 || static_cast<size_t>(index) >= titles_.size()) return -2;
  *out_info = titles_[static_cast<size_t>(index)];
  return 0;
}

int32_t PlayerEngine::chapter_count() const {
  std::lock_guard<std::mutex> il(info_mu_);
  return static_cast<int32_t>(chapters_.size());
}

int32_t PlayerEngine::chapter_info(int32_t index, dw_chapter_info_t* out_info) const {
  if (!out_info) return -1;
  std::lock_guard<std::mutex> il(info_mu_);
  if (index < 0 || static_cast<size_t>(index) >= chapters_.size()) return -2;
  *out_info = chapters_[static_cast<size_t>(index)];
  return 0;
}

int64_t PlayerEngine::position_us() const {
  if (seek_req_.load()) return seek_target_us_.load();
  const int64_t dur = duration_us_.load();
  const int64_t pos = clock_.now_us();
  return (dur > 0 && pos > dur) ? dur : pos;
}

int64_t PlayerEngine::buffered_us() const {
  const int64_t start_off = stream_start_offset_us_.load();
  int64_t best = position_us();
  if (has_video_stream_.load()) {
    const int64_t vp = to_us(video_q_.last_pts(), video_tb_);
    if (vp >= 0 && vp - start_off > best) best = vp - start_off;
  }
  if (has_audio_stream_.load()) {
    const int64_t ap = to_us(audio_q_.last_pts(), audio_tb_);
    if (ap >= 0 && ap - start_off > best) best = ap - start_off;
  }
  const int64_t dur = duration_us_.load();
  if (dur > 0 && best > dur) best = dur;
  return clamp_nonneg(best);
}

int32_t PlayerEngine::track_count() const {
  std::lock_guard<std::mutex> il(info_mu_);
  return static_cast<int32_t>(tracks_.size());
}

int32_t PlayerEngine::track_info(int32_t index, dw_track_info_t* out_info) const {
  if (!out_info) return -1;
  std::lock_guard<std::mutex> il(info_mu_);
  if (index < 0 || static_cast<size_t>(index) >= tracks_.size()) return -2;
  *out_info = tracks_[static_cast<size_t>(index)];
  return 0;
}

int32_t PlayerEngine::video_info(dw_video_info_t* out_info) const {
  if (!out_info) return -1;
  std::lock_guard<std::mutex> il(info_mu_);
  *out_info = video_info_;
  return 0;
}

int32_t PlayerEngine::active_subtitle(char* out_buf, int32_t buf_size) const {
  if (!out_buf || buf_size <= 0) return -1;
  std::lock_guard<std::mutex> sl(sub_mu_);
  if (active_sub_text_.empty()) {
    out_buf[0] = '\0';
    return 0;
  }
  const int32_t len = static_cast<int32_t>(
      std::min<size_t>(active_sub_text_.size(), static_cast<size_t>(buf_size - 1)));
  std::memcpy(out_buf, active_sub_text_.data(), static_cast<size_t>(len));
  out_buf[len] = '\0';
  return len;
}

int32_t PlayerEngine::copy_active_subtitle_bitmap(
    uint8_t* out_rgba,
    int32_t buf_bytes,
    dw_subtitle_bitmap_t* out_meta) const {
  if (!out_meta) return -1;
  std::memset(out_meta, 0, sizeof(*out_meta));
  std::lock_guard<std::mutex> sl(sub_mu_);
  if (active_sub_bitmap_.seq == 0 || active_sub_bitmap_.bmp.empty()) {
    return 0;
  }
  const auto& b = active_sub_bitmap_.bmp;
  out_meta->canvas_width = b.canvas_width;
  out_meta->canvas_height = b.canvas_height;
  out_meta->x = b.x;
  out_meta->y = b.y;
  out_meta->width = b.width;
  out_meta->height = b.height;
  out_meta->bitmap_seq = active_sub_bitmap_.seq;

  const int32_t needed = static_cast<int32_t>(b.rgba.size());
  if (!out_rgba || buf_bytes < needed) {
    return -1;
  }
  std::memcpy(out_rgba, b.rgba.data(), b.rgba.size());
  return 1;
}

int32_t PlayerEngine::poll_event(dw_event_t* out_event) {
  return events_.pop(out_event) ? 1 : 0;
}

int32_t PlayerEngine::copy_video_frame(
    uint8_t* out_rgba,
    int32_t buf_bytes,
    dw_frame_view_t* out_meta) const {
  return frame_buf_.copy_full(out_rgba, buf_bytes, out_meta);
}

int32_t PlayerEngine::capture_low_res_rgba(
    int32_t tw,
    int32_t th,
    uint8_t* out_rgba,
    int32_t buf_bytes) const {
#ifdef _WIN32
  if (gpu_surface_enabled_.load() && d3d11_renderer_) {
    const int32_t rc = d3d11_renderer_->capture_low_res_rgba(tw, th, out_rgba, buf_bytes);
    if (rc != 0) return rc;
  }
#elif defined(__ANDROID__)
  if (gpu_surface_enabled_.load() && egl_renderer_) {
    const int32_t rc = egl_renderer_->capture_low_res_rgba(tw, th, out_rgba, buf_bytes);
    if (rc != 0) return rc;
  }
#endif
  return frame_buf_.capture_low_res(tw, th, out_rgba, buf_bytes);
}

void PlayerEngine::sync_subtitle_clock(int64_t clock_pts_us) {
  const int64_t delay_us = static_cast<int64_t>(subtitle_delay_sec_.load() * 1000000.0);
  const int64_t eff_us = clock_pts_us - delay_us;

  std::lock_guard<std::mutex> sl(sub_mu_);

  // 1. Multi-cue overlapping text subtitles (supports dual-Dialogue bilingual ASS/SRT)
  while (!pending_subs_.empty() && pending_subs_.front().start_us <= eff_us + 20000) {
    SubtitleCue cue = std::move(pending_subs_.front());
    pending_subs_.pop_front();
    if (cue.end_us <= 0 || eff_us <= cue.end_us) {
      active_text_cues_.push_back(std::move(cue));
    }
  }

  active_text_cues_.erase(
      std::remove_if(
          active_text_cues_.begin(),
          active_text_cues_.end(),
          [eff_us](const SubtitleCue& c) { return c.end_us > 0 && eff_us > c.end_us; }),
      active_text_cues_.end());

  std::string joined;
  for (const auto& c : active_text_cues_) {
    if (c.text.empty()) continue;
    if (joined.find(c.text) != std::string::npos) continue;
    if (!joined.empty()) joined.push_back('\n');
    joined += c.text;
  }
  if (joined != active_sub_text_) {
    active_sub_text_ = std::move(joined);
    events_.push(
        DW_EVENT_SUBTITLE_UPDATED,
        active_sub_text_.empty() ? 0 : 1,
        clock_pts_us,
        active_sub_text_);
  }

  // 2. Graphical bitmap subtitles (HDMV PGS / DVD VobSub / DVB)
  if (active_sub_bitmap_.seq != 0 && active_sub_bitmap_.end_us > 0 &&
      eff_us >= active_sub_bitmap_.end_us) {
    active_sub_bitmap_ = BitmapSubtitleCue{};
    events_.push(DW_EVENT_SUBTITLE_BITMAP_UPDATED, 0, clock_pts_us, "");
  }

  while (!pending_bitmap_subs_.empty() &&
         pending_bitmap_subs_.front().end_us > 0 &&
         eff_us >= pending_bitmap_subs_.front().end_us) {
    pending_bitmap_subs_.pop_front();
  }

  while (!pending_bitmap_subs_.empty() &&
         pending_bitmap_subs_.front().start_us <= eff_us + 20000) {
    BitmapSubtitleCue next_bmp = std::move(pending_bitmap_subs_.front());
    pending_bitmap_subs_.pop_front();
    if (next_bmp.end_us <= 0 || eff_us < next_bmp.end_us) {
      active_sub_bitmap_ = std::move(next_bmp);
      events_.push(
          DW_EVENT_SUBTITLE_BITMAP_UPDATED,
          1,
          clock_pts_us,
          "");
    }
  }
}

void PlayerEngine::demux_loop() {
  AVPacket* pkt = av_packet_alloc();
  if (!pkt) return;

  bool eof_sent = false;
  while (!quit_req_.load()) {
    if (seek_req_.exchange(false)) {
      {
        std::lock_guard<std::mutex> cl(sub_cache_mu_);
        clear_subtitle_packet_cache_locked();
      }
      const int64_t target_us = seek_target_us_.load();
      bool used_byte_seek = false;

      if (is_iso_session_.load() && iso_disc_ && duration_us_.load() > 0) {
        const auto& all_t = iso_disc_->titles();
        const int32_t tidx = active_title_idx_.load();
        if (tidx >= 0 && static_cast<size_t>(tidx) < all_t.size() &&
            all_t[static_cast<size_t>(tidx)].clips.size() > 1) {
          const uint64_t total_b = all_t[static_cast<size_t>(tidx)].total_bytes;
          int64_t byte_pos = static_cast<int64_t>(
              (static_cast<double>(target_us) / static_cast<double>(duration_us_.load())) *
              static_cast<double>(total_b));
          byte_pos -= (byte_pos % 192);
          if (av_seek_frame(fmt_ctx_, -1, std::max<int64_t>(0, byte_pos), AVSEEK_FLAG_BYTE) >= 0) {
            used_byte_seek = true;
            video_seek_floor_us_.store(0);
            audio_seek_floor_us_.store(0);
          }
        }
      }

      if (!used_byte_seek) {
        const int64_t target_stream_us = target_us + stream_start_offset_us_.load();
        const int64_t ts = av_rescale_q(target_stream_us, AVRational{1, 1000000}, AV_TIME_BASE_Q);
        int sret = av_seek_frame(fmt_ctx_, -1, ts, AVSEEK_FLAG_BACKWARD);
        if (sret < 0 && is_iso_session_.load() && iso_disc_ && duration_us_.load() > 0) {
          const auto& all_t = iso_disc_->titles();
          const int32_t tidx = active_title_idx_.load();
          if (tidx >= 0 && static_cast<size_t>(tidx) < all_t.size()) {
            const uint64_t total_b = all_t[static_cast<size_t>(tidx)].total_bytes;
            int64_t byte_pos = static_cast<int64_t>(
                (static_cast<double>(target_us) / static_cast<double>(duration_us_.load())) *
                static_cast<double>(total_b));
            byte_pos -= (byte_pos % 192);
            sret = av_seek_frame(fmt_ctx_, -1, std::max<int64_t>(0, byte_pos), AVSEEK_FLAG_BYTE);
            if (sret >= 0) {
              video_seek_floor_us_.store(0);
              audio_seek_floor_us_.store(0);
            }
          }
        }
        if (sret < 0) {
          events_.push(DW_EVENT_WARNING, sret, target_us, "Seek failed: " + av_err_string(sret));
        }
      }

      eof_sent = false;
      set_state(paused_.load() ? DW_STATE_PAUSED : DW_STATE_PLAYING);
    }

    if (eof_sent) {
      std::this_thread::sleep_for(std::chrono::milliseconds(15));
      continue;
    }

    const int ret = av_read_frame(fmt_ctx_, pkt);
    if (ret < 0) {
      if (ret == AVERROR_EOF) {
        if (has_video_stream_.load()) video_q_.push_eof(video_q_.serial());
        if (has_audio_stream_.load()) audio_q_.push_eof(audio_q_.serial());
        sub_q_.push_eof(sub_q_.serial());
        eof_sent = true;
      } else if (!quit_req_.load() && !abort_req_.load()) {
        events_.push(DW_EVENT_WARNING, ret, clock_.now_us(), "Demux error: " + av_err_string(ret));
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
      }
      continue;
    }

    const int32_t v_idx = video_stream_idx_.load();
    const int32_t a_idx = audio_stream_idx_.load();
    const int32_t s_idx = sub_stream_idx_.load();

    if (pkt->stream_index == v_idx) {
      video_q_.push_packet(pkt, video_q_.serial(), true);
    } else if (pkt->stream_index == a_idx) {
      audio_q_.push_packet(pkt, audio_q_.serial(), true);
    } else if (pkt->stream_index >= 0 &&
               static_cast<unsigned int>(pkt->stream_index) < fmt_ctx_->nb_streams &&
               fmt_ctx_->streams[pkt->stream_index]->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE) {
      AVPacket* cached_clone = av_packet_clone(pkt);
      if (cached_clone) {
        const AVRational stb = fmt_ctx_->streams[pkt->stream_index]->time_base;
        int64_t p_us = to_us(pkt->pts != AV_NOPTS_VALUE ? pkt->pts : pkt->dts, stb);
        p_us = (p_us >= 0) ? clamp_nonneg(p_us - stream_start_offset_us_.load()) : clock_.now_us();
        const size_t entry_bytes = static_cast<size_t>(std::max(0, cached_clone->size)) + 96u;
        constexpr size_t kMaxSubCacheBytes = 12u * 1024u * 1024u;
        std::lock_guard<std::mutex> cl(sub_cache_mu_);
        sub_pkt_cache_.push_back(CachedSubtitlePacket{
            pkt->stream_index, p_us, entry_bytes, cached_clone});
        sub_pkt_cache_bytes_ += entry_bytes;
        const int64_t keep_floor_us = std::max<int64_t>(0, clock_.now_us() - 25000000);
        while (sub_pkt_cache_bytes_ > kMaxSubCacheBytes && sub_pkt_cache_.size() > 16) {
          if (sub_pkt_cache_.front().pts_us > keep_floor_us &&
              sub_pkt_cache_bytes_ <= kMaxSubCacheBytes * 2) {
            break;
          }
          CachedSubtitlePacket old = sub_pkt_cache_.front();
          sub_pkt_cache_.pop_front();
          sub_pkt_cache_bytes_ =
              (sub_pkt_cache_bytes_ >= old.bytes) ? (sub_pkt_cache_bytes_ - old.bytes) : 0;
          if (old.pkt) av_packet_free(&old.pkt);
        }
      }
      if (pkt->stream_index == s_idx) {
        sub_q_.push_packet(pkt, sub_q_.serial(), false);
      }
    }
    av_packet_unref(pkt);
  }

  av_packet_free(&pkt);
}

void PlayerEngine::video_loop() {
  AVFrame* raw = av_frame_alloc();
  AVFrame* sw_frame = av_frame_alloc();
  AVFrame* rgba = av_frame_alloc();
  SwsContext* sws = nullptr;
  int sws_src_w = 0;
  int sws_src_h = 0;
  AVPixelFormat sws_src_fmt = AV_PIX_FMT_NONE;
  int sws_dst_w = 0;
  int sws_dst_h = 0;
  bool first_frame_shown = false;
  bool info_refreshed_from_frame = false;
#if defined(_WIN32) || defined(__ANDROID__) || defined(__APPLE__)
  int64_t last_telemetry_push_ms = 0;
  int32_t prev_hdr_passthrough = -1;
  int32_t prev_dovi_rpu = -1;
#endif
  int dropped_streak = 0;

  while (!quit_req_.load()) {
    QueuedPacket q{};
    if (!video_q_.pop(&q, true)) continue;

    if (q.is_flush) {
      std::lock_guard<std::mutex> dl(video_dec_mu_);
      if (video_ctx_) avcodec_flush_buffers(video_ctx_);
      first_frame_shown = false;
      dropped_streak = 0;
      continue;
    }

    if (q.is_eof) {
      std::lock_guard<std::mutex> dl(video_dec_mu_);
      if (video_ctx_) avcodec_send_packet(video_ctx_, nullptr);
    } else {
      std::lock_guard<std::mutex> dl(video_dec_mu_);
      if (video_ctx_) avcodec_send_packet(video_ctx_, q.pkt);
      av_packet_free(&q.pkt);
    }

    while (!quit_req_.load()) {
      int recv = AVERROR(EAGAIN);
      AVPixelFormat hw_fmt = AV_PIX_FMT_NONE;
      {
        std::lock_guard<std::mutex> dl(video_dec_mu_);
        if (!video_ctx_) break;
        hw_fmt = video_hw_.pix_fmt;
        recv = avcodec_receive_frame(video_ctx_, raw);
      }

      if (recv == AVERROR(EAGAIN)) break;
      if (recv == AVERROR_EOF) {
        video_eof_.store(true);
        if (!has_audio_stream_.load() || audio_eof_.load()) {
          set_state(DW_STATE_ENDED);
          events_.push(DW_EVENT_COMPLETED, 0, duration_us_.load(), "");
        }
        break;
      }
      if (recv < 0) break;

      int64_t pts_raw = raw->best_effort_timestamp;
      if (pts_raw == AV_NOPTS_VALUE) pts_raw = raw->pts;
      int64_t pts_us = to_us(pts_raw, video_tb_);
      if (pts_us >= 0) {
        pts_us = clamp_nonneg(pts_us - stream_start_offset_us_.load());
      } else {
        pts_us = clock_.now_us();
      }

      const int64_t v_floor = video_seek_floor_us_.load();
      if (v_floor > 0) {
        if (pts_us + 80000 < v_floor) {
          av_frame_unref(raw);
          continue;
        }
        video_seek_floor_us_.store(0);
      }

      if (first_frame_shown) {
        while (!quit_req_.load() && !seek_req_.load() && q.serial == video_q_.serial()) {
          if (paused_.load()) {
            std::unique_lock<std::mutex> pl(pause_mu_);
            pause_cv_.wait_for(pl, std::chrono::milliseconds(30));
            continue;
          }
          const int64_t diff_us = pts_us - clock_.now_us();
          if (diff_us <= 3000) break;
          const int64_t wait_us = std::min<int64_t>(diff_us - 1500, 15000);
          std::unique_lock<std::mutex> pl(pause_mu_);
          pause_cv_.wait_for(pl, std::chrono::microseconds(wait_us));
        }

        if (!paused_.load() && q.serial == video_q_.serial()) {
          const int64_t lag_us = clock_.now_us() - pts_us;
          if (lag_us > 80000 && dropped_streak < 5) {
            ++dropped_streak;
            av_frame_unref(raw);
            continue;
          }
          dropped_streak = 0;
        }
      }

      if (q.serial != video_q_.serial()) {
        av_frame_unref(raw);
        continue;
      }

      const int32_t v_idx = video_stream_idx_.load();
      const AVStream* vstream =
          (fmt_ctx_ && v_idx >= 0 && static_cast<unsigned int>(v_idx) < fmt_ctx_->nb_streams)
              ? fmt_ctx_->streams[v_idx]
              : nullptr;

      bool rendered_gpu = false;
#ifdef _WIN32
      if (gpu_surface_enabled_.load() && d3d11_renderer_) {
        dw_gpu_surface_info_t ginfo{};
        HdrRenderTelemetry tel{};
        const dw_hdr_format_t frame_hdr = detect_hdr_format(vstream, raw);
        hdr_format_.store(static_cast<int32_t>(frame_hdr));
        if (d3d11_renderer_->render_frame(
                vstream, raw, frame_hdr, static_hdr_meta_, pts_us, &ginfo, &tel)) {
          rendered_gpu = true;
          clock_.update_video_fallback(pts_us, clock_.serial());
          sync_subtitle_clock(pts_us);
          first_frame_shown = true;
          if (!first_frame_rendered_.exchange(true)) {
            events_.push(DW_EVENT_FIRST_FRAME_RENDERED, 1, pts_us, "");
          }
          notify_frame_ready(ginfo.width, ginfo.height, pts_us, ginfo.frame_seq);

          const int32_t cur_pass = tel.hdr_passthrough_active ? 1 : 0;
          const int32_t cur_rpu = tel.dovi_rpu_active ? 1 : 0;
          const int64_t now_ms = steady_ms();
          if (!info_refreshed_from_frame || cur_pass != prev_hdr_passthrough ||
              cur_rpu != prev_dovi_rpu || (now_ms - last_telemetry_push_ms > 1500 && cur_rpu != 0)) {
            std::lock_guard<std::mutex> vl(video_dec_mu_);
            std::lock_guard<std::mutex> il(info_mu_);
            if (vstream) {
              const bool zero_copy = (hw_fmt != AV_PIX_FMT_NONE && raw->format == hw_fmt);
              update_video_info_locked(vstream, video_ctx_, video_hw_, raw, zero_copy);
              events_.push(DW_EVENT_VIDEO_INFO_CHANGED, 0, pts_us, "");
            }
            info_refreshed_from_frame = true;
            prev_hdr_passthrough = cur_pass;
            prev_dovi_rpu = cur_rpu;
            last_telemetry_push_ms = now_ms;
          }
        }
      }
#elif defined(__ANDROID__)
      if (gpu_surface_enabled_.load() && egl_renderer_ && egl_renderer_->is_surface_active()) {
        AndroidHdrTelemetry tel{};
        const dw_hdr_format_t frame_hdr = detect_hdr_format(vstream, raw);
        hdr_format_.store(static_cast<int32_t>(frame_hdr));
        if (egl_renderer_->render_frame(
                vstream, raw, frame_hdr, static_hdr_meta_, pts_us, &tel)) {
          rendered_gpu = true;
          clock_.update_video_fallback(pts_us, clock_.serial());
          sync_subtitle_clock(pts_us);
          first_frame_shown = true;
          if (!first_frame_rendered_.exchange(true)) {
            events_.push(DW_EVENT_FIRST_FRAME_RENDERED, 1, pts_us, "");
          }

          const int32_t cur_pass = tel.hdr_passthrough_active ? 1 : 0;
          const int32_t cur_rpu = tel.dovi_rpu_active ? 1 : 0;
          const int64_t now_ms = steady_ms();
          if (!info_refreshed_from_frame || cur_pass != prev_hdr_passthrough ||
              cur_rpu != prev_dovi_rpu || (now_ms - last_telemetry_push_ms > 1500 && cur_rpu != 0)) {
            std::lock_guard<std::mutex> vl(video_dec_mu_);
            std::lock_guard<std::mutex> il(info_mu_);
            if (vstream) {
              update_video_info_locked(vstream, video_ctx_, video_hw_, raw, false);
              std::snprintf(
                  video_info_.pipeline_label,
                  sizeof(video_info_.pipeline_label),
                  "Dongwen Core 3.0 · %s",
                  tel.hdr_passthrough_active ? "EGL 10-bit PQ HDR Direct" : "EGL GLES3 Shader");
              events_.push(DW_EVENT_VIDEO_INFO_CHANGED, 0, pts_us, "");
            }
            info_refreshed_from_frame = true;
            prev_hdr_passthrough = cur_pass;
            prev_dovi_rpu = cur_rpu;
            last_telemetry_push_ms = now_ms;
          }
        }
      }
#elif defined(__APPLE__)
      if (gpu_surface_enabled_.load() && metal_renderer_ && metal_renderer_->is_layer_active()) {
        AppleEdrTelemetry tel{};
        const dw_hdr_format_t frame_hdr = detect_hdr_format(vstream, raw);
        hdr_format_.store(static_cast<int32_t>(frame_hdr));
        if (metal_renderer_->render_frame(
                vstream, raw, frame_hdr, static_hdr_meta_, pts_us, &tel)) {
          rendered_gpu = true;
          clock_.update_video_fallback(pts_us, clock_.serial());
          sync_subtitle_clock(pts_us);
          first_frame_shown = true;
          if (!first_frame_rendered_.exchange(true)) {
            events_.push(DW_EVENT_FIRST_FRAME_RENDERED, 1, pts_us, "");
          }

          const int32_t cur_pass = tel.hdr_passthrough_active ? 1 : 0;
          const int32_t cur_rpu = tel.dovi_rpu_active ? 1 : 0;
          const int64_t now_ms = steady_ms();
          if (!info_refreshed_from_frame || cur_pass != prev_hdr_passthrough ||
              cur_rpu != prev_dovi_rpu || (now_ms - last_telemetry_push_ms > 1500 && cur_rpu != 0)) {
            std::lock_guard<std::mutex> vl(video_dec_mu_);
            std::lock_guard<std::mutex> il(info_mu_);
            if (vstream) {
              const bool zero_copy = (hw_fmt != AV_PIX_FMT_NONE && raw->format == hw_fmt);
              update_video_info_locked(vstream, video_ctx_, video_hw_, raw, zero_copy);
              std::snprintf(
                  video_info_.pipeline_label,
                  sizeof(video_info_.pipeline_label),
                  "Dongwen Core 3.0 · %s",
                  tel.hdr_passthrough_active ? "VideoToolbox Metal 16-bit EDR" : "VideoToolbox Metal Shader");
              events_.push(DW_EVENT_VIDEO_INFO_CHANGED, 0, pts_us, "");
            }
            info_refreshed_from_frame = true;
            prev_hdr_passthrough = cur_pass;
            prev_dovi_rpu = cur_rpu;
            last_telemetry_push_ms = now_ms;
          }
        }
      }
#endif

      if (!rendered_gpu) {
        if (!info_refreshed_from_frame && vstream) {
          std::lock_guard<std::mutex> vl(video_dec_mu_);
          std::lock_guard<std::mutex> il(info_mu_);
          update_video_info_locked(vstream, video_ctx_, video_hw_, raw, false);
          events_.push(DW_EVENT_VIDEO_INFO_CHANGED, 0, pts_us, "");
          info_refreshed_from_frame = true;
        }

        AVFrame* src = raw;
        if (hw_fmt != AV_PIX_FMT_NONE && raw->format == hw_fmt) {
          av_frame_unref(sw_frame);
          if (av_hwframe_transfer_data(sw_frame, raw, 0) < 0) {
            av_frame_unref(raw);
            continue;
          }
          sw_frame->pts = raw->pts;
          sw_frame->best_effort_timestamp = raw->best_effort_timestamp;
          src = sw_frame;
        }

        const AVPixelFormat src_fmt = normalize_legacy_pix_fmt(static_cast<AVPixelFormat>(src->format));
        int dst_w = 0;
        int dst_h = 0;
        compute_output_dims(src->width, src->height, config_.max_output_width, config_.max_output_height,
                            &dst_w, &dst_h);

        if (!sws || sws_src_w != src->width || sws_src_h != src->height ||
            sws_src_fmt != src_fmt || sws_dst_w != dst_w || sws_dst_h != dst_h) {
          if (sws) sws_freeContext(sws);
          sws = sws_getContext(
              src->width, src->height, src_fmt,
              dst_w, dst_h, AV_PIX_FMT_RGBA,
              SWS_FAST_BILINEAR, nullptr, nullptr, nullptr);
          sws_src_w = src->width;
          sws_src_h = src->height;
          sws_src_fmt = src_fmt;
          sws_dst_w = dst_w;
          sws_dst_h = dst_h;
          av_frame_unref(rgba);
          rgba->format = AV_PIX_FMT_RGBA;
          rgba->width = dst_w;
          rgba->height = dst_h;
          av_frame_get_buffer(rgba, 32);
        }

        if (sws) {
          sws_scale(sws, src->data, src->linesize, 0, src->height, rgba->data, rgba->linesize);
          frame_buf_.store(rgba->data[0], rgba->linesize[0], dst_w, dst_h, pts_us);
          clock_.update_video_fallback(pts_us, clock_.serial());
          sync_subtitle_clock(pts_us);
          first_frame_shown = true;
          if (!first_frame_rendered_.exchange(true)) {
            events_.push(DW_EVENT_FIRST_FRAME_RENDERED, 1, pts_us, "");
          }
          notify_frame_ready(dst_w, dst_h, pts_us, frame_buf_.seq());
        }
      }

      av_frame_unref(raw);
    }
  }

  if (sws) sws_freeContext(sws);
  av_frame_free(&rgba);
  av_frame_free(&sw_frame);
  av_frame_free(&raw);
}

void PlayerEngine::audio_loop() {
  AVFrame* frame = av_frame_alloc();
  SwrContext* swr = nullptr;
  int swr_in_rate = 0;
  int swr_in_ch = 0;
  AVSampleFormat swr_in_fmt = AV_SAMPLE_FMT_NONE;

  const int out_rate = config_.audio_sample_rate > 0 ? config_.audio_sample_rate : 48000;
  const int out_ch = config_.audio_channels > 0 ? config_.audio_channels : 2;
  AVChannelLayout out_layout{};
  av_channel_layout_default(&out_layout, out_ch);

  AudioTempo tempo(out_rate, out_ch);
  std::vector<int16_t> pcm_buf;
  std::vector<int16_t> tempo_buf;

  while (!quit_req_.load()) {
    QueuedPacket q{};
    if (!audio_q_.pop(&q, true)) continue;

    if (q.is_flush) {
      std::lock_guard<std::mutex> dl(audio_dec_mu_);
      if (audio_ctx_) avcodec_flush_buffers(audio_ctx_);
      tempo.reset();
      continue;
    }

    if (q.is_eof) {
      std::lock_guard<std::mutex> dl(audio_dec_mu_);
      if (audio_ctx_) avcodec_send_packet(audio_ctx_, nullptr);
    } else {
      std::lock_guard<std::mutex> dl(audio_dec_mu_);
      if (audio_ctx_) avcodec_send_packet(audio_ctx_, q.pkt);
      av_packet_free(&q.pkt);
    }

    while (!quit_req_.load()) {
      int recv = AVERROR(EAGAIN);
      {
        std::lock_guard<std::mutex> dl(audio_dec_mu_);
        if (!audio_ctx_) break;
        recv = avcodec_receive_frame(audio_ctx_, frame);
      }
      if (recv == AVERROR(EAGAIN)) break;
      if (recv == AVERROR_EOF) {
        audio_eof_.store(true);
        if (!has_video_stream_.load() || video_eof_.load()) {
          set_state(DW_STATE_ENDED);
          events_.push(DW_EVENT_COMPLETED, 0, duration_us_.load(), "");
        }
        break;
      }
      if (recv < 0) break;

      while (!quit_req_.load() && paused_.load() && !seek_req_.load() && q.serial == audio_q_.serial()) {
        std::unique_lock<std::mutex> pl(pause_mu_);
        pause_cv_.wait_for(pl, std::chrono::milliseconds(25));
      }
      if (q.serial != audio_q_.serial()) {
        av_frame_unref(frame);
        break;
      }

      const int in_rate = frame->sample_rate > 0 ? frame->sample_rate : out_rate;
      const int in_ch = frame->ch_layout.nb_channels > 0 ? frame->ch_layout.nb_channels : out_ch;
      const AVSampleFormat in_fmt = static_cast<AVSampleFormat>(frame->format);

      if (!swr || swr_in_rate != in_rate || swr_in_ch != in_ch || swr_in_fmt != in_fmt) {
        if (swr) swr_free(&swr);
        AVChannelLayout in_layout{};
        if (av_channel_layout_copy(&in_layout, &frame->ch_layout) < 0 || in_layout.nb_channels <= 0) {
          av_channel_layout_default(&in_layout, in_ch);
        }
        swr_alloc_set_opts2(
            &swr,
            &out_layout, AV_SAMPLE_FMT_S16, out_rate,
            &in_layout, in_fmt, in_rate,
            0, nullptr);
        av_channel_layout_uninit(&in_layout);
        if (swr && swr_init(swr) < 0) {
          swr_free(&swr);
        }
        swr_in_rate = in_rate;
        swr_in_ch = in_ch;
        swr_in_fmt = in_fmt;
      }

      int64_t pts_us = to_us(frame->pts, audio_tb_);
      if (pts_us >= 0) {
        pts_us = clamp_nonneg(pts_us - stream_start_offset_us_.load());
      } else {
        pts_us = clock_.now_us();
      }

      const int64_t a_floor = audio_seek_floor_us_.load();
      if (a_floor > 0) {
        if (pts_us + 40000 < a_floor) {
          av_frame_unref(frame);
          continue;
        }
        audio_seek_floor_us_.store(0);
      }

      if (swr) {
        const int max_out_samples = static_cast<int>(av_rescale_rnd(
            swr_get_delay(swr, in_rate) + frame->nb_samples,
            out_rate, in_rate, AV_ROUND_UP));
        pcm_buf.resize(static_cast<size_t>(std::max(1, max_out_samples)) * out_ch);
        uint8_t* out_planes[1] = {reinterpret_cast<uint8_t*>(pcm_buf.data())};
        const int converted = swr_convert(
            swr, out_planes, max_out_samples,
            const_cast<const uint8_t**>(frame->extended_data), frame->nb_samples);
        if (converted > 0) {
          const double cur_rate = clock_.rate();
          tempo.set_rate(cur_rate);
          tempo.process(pcm_buf.data(), converted, &tempo_buf);
          const int32_t out_frames = static_cast<int32_t>(tempo_buf.size() / static_cast<size_t>(out_ch));
          if (out_frames > 0) {
            const double gain = volume_.load();
            if (std::abs(gain - 1.0) > 0.001) {
              for (int16_t& sample : tempo_buf) {
                const int32_t scaled = static_cast<int32_t>(std::lrint(sample * gain));
                sample = static_cast<int16_t>(std::clamp(scaled, -32768, 32767));
              }
            }

            dw_audio_pcm_callback_t cb = nullptr;
            void* user = nullptr;
            bool is_native = false;
            {
              std::lock_guard<std::mutex> cbl(audio_cb_mu_);
              cb = audio_cb_;
              user = audio_cb_user_;
              is_native = native_audio_enabled_;
            }
            if (cb) {
              cb(tempo_buf.data(), out_frames, out_ch, out_rate, pts_us, user);
              if (config_.enable_audio_clock && !paused_.load() && q.serial == audio_q_.serial()) {
                int64_t sink_latency_us = 0;
#ifdef _WIN32
                if (is_native) {
                  sink_latency_us = wasapi_sink_.buffered_duration_us();
                }
#elif defined(__ANDROID__)
                if (is_native) {
                  sink_latency_us = aaudio_sink_.buffered_duration_us();
                }
#elif defined(__APPLE__)
                if (is_native) {
                  sink_latency_us = audiounit_sink_.buffered_duration_us();
                }
#else
                (void)is_native;
#endif
                const int64_t media_latency_us = static_cast<int64_t>(
                    static_cast<double>(sink_latency_us) * cur_rate);
                const int64_t heard_pts_us = clamp_nonneg(pts_us - media_latency_us);
                clock_.update_audio_pts(heard_pts_us, clock_.serial());
                sync_subtitle_clock(heard_pts_us);
              }
            } else {
              const int64_t frame_dur_us = static_cast<int64_t>(
                  (static_cast<double>(out_frames) * 1000000.0) / out_rate);
              if (frame_dur_us > 1000 && !paused_.load()) {
                std::this_thread::sleep_for(
                    std::chrono::microseconds(std::min<int64_t>(frame_dur_us, 25000)));
              }
            }
          }
        }
      }

      av_frame_unref(frame);
    }
  }

  av_channel_layout_uninit(&out_layout);
  if (swr) swr_free(&swr);
  av_frame_free(&frame);
}

void PlayerEngine::subtitle_loop() {
  while (!quit_req_.load()) {
    QueuedPacket q{};
    if (!sub_q_.pop(&q, true)) continue;

    if (q.is_flush) {
      std::lock_guard<std::mutex> dl(sub_dec_mu_);
      if (sub_ctx_) avcodec_flush_buffers(sub_ctx_);
      continue;
    }
    if (q.is_eof) continue;

    AVSubtitle sub{};
    int got_sub = 0;
    int decoded = -1;
    int32_t sub_canvas_w = 0;
    int32_t sub_canvas_h = 0;
    {
      std::lock_guard<std::mutex> dl(sub_dec_mu_);
      if (sub_ctx_) {
        sub_canvas_w = sub_ctx_->width;
        sub_canvas_h = sub_ctx_->height;
        decoded = avcodec_decode_subtitle2(sub_ctx_, &sub, &got_sub, q.pkt);
      }
    }
    if (sub_canvas_w <= 0 || sub_canvas_h <= 0) {
      std::lock_guard<std::mutex> il(info_mu_);
      if (sub_canvas_w <= 0) sub_canvas_w = video_info_.width > 0 ? video_info_.width : 1920;
      if (sub_canvas_h <= 0) sub_canvas_h = video_info_.height > 0 ? video_info_.height : 1080;
    }

    const int64_t raw_ts = (q.pkt->pts != AV_NOPTS_VALUE) ? q.pkt->pts : q.pkt->dts;
    int64_t pkt_pts_us = to_us(raw_ts, sub_tb_);
    if (pkt_pts_us >= 0) {
      pkt_pts_us = clamp_nonneg(pkt_pts_us - stream_start_offset_us_.load());
    }
    const int64_t pkt_dur_us =
        (q.pkt->duration > 0) ? av_rescale_q(q.pkt->duration, sub_tb_, AVRational{1, 1000000}) : 0;
    av_packet_free(&q.pkt);

    if (decoded >= 0 && got_sub) {
      const int64_t base_us = pkt_pts_us >= 0 ? pkt_pts_us : clock_.now_us();
      const int64_t raw_start_us =
          base_us + static_cast<int64_t>(sub.start_display_time) * 1000;
      const bool has_valid_end_ms =
          sub.end_display_time > sub.start_display_time &&
          sub.end_display_time < 0x7FFFFFFFu;
      const bool has_explicit_end = has_valid_end_ms || (pkt_dur_us > 0);
      const int64_t raw_end_us = has_valid_end_ms
                                     ? (base_us + static_cast<int64_t>(sub.end_display_time) * 1000)
                                     : (base_us + (pkt_dur_us > 0 ? pkt_dur_us : 12000000));

      std::ostringstream oss;
      bool has_bitmap_rect = false;
      for (unsigned int i = 0; i < sub.num_rects; ++i) {
        const AVSubtitleRect* r = sub.rects[i];
        if (!r) continue;
        if (r->type == SUBTITLE_BITMAP) {
          has_bitmap_rect = true;
          continue;
        }
        std::string piece;
        if (r->type == SUBTITLE_ASS && r->ass) {
          piece = extract_ass_dialogue_text(r->ass);
        } else if (r->type == SUBTITLE_TEXT && r->text) {
          piece = clean_subtitle_markup(r->text);
        }
        if (!piece.empty()) {
          if (oss.tellp() > 0) oss << "\n";
          oss << piece;
        }
      }

      const std::string text = oss.str();
      if (!text.empty()) {
        const int64_t text_end_us = has_explicit_end ? raw_end_us : (raw_start_us + 4500000);
        std::lock_guard<std::mutex> sl(sub_mu_);
        auto pos = std::upper_bound(
            pending_subs_.begin(),
            pending_subs_.end(),
            raw_start_us,
            [](int64_t lhs, const SubtitleCue& rhs) { return lhs < rhs.start_us; });
        pending_subs_.insert(pos, SubtitleCue{raw_start_us, text_end_us, text});
      }

      if (has_bitmap_rect || sub.num_rects == 0) {
        RgbaSubtitleBitmap composited;
        const bool ok_bmp =
            has_bitmap_rect &&
            composite_subtitle_bitmaps(sub, sub_canvas_w, sub_canvas_h, &composited);
        {
          std::lock_guard<std::mutex> sl(sub_mu_);
          // Close any open-ended Blu-ray PGS cue upon receiving a PGS Clear Display Set or next PGS Display Set
          if (active_sub_bitmap_.seq != 0 && active_sub_bitmap_.open_ended &&
              raw_start_us >= active_sub_bitmap_.start_us) {
            active_sub_bitmap_.end_us = std::min(active_sub_bitmap_.end_us, raw_start_us);
            active_sub_bitmap_.open_ended = false;
          }
          for (auto& pb : pending_bitmap_subs_) {
            if (pb.open_ended && raw_start_us >= pb.start_us) {
              pb.end_us = std::min(pb.end_us, raw_start_us);
              pb.open_ended = false;
            }
          }
          if (ok_bmp) {
            BitmapSubtitleCue bcue;
            bcue.start_us = raw_start_us;
            bcue.end_us = raw_end_us;
            bcue.open_ended = !has_explicit_end;
            bcue.seq = next_sub_bitmap_seq_++;
            bcue.bmp = std::move(composited);
            auto pos = std::upper_bound(
                pending_bitmap_subs_.begin(),
                pending_bitmap_subs_.end(),
                raw_start_us,
                [](int64_t lhs, const BitmapSubtitleCue& rhs) { return lhs < rhs.start_us; });
            pending_bitmap_subs_.insert(pos, std::move(bcue));
          }
        }
      }

      sync_subtitle_clock(clock_.now_us());
      avsubtitle_free(&sub);
    }
  }
}

}  // namespace dongwen
