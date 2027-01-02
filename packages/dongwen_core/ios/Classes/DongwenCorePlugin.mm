#import "DongwenCorePlugin.h"

#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/CAMetalLayer.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#ifdef DONGWEN_CORE_HAS_NATIVE
#include "dongwen_core.h"
#endif

namespace {

static NSString* const kChannelName = @"dongwen_core/player";
static NSString* const kViewType = @"dongwen_core/video_view";

#ifdef DONGWEN_CORE_HAS_NATIVE

struct IosPlayerSession {
  dw_player_t* handle = nullptr;
  __weak CAMetalLayer* metal_layer = nil;
  int32_t fit_mode = DW_FIT_CONTAIN;
  int32_t view_w = 0;
  int32_t view_h = 0;
  std::atomic<bool> closing{false};
  std::mutex layer_mu;

  explicit IosPlayerSession(dw_player_t* h) : handle(h) {}

  void AttachLayer(CAMetalLayer* layer, int32_t w_px, int32_t h_px) {
    if (closing.load() || !handle) return;
    std::lock_guard<std::mutex> lock(layer_mu);
    metal_layer = layer;
    view_w = std::max<int32_t>(16, w_px);
    view_h = std::max<int32_t>(16, h_px);
    dw_player_set_presentation_hwnd(handle, (__bridge void*)layer, nullptr);
    dw_player_set_viewport(handle, view_w, view_h, fit_mode);
  }

  void UpdateViewport(int32_t w_px, int32_t h_px) {
    if (closing.load() || !handle) return;
    std::lock_guard<std::mutex> lock(layer_mu);
    if (w_px > 0) view_w = w_px;
    if (h_px > 0) view_h = h_px;
    if (view_w > 0 && view_h > 0) {
      dw_player_set_viewport(handle, view_w, view_h, fit_mode);
    }
  }

  void SetFit(int32_t next_fit) {
    if (closing.load() || !handle) return;
    std::lock_guard<std::mutex> lock(layer_mu);
    fit_mode = std::clamp(next_fit, 0, 4);
    if (view_w > 0 && view_h > 0) {
      dw_player_set_viewport(handle, view_w, view_h, fit_mode);
    }
  }

  void DetachLayer() {
    std::lock_guard<std::mutex> lock(layer_mu);
    metal_layer = nil;
    if (handle) {
      dw_player_set_presentation_hwnd(handle, nullptr, nullptr);
    }
  }

  ~IosPlayerSession() {
    closing.store(true);
    DetachLayer();
    if (handle) {
      dw_player_close(handle);
      dw_player_destroy(handle);
      handle = nullptr;
    }
  }
};

std::mutex g_ios_mu;
int64_t g_ios_next_id = 1;
std::map<int64_t, std::shared_ptr<IosPlayerSession>> g_ios_sessions;

std::shared_ptr<IosPlayerSession> FindIosSession(int64_t id) {
  std::lock_guard<std::mutex> lock(g_ios_mu);
  auto it = g_ios_sessions.find(id);
  return (it != g_ios_sessions.end()) ? it->second : nullptr;
}

void QueryIosScreenEdrCaps(bool* out_hdr, double* out_max_nits, double* out_min_nits) {
  *out_hdr = true;
  *out_max_nits = 1000.0;
  *out_min_nits = 0.005;
  UIScreen* screen = [UIScreen mainScreen];
  if (!screen) return;
  if (@available(iOS 16.0, *)) {
    const CGFloat potential = screen.potentialEDRHeadroom;
    if (potential > 1.05) {
      *out_hdr = true;
      *out_max_nits = std::clamp(static_cast<double>(potential) * 203.0, 400.0, 4000.0);
    } else {
      *out_hdr = false;
      *out_max_nits = 203.0;
    }
  }
}

void ActivatePlaybackAudioSession() {
  AVAudioSession* session = [AVAudioSession sharedInstance];
  NSError* err = nil;
  [session setCategory:AVAudioSessionCategoryPlayback
                  mode:AVAudioSessionModeMoviePlayback
               options:0
                 error:&err];
  [session setActive:YES error:&err];
}

#endif  // DONGWEN_CORE_HAS_NATIVE

int64_t ArgInt64(NSDictionary* dict, NSString* key, int64_t fallback = 0) {
  if (![dict isKindOfClass:[NSDictionary class]]) return fallback;
  id val = dict[key];
  return [val isKindOfClass:[NSNumber class]] ? [val longLongValue] : fallback;
}

int32_t ArgInt32(NSDictionary* dict, NSString* key, int32_t fallback = 0) {
  return static_cast<int32_t>(ArgInt64(dict, key, fallback));
}

double ArgDouble(NSDictionary* dict, NSString* key, double fallback = 0.0) {
  if (![dict isKindOfClass:[NSDictionary class]]) return fallback;
  id val = dict[key];
  return [val isKindOfClass:[NSNumber class]] ? [val doubleValue] : fallback;
}

bool ArgBool(NSDictionary* dict, NSString* key, bool fallback = false) {
  if (![dict isKindOfClass:[NSDictionary class]]) return fallback;
  id val = dict[key];
  return [val isKindOfClass:[NSNumber class]] ? [val boolValue] : fallback;
}

std::string ArgString(NSDictionary* dict, NSString* key) {
  if (![dict isKindOfClass:[NSDictionary class]]) return "";
  id val = dict[key];
  if (![val isKindOfClass:[NSString class]]) return "";
  const char* utf = [(NSString*)val UTF8String];
  return utf ? std::string(utf) : "";
}

}  // namespace

