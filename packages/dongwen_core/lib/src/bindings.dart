import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

const int dongwenCoreAbiVersion = 3;

enum DwState {
  idle(0),
  opening(1),
  buffering(2),
  playing(3),
  paused(4),
  seeking(5),
  ended(6),
  error(7);

  const DwState(this.value);
  final int value;

  static DwState fromValue(int v) => DwState.values.firstWhere(
        (e) => e.value == v,
        orElse: () => DwState.idle,
      );
}

enum DwTrackType {
  video(0),
  audio(1),
  subtitle(2);

  const DwTrackType(this.value);
  final int value;

  static DwTrackType fromValue(int v) => DwTrackType.values.firstWhere(
        (e) => e.value == v,
        orElse: () => DwTrackType.video,
      );
}

enum DwHdrFormat {
  none(0),
  hlg(1),
  hdr10(2),
  hdr10Plus(3),
  doviP5(4),
  doviP7(5),
  doviP8(6),
  doviOther(7);

  const DwHdrFormat(this.value);
  final int value;

  bool get isHdr => this != DwHdrFormat.none;
  bool get isDolbyVision =>
      this == DwHdrFormat.doviP5 ||
      this == DwHdrFormat.doviP7 ||
      this == DwHdrFormat.doviP8 ||
      this == DwHdrFormat.doviOther;

  static DwHdrFormat fromValue(int v) => DwHdrFormat.values.firstWhere(
        (e) => e.value == v,
        orElse: () => DwHdrFormat.none,
      );
}

enum DwHdrOutputMode {
  autoPassthrough(0),
  forcePassthrough(1),
  forceTonemap(2);

  const DwHdrOutputMode(this.value);
  final int value;

  static DwHdrOutputMode fromValue(int v) => DwHdrOutputMode.values.firstWhere(
        (e) => e.value == v,
        orElse: () => DwHdrOutputMode.autoPassthrough,
      );
}

enum DwToneMapCurve {
  auto(0),
  bt2446a(1),
  spline(2),
  hable(3),
  reinhard(4);

  const DwToneMapCurve(this.value);
  final int value;

  static DwToneMapCurve fromPref(String pref) => switch (pref.toLowerCase().trim()) {
        'bt.2446a' || 'bt2446a' => DwToneMapCurve.bt2446a,
        'spline' => DwToneMapCurve.spline,
        'hable' => DwToneMapCurve.hable,
        'reinhard' => DwToneMapCurve.reinhard,
        _ => DwToneMapCurve.auto,
      };
}

enum DwVideoFitMode {
  contain(0),
  cover(1),
  fill(2),
  fitWidth(3),
  fitHeight(4);

  const DwVideoFitMode(this.value);
  final int value;
}

enum DwHwMode {
  auto(0),
  forceHw(1),
  forceSw(2);

  const DwHwMode(this.value);
  final int value;
}

enum DwEventType {
  none(0),
  stateChanged(1),
  tracksChanged(2),
  videoInfoChanged(3),
  subtitleUpdated(4),
  completed(5),
  warning(6),
  fatalError(7),
  opened(8),
  titlesChanged(9),
  chaptersChanged(10),
  firstFrameRendered(11),
  subtitleBitmapUpdated(12);

  const DwEventType(this.value);
  final int value;

  static DwEventType fromValue(int v) => DwEventType.values.firstWhere(
        (e) => e.value == v,
        orElse: () => DwEventType.none,
      );
}

final class DwPlayer extends Opaque {}

final class DwConfig extends Struct {
  @Uint32()
  external int abiVersion;

  @Int32()
  external int hwMode;

  @Int32()
  external int bufferBudgetMb;

  @Int32()
  external int maxOutputWidth;

  @Int32()
  external int maxOutputHeight;

  @Int32()
  external int audioSampleRate;

  @Int32()
  external int audioChannels;

  @Int32()
  external int enableAudioClock;

  @Double()
  external double openTimeoutSec;

  @Int32()
  external int hdrOutputMode;

  @Int32()
  external int toneMapCurve;
}

final class DwTrackInfo extends Struct {
  @Int32()
  external int streamIndex;

  @Int32()
  external int type;

  @Array(128)
  external Array<Uint8> title;

  @Array(32)
  external Array<Uint8> language;

  @Array(64)
  external Array<Uint8> codec;

  @Int32()
  external int channels;

  @Int32()
  external int sampleRate;

  @Int32()
  external int width;

  @Int32()
  external int height;

  @Int32()
  external int bitDepth;

  @Int32()
  external int isDefault;

  @Int32()
  external int isBitmap;
}

final class DwTitleInfo extends Struct {
  @Int32()
  external int index;

  @Int32()
  external int playlistId;

