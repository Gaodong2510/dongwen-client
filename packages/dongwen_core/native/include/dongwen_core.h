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

#define DONGWEN_CORE_ABI_VERSION 3u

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

typedef enum dw_hdr_output_mode {
  DW_HDR_OUTPUT_AUTO_PASSTHROUGH = 0,  /* Native 10/16-bit HDR passthrough on HDR display; tone-map on SDR */
  DW_HDR_OUTPUT_FORCE_PASSTHROUGH = 1, /* Force native PQ / scRGB HDR signal passthrough */
  DW_HDR_OUTPUT_FORCE_TONEMAP = 2,     /* Force dynamic HDR -> SDR tone-mapping */
} dw_hdr_output_mode_t;

typedef enum dw_tone_map_curve {
  DW_TONEMAP_AUTO = 0,     /* Dynamic ITU-R BT.2446a + Dolby Vision RPU L1/L2 knee */
  DW_TONEMAP_BT2446A = 1,  /* ITU-R BT.2446 Method A reference perceptual knee */
  DW_TONEMAP_SPLINE = 2,   /* Hermite spline highlight roll-off (preserves mid-tones 1:1) */
  DW_TONEMAP_HABLE = 3,    /* Hable / Uncharted 2 filmic curve */
  DW_TONEMAP_REINHARD = 4, /* Extended luminance Reinhard curve */
} dw_tone_map_curve_t;

typedef enum dw_video_fit_mode {
  DW_FIT_CONTAIN = 0,
  DW_FIT_COVER = 1,
  DW_FIT_FILL = 2,
  DW_FIT_WIDTH = 3,
  DW_FIT_HEIGHT = 4,
} dw_video_fit_mode_t;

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
  DW_EVENT_OPENED = 8,
  DW_EVENT_TITLES_CHANGED = 9,
  DW_EVENT_CHAPTERS_CHANGED = 10,
  DW_EVENT_FIRST_FRAME_RENDERED = 11,
  DW_EVENT_SUBTITLE_BITMAP_UPDATED = 12,
} dw_event_type_t;