@interface DongwenMetalEdrView : UIView
@property(nonatomic, assign) int64_t playerId;
@end

@implementation DongwenMetalEdrView

+ (Class)layerClass {
  return [CAMetalLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame playerId:(int64_t)playerId {
  self = [super initWithFrame:frame];
  if (self) {
    _playerId = playerId;
    self.backgroundColor = [UIColor blackColor];
    self.opaque = YES;
    self.userInteractionEnabled = NO;
    CGFloat scale = [UIScreen mainScreen].nativeScale;
    if (scale < 1.0) scale = [UIScreen mainScreen].scale;
    self.contentScaleFactor = scale;
    CAMetalLayer* ml = (CAMetalLayer*)self.layer;
    ml.contentsScale = scale;
    ml.backgroundColor = [UIColor blackColor].CGColor;
  }
  return self;
}

- (void)didMoveToWindow {
  [super didMoveToWindow];
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindIosSession(self.playerId);
  if (!s) return;
  if (self.window) {
    CAMetalLayer* ml = (CAMetalLayer*)self.layer;
    const CGFloat scale = self.contentScaleFactor > 0 ? self.contentScaleFactor : 2.0;
    const CGSize b = self.bounds.size;
    const int32_t w_px = std::max<int32_t>(16, static_cast<int32_t>(b.width * scale));
    const int32_t h_px = std::max<int32_t>(16, static_cast<int32_t>(b.height * scale));
    ml.drawableSize = CGSizeMake(w_px, h_px);
    s->AttachLayer(ml, w_px, h_px);
  } else {
    s->DetachLayer();
  }
#endif
}

- (void)layoutSubviews {
  [super layoutSubviews];
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindIosSession(self.playerId);
  if (!s) return;
  CAMetalLayer* ml = (CAMetalLayer*)self.layer;
  const CGFloat scale = self.contentScaleFactor > 0 ? self.contentScaleFactor : 2.0;
  const CGSize b = self.bounds.size;
  const int32_t w_px = std::max<int32_t>(16, static_cast<int32_t>(b.width * scale));
  const int32_t h_px = std::max<int32_t>(16, static_cast<int32_t>(b.height * scale));
  ml.drawableSize = CGSizeMake(w_px, h_px);
  if (self.window) {
    s->AttachLayer(ml, w_px, h_px);
  }
  s->UpdateViewport(w_px, h_px);
#endif
}

@end

@interface DongwenEdrPlatformView : NSObject <FlutterPlatformView>
- (instancetype)initWithFrame:(CGRect)frame arguments:(id)args;
@end

@implementation DongwenEdrPlatformView {
  DongwenMetalEdrView* _metalView;
  int64_t _playerId;
}

- (instancetype)initWithFrame:(CGRect)frame arguments:(id)args {
  self = [super init];
  if (self) {
    _playerId = [args isKindOfClass:[NSDictionary class]]
                    ? ArgInt64((NSDictionary*)args, @"playerId", -1)
                    : -1;
    _metalView = [[DongwenMetalEdrView alloc] initWithFrame:frame playerId:_playerId];
  }
  return self;
}

- (UIView*)view {
  return _metalView;
}

- (void)dealloc {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindIosSession(_playerId);
  if (s) s->DetachLayer();
#endif
}

@end

@interface DongwenEdrViewFactory : NSObject <FlutterPlatformViewFactory>
@end

@implementation DongwenEdrViewFactory

- (NSObject<FlutterMessageCodec>*)createArgsCodec {
  return [FlutterStandardMessageCodec sharedInstance];
}

- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  (void)viewId;
  return [[DongwenEdrPlatformView alloc] initWithFrame:frame arguments:args];
}

@end

@implementation DongwenCorePlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  FlutterMethodChannel* channel =
      [FlutterMethodChannel methodChannelWithName:kChannelName
                                  binaryMessenger:[registrar messenger]];
  DongwenCorePlugin* instance = [[DongwenCorePlugin alloc] init];
  [registrar addMethodCallDelegate:instance channel:channel];
  [registrar registerViewFactory:[[DongwenEdrViewFactory alloc] init] withId:kViewType];
}