  @Int64()
  external int durationUs;

  @Uint64()
  external int sizeBytes;

  @Int32()
  external int chapterCount;

  @Int32()
  external int clipCount;

  @Array(128)
  external Array<Uint8> name;
}

final class DwChapterInfo extends Struct {
  @Int32()
  external int index;

  @Int64()
  external int startUs;

  @Int64()
  external int endUs;

  @Array(128)
  external Array<Uint8> title;
}

final class DwVideoInfo extends Struct {
  @Int32()
  external int width;

  @Int32()
  external int height;

  @Double()
  external double frameRate;

  @Int32()
  external int bitDepth;

  @Int32()
  external int hdrFormat;

  @Int32()
  external int isSoftwareDecode;

  @Double()
  external double maxCllNits;

  @Double()
  external double maxFallNits;

  @Double()
  external double masteringMinNits;

  @Double()
  external double masteringMaxNits;

  @Double()
  external double displayMaxNits;

  @Int32()
  external int hdrPassthroughActive;

  @Int32()
  external int doviProfile;

  @Int32()
  external int doviRpuActive;

  @Int32()
  external int isIsoDisc;

  @Array(64)
  external Array<Uint8> colorInfo;

  @Array(64)
  external Array<Uint8> decoderLabel;

  @Array(96)
  external Array<Uint8> pipelineLabel;
}

final class DwEvent extends Struct {
  @Int32()
  external int type;

  @Int32()
  external int code;

  @Int64()
  external int timestampUs;

  @Array(256)
  external Array<Uint8> message;
}

final class DwFrameView extends Struct {
  external Pointer<Uint8> data;

  @Int32()
  external int width;

  @Int32()
  external int height;

  @Int32()
  external int stride;

  @Int64()
  external int ptsUs;

  @Uint64()
  external int frameSeq;
}

final class DwSubtitleBitmap extends Struct {
  @Int32()
  external int canvasWidth;

  @Int32()
  external int canvasHeight;

  @Int32()
  external int x;

  @Int32()
  external int y;

  @Int32()
  external int width;

  @Int32()
  external int height;

  @Uint64()
  external int bitmapSeq;
}

String decodeFixedUtf8(Array<Uint8> arr, int maxLen) {
  final bytes = <int>[];
  for (var i = 0; i < maxLen; i++) {
    final b = arr[i];
    if (b == 0) break;
    bytes.add(b);
  }
  return bytes.isEmpty ? '' : utf8.decode(bytes, allowMalformed: true);
}

