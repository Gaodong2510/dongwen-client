package cc.dongwen.core;

import android.app.Activity;
import android.content.Context;
import android.graphics.Color;
import android.hardware.display.DisplayManager;
import android.os.Build;
import android.view.Display;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.widget.FrameLayout;
import android.content.pm.ActivityInfo;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.util.HashMap;
import java.util.Map;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.StandardMessageCodec;
import io.flutter.plugin.platform.PlatformView;
import io.flutter.plugin.platform.PlatformViewFactory;

/**
 * Dongwen Core 3.0 Android Native Plugin:
 * - Bridges MethodChannel("dongwen_core/player") to libdongwen_core.so + libdongwen_core_jni.so
 * - Provides dedicated HDR10 / Dolby Vision P5 & P8 SurfaceView PlatformView ("dongwen_core/video_view")
 * - Automatically enables Android Window COLOR_MODE_HDR when an HDR display is detected.
 */
public final class DongwenCorePlugin implements FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
  private static final String CHANNEL_NAME = "dongwen_core/player";
  private static final String VIEW_TYPE = "dongwen_core/video_view";
  private static boolean sNativeLoaded = false;

  static {
    try {
      try {
        System.loadLibrary("dongwen_core");
      } catch (UnsatisfiedLinkError ignored) {
        // Optional when built in stub mode without FFmpeg SDK
      }
      System.loadLibrary("dongwen_core_jni");
      sNativeLoaded = true;
    } catch (UnsatisfiedLinkError ignored) {
      sNativeLoaded = false;
    }
  }

  private MethodChannel channel;
  private Context appContext;
  @Nullable private Activity activity;

  @Override
  public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
    appContext = binding.getApplicationContext();
    channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    channel.setMethodCallHandler(this);
    binding.getPlatformViewRegistry().registerViewFactory(VIEW_TYPE, new HdrSurfaceViewFactory());
  }

  @Override
  public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
    if (channel != null) {
      channel.setMethodCallHandler(null);
      channel = null;
    }
    appContext = null;
  }

  @Override
  public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
    activity = binding.getActivity();
    enableWindowHdrModeIfAvailable(activity);
  }

  @Override
  public void onDetachedFromActivityForConfigChanges() {
    activity = null;
  }

  @Override
  public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) {
    activity = binding.getActivity();
    enableWindowHdrModeIfAvailable(activity);
  }

  @Override
  public void onDetachedFromActivity() {
    activity = null;
  }

  private static void enableWindowHdrModeIfAvailable(@Nullable Activity act) {
    if (act == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
    try {
      Window win = act.getWindow();
      if (win != null) {
        win.setColorMode(ActivityInfo.COLOR_MODE_HDR);
      }
    } catch (Throwable ignored) {
    }
  }

  private static final class DisplayHdrCaps {
    final boolean hdrSupported;
    final double maxNits;
    final double minNits;

    DisplayHdrCaps(boolean hdrSupported, double maxNits, double minNits) {
      this.hdrSupported = hdrSupported;
      this.maxNits = maxNits;
      this.minNits = minNits;
    }
  }

  @SuppressWarnings("deprecation")
  private DisplayHdrCaps queryDisplayHdrCaps() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
      return new DisplayHdrCaps(false, 203.0, 0.05);
    }
    try {
      Display display = null;
      if (activity != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        display = activity.getDisplay();
      }
      if (display == null && appContext != null) {
        DisplayManager dm = (DisplayManager) appContext.getSystemService(Context.DISPLAY_SERVICE);
        if (dm != null) {
          display = dm.getDisplay(Display.DEFAULT_DISPLAY);
        }
      }
      if (display != null) {
        Display.HdrCapabilities caps = display.getHdrCapabilities();
        if (caps != null) {
          int[] types = caps.getSupportedHdrTypes();
          boolean hasHdr = types != null && types.length > 0;
          double maxL = caps.getDesiredMaxLuminance();
          double minL = caps.getDesiredMinLuminance();
          if (maxL <= 50.0) maxL = hasHdr ? 1000.0 : 203.0;
          if (minL <= 0.0) minL = 0.05;
          return new DisplayHdrCaps(hasHdr, maxL, minL);
        }
      }
    } catch (Throwable ignored) {
    }
    return new DisplayHdrCaps(false, 203.0, 0.05);
  }

  private static long argLong(@Nullable Map<?, ?> map, String key, long defVal) {
    if (map == null) return defVal;
    Object v = map.get(key);
    return (v instanceof Number) ? ((Number) v).longValue() : defVal;
  }

  private static int argInt(@Nullable Map<?, ?> map, String key, int defVal) {
    return (int) argLong(map, key, defVal);
  }

  private static double argDouble(@Nullable Map<?, ?> map, String key, double defVal) {
    if (map == null) return defVal;
    Object v = map.get(key);
    return (v instanceof Number) ? ((Number) v).doubleValue() : defVal;
  }

  private static boolean argBool(@Nullable Map<?, ?> map, String key, boolean defVal) {
    if (map == null) return defVal;
    Object v = map.get(key);
    return (v instanceof Boolean) ? (Boolean) v : defVal;
  }

  private static String argString(@Nullable Map<?, ?> map, String key, String defVal) {
    if (map == null) return defVal;
    Object v = map.get(key);
    return (v instanceof String) ? (String) v : defVal;
  }

  @Override
  public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
    final String method = call.method;
    if ("isAvailable".equals(method)) {
      result.success(sNativeLoaded && nativeIsAvailable());
      return;
    }

    if (!sNativeLoaded || !nativeIsAvailable()) {
      result.error("unavailable", "Dongwen Core native library is unavailable on this build", null);
      return;
    }

    final Map<?, ?> args = (call.arguments instanceof Map) ? (Map<?, ?>) call.arguments : null;

    if ("create".equals(method)) {
      enableWindowHdrModeIfAvailable(activity);
      DisplayHdrCaps caps = queryDisplayHdrCaps();
      long id = nativeCreate(
          argInt(args, "hwMode", 0),
          argInt(args, "hdrOutputMode", 0),
          argInt(args, "toneMapCurve", 0),
          argInt(args, "bufferBudgetMb", 64),
          argInt(args, "maxOutputWidth", 0),
          argInt(args, "maxOutputHeight", 0),
          caps.hdrSupported,
          caps.maxNits,
          caps.minNits);
      if (id <= 0) {
        result.error("create_failed", "Failed to create Dongwen Core Android session", null);
        return;
      }
      Map<String, Object> out = new HashMap<>();
      out.put("playerId", id);
      out.put("textureId", -1L);
      out.put("gpuZeroCopy", true);
      out.put("swapchainPassthrough", false);
      out.put("requiresSeeThrough", false);
      out.put("usePlatformView", true);
      out.put("platformViewType", VIEW_TYPE);
      out.put("version", nativeVersionString());
      out.put("hwBackends", nativeProbeHwBackends());
      result.success(out);
      return;
    }

    final long playerId = argLong(args, "playerId", -1L);
    if (playerId <= 0) {
      result.error("invalid_args", "Valid playerId required", null);
      return;
    }

    switch (method) {
      case "dispose":
        nativeDispose(playerId);
        result.success(true);
        return;
      case "open":
        result.success(nativeOpen(
            playerId,
            argString(args, "uri", ""),
            argString(args, "headers", ""),
            argLong(args, "startAtUs", 0L),
            argBool(args, "autoPlay", true)));
        return;
      case "close":
        nativeClose(playerId);
        result.success(true);
        return;
      case "play":
        result.success(nativePlay(playerId));
        return;
      case "pause":
        result.success(nativePause(playerId));
        return;
      case "seek":
        result.success(nativeSeek(playerId, argLong(args, "positionUs", 0L)));
        return;
      case "setRate":
        result.success(nativeSetRate(playerId, argDouble(args, "rate", 1.0)));
        return;
      case "setVolume":
        result.success(nativeSetVolume(playerId, argDouble(args, "volume", 100.0)));
        return;
      case "setHwMode":
        result.success(nativeSetHwMode(playerId, argInt(args, "hwMode", 0)));
        return;
      case "setHdrOutputMode":
        result.success(nativeSetHdrOutputMode(playerId, argInt(args, "hdrOutputMode", 0)));
        return;
      case "setToneMapCurve":
        result.success(nativeSetToneMapCurve(playerId, argInt(args, "toneMapCurve", 0)));
        return;
      case "setFitMode":
        result.success(nativeSetFitMode(playerId, argInt(args, "fitMode", 0)));
        return;
      case "setSubtitleDelay":
        result.success(nativeSetSubtitleDelay(playerId, argDouble(args, "delaySec", 0.0)));
        return;
      case "selectTrack":
        result.success(nativeSelectTrack(
            playerId,
            argInt(args, "trackType", 2),
            argInt(args, "streamIndex", -1)));
        return;
      case "selectTitle":
        result.success(nativeSelectTitle(playerId, argInt(args, "titleIndex", 0)));
        return;
      case "pollSnapshot": {
        Map<String, Object> snap = nativePollSnapshot(
            playerId,
            argBool(args, "includeTracks", false),
            argBool(args, "includeTitles", false),
            argBool(args, "includeChapters", false),
            argBool(args, "includeVideoInfo", false),
            argLong(args, "lastSubtitleBitmapSeq", 0L));
        if (snap == null) {
          result.error("not_found", "Dongwen Core session not found", null);
        } else {
          result.success(snap);
        }
        return;
      }
      case "captureLowResRgba": {
        byte[] rgba = nativeCaptureLowResRgba(
            playerId,
            argInt(args, "width", 256),
            argInt(args, "height", 144));
        result.success(rgba);
        return;
      }
      default:
        result.notImplemented();
    }
  }

  private static final class HdrSurfaceViewFactory extends PlatformViewFactory {
    HdrSurfaceViewFactory() {
      super(StandardMessageCodec.INSTANCE);
    }

    @NonNull
    @Override
    public PlatformView create(@NonNull Context context, int viewId, @Nullable Object args) {
      long playerId = -1L;
      if (args instanceof Map) {
        playerId = argLong((Map<?, ?>) args, "playerId", -1L);
      }
      return new HdrSurfacePlatformView(context, playerId);
    }
  }

  private static final class HdrSurfacePlatformView implements PlatformView, SurfaceHolder.Callback {
    private final FrameLayout rootContainer;
    private final SurfaceView surfaceView;
    private final long playerId;

    HdrSurfacePlatformView(@NonNull Context context, long playerId) {
      this.playerId = playerId;
      this.rootContainer = new FrameLayout(context);
      this.rootContainer.setBackgroundColor(Color.BLACK);
      this.rootContainer.setClickable(false);
      this.rootContainer.setFocusable(false);
      this.rootContainer.setLayoutParams(new ViewGroup.LayoutParams(
          ViewGroup.LayoutParams.MATCH_PARENT,
          ViewGroup.LayoutParams.MATCH_PARENT));

      this.surfaceView = new SurfaceView(context);
      // Elevate to MediaOverlay (-1): strictly above paused background FlutterSurfaceView (-2)
      // and strictly below Flutter Hybrid Composition UI / Danmaku / PGS Subtitle layer (0),
      // while preserving direct SurfaceFlinger HWC 10-bit BT.2020 PQ HDR passthrough!
      this.surfaceView.setZOrderMediaOverlay(true);
      this.surfaceView.setClickable(false);
      this.surfaceView.setFocusable(false);
      this.surfaceView.getHolder().addCallback(this);
      this.rootContainer.addView(
          this.surfaceView,
          new FrameLayout.LayoutParams(
              ViewGroup.LayoutParams.MATCH_PARENT,
              ViewGroup.LayoutParams.MATCH_PARENT));
    }

    @NonNull
    @Override
    public View getView() {
      return rootContainer;
    }

    @Override
    public void surfaceCreated(@NonNull SurfaceHolder holder) {
      if (!sNativeLoaded || playerId <= 0) return;
      Surface s = holder.getSurface();
      if (s != null && s.isValid()) {
        nativeAttachSurface(playerId, s, surfaceView.getWidth(), surfaceView.getHeight());
      }
    }

    @Override
    public void surfaceChanged(@NonNull SurfaceHolder holder, int format, int width, int height) {
      if (!sNativeLoaded || playerId <= 0) return;
      Surface s = holder.getSurface();
      if (s != null && s.isValid()) {
        nativeAttachSurface(playerId, s, width, height);
        nativeUpdateViewport(playerId, width, height);
      }
    }

    @Override
    public void surfaceDestroyed(@NonNull SurfaceHolder holder) {
      if (!sNativeLoaded || playerId <= 0) return;
      nativeDetachSurface(playerId);
    }

    @Override
    public void dispose() {
      surfaceView.getHolder().removeCallback(this);
      if (sNativeLoaded && playerId > 0) {
        nativeDetachSurface(playerId);
      }
    }
  }

  private static native boolean nativeIsAvailable();
  private static native String nativeVersionString();
  private static native String nativeProbeHwBackends();
  private static native long nativeCreate(
      int hwMode,
      int hdrOutputMode,
      int toneMapCurve,
      int bufferBudgetMb,
      int maxOutputWidth,
      int maxOutputHeight,
      boolean displayHdrSupported,
      double displayMaxNits,
      double displayMinNits);
  private static native void nativeDispose(long playerId);
  private static native void nativeAttachSurface(long playerId, Surface surface, int width, int height);
  private static native void nativeUpdateViewport(long playerId, int width, int height);
  private static native void nativeDetachSurface(long playerId);
  private static native int nativeOpen(
      long playerId, String uri, String headers, long startAtUs, boolean autoPlay);
  private static native void nativeClose(long playerId);
  private static native int nativePlay(long playerId);
  private static native int nativePause(long playerId);
  private static native int nativeSeek(long playerId, long positionUs);
  private static native int nativeSetRate(long playerId, double rate);
  private static native int nativeSetVolume(long playerId, double volume);
  private static native int nativeSetHwMode(long playerId, int hwMode);
  private static native int nativeSetHdrOutputMode(long playerId, int hdrOutputMode);
  private static native int nativeSetToneMapCurve(long playerId, int toneMapCurve);
  private static native int nativeSetFitMode(long playerId, int fitMode);
  private static native int nativeSetSubtitleDelay(long playerId, double delaySec);
  private static native int nativeSelectTrack(long playerId, int trackType, int streamIndex);
  private static native int nativeSelectTitle(long playerId, int titleIndex);
  private static native Map<String, Object> nativePollSnapshot(
      long playerId,
      boolean includeTracks,
      boolean includeTitles,
      boolean includeChapters,
      boolean includeVideoInfo,
      long lastSubBitmapSeq);
  private static native byte[] nativeCaptureLowResRgba(long playerId, int width, int height);
}
