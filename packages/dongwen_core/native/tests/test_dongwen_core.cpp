#include <atomic>
#include <cassert>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <string>
#include <thread>
#include <vector>

#include "dongwen_core.h"

namespace {

int g_failures = 0;

#define CHECK(cond, msg)                                                                   \
  do {                                                                                     \
    if (!(cond)) {                                                                         \
      std::cerr << "[FAIL] " << __FILE__ << ":" << __LINE__ << " " << (msg) << std::endl; \
      ++g_failures;                                                                        \
    }                                                                                      \
  } while (0)

struct AudioStats {
  std::atomic<int64_t> callbacks{0};
  std::atomic<int64_t> frames{0};
  std::atomic<int64_t> last_pts_us{-1};
  std::atomic<int32_t> channels{0};
  std::atomic<int32_t> sample_rate{0};
};

struct FramePushStats {
  std::atomic<int64_t> pushes{0};
  std::atomic<int32_t> width{0};
  std::atomic<int32_t> height{0};
  std::atomic<uint64_t> seq{0};
};

void on_audio_pcm(
    const int16_t* pcm,
    int32_t frame_count,
    int32_t channels,
    int32_t sample_rate,
    int64_t pts_us,
    void* user_data) {
  auto* stats = static_cast<AudioStats*>(user_data);
  if (!stats || !pcm || frame_count <= 0) return;
  stats->callbacks.fetch_add(1);
  stats->frames.fetch_add(frame_count);
  stats->channels.store(channels);
  stats->sample_rate.store(sample_rate);
  stats->last_pts_us.store(pts_us);
  const int64_t dur_us =
      (static_cast<int64_t>(frame_count) * 1000000LL) / (sample_rate > 0 ? sample_rate : 48000);
  if (dur_us > 0) {
    std::this_thread::sleep_for(std::chrono::microseconds(dur_us));
  }
}

void on_frame_ready(
    int32_t width,
    int32_t height,
    int64_t /*pts_us*/,
    uint64_t frame_seq,
    void* user_data) {
  auto* stats = static_cast<FramePushStats*>(user_data);
  if (!stats) return;
  stats->pushes.fetch_add(1);
  stats->width.store(width);
  stats->height.store(height);
  stats->seq.store(frame_seq);
}

void test_abi_and_probe() {
  CHECK(dw_core_abi_version() == DONGWEN_CORE_ABI_VERSION, "ABI version mismatch");
  const char* ver = dw_core_version_string();
  CHECK(ver != nullptr && std::strstr(ver, "Dongwen Core 2.") != nullptr, "Version string invalid");

  char hw_buf[256]{};
  const int32_t hw_len = dw_core_probe_hw_backends(hw_buf, sizeof(hw_buf));
  CHECK(hw_len >= 0, "HW backend probe returned error");
  std::cout << "[INFO] " << ver << " | probed HW backends: "
            << (hw_buf[0] ? hw_buf : "(none)") << std::endl;

  dw_config_t bad_cfg{};
  dw_config_init_default(&bad_cfg);
  bad_cfg.abi_version = 9999;
  CHECK(dw_player_create(&bad_cfg) == nullptr, "Bad ABI version must fail creation");
}

void test_media_playback(const char* media_path) {
  dw_config_t cfg{};
  dw_config_init_default(&cfg);
  cfg.hw_mode = DW_HW_FORCE_SW;
  cfg.buffer_budget_mb = 32;
  cfg.max_output_width = 640;
  cfg.max_output_height = 360;

  dw_player_t* p = dw_player_create(&cfg);
  CHECK(p != nullptr, "dw_player_create failed");
  if (!p) return;

  AudioStats audio_stats;
  FramePushStats frame_stats;
  dw_player_set_audio_callback(p, &on_audio_pcm, &audio_stats);
  dw_player_set_frame_ready_callback(p, &on_frame_ready, &frame_stats);

  // 1. Missing file fails gracefully.
  CHECK(dw_player_open(p, "/nonexistent/dongwen_missing.mkv", nullptr, 0, 1) < 0,
        "Missing file should return error");
  CHECK(dw_player_get_state(p) == DW_STATE_ERROR, "State should be ERROR on missing file");

  // 2. Non-blocking async open returns immediately and emits DW_EVENT_OPENED.
  const auto t0 = std::chrono::steady_clock::now();
  const int32_t async_rc = dw_player_open_async(p, media_path, nullptr, 0, 1);
  const auto open_call_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                                std::chrono::steady_clock::now() - t0)
                                .count();
  CHECK(async_rc == 0, "dw_player_open_async failed");
  CHECK(open_call_ms < 200, "dw_player_open_async must not block caller");

  bool opened_event = false;
  for (int i = 0; i < 80 && !opened_event; ++i) {
    dw_event_t ev{};
    while (dw_player_poll_event(p, &ev) == 1) {
      if (ev.type == DW_EVENT_OPENED) opened_event = true;
    }
    if (!opened_event) std::this_thread::sleep_for(std::chrono::milliseconds(15));
  }
  CHECK(opened_event, "Expected DW_EVENT_OPENED from async open");
  if (!opened_event) {
    dw_player_destroy(p);
    return;
  }

  const int64_t dur_us = dw_player_get_duration_us(p);
  CHECK(dur_us >= 1500000, "Expected duration >= 1.5s");
  std::cout << "[INFO] Async-opened " << media_path << " in " << open_call_ms
            << "ms (call time) | duration_ms=" << (dur_us / 1000) << std::endl;

