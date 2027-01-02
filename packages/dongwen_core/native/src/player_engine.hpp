#ifndef DONGWEN_CORE_PLAYER_ENGINE_HPP_
#define DONGWEN_CORE_PLAYER_ENGINE_HPP_

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

#include "clock.hpp"
#include "dongwen_core.h"
#include "event_queue.hpp"
#include "frame_buffer.hpp"
#include "hdr_dovi_metadata.hpp"
#include "hwaccel.hpp"
#include "iso_bluray.hpp"
#include "packet_queue.hpp"
#include "subtitle_bitmap.hpp"
#ifdef _WIN32
#include "audio_sink_wasapi.hpp"
#include "d3d11_video_renderer.hpp"
#elif defined(__ANDROID__)
#include "audio_sink_aaudio.hpp"
#include "egl_gles_video_renderer.hpp"
#elif defined(__APPLE__)
#include "audio_sink_audiounit.hpp"
#include "metal_edr_video_renderer.hpp"
#endif

namespace dongwen {

class PlayerEngine {
 public:
  explicit PlayerEngine(const dw_config_t& cfg);
  ~PlayerEngine();

  PlayerEngine(const PlayerEngine&) = delete;
  PlayerEngine& operator=(const PlayerEngine&) = delete;

  void set_audio_callback(dw_audio_pcm_callback_t cb, void* user_data);
  void set_frame_ready_callback(dw_frame_ready_callback_t cb, void* user_data);
  int32_t enable_native_audio(bool enable);
  int32_t enable_gpu_surface(bool enable);
  int32_t get_gpu_surface(dw_gpu_surface_info_t* out_info) const;

  int32_t set_presentation_hwnd(void* hwnd, void* monitor_hwnd);
  int32_t set_viewport(int32_t width, int32_t height, int32_t fit_mode);
  int32_t is_swapchain_active() const;
  int32_t has_first_frame() const { return first_frame_rendered_.load() ? 1 : 0; }
  int32_t set_display_hdr_capabilities(
      bool hdr_supported,
      double max_nits,
      double min_nits,
      double sdr_white_nits);
  int32_t set_hdr_output_mode(int32_t hdr_output_mode);
  int32_t set_tone_map_curve(int32_t tone_map_curve);

  int32_t open(const char* uri, const char* headers_crlf, int64_t start_at_us, int32_t auto_play);
  int32_t open_async(const char* uri, const char* headers_crlf, int64_t start_at_us, int32_t auto_play);
  void close();

  int32_t play();
  int32_t pause();
  int32_t seek(int64_t position_us);
  int32_t set_rate(double rate);
  int32_t set_volume(double volume_0_to_100);
  int32_t set_hw_mode(int32_t hw_mode);
  int32_t set_subtitle_delay(double delay_sec);
  int32_t select_track(int32_t track_type, int32_t stream_index);

  // Blu-ray / 4K UHD ISO Titles & Container Chapters
  int32_t title_count() const;
  int32_t title_info(int32_t index, dw_title_info_t* out_info) const;
  int32_t active_title() const { return active_title_idx_.load(); }
  int32_t select_title(int32_t title_index);

  int32_t chapter_count() const;
  int32_t chapter_info(int32_t index, dw_chapter_info_t* out_info) const;

  int32_t state() const { return static_cast<int32_t>(state_.load()); }
  int64_t position_us() const;
  int64_t duration_us() const { return duration_us_.load(); }
  int64_t buffered_us() const;

  int32_t track_count() const;
  int32_t track_info(int32_t index, dw_track_info_t* out_info) const;
  int32_t video_info(dw_video_info_t* out_info) const;
  int32_t active_subtitle(char* out_buf, int32_t buf_size) const;
  int32_t copy_active_subtitle_bitmap(
      uint8_t* out_rgba,
      int32_t buf_bytes,
      dw_subtitle_bitmap_t* out_meta) const;
  int32_t poll_event(dw_event_t* out_event);