class DongwenCoreBindings {
  DongwenCoreBindings._(this.lib)
      : abiVersion = lib.lookupFunction<Uint32 Function(), int Function()>(
          'dw_core_abi_version',
        ),
        versionString = lib.lookupFunction<Pointer<Utf8> Function(),
            Pointer<Utf8> Function()>('dw_core_version_string'),
        configInitDefault = lib.lookupFunction<Void Function(Pointer<DwConfig>),
            void Function(Pointer<DwConfig>)>('dw_config_init_default'),
        playerCreate = lib.lookupFunction<
            Pointer<DwPlayer> Function(Pointer<DwConfig>),
            Pointer<DwPlayer> Function(Pointer<DwConfig>)>('dw_player_create'),
        playerDestroy = lib.lookupFunction<Void Function(Pointer<DwPlayer>),
            void Function(Pointer<DwPlayer>)>('dw_player_destroy'),
        playerEnableNativeAudio = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32),
            int Function(Pointer<DwPlayer>, int)>(
            'dw_player_enable_native_audio'),
        playerSetViewport = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32, Int32, Int32),
            int Function(
                Pointer<DwPlayer>, int, int, int)>('dw_player_set_viewport'),
        playerIsSwapchainActive = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_is_swapchain_active'),
        playerHasFirstFrame = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_has_first_frame'),
        playerSetDisplayHdrCapabilities = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32, Double, Double, Double),
            int Function(Pointer<DwPlayer>, int, double, double, double)>(
            'dw_player_set_display_hdr_capabilities'),
        playerSetHdrOutputMode = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32),
            int Function(
                Pointer<DwPlayer>, int)>('dw_player_set_hdr_output_mode'),
        playerSetToneMapCurve = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32),
            int Function(
                Pointer<DwPlayer>, int)>('dw_player_set_tone_map_curve'),
        playerOpen = lib.lookupFunction<
            Int32 Function(
              Pointer<DwPlayer>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Int64,
              Int32,
            ),
            int Function(
              Pointer<DwPlayer>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              int,
              int,
            )>('dw_player_open'),
        playerOpenAsync = lib.lookupFunction<
            Int32 Function(
              Pointer<DwPlayer>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Int64,
              Int32,
            ),
            int Function(
              Pointer<DwPlayer>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              int,
              int,
            )>('dw_player_open_async'),
        playerClose = lib.lookupFunction<Void Function(Pointer<DwPlayer>),
            void Function(Pointer<DwPlayer>)>('dw_player_close'),
        playerPlay = lib.lookupFunction<Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_play'),
        playerPause = lib.lookupFunction<Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_pause'),
        playerSeek = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int64),
            int Function(Pointer<DwPlayer>, int)>('dw_player_seek'),
        playerSetRate = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Double),
            int Function(Pointer<DwPlayer>, double)>('dw_player_set_rate'),
        playerSetVolume = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Double),
            int Function(Pointer<DwPlayer>, double)>('dw_player_set_volume'),
        playerSetHwMode = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32),
            int Function(Pointer<DwPlayer>, int)>('dw_player_set_hw_mode'),
        playerSetSubtitleDelay = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Double),
            int Function(
                Pointer<DwPlayer>, double)>('dw_player_set_subtitle_delay'),
        playerSelectTrack = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32, Int32),
            int Function(
                Pointer<DwPlayer>, int, int)>('dw_player_select_track'),
        playerGetTitleCount = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_get_title_count'),
        playerGetTitleInfo = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32, Pointer<DwTitleInfo>),
            int Function(Pointer<DwPlayer>, int, Pointer<DwTitleInfo>)>(
            'dw_player_get_title_info'),
        playerGetActiveTitle = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_get_active_title'),
        playerSelectTitle = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32),
            int Function(Pointer<DwPlayer>, int)>('dw_player_select_title'),
        playerGetChapterCount = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_get_chapter_count'),
        playerGetChapterInfo = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32, Pointer<DwChapterInfo>),
            int Function(Pointer<DwPlayer>, int, Pointer<DwChapterInfo>)>(
            'dw_player_get_chapter_info'),
        playerGetState = lib.lookupFunction<Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_get_state'),
        playerGetPositionUs = lib.lookupFunction<
            Int64 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_get_position_us'),
        playerGetDurationUs = lib.lookupFunction<
            Int64 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_get_duration_us'),
        playerGetBufferedUs = lib.lookupFunction<
            Int64 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_get_buffered_us'),
        playerGetTrackCount = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>),
            int Function(Pointer<DwPlayer>)>('dw_player_get_track_count'),
        playerGetTrackInfo = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Int32, Pointer<DwTrackInfo>),
            int Function(Pointer<DwPlayer>, int, Pointer<DwTrackInfo>)>(
            'dw_player_get_track_info'),
        playerGetVideoInfo = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Pointer<DwVideoInfo>),
            int Function(Pointer<DwPlayer>, Pointer<DwVideoInfo>)>(
            'dw_player_get_video_info'),
        playerGetActiveSubtitle = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Pointer<Utf8>, Int32),
            int Function(Pointer<DwPlayer>, Pointer<Utf8>, int)>(
            'dw_player_get_active_subtitle'),
        playerCopyActiveSubtitleBitmap = lib.lookupFunction<
            Int32 Function(
              Pointer<DwPlayer>,
              Pointer<Uint8>,
              Int32,
              Pointer<DwSubtitleBitmap>,
            ),
            int Function(
              Pointer<DwPlayer>,
              Pointer<Uint8>,
              int,
              Pointer<DwSubtitleBitmap>,
            )>('dw_player_copy_active_subtitle_bitmap'),
        playerPollEvent = lib.lookupFunction<
            Int32 Function(Pointer<DwPlayer>, Pointer<DwEvent>),
            int Function(Pointer<DwPlayer>, Pointer<DwEvent>)>(
            'dw_player_poll_event'),
        playerCopyVideoFrame = lib.lookupFunction<
            Int32 Function(
              Pointer<DwPlayer>,
              Pointer<Uint8>,
              Int32,
              Pointer<DwFrameView>,
            ),
            int Function(
              Pointer<DwPlayer>,
              Pointer<Uint8>,
              int,
              Pointer<DwFrameView>,
            )>('dw_player_copy_video_frame'),
        playerCaptureLowResRgba = lib.lookupFunction<
            Int32 Function(
              Pointer<DwPlayer>,
              Int32,
              Int32,
              Pointer<Uint8>,
              Int32,
            ),
            int Function(
              Pointer<DwPlayer>,
              int,
              int,
              Pointer<Uint8>,
              int,
            )>('dw_player_capture_low_res_rgba'),
        probeHwBackends = lib.lookupFunction<
            Int32 Function(Pointer<Utf8>, Int32),
            int Function(Pointer<Utf8>, int)>('dw_core_probe_hw_backends');

  factory DongwenCoreBindings.open({String? libraryPath}) {
    final lib = libraryPath != null && libraryPath.isNotEmpty
        ? DynamicLibrary.open(libraryPath)
        : _openDefaultLibrary();
    final bindings = DongwenCoreBindings._(lib);
    final abi = bindings.abiVersion();
    if (abi != dongwenCoreAbiVersion) {
      throw StateError(
        'Dongwen Core ABI mismatch: expected $dongwenCoreAbiVersion, got $abi',
      );
    }
    return bindings;
  }

  static DynamicLibrary _openDefaultLibrary() {
    if (Platform.isWindows) return DynamicLibrary.open('dongwen_core.dll');
    if (Platform.isMacOS || Platform.isIOS) {
      return DynamicLibrary.process();
    }
    return DynamicLibrary.open('libdongwen_core.so');
  }

  final DynamicLibrary lib;

  final int Function() abiVersion;
  final Pointer<Utf8> Function() versionString;
  final void Function(Pointer<DwConfig>) configInitDefault;
  final Pointer<DwPlayer> Function(Pointer<DwConfig>) playerCreate;
  final void Function(Pointer<DwPlayer>) playerDestroy;
  final int Function(Pointer<DwPlayer>, int) playerEnableNativeAudio;
  final int Function(Pointer<DwPlayer>, int, int, int) playerSetViewport;
  final int Function(Pointer<DwPlayer>) playerIsSwapchainActive;
  final int Function(Pointer<DwPlayer>) playerHasFirstFrame;
  final int Function(Pointer<DwPlayer>, int, double, double, double)
      playerSetDisplayHdrCapabilities;
  final int Function(Pointer<DwPlayer>, int) playerSetHdrOutputMode;
  final int Function(Pointer<DwPlayer>, int) playerSetToneMapCurve;
  final int Function(
    Pointer<DwPlayer>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    int,
    int,
  ) playerOpen;
  final int Function(
    Pointer<DwPlayer>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    int,
    int,
  ) playerOpenAsync;
  final void Function(Pointer<DwPlayer>) playerClose;
  final int Function(Pointer<DwPlayer>) playerPlay;
  final int Function(Pointer<DwPlayer>) playerPause;
  final int Function(Pointer<DwPlayer>, int) playerSeek;
  final int Function(Pointer<DwPlayer>, double) playerSetRate;
  final int Function(Pointer<DwPlayer>, double) playerSetVolume;
  final int Function(Pointer<DwPlayer>, int) playerSetHwMode;
  final int Function(Pointer<DwPlayer>, double) playerSetSubtitleDelay;
  final int Function(Pointer<DwPlayer>, int, int) playerSelectTrack;
  final int Function(Pointer<DwPlayer>) playerGetTitleCount;
  final int Function(Pointer<DwPlayer>, int, Pointer<DwTitleInfo>)
      playerGetTitleInfo;
  final int Function(Pointer<DwPlayer>) playerGetActiveTitle;
  final int Function(Pointer<DwPlayer>, int) playerSelectTitle;
  final int Function(Pointer<DwPlayer>) playerGetChapterCount;
  final int Function(Pointer<DwPlayer>, int, Pointer<DwChapterInfo>)
      playerGetChapterInfo;
  final int Function(Pointer<DwPlayer>) playerGetState;
  final int Function(Pointer<DwPlayer>) playerGetPositionUs;
  final int Function(Pointer<DwPlayer>) playerGetDurationUs;
  final int Function(Pointer<DwPlayer>) playerGetBufferedUs;
  final int Function(Pointer<DwPlayer>) playerGetTrackCount;
  final int Function(Pointer<DwPlayer>, int, Pointer<DwTrackInfo>)
      playerGetTrackInfo;
  final int Function(Pointer<DwPlayer>, Pointer<DwVideoInfo>)
      playerGetVideoInfo;
  final int Function(Pointer<DwPlayer>, Pointer<Utf8>, int)
      playerGetActiveSubtitle;
  final int Function(
    Pointer<DwPlayer>,
    Pointer<Uint8>,
    int,
    Pointer<DwSubtitleBitmap>,
  ) playerCopyActiveSubtitleBitmap;
  final int Function(Pointer<DwPlayer>, Pointer<DwEvent>) playerPollEvent;
  final int Function(
    Pointer<DwPlayer>,
    Pointer<Uint8>,
    int,
    Pointer<DwFrameView>,
  ) playerCopyVideoFrame;
  final int Function(
    Pointer<DwPlayer>,
    int,
    int,
    Pointer<Uint8>,
    int,
  ) playerCaptureLowResRgba;
  final int Function(Pointer<Utf8>, int) probeHwBackends;
}