  // 3. Verify tracks.
  const int32_t tc = dw_player_get_track_count(p);
  CHECK(tc >= 2, "Expected at least video + audio tracks");
  int video_tracks = 0;
  int audio_tracks = 0;
  int sub_tracks = 0;
  int first_sub_idx = -1;
  int second_audio_idx = -1;
  for (int32_t i = 0; i < tc; ++i) {
    dw_track_info_t t{};
    CHECK(dw_player_get_track_info(p, i, &t) == 0, "track_info failed");
    if (t.type == DW_TRACK_VIDEO) ++video_tracks;
    if (t.type == DW_TRACK_AUDIO) {
      ++audio_tracks;
      if (audio_tracks == 2) second_audio_idx = t.stream_index;
    }
    if (t.type == DW_TRACK_SUBTITLE) {
      ++sub_tracks;
      if (first_sub_idx < 0) first_sub_idx = t.stream_index;
    }
  }
  CHECK(video_tracks >= 1, "Expected >= 1 video track");
  CHECK(audio_tracks >= 1, "Expected >= 1 audio track");

  // 4. Verify push frame-ready callback fires (zero polling).
  for (int i = 0; i < 60 && frame_stats.pushes.load() == 0; ++i) {
    std::this_thread::sleep_for(std::chrono::milliseconds(20));
  }
  CHECK(frame_stats.pushes.load() >= 1, "Expected frame_ready push callback");
  CHECK(frame_stats.width.load() == 640 && frame_stats.height.load() == 360,
        "Unexpected pushed frame dimensions");

  // 5. Verify CPU RGBA copy & low-res AI capture.
  std::vector<uint8_t> rgba(640 * 360 * 4);
  dw_frame_view_t meta{};
  CHECK(dw_player_copy_video_frame(p, rgba.data(), static_cast<int32_t>(rgba.size()), &meta) == 1,
        "copy_video_frame failed");
  std::vector<uint8_t> low_res(256 * 144 * 4);
  CHECK(dw_player_capture_low_res_rgba(p, 256, 144, low_res.data(),
                                       static_cast<int32_t>(low_res.size())) == 1,
        "Low-res RGBA capture failed");
  CHECK(low_res[3] == 255, "Low-res RGBA alpha must be opaque");

  // 6. Verify video info.
  dw_video_info_t vi{};
  CHECK(dw_player_get_video_info(p, &vi) == 0, "video_info failed");
  CHECK(std::strstr(vi.pipeline_label, "Dongwen Core") != nullptr,
        "pipeline_label should be branded Dongwen Core");

  // 7. Verify audio PCM & WSOLA 2.0x pitch-preserving tempo stretching.
  for (int i = 0; i < 40 && audio_stats.callbacks.load() == 0; ++i) {
    std::this_thread::sleep_for(std::chrono::milliseconds(25));
  }
  CHECK(audio_stats.callbacks.load() > 0, "Expected audio PCM callbacks");
  CHECK(dw_player_set_rate(p, 2.0) == 0, "set_rate(2.0) failed");
  const int64_t frames_before = audio_stats.frames.load();
  std::this_thread::sleep_for(std::chrono::milliseconds(160));
  CHECK(audio_stats.frames.load() > frames_before, "WSOLA 2.0x tempo should continue emitting PCM");
  CHECK(dw_player_set_rate(p, 1.0) == 0, "set_rate(1.0) failed");

  // 8. Verify subtitle decode.
  if (sub_tracks > 0) {
    char sub_buf[512]{};
    bool got_sub = false;
    for (int i = 0; i < 40; ++i) {
      if (dw_player_get_active_subtitle(p, sub_buf, sizeof(sub_buf)) > 0) {
        got_sub = true;
        break;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(25));
    }
    CHECK(got_sub, "Expected decoded embedded subtitle cue");
    std::cout << "[INFO] Decoded subtitle: " << sub_buf << std::endl;
  }

  // 9. Pause freezes clock + Seek moves accurately.
  CHECK(dw_player_pause(p) == 0, "pause failed");
  CHECK(dw_player_get_state(p) == DW_STATE_PAUSED, "Expected PAUSED state");
  const int64_t paused_pos_a = dw_player_get_position_us(p);
  std::this_thread::sleep_for(std::chrono::milliseconds(120));
  CHECK(dw_player_get_position_us(p) == paused_pos_a, "Clock must not advance while paused");

  const int64_t seek_target = dur_us / 2;
  CHECK(dw_player_seek(p, seek_target) == 0, "seek failed");
  std::this_thread::sleep_for(std::chrono::milliseconds(150));
  const int64_t after_seek = dw_player_get_position_us(p);
  CHECK(after_seek >= seek_target - 500000 && after_seek <= seek_target + 500000,
        "Position after seek out of range");

  if (first_sub_idx >= 0) {
    CHECK(dw_player_select_track(p, DW_TRACK_SUBTITLE, first_sub_idx) == 0, "select sub failed");
    CHECK(dw_player_select_track(p, DW_TRACK_SUBTITLE, -1) == 0, "disable sub failed");
  }
  if (second_audio_idx >= 0) {
    CHECK(dw_player_select_track(p, DW_TRACK_AUDIO, second_audio_idx) == 0, "select audio 2 failed");
  }

  dw_player_close(p);
  CHECK(dw_player_get_state(p) == DW_STATE_IDLE, "State should be IDLE after close");
  dw_player_destroy(p);
}

}  // namespace

int main(int argc, char** argv) {
  test_abi_and_probe();
  const char* sample = (argc >= 2) ? argv[1] : std::getenv("DONGWEN_TEST_MEDIA");
  if (sample && sample[0] != '\0') {
    test_media_playback(sample);
  } else {
    std::cout << "[WARN] No sample media provided; skipping playback integration test" << std::endl;
  }

  if (g_failures == 0) {
    std::cout << "[PASS] All Dongwen Core v2 tests passed!" << std::endl;
    return 0;
  }
  std::cerr << "[FAIL] " << g_failures << " check(s) failed." << std::endl;
  return 1;
}