  int32_t copy_video_frame(uint8_t* out_rgba, int32_t buf_bytes, dw_frame_view_t* out_meta) const;
  int32_t capture_low_res_rgba(int32_t tw, int32_t th, uint8_t* out_rgba, int32_t buf_bytes) const;

 private:
  struct OpenCommand {
    uint64_t gen = 0;
    std::string uri;
    std::string headers;
    int64_t start_at_us = 0;
    int32_t auto_play = 1;
    int32_t iso_title_index = 0;
    bool is_title_switch = false;
    bool is_close = false;
  };

  struct SubtitleCue {
    int64_t start_us = 0;
    int64_t end_us = 0;
    std::string text;
  };

  struct BitmapSubtitleCue {
    int64_t start_us = 0;
    int64_t end_us = 0;
    bool open_ended = false;
    uint64_t seq = 0;
    RgbaSubtitleBitmap bmp;
  };

  struct CachedSubtitlePacket {
    int32_t stream_index = -1;
    int64_t pts_us = 0;
    size_t bytes = 0;
    AVPacket* pkt = nullptr;
  };

  static int interrupt_callback(void* opaque);

  void cmd_loop();
  int32_t open_internal(
      const char* uri,
      const char* headers_crlf,
      int64_t start_at_us,
      int32_t auto_play,
      int32_t requested_title_index,
      bool reuse_open_iso,
      uint64_t expected_gen);

  void set_state(dw_state_t next, const std::string& msg = "");
  void stop_session_locked(bool close_iso_disc = true);
  void start_threads();
  void stop_threads();

  bool open_decoder_for_stream(
      int32_t stream_index,
      AVMediaType media_type,
      AVCodecContext** out_ctx,
      HwBackendChoice* out_hw,
      bool allow_hw);

  void update_video_info_locked(
      const AVStream* vstream,
      const AVCodecContext* vctx,
      const HwBackendChoice& hw,
      const AVFrame* frame,
      bool gpu_zero_copy);

  void notify_frame_ready(int32_t w, int32_t h, int64_t pts_us, uint64_t seq);

  void demux_loop();
  void video_loop();
  void audio_loop();
  void subtitle_loop();

  void sync_subtitle_clock(int64_t clock_pts_us);
  void clear_subtitle_packet_cache_locked();
  bool replay_cached_subtitle_packets(int32_t stream_index, int64_t around_pts_us);

  dw_config_t config_{};
  std::atomic<dw_state_t> state_{DW_STATE_IDLE};
  std::atomic<bool> abort_req_{false};
  std::atomic<bool> quit_req_{false};
  std::atomic<bool> paused_{true};
  std::atomic<bool> seek_req_{false};
  std::atomic<int64_t> seek_target_us_{0};
  std::atomic<int64_t> open_deadline_ms_{0};
  std::atomic<int64_t> duration_us_{0};
  std::atomic<int64_t> stream_start_offset_us_{0};
  std::atomic<double> volume_{1.0};
  std::atomic<double> subtitle_delay_sec_{0.0};
  std::atomic<int32_t> hw_mode_{DW_HW_AUTO};
  std::atomic<int32_t> hdr_format_{DW_HDR_NONE};
  std::atomic<int32_t> hdr_output_mode_{DW_HDR_OUTPUT_AUTO_PASSTHROUGH};
  std::atomic<int32_t> tone_map_curve_{DW_TONEMAP_AUTO};

  std::atomic<bool> video_eof_{false};
  std::atomic<bool> audio_eof_{false};
  std::atomic<bool> has_video_stream_{false};
  std::atomic<bool> has_audio_stream_{false};
  std::atomic<bool> is_iso_session_{false};
  std::atomic<int32_t> active_title_idx_{0};
  std::atomic<bool> first_frame_rendered_{false};
  std::atomic<bool> display_hdr_supported_{false};
  std::atomic<double> display_max_nits_{203.0};
  std::atomic<double> display_min_nits_{0.05};
  std::atomic<double> display_sdr_white_nits_{203.0};

