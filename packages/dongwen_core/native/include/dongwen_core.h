#ifndef DONGWEN_CORE_H_
#define DONGWEN_CORE_H_

#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
#  ifdef DONGWEN_CORE_EXPORTS
#    define DW_API __declspec(dllexport)
#  else
#    define DW_API __declspec(dllimport)
#  endif
#else
#  define DW_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define DONGWEN_CORE_ABI_VERSION 1u

typedef struct dw_player dw_player_t;

typedef enum dw_state {
  DW_STATE_IDLE = 0,
  DW_STATE_OPENING = 1,
  DW_STATE_BUFFERING = 2,
  DW_STATE_PLAYING = 3,
  DW_STATE_PAUSED = 4,
  DW_STATE_SEEKING = 5,
  DW_STATE_ENDED = 6,
  DW_STATE_ERROR = 7,
} dw_state_t;

typedef enum dw_track_type {
  DW_TRACK_VIDEO = 0,
  DW_TRACK_AUDIO = 1,
  DW_TRACK_SUBTITLE = 2,
} dw_track_type_t;

typedef enum dw_hdr_format {
  DW_HDR_NONE = 0,
  DW_HDR_HLG = 1,
  DW_HDR_HDR10 = 2,
  DW_HDR_HDR10_PLUS = 3,
  DW_HDR_DOVI_P5 = 4,
  DW_HDR_DOVI_P7 = 5,
  DW_HDR_DOVI_P8 = 6,
  DW_HDR_DOVI_OTHER = 7,
} dw_hdr_format_t;

typedef enum dw_hw_mode {
  DW_HW_AUTO = 0,
  DW_HW_FORCE_HW = 1,
  DW_HW_FORCE_SW = 2,
} dw_hw_mode_t;

typedef enum dw_event_type {
  DW_EVENT_NONE = 0,
  DW_EVENT_STATE_CHANGED = 1,
  DW_EVENT_TRACKS_CHANGED = 2,
  DW_EVENT_VIDEO_INFO_CHANGED = 3,
  DW_EVENT_SUBTITLE_UPDATED = 4,
  DW_EVENT_COMPLETED = 5,
  DW_EVENT_WARNING = 6,
  DW_EVENT_FATAL_ERROR = 7,
} dw_event_type_t;

typedef struct dw_config {
  uint32_t abi_version;
  int32_t hw_mode;            /* dw_hw_mode_t */
  int32_t buffer_budget_mb;   /* total demux queue budget, e.g. 64 */
  int32_t max_output_width;   /* 0 = native resolution */
  int32_t max_output_height;  /* 0 = native resolution */
  int32_t audio_sample_rate;  /* 0 = 48000 */
  int32_t audio_channels;     /* 0 = 2 (stereo) */
  int32_t enable_audio_clock; /* 1 = audio master when sink active */
  double open_timeout_sec;    /* 0 = 15.0s */
} dw_config_t;

typedef struct dw_track_info {
  int32_t stream_index;
  int32_t type; /* dw_track_type_t */
  char title[128];
  char language[32];
  char codec[64];
  int32_t channels;
  int32_t sample_rate;
  int32_t width;
  int32_t height;
  int32_t bit_depth;
  int32_t is_default;
  int32_t is_bitmap;
} dw_track_info_t;

typedef struct dw_video_info {
  int32_t width;
  int32_t height;
  double frame_rate;
  int32_t bit_depth;
  int32_t hdr_format; /* dw_hdr_format_t */
  int32_t is_software_decode;
  char color_info[64];
  char decoder_label[64];
  char pipeline_label[96];
} dw_video_info_t;

typedef struct dw_event {
  int32_t type;      /* dw_event_type_t */
  int32_t code;      /* e.g. dw_state_t or error code */
  int64_t timestamp_us;
  char message[256];
} dw_event_t;

typedef struct dw_frame_view {
  const uint8_t* data; /* packed RGBA8888 */
  int32_t width;
  int32_t height;
  int32_t stride;
  int64_t pts_us;
  uint64_t frame_seq;
} dw_frame_view_t;

/**
 * Optional native audio output callback.
 * Called on the audio decode thread with interleaved signed 16-bit PCM.
 * Implementations should be non-blocking or write into a ring buffer.
 */
typedef void (*dw_audio_pcm_callback_t)(
    const int16_t* pcm_samples,
    int32_t frame_count,
    int32_t channels,
    int32_t sample_rate,
    int64_t pts_us,
    void* user_data);