typedef struct dw_config {
  uint32_t abi_version;
  int32_t hw_mode;            /* dw_hw_mode_t */
  int32_t buffer_budget_mb;   /* total demux queue budget, e.g. 64 */
  int32_t max_output_width;   /* 0 = native resolution (recommended for GPU zero-copy) */
  int32_t max_output_height;  /* 0 = native resolution */
  int32_t audio_sample_rate;  /* 0 = 48000 */
  int32_t audio_channels;     /* 0 = 2 (stereo) */
  int32_t enable_audio_clock; /* 1 = audio master when sink active */
  double open_timeout_sec;    /* 0 = 15.0s */
  int32_t hdr_output_mode;    /* dw_hdr_output_mode_t */
  int32_t tone_map_curve;     /* dw_tone_map_curve_t */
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

typedef struct dw_title_info {
  int32_t index;
  int32_t playlist_id;   /* e.g. 800 for 00800.mpls */
  int64_t duration_us;
  uint64_t size_bytes;
  int32_t chapter_count;
  int32_t clip_count;
  char name[128];
} dw_title_info_t;

typedef struct dw_chapter_info {
  int32_t index;
  int64_t start_us;
  int64_t end_us;
  char title[128];
} dw_chapter_info_t;

typedef struct dw_video_info {
  int32_t width;
  int32_t height;
  double frame_rate;
  int32_t bit_depth;
  int32_t hdr_format; /* dw_hdr_format_t */
  int32_t is_software_decode;
  double max_cll_nits;        /* Content MaxCLL or RPU L1/L6 max luminance (cd/m^2) */
  double max_fall_nits;       /* Content MaxFALL or RPU L1 average luminance (cd/m^2) */
  double mastering_min_nits;  /* Mastering display min luminance (cd/m^2) */
  double mastering_max_nits;  /* Mastering display max luminance (cd/m^2) */
  double display_max_nits;    /* Target monitor peak luminance (cd/m^2) */
  int32_t hdr_passthrough_active; /* 1 = 10/16-bit HDR native passthrough SwapChain active */
  int32_t dovi_profile;       /* 0, 5, 7, 8 */
  int32_t dovi_rpu_active;    /* 1 = live per-frame Dolby Vision RPU reshaping active */
  int32_t is_iso_disc;        /* 1 = Blu-ray / 4K UHD ISO disc stream */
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
  const uint8_t* data; /* packed RGBA8888 (CPU fallback path) */
  int32_t width;
  int32_t height;
  int32_t stride;
  int64_t pts_us;
  uint64_t frame_seq;
} dw_frame_view_t;

typedef struct dw_gpu_surface_info {
  void* shared_handle; /* Windows DXGI HANDLE (ID3D11Texture2D B8G8R8A8_UNORM fallback) */
  int32_t width;
  int32_t height;
  int64_t pts_us;
  uint64_t frame_seq;
} dw_gpu_surface_info_t;

typedef struct dw_subtitle_bitmap {
  int32_t canvas_width;  /* Reference subtitle plane width, e.g. 1920 or 3840 */
  int32_t canvas_height; /* Reference subtitle plane height, e.g. 1080 or 2160 */
  int32_t x;             /* Left offset inside canvas */
  int32_t y;             /* Top offset inside canvas */
  int32_t width;         /* Cropped RGBA8888 bitmap width */
  int32_t height;        /* Cropped RGBA8888 bitmap height */
  uint64_t bitmap_seq;   /* Monotonic sequence id (0 = no active bitmap) */
} dw_subtitle_bitmap_t;

typedef void (*dw_audio_pcm_callback_t)(
    const int16_t* pcm_samples,
    int32_t frame_count,
    int32_t channels,
    int32_t sample_rate,
    int64_t pts_us,
    void* user_data);

typedef void (*dw_frame_ready_callback_t)(
    int32_t width,
    int32_t height,
    int64_t pts_us,
    uint64_t frame_seq,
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

DW_API void dw_player_set_frame_ready_callback(
    dw_player_t* player,
    dw_frame_ready_callback_t callback,
    void* user_data);

DW_API int32_t dw_player_enable_native_audio(
    dw_player_t* player,
    int32_t enable);

DW_API int32_t dw_player_enable_gpu_surface(
    dw_player_t* player,
    int32_t enable);

DW_API int32_t dw_player_get_gpu_surface(
    const dw_player_t* player,
    dw_gpu_surface_info_t* out_info);

/**
 * Attaches a native presentation HWND (e.g. click-through WS_POPUP behind Flutter HWND)
 * for true 10-bit PQ (R10G10B10A2_UNORM + ST.2084) / 16-bit scRGB (R16G16B16A16_FLOAT)
 * Flip-Model IDXGISwapChain4 HDR passthrough. Returns 0 on success, -1 if unavailable.
 */
DW_API int32_t dw_player_set_presentation_hwnd(
    dw_player_t* player,
    void* hwnd,
    void* monitor_hwnd);

DW_API int32_t dw_player_set_viewport(
    dw_player_t* player,
    int32_t width,
    int32_t height,
    int32_t fit_mode);

DW_API int32_t dw_player_is_swapchain_active(const dw_player_t* player);
DW_API int32_t dw_player_has_first_frame(const dw_player_t* player);

DW_API int32_t dw_player_set_display_hdr_capabilities(
    dw_player_t* player,
    int32_t hdr_supported,
    double max_luminance_nits,
    double min_luminance_nits,
    double sdr_white_nits);

DW_API int32_t dw_player_set_hdr_output_mode(
    dw_player_t* player,
    int32_t hdr_output_mode);

DW_API int32_t dw_player_set_tone_map_curve(
    dw_player_t* player,
    int32_t tone_map_curve);

DW_API int32_t dw_player_open(
    dw_player_t* player,
    const char* uri,
    const char* headers_crlf,
    int64_t start_at_us,
    int32_t auto_play);

DW_API int32_t dw_player_open_async(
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

/* Blu-ray / 4K UHD ISO Disc Titles & Container Chapters */
DW_API int32_t dw_player_get_title_count(const dw_player_t* player);
DW_API int32_t dw_player_get_title_info(
    const dw_player_t* player,
    int32_t index,
    dw_title_info_t* out_info);
DW_API int32_t dw_player_get_active_title(const dw_player_t* player);
DW_API int32_t dw_player_select_title(dw_player_t* player, int32_t title_index);

DW_API int32_t dw_player_get_chapter_count(const dw_player_t* player);
DW_API int32_t dw_player_get_chapter_info(
    const dw_player_t* player,
    int32_t index,
    dw_chapter_info_t* out_info);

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

DW_API int32_t dw_player_get_active_subtitle(
    const dw_player_t* player,
    char* out_buf,
    int32_t buf_size);

DW_API int32_t dw_player_copy_active_subtitle_bitmap(
    const dw_player_t* player,
    uint8_t* out_rgba,
    int32_t buf_bytes,
    dw_subtitle_bitmap_t* out_meta);

DW_API int32_t dw_player_poll_event(
    dw_player_t* player,
    dw_event_t* out_event);

DW_API int32_t dw_player_copy_video_frame(
    const dw_player_t* player,
    uint8_t* out_rgba,
    int32_t buf_bytes,
    dw_frame_view_t* out_meta);

DW_API int32_t dw_player_capture_low_res_rgba(
    const dw_player_t* player,
    int32_t target_width,
    int32_t target_height,
    uint8_t* out_rgba,
    int32_t buf_bytes);

DW_API int32_t dw_core_probe_hw_backends(char* out_buf, int32_t buf_size);

#ifdef __cplusplus
}
#endif

#endif /* DONGWEN_CORE_H_ */