  std::atomic<int32_t> video_stream_idx_{-1};
  std::atomic<int32_t> audio_stream_idx_{-1};
  std::atomic<int32_t> sub_stream_idx_{-1};

  // Async command runner
  std::atomic<uint64_t> open_gen_{0};
  std::atomic<bool> cmd_quit_{false};
  std::mutex cmd_mu_;
  std::condition_variable cmd_cv_;
  std::deque<OpenCommand> cmd_q_;
  std::thread cmd_thread_;

  mutable std::mutex api_mu_;
  mutable std::mutex audio_cb_mu_;
  mutable std::mutex frame_cb_mu_;
  mutable std::mutex sub_mu_;
  mutable std::mutex info_mu_;

  mutable std::mutex video_dec_mu_;
  mutable std::mutex audio_dec_mu_;
  mutable std::mutex sub_dec_mu_;

  dw_audio_pcm_callback_t audio_cb_{nullptr};
  void* audio_cb_user_{nullptr};
  bool native_audio_enabled_{false};

  dw_frame_ready_callback_t frame_cb_{nullptr};
  void* frame_cb_user_{nullptr};

#ifdef _WIN32
  WasapiAudioSink wasapi_sink_;
  mutable std::unique_ptr<D3D11VideoRenderer> d3d11_renderer_;
#elif defined(__ANDROID__)
  AAudioSink aaudio_sink_;
  mutable std::unique_ptr<EglGlesVideoRenderer> egl_renderer_;
#elif defined(__APPLE__)
  AudioUnitSink audiounit_sink_;
  mutable std::unique_ptr<MetalEdrVideoRenderer> metal_renderer_;
#endif
  std::atomic<bool> gpu_surface_enabled_{false};

  // Blu-ray / 4K UHD ISO virtual disc state
  std::string current_uri_;
  std::string current_headers_;
  std::unique_ptr<IsoBlurayDisc> iso_disc_;
  AVIOContext* iso_title_avio_{nullptr};

  AVFormatContext* fmt_ctx_{nullptr};
  AVCodecContext* video_ctx_{nullptr};
  AVCodecContext* audio_ctx_{nullptr};
  AVCodecContext* sub_ctx_{nullptr};
  HwBackendChoice video_hw_{};
  StaticHdrMetadata static_hdr_meta_{};

  AVRational video_tb_{1, 1000};
  AVRational audio_tb_{1, 1000};
  AVRational sub_tb_{1, 1000};

  PacketQueue video_q_;
  PacketQueue audio_q_;
  PacketQueue sub_q_;
  MediaClock clock_;
  FrameBuffer frame_buf_;
  EventQueue events_;

  std::vector<dw_track_info_t> tracks_;
  std::vector<dw_title_info_t> titles_;
  std::vector<dw_chapter_info_t> chapters_;
  dw_video_info_t video_info_{};

  std::string active_sub_text_;
  std::vector<SubtitleCue> active_text_cues_;
  std::deque<SubtitleCue> pending_subs_;

  BitmapSubtitleCue active_sub_bitmap_;
  std::deque<BitmapSubtitleCue> pending_bitmap_subs_;
  uint64_t next_sub_bitmap_seq_{1};

  mutable std::mutex sub_cache_mu_;
  std::deque<CachedSubtitlePacket> sub_pkt_cache_;
  size_t sub_pkt_cache_bytes_{0};

  std::atomic<int64_t> video_seek_floor_us_{0};
  std::atomic<int64_t> audio_seek_floor_us_{0};
  std::atomic<uint64_t> playback_serial_{1};

  std::thread demux_thread_;
  std::thread video_thread_;
  std::thread audio_thread_;
  std::thread sub_thread_;

  std::mutex pause_mu_;
  std::condition_variable pause_cv_;
};

}  // namespace dongwen

#endif  // DONGWEN_CORE_PLAYER_ENGINE_HPP_