DW_API uint32_t dw_core_abi_version(void);
DW_API const char* dw_core_version_string(void);
DW_API void dw_config_init_default(dw_config_t* out_config);

DW_API dw_player_t* dw_player_create(const dw_config_t* config);
DW_API void dw_player_destroy(dw_player_t* player);

DW_API void dw_player_set_audio_callback(
    dw_player_t* player,
    dw_audio_pcm_callback_t callback,
    void* user_data);

/**
 * Enables or disables the built-in platform native audio output sink
 * (e.g. WASAPI on Windows). Returns 0 on success, -1 if unavailable.
 */
DW_API int32_t dw_player_enable_native_audio(
    dw_player_t* player,
    int32_t enable);

/**
 * Opens a local file or HTTP(S) media URL.
 * headers_crlf: optional "Key: Value\r\nKey2: Value2\r\n" string (may be NULL).
 * start_at_us: optional initial seek position in microseconds (0 = start).
 * auto_play: 1 to start playing immediately, 0 to pause after preroll.
 */
DW_API int32_t dw_player_open(
    dw_player_t* player,
    const char* uri,
    const char* headers_crlf,
    int64_t start_at_us,
    int32_t auto_play);

DW_API void dw_player_close(dw_player_t* player);

DW_API int32_t dw_player_play(dw_player_t* player);
DW_API int32_t dw_player_pause(dw_player_t* player);
DW_API int32_t dw_player_seek(dw_player_t* player, int64_t position_us);
DW_API int32_t dw_player_set_rate(dw_player_t* player, double rate);
DW_API int32_t dw_player_set_volume(dw_player_t* player, double volume_0_to_100);
DW_API int32_t dw_player_set_hw_mode(dw_player_t* player, int32_t hw_mode);
DW_API int32_t dw_player_set_subtitle_delay(dw_player_t* player, double delay_sec);

DW_API int32_t dw_player_select_track(
    dw_player_t* player,
    int32_t track_type,
    int32_t stream_index); /* -1 disables subtitle track */

DW_API int32_t dw_player_get_state(const dw_player_t* player);
DW_API int64_t dw_player_get_position_us(const dw_player_t* player);
DW_API int64_t dw_player_get_duration_us(const dw_player_t* player);
DW_API int64_t dw_player_get_buffered_us(const dw_player_t* player);

DW_API int32_t dw_player_get_track_count(const dw_player_t* player);
DW_API int32_t dw_player_get_track_info(
    const dw_player_t* player,
    int32_t index,
    dw_track_info_t* out_info);

DW_API int32_t dw_player_get_video_info(
    const dw_player_t* player,
    dw_video_info_t* out_info);

/**
 * Copies active subtitle UTF-8 text into out_buf (NUL-terminated).
 * Returns length written (excluding NUL), or 0 if no active cue.
 */
DW_API int32_t dw_player_get_active_subtitle(
    const dw_player_t* player,
    char* out_buf,
    int32_t buf_size);

/**
 * Pops next queued event (non-blocking).
 * Returns 1 if an event was written to out_event, 0 if queue empty.
 */
DW_API int32_t dw_player_poll_event(
    dw_player_t* player,
    dw_event_t* out_event);

/**
 * Copies the latest decoded RGBA8888 frame into caller-owned buffer.
 * Returns 1 on success, 0 if no frame yet, -1 if buffer too small.
 * If out_meta != NULL, fills width/height/stride/pts_us/frame_seq (data = out_rgba).
 */
DW_API int32_t dw_player_copy_video_frame(
    const dw_player_t* player,
    uint8_t* out_rgba,
    int32_t buf_bytes,
    dw_frame_view_t* out_meta);

/**
 * Captures a low-resolution RGBA8888 frame (e.g. 256x144) for AI danmaku mask.
 * Returns 1 on success, 0 if no decoded frame available, < 0 on error.
 */
DW_API int32_t dw_player_capture_low_res_rgba(
    const dw_player_t* player,
    int32_t target_width,
    int32_t target_height,
    uint8_t* out_rgba,
    int32_t buf_bytes);

/**
 * Returns a human-readable list of hardware decode backends probed on this host.
 */
DW_API int32_t dw_core_probe_hw_backends(char* out_buf, int32_t buf_size);

#ifdef __cplusplus
}
#endif

#endif /* DONGWEN_CORE_H_ */
