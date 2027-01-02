#include "dongwen_core.h"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <new>
#include <string>

#include "hwaccel.hpp"
#include "player_engine.hpp"

struct dw_player {
  dongwen::PlayerEngine engine;
  explicit dw_player(const dw_config_t& cfg) : engine(cfg) {}
};

extern "C" {

uint32_t dw_core_abi_version(void) {
  return DONGWEN_CORE_ABI_VERSION;
}

const char* dw_core_version_string(void) {
  return "Dongwen Core 3.0.0";
}

void dw_config_init_default(dw_config_t* out_config) {
  if (!out_config) return;
  std::memset(out_config, 0, sizeof(*out_config));
  out_config->abi_version = DONGWEN_CORE_ABI_VERSION;
  out_config->hw_mode = DW_HW_AUTO;
  out_config->buffer_budget_mb = 64;
  out_config->max_output_width = 0;
  out_config->max_output_height = 0;
  out_config->audio_sample_rate = 48000;
  out_config->audio_channels = 2;
  out_config->enable_audio_clock = 1;
  out_config->open_timeout_sec = 15.0;
  out_config->hdr_output_mode = DW_HDR_OUTPUT_AUTO_PASSTHROUGH;
  out_config->tone_map_curve = DW_TONEMAP_AUTO;
}

dw_player_t* dw_player_create(const dw_config_t* config) {
  dw_config_t cfg{};
  dw_config_init_default(&cfg);
  if (config) {
    if (config->abi_version != 0 && config->abi_version != DONGWEN_CORE_ABI_VERSION) {
      return nullptr;
    }
    cfg = *config;
    cfg.abi_version = DONGWEN_CORE_ABI_VERSION;
  }
  return new (std::nothrow) dw_player(cfg);
}

void dw_player_destroy(dw_player_t* player) {
  delete player;
}

void dw_player_set_audio_callback(
    dw_player_t* player,
    dw_audio_pcm_callback_t callback,
    void* user_data) {
  if (!player) return;
  player->engine.set_audio_callback(callback, user_data);
}

void dw_player_set_frame_ready_callback(
    dw_player_t* player,
    dw_frame_ready_callback_t callback,
    void* user_data) {
  if (!player) return;
  player->engine.set_frame_ready_callback(callback, user_data);
}

int32_t dw_player_enable_native_audio(
    dw_player_t* player,
    int32_t enable) {
  if (!player) return -1;
  return player->engine.enable_native_audio(enable != 0);
}

int32_t dw_player_enable_gpu_surface(
    dw_player_t* player,
    int32_t enable) {
  if (!player) return -1;
  return player->engine.enable_gpu_surface(enable != 0);
}

int32_t dw_player_get_gpu_surface(
    const dw_player_t* player,
    dw_gpu_surface_info_t* out_info) {
  if (!player) return -1;
  return player->engine.get_gpu_surface(out_info);
}

int32_t dw_player_set_presentation_hwnd(
    dw_player_t* player,
    void* hwnd,
    void* monitor_hwnd) {
  if (!player) return -1;
  return player->engine.set_presentation_hwnd(hwnd, monitor_hwnd);
}

int32_t dw_player_set_viewport(
    dw_player_t* player,
    int32_t width,
    int32_t height,
    int32_t fit_mode) {
  if (!player) return -1;
  return player->engine.set_viewport(width, height, fit_mode);
}

int32_t dw_player_is_swapchain_active(const dw_player_t* player) {
  if (!player) return 0;
  return player->engine.is_swapchain_active();
}

int32_t dw_player_has_first_frame(const dw_player_t* player) {
  if (!player) return 0;
  return player->engine.has_first_frame();
}

int32_t dw_player_set_display_hdr_capabilities(
    dw_player_t* player,
    int32_t hdr_supported,
    double max_luminance_nits,
    double min_luminance_nits,
    double sdr_white_nits) {
  if (!player) return -1;
  return player->engine.set_display_hdr_capabilities(
      hdr_supported != 0, max_luminance_nits, min_luminance_nits, sdr_white_nits);
}

int32_t dw_player_set_hdr_output_mode(
    dw_player_t* player,
    int32_t hdr_output_mode) {
  if (!player) return -1;
  return player->engine.set_hdr_output_mode(hdr_output_mode);
}

int32_t dw_player_set_tone_map_curve(
    dw_player_t* player,
    int32_t tone_map_curve) {
  if (!player) return -1;
  return player->engine.set_tone_map_curve(tone_map_curve);
}

int32_t dw_player_open(
    dw_player_t* player,
    const char* uri,
    const char* headers_crlf,
    int64_t start_at_us,
    int32_t auto_play) {
  if (!player) return -1;
  return player->engine.open(uri, headers_crlf, start_at_us, auto_play);
}

int32_t dw_player_open_async(
    dw_player_t* player,
    const char* uri,
    const char* headers_crlf,
    int64_t start_at_us,
    int32_t auto_play) {
  if (!player) return -1;
  return player->engine.open_async(uri, headers_crlf, start_at_us, auto_play);
}

void dw_player_close(dw_player_t* player) {
  if (!player) return;
  player->engine.close();
}

int32_t dw_player_play(dw_player_t* player) {
  return player ? player->engine.play() : -1;
}

int32_t dw_player_pause(dw_player_t* player) {
  return player ? player->engine.pause() : -1;
}

int32_t dw_player_seek(dw_player_t* player, int64_t position_us) {
  return player ? player->engine.seek(position_us) : -1;
}

int32_t dw_player_set_rate(dw_player_t* player, double rate) {
  return player ? player->engine.set_rate(rate) : -1;
}

int32_t dw_player_set_volume(dw_player_t* player, double volume_0_to_100) {
  return player ? player->engine.set_volume(volume_0_to_100) : -1;
}

int32_t dw_player_set_hw_mode(dw_player_t* player, int32_t hw_mode) {
  return player ? player->engine.set_hw_mode(hw_mode) : -1;
}

int32_t dw_player_set_subtitle_delay(dw_player_t* player, double delay_sec) {
  return player ? player->engine.set_subtitle_delay(delay_sec) : -1;
}

int32_t dw_player_select_track(
    dw_player_t* player,
    int32_t track_type,
    int32_t stream_index) {
  return player ? player->engine.select_track(track_type, stream_index) : -1;
}

int32_t dw_player_get_title_count(const dw_player_t* player) {
  return player ? player->engine.title_count() : 0;
}

int32_t dw_player_get_title_info(
    const dw_player_t* player,
    int32_t index,
    dw_title_info_t* out_info) {
  return player ? player->engine.title_info(index, out_info) : -1;
}

int32_t dw_player_get_active_title(const dw_player_t* player) {
  return player ? player->engine.active_title() : 0;
}

int32_t dw_player_select_title(dw_player_t* player, int32_t title_index) {
  return player ? player->engine.select_title(title_index) : -1;
}

int32_t dw_player_get_chapter_count(const dw_player_t* player) {
  return player ? player->engine.chapter_count() : 0;
}

int32_t dw_player_get_chapter_info(
    const dw_player_t* player,
    int32_t index,
    dw_chapter_info_t* out_info) {
  return player ? player->engine.chapter_info(index, out_info) : -1;
}

int32_t dw_player_get_state(const dw_player_t* player) {
  return player ? player->engine.state() : static_cast<int32_t>(DW_STATE_IDLE);
}

int64_t dw_player_get_position_us(const dw_player_t* player) {
  return player ? player->engine.position_us() : 0;
}

int64_t dw_player_get_duration_us(const dw_player_t* player) {
  return player ? player->engine.duration_us() : 0;
}

int64_t dw_player_get_buffered_us(const dw_player_t* player) {
  return player ? player->engine.buffered_us() : 0;
}

int32_t dw_player_get_track_count(const dw_player_t* player) {
  return player ? player->engine.track_count() : 0;
}

int32_t dw_player_get_track_info(
    const dw_player_t* player,
    int32_t index,
    dw_track_info_t* out_info) {
  return player ? player->engine.track_info(index, out_info) : -1;
}

int32_t dw_player_get_video_info(
    const dw_player_t* player,
    dw_video_info_t* out_info) {
  return player ? player->engine.video_info(out_info) : -1;
}

int32_t dw_player_get_active_subtitle(
    const dw_player_t* player,
    char* out_buf,
    int32_t buf_size) {
  return player ? player->engine.active_subtitle(out_buf, buf_size) : -1;
}

int32_t dw_player_copy_active_subtitle_bitmap(
    const dw_player_t* player,
    uint8_t* out_rgba,
    int32_t buf_bytes,
    dw_subtitle_bitmap_t* out_meta) {
  return player ? player->engine.copy_active_subtitle_bitmap(out_rgba, buf_bytes, out_meta) : -1;
}

int32_t dw_player_poll_event(
    dw_player_t* player,
    dw_event_t* out_event) {
  return player ? player->engine.poll_event(out_event) : 0;
}

int32_t dw_player_copy_video_frame(
    const dw_player_t* player,
    uint8_t* out_rgba,
    int32_t buf_bytes,
    dw_frame_view_t* out_meta) {
  return player ? player->engine.copy_video_frame(out_rgba, buf_bytes, out_meta) : -1;
}

int32_t dw_player_capture_low_res_rgba(
    const dw_player_t* player,
    int32_t target_width,
    int32_t target_height,
    uint8_t* out_rgba,
    int32_t buf_bytes) {
  return player
             ? player->engine.capture_low_res_rgba(target_width, target_height, out_rgba, buf_bytes)
             : -1;
}

int32_t dw_core_probe_hw_backends(char* out_buf, int32_t buf_size) {
  if (!out_buf || buf_size <= 0) return -1;
  const std::string list = dongwen::probe_available_hw_backends();
  std::snprintf(out_buf, static_cast<size_t>(buf_size), "%s", list.c_str());
  return static_cast<int32_t>(std::min<size_t>(list.size(), static_cast<size_t>(buf_size - 1)));
}

}  // extern "C"