- (void)handleMethodCall:(FlutterMethodCall*)call result:(FlutterResult)result {
  NSString* method = call.method;

  if ([method isEqualToString:@"isAvailable"]) {
#ifdef DONGWEN_CORE_HAS_NATIVE
    result(@YES);
#else
    result(@NO);
#endif
    return;
  }

#ifndef DONGWEN_CORE_HAS_NATIVE
  result([FlutterError errorWithCode:@"unavailable"
                             message:@"Dongwen Core native FFmpeg SDK not linked in this iOS build"
                             details:nil]);
  return;
#else
  NSDictionary* args = [call.arguments isKindOfClass:[NSDictionary class]]
                           ? (NSDictionary*)call.arguments
                           : @{};

  if ([method isEqualToString:@"create"]) {
    ActivatePlaybackAudioSession();
    dw_config_t cfg{};
    dw_config_init_default(&cfg);
    cfg.hw_mode = ArgInt32(args, @"hwMode", DW_HW_AUTO);
    cfg.hdr_output_mode = ArgInt32(args, @"hdrOutputMode", DW_HDR_OUTPUT_AUTO_PASSTHROUGH);
    cfg.tone_map_curve = ArgInt32(args, @"toneMapCurve", DW_TONEMAP_AUTO);
    cfg.buffer_budget_mb = ArgInt32(args, @"bufferBudgetMb", 64);
    cfg.max_output_width = ArgInt32(args, @"maxOutputWidth", 0);
    cfg.max_output_height = ArgInt32(args, @"maxOutputHeight", 0);

    dw_player_t* handle = dw_player_create(&cfg);
    if (!handle) {
      result([FlutterError errorWithCode:@"create_failed"
                                 message:@"Failed to create Dongwen Core iOS session"
                                 details:nil]);
      return;
    }

    bool edr_ok = true;
    double max_nits = 1000.0;
    double min_nits = 0.005;
    QueryIosScreenEdrCaps(&edr_ok, &max_nits, &min_nits);
    dw_player_set_display_hdr_capabilities(handle, edr_ok ? 1 : 0, max_nits, min_nits, 203.0);
    dw_player_enable_native_audio(handle, 1);
    dw_player_enable_gpu_surface(handle, 1);

    auto session = std::make_shared<IosPlayerSession>(handle);
    int64_t pid = 0;
    {
      std::lock_guard<std::mutex> lock(g_ios_mu);
      pid = g_ios_next_id++;
      g_ios_sessions[pid] = session;
    }

    char hw_buf[256]{};
    dw_core_probe_hw_backends(hw_buf, static_cast<int32_t>(sizeof(hw_buf)));

    result(@{
      @"playerId" : @(pid),
      @"textureId" : @(-1),
      @"gpuZeroCopy" : @YES,
      @"swapchainPassthrough" : @NO,
      @"requiresSeeThrough" : @NO,
      @"usePlatformView" : @YES,
      @"platformViewType" : kViewType,
      @"version" : [NSString stringWithUTF8String:dw_core_version_string()],
      @"hwBackends" : [NSString stringWithUTF8String:hw_buf],
    });
    return;
  }

  const int64_t player_id = ArgInt64(args, @"playerId", -1);
  if (player_id <= 0) {
    result([FlutterError errorWithCode:@"invalid_args" message:@"Valid playerId required" details:nil]);
    return;
  }

  if ([method isEqualToString:@"dispose"]) {
    std::shared_ptr<IosPlayerSession> session;
    {
      std::lock_guard<std::mutex> lock(g_ios_mu);
      auto it = g_ios_sessions.find(player_id);
      if (it != g_ios_sessions.end()) {
        session = std::move(it->second);
        g_ios_sessions.erase(it);
      }
    }
    if (session) {
      session->closing.store(true);
      session->DetachLayer();
      std::thread([s = std::move(session)]() mutable { s.reset(); }).detach();
    }
    result(@YES);
    return;
  }

  auto session = FindIosSession(player_id);
  if (!session || !session->handle || session->closing.load()) {
    result([FlutterError errorWithCode:@"not_found" message:@"Dongwen Core session not found" details:nil]);
    return;
  }

  if ([method isEqualToString:@"open"]) {
    ActivatePlaybackAudioSession();
    const std::string uri = ArgString(args, @"uri");
    const std::string headers = ArgString(args, @"headers");
    const int64_t start_us = ArgInt64(args, @"startAtUs", 0);
    const bool auto_play = ArgBool(args, @"autoPlay", true);
    const int32_t rc = dw_player_open_async(
        session->handle,
        uri.c_str(),
        headers.empty() ? nullptr : headers.c_str(),
        start_us,
        auto_play ? 1 : 0);
    result(@(rc));
    return;
  }

  if ([method isEqualToString:@"close"]) {
    std::thread([s = session]() {
      if (s->handle) dw_player_close(s->handle);
    }).detach();
    result(@YES);
    return;
  }
  if ([method isEqualToString:@"play"]) {
    result(@(dw_player_play(session->handle)));
    return;
  }
  if ([method isEqualToString:@"pause"]) {
    result(@(dw_player_pause(session->handle)));
    return;
  }
  if ([method isEqualToString:@"seek"]) {
    result(@(dw_player_seek(session->handle, ArgInt64(args, @"positionUs", 0))));
    return;
  }
  if ([method isEqualToString:@"setRate"]) {
    result(@(dw_player_set_rate(session->handle, ArgDouble(args, @"rate", 1.0))));
    return;
  }
  if ([method isEqualToString:@"setVolume"]) {
    result(@(dw_player_set_volume(session->handle, ArgDouble(args, @"volume", 100.0))));
    return;
  }
  if ([method isEqualToString:@"setHwMode"]) {
    result(@(dw_player_set_hw_mode(session->handle, ArgInt32(args, @"hwMode", 0))));
    return;
  }
  if ([method isEqualToString:@"setHdrOutputMode"]) {
    result(@(dw_player_set_hdr_output_mode(session->handle, ArgInt32(args, @"hdrOutputMode", 0))));
    return;
  }
  if ([method isEqualToString:@"setToneMapCurve"]) {
    result(@(dw_player_set_tone_map_curve(session->handle, ArgInt32(args, @"toneMapCurve", 0))));
    return;
  }
  if ([method isEqualToString:@"setFitMode"]) {
    session->SetFit(ArgInt32(args, @"fitMode", 0));
    result(@(0));
    return;
  }
  if ([method isEqualToString:@"setSubtitleDelay"]) {
    result(@(dw_player_set_subtitle_delay(session->handle, ArgDouble(args, @"delaySec", 0.0))));
    return;
  }
  if ([method isEqualToString:@"selectTrack"]) {
    result(@(dw_player_select_track(
        session->handle,
        ArgInt32(args, @"trackType", DW_TRACK_SUBTITLE),
        ArgInt32(args, @"streamIndex", -1))));
    return;
  }
  if ([method isEqualToString:@"selectTitle"]) {
    result(@(dw_player_select_title(session->handle, ArgInt32(args, @"titleIndex", 0))));
    return;
  }

  if ([method isEqualToString:@"pollSnapshot"]) {
    NSMutableDictionary* snap = [NSMutableDictionary dictionaryWithCapacity:16];
    snap[@"state"] = @(dw_player_get_state(session->handle));
    snap[@"hasFirstFrame"] = @(dw_player_has_first_frame(session->handle) != 0);
    snap[@"positionUs"] = @(dw_player_get_position_us(session->handle));
    snap[@"durationUs"] = @(dw_player_get_duration_us(session->handle));
    snap[@"bufferedUs"] = @(dw_player_get_buffered_us(session->handle));
    snap[@"activeTitle"] = @(dw_player_get_active_title(session->handle));

    char sub_buf[2048]{};
    const int32_t sub_len = dw_player_get_active_subtitle(
        session->handle, sub_buf, static_cast<int32_t>(sizeof(sub_buf)));
    snap[@"activeSubtitle"] =
        (sub_len > 0) ? ([NSString stringWithUTF8String:sub_buf] ?: @"") : @"";

    const uint64_t client_bmp_seq =
        static_cast<uint64_t>(std::max<int64_t>(0, ArgInt64(args, @"lastSubtitleBitmapSeq", 0)));
    dw_subtitle_bitmap_t bmp_meta{};
    const int32_t bmp_probe =
        dw_player_copy_active_subtitle_bitmap(session->handle, nullptr, 0, &bmp_meta);
    if (bmp_probe == 0 || bmp_meta.bitmap_seq == 0 || bmp_meta.width <= 0 || bmp_meta.height <= 0) {
      snap[@"subtitleBitmapSeq"] = @(0);
    } else {
      snap[@"subtitleBitmapSeq"] = @(static_cast<int64_t>(bmp_meta.bitmap_seq));
      if (bmp_meta.bitmap_seq != client_bmp_seq) {
        const size_t rgba_bytes =
            static_cast<size_t>(bmp_meta.width) * static_cast<size_t>(bmp_meta.height) * 4u;
        if (rgba_bytes > 0 && rgba_bytes <= 32u * 1024u * 1024u) {
          NSMutableData* data = [NSMutableData dataWithLength:rgba_bytes];
          if (data && dw_player_copy_active_subtitle_bitmap(
                          session->handle,
                          static_cast<uint8_t*>(data.mutableBytes),
                          static_cast<int32_t>(rgba_bytes),
                          &bmp_meta) == 1) {
            snap[@"subtitleBitmap"] = @{
              @"seq" : @(static_cast<int64_t>(bmp_meta.bitmap_seq)),
              @"canvasWidth" : @(bmp_meta.canvas_width),
              @"canvasHeight" : @(bmp_meta.canvas_height),
              @"x" : @(bmp_meta.x),
              @"y" : @(bmp_meta.y),
              @"width" : @(bmp_meta.width),
              @"height" : @(bmp_meta.height),
              @"rgba" : [FlutterStandardTypedData typedDataWithBytes:data],
            };
          }
        }
      }
    }

    bool want_vi = ArgBool(args, @"includeVideoInfo", false);
    bool want_tracks = ArgBool(args, @"includeTracks", false);
    bool want_titles = ArgBool(args, @"includeTitles", false);
    bool want_chapters = ArgBool(args, @"includeChapters", false);

    NSMutableArray* events_list = [NSMutableArray array];
    dw_event_t ev{};
    while (dw_player_poll_event(session->handle, &ev) == 1) {
      if (ev.type == DW_EVENT_VIDEO_INFO_CHANGED || ev.type == DW_EVENT_OPENED) want_vi = true;
      if (ev.type == DW_EVENT_TRACKS_CHANGED || ev.type == DW_EVENT_OPENED) want_tracks = true;
      if (ev.type == DW_EVENT_TITLES_CHANGED || ev.type == DW_EVENT_OPENED) want_titles = true;
      if (ev.type == DW_EVENT_CHAPTERS_CHANGED || ev.type == DW_EVENT_OPENED) want_chapters = true;

      [events_list addObject:@{
        @"type" : @(ev.type),
        @"code" : @(ev.code),
        @"timestampUs" : @(ev.timestamp_us),
        @"message" : ([NSString stringWithUTF8String:ev.message] ?: @""),
      }];
    }
    snap[@"events"] = events_list;

    if (want_vi) {
      dw_video_info_t vi{};
      if (dw_player_get_video_info(session->handle, &vi) == 0 && vi.width > 0 && vi.height > 0) {
        snap[@"videoInfo"] = @{
          @"width" : @(vi.width),
          @"height" : @(vi.height),
          @"frameRate" : @(vi.frame_rate),
          @"bitDepth" : @(vi.bit_depth),
          @"hdrFormat" : @(vi.hdr_format),
          @"isSoftwareDecode" : @(vi.is_software_decode != 0),
          @"maxCllNits" : @(vi.max_cll_nits),
          @"maxFallNits" : @(vi.max_fall_nits),
          @"masteringMinNits" : @(vi.mastering_min_nits),
          @"masteringMaxNits" : @(vi.mastering_max_nits),
          @"displayMaxNits" : @(vi.display_max_nits),
          @"hdrPassthroughActive" : @(vi.hdr_passthrough_active != 0),
          @"doviProfile" : @(vi.dovi_profile),
          @"doviRpuActive" : @(vi.dovi_rpu_active != 0),
          @"isIsoDisc" : @(vi.is_iso_disc != 0),
          @"colorInfo" : ([NSString stringWithUTF8String:vi.color_info] ?: @""),
          @"decoderLabel" : ([NSString stringWithUTF8String:vi.decoder_label] ?: @""),
          @"pipelineLabel" : ([NSString stringWithUTF8String:vi.pipeline_label] ?: @""),
        };
      }
    }

    if (want_tracks) {
      NSMutableArray* tl = [NSMutableArray array];
      const int32_t cnt = dw_player_get_track_count(session->handle);
      for (int32_t i = 0; i < cnt; ++i) {
        dw_track_info_t ti{};
        if (dw_player_get_track_info(session->handle, i, &ti) != 0) continue;
        [tl addObject:@{
          @"streamIndex" : @(ti.stream_index),
          @"type" : @(ti.type),
          @"title" : ([NSString stringWithUTF8String:ti.title] ?: @""),
          @"language" : ([NSString stringWithUTF8String:ti.language] ?: @""),
          @"codec" : ([NSString stringWithUTF8String:ti.codec] ?: @""),
          @"channels" : @(ti.channels),
          @"sampleRate" : @(ti.sample_rate),
          @"width" : @(ti.width),
          @"height" : @(ti.height),
          @"bitDepth" : @(ti.bit_depth),
          @"isDefault" : @(ti.is_default != 0),
          @"isBitmap" : @(ti.is_bitmap != 0),
        }];
      }
      snap[@"tracks"] = tl;
    }

    if (want_titles) {
      NSMutableArray* tl = [NSMutableArray array];
      const int32_t cnt = dw_player_get_title_count(session->handle);
      for (int32_t i = 0; i < cnt; ++i) {
        dw_title_info_t ti{};
        if (dw_player_get_title_info(session->handle, i, &ti) != 0) continue;
        [tl addObject:@{
          @"index" : @(ti.index),
          @"playlistId" : @(ti.playlist_id),
          @"durationUs" : @(ti.duration_us),
          @"sizeBytes" : @(static_cast<int64_t>(ti.size_bytes)),
          @"chapterCount" : @(ti.chapter_count),
          @"clipCount" : @(ti.clip_count),
          @"name" : ([NSString stringWithUTF8String:ti.name] ?: @""),
        }];
      }
      snap[@"titles"] = tl;
    }

    if (want_chapters) {
      NSMutableArray* cl = [NSMutableArray array];
      const int32_t cnt = dw_player_get_chapter_count(session->handle);
      for (int32_t i = 0; i < cnt; ++i) {
        dw_chapter_info_t ci{};
        if (dw_player_get_chapter_info(session->handle, i, &ci) != 0) continue;
        [cl addObject:@{
          @"index" : @(ci.index),
          @"startUs" : @(ci.start_us),
          @"endUs" : @(ci.end_us),
          @"title" : ([NSString stringWithUTF8String:ci.title] ?: @""),
        }];
      }
      snap[@"chapters"] = cl;
    }

    result(snap);
    return;
  }

  if ([method isEqualToString:@"captureLowResRgba"]) {
    const int32_t w = ArgInt32(args, @"width", 256);
    const int32_t h = ArgInt32(args, @"height", 144);
    if (w <= 0 || h <= 0) {
      result(nil);
      return;
    }
    const int32_t bytes = w * h * 4;
    NSMutableData* data = [NSMutableData dataWithLength:static_cast<NSUInteger>(bytes)];
    if (data && dw_player_capture_low_res_rgba(
                    session->handle, w, h, static_cast<uint8_t*>(data.mutableBytes), bytes) == 1) {
      result([FlutterStandardTypedData typedDataWithBytes:data]);
    } else {
      result(nil);
    }
    return;
  }

  result(FlutterMethodNotImplemented);
#endif
}

@end
