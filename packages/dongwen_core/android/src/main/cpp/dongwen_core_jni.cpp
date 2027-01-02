#include <android/native_window_jni.h>
#include <jni.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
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

#ifdef DONGWEN_CORE_HAS_NATIVE

struct AndroidPlayerSession {
  dw_player_t* handle = nullptr;
  ANativeWindow* window = nullptr;
  int32_t fit_mode = DW_FIT_CONTAIN;
  int32_t view_w = 0;
  int32_t view_h = 0;
  std::atomic<bool> closing{false};
  std::mutex win_mu;

  explicit AndroidPlayerSession(dw_player_t* h) : handle(h) {}

  void AttachSurface(JNIEnv* env, jobject jsurface, int32_t width, int32_t height) {
    if (closing.load() || !handle) return;
    std::lock_guard<std::mutex> lock(win_mu);
    ANativeWindow* next_win = jsurface ? ANativeWindow_fromSurface(env, jsurface) : nullptr;
    if (window) {
      dw_player_set_presentation_hwnd(handle, nullptr, nullptr);
      ANativeWindow_release(window);
      window = nullptr;
    }
    window = next_win;
    if (window) {
      view_w = width > 0 ? width : ANativeWindow_getWidth(window);
      view_h = height > 0 ? height : ANativeWindow_getHeight(window);
      dw_player_set_presentation_hwnd(handle, window, nullptr);
      dw_player_set_viewport(handle, std::max(16, view_w), std::max(16, view_h), fit_mode);
    }
  }

  void UpdateViewport(int32_t width, int32_t height) {
    if (closing.load() || !handle) return;
    std::lock_guard<std::mutex> lock(win_mu);
    if (width > 0) view_w = width;
    if (height > 0) view_h = height;
    if (view_w > 0 && view_h > 0) {
      dw_player_set_viewport(handle, view_w, view_h, fit_mode);
    }
  }

  void SetFit(int32_t next_fit) {
    if (closing.load() || !handle) return;
    std::lock_guard<std::mutex> lock(win_mu);
    fit_mode = std::clamp(next_fit, 0, 4);
    if (view_w > 0 && view_h > 0) {
      dw_player_set_viewport(handle, view_w, view_h, fit_mode);
    }
  }

  void DetachSurface() {
    std::lock_guard<std::mutex> lock(win_mu);
    if (handle) {
      dw_player_set_presentation_hwnd(handle, nullptr, nullptr);
    }
    if (window) {
      ANativeWindow_release(window);
      window = nullptr;
    }
  }

  ~AndroidPlayerSession() {
    closing.store(true);
    DetachSurface();
    if (handle) {
      dw_player_close(handle);
      dw_player_destroy(handle);
      handle = nullptr;
    }
  }
};

std::mutex g_mu;
int64_t g_next_id = 1;
std::map<int64_t, std::shared_ptr<AndroidPlayerSession>> g_sessions;

std::shared_ptr<AndroidPlayerSession> FindSession(int64_t id) {
  std::lock_guard<std::mutex> lock(g_mu);
  auto it = g_sessions.find(id);
  return (it != g_sessions.end()) ? it->second : nullptr;
}

std::string JStringToStd(JNIEnv* env, jstring js) {
  if (!js) return "";
  const char* utf = env->GetStringUTFChars(js, nullptr);
  if (!utf) return "";
  std::string out(utf);
  env->ReleaseStringUTFChars(js, utf);
  return out;
}

void PutMapEntry(JNIEnv* env, jobject map, jmethodID put_mid, const char* key, jobject val) {
  jstring jkey = env->NewStringUTF(key);
  env->CallObjectMethod(map, put_mid, jkey, val);
  env->DeleteLocalRef(jkey);
  if (val) env->DeleteLocalRef(val);
}

jobject BoxInt(JNIEnv* env, int32_t v) {
  jclass cls = env->FindClass("java/lang/Integer");
  jmethodID mid = env->GetStaticMethodID(cls, "valueOf", "(I)Ljava/lang/Integer;");
  jobject obj = env->CallStaticObjectMethod(cls, mid, v);
  env->DeleteLocalRef(cls);
  return obj;
}

jobject BoxLong(JNIEnv* env, int64_t v) {
  jclass cls = env->FindClass("java/lang/Long");
  jmethodID mid = env->GetStaticMethodID(cls, "valueOf", "(J)Ljava/lang/Long;");
  jobject obj = env->CallStaticObjectMethod(cls, mid, static_cast<jlong>(v));
  env->DeleteLocalRef(cls);
  return obj;
}

jobject BoxDouble(JNIEnv* env, double v) {
  jclass cls = env->FindClass("java/lang/Double");
  jmethodID mid = env->GetStaticMethodID(cls, "valueOf", "(D)Ljava/lang/Double;");
  jobject obj = env->CallStaticObjectMethod(cls, mid, v);
  env->DeleteLocalRef(cls);
  return obj;
}

jobject BoxBool(JNIEnv* env, bool v) {
  jclass cls = env->FindClass("java/lang/Boolean");
  jmethodID mid = env->GetStaticMethodID(cls, "valueOf", "(Z)Ljava/lang/Boolean;");
  jobject obj = env->CallStaticObjectMethod(cls, mid, static_cast<jboolean>(v ? JNI_TRUE : JNI_FALSE));
  env->DeleteLocalRef(cls);
  return obj;
}

#endif  // DONGWEN_CORE_HAS_NATIVE

}  // namespace

extern "C" {

JNIEXPORT jboolean JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeIsAvailable(JNIEnv* /*env*/, jclass /*clazz*/) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  return JNI_TRUE;
#else
  return JNI_FALSE;
#endif
}

JNIEXPORT jstring JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeVersionString(JNIEnv* env, jclass /*clazz*/) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  return env->NewStringUTF(dw_core_version_string());
#else
  return env->NewStringUTF("Dongwen Core 3.0 (unavailable)");
#endif
}

JNIEXPORT jstring JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeProbeHwBackends(JNIEnv* env, jclass /*clazz*/) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  char buf[256]{};
  dw_core_probe_hw_backends(buf, static_cast<int32_t>(sizeof(buf)));
  return env->NewStringUTF(buf);
#else
  return env->NewStringUTF("");
#endif
}

JNIEXPORT jlong JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeCreate(
    JNIEnv* /*env*/,
    jclass /*clazz*/,
    jint hw_mode,
    jint hdr_output_mode,
    jint tone_map_curve,
    jint buffer_budget_mb,
    jint max_w,
    jint max_h,
    jboolean display_hdr_supported,
    jdouble display_max_nits,
    jdouble display_min_nits) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  dw_config_t cfg{};
  dw_config_init_default(&cfg);
  cfg.hw_mode = hw_mode;
  cfg.hdr_output_mode = hdr_output_mode;
  cfg.tone_map_curve = tone_map_curve;
  cfg.buffer_budget_mb = buffer_budget_mb > 0 ? buffer_budget_mb : 64;
  cfg.max_output_width = max_w;
  cfg.max_output_height = max_h;

  dw_player_t* handle = dw_player_create(&cfg);
  if (!handle) return -1;

  dw_player_set_display_hdr_capabilities(
      handle,
      display_hdr_supported == JNI_TRUE ? 1 : 0,
      display_max_nits,
      display_min_nits,
      203.0);
  dw_player_enable_native_audio(handle, 1);
  dw_player_enable_gpu_surface(handle, 1);

  auto session = std::make_shared<AndroidPlayerSession>(handle);
  std::lock_guard<std::mutex> lock(g_mu);
  const int64_t id = g_next_id++;
  g_sessions[id] = std::move(session);
  return static_cast<jlong>(id);
#else
  (void)hw_mode;
  (void)hdr_output_mode;
  (void)tone_map_curve;
  (void)buffer_budget_mb;
  (void)max_w;
  (void)max_h;
  (void)display_hdr_supported;
  (void)display_max_nits;
  (void)display_min_nits;
  return -1;
#endif
}

JNIEXPORT void JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeDispose(
    JNIEnv* /*env*/,
    jclass /*clazz*/,
    jlong player_id) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  std::shared_ptr<AndroidPlayerSession> session;
  {
    std::lock_guard<std::mutex> lock(g_mu);
    auto it = g_sessions.find(static_cast<int64_t>(player_id));
    if (it != g_sessions.end()) {
      session = std::move(it->second);
      g_sessions.erase(it);
    }
  }
  if (session) {
    session->closing.store(true);
    session->DetachSurface();
    std::thread([s = std::move(session)]() mutable { s.reset(); }).detach();
  }
#else
  (void)player_id;
#endif
}

JNIEXPORT void JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeAttachSurface(
    JNIEnv* env,
    jclass /*clazz*/,
    jlong player_id,
    jobject surface,
    jint width,
    jint height) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(static_cast<int64_t>(player_id));
  if (s) s->AttachSurface(env, surface, width, height);
#else
  (void)env;
  (void)player_id;
  (void)surface;
  (void)width;
  (void)height;
#endif
}

JNIEXPORT void JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeUpdateViewport(
    JNIEnv* /*env*/,
    jclass /*clazz*/,
    jlong player_id,
    jint width,
    jint height) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(static_cast<int64_t>(player_id));
  if (s) s->UpdateViewport(width, height);
#else
  (void)player_id;
  (void)width;
  (void)height;
#endif
}

JNIEXPORT void JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeDetachSurface(
    JNIEnv* /*env*/,
    jclass /*clazz*/,
    jlong player_id) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(static_cast<int64_t>(player_id));
  if (s) s->DetachSurface();
#else
  (void)player_id;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeOpen(
    JNIEnv* env,
    jclass /*clazz*/,
    jlong player_id,
    jstring juri,
    jstring jheaders,
    jlong start_us,
    jboolean auto_play) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(static_cast<int64_t>(player_id));
  if (!s || !s->handle || s->closing.load()) return -1;
  const std::string uri = JStringToStd(env, juri);
  const std::string headers = JStringToStd(env, jheaders);
  return dw_player_open_async(
      s->handle,
      uri.c_str(),
      headers.empty() ? nullptr : headers.c_str(),
      static_cast<int64_t>(start_us),
      auto_play == JNI_TRUE ? 1 : 0);
#else
  (void)env;
  (void)player_id;
  (void)juri;
  (void)jheaders;
  (void)start_us;
  (void)auto_play;
  return -1;
#endif
}

JNIEXPORT void JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeClose(
    JNIEnv* /*env*/,
    jclass /*clazz*/,
    jlong player_id) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(static_cast<int64_t>(player_id));
  if (s) {
    std::thread([session = std::move(s)]() {
      if (session->handle) dw_player_close(session->handle);
    }).detach();
  }
#else
  (void)player_id;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativePlay(JNIEnv*, jclass, jlong id) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_play(s->handle) : -1;
#else
  (void)id;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativePause(JNIEnv*, jclass, jlong id) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_pause(s->handle) : -1;
#else
  (void)id;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSeek(JNIEnv*, jclass, jlong id, jlong pos_us) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_seek(s->handle, pos_us) : -1;
#else
  (void)id;
  (void)pos_us;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSetRate(JNIEnv*, jclass, jlong id, jdouble rate) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_set_rate(s->handle, rate) : -1;
#else
  (void)id;
  (void)rate;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSetVolume(JNIEnv*, jclass, jlong id, jdouble vol) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_set_volume(s->handle, vol) : -1;
#else
  (void)id;
  (void)vol;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSetHwMode(JNIEnv*, jclass, jlong id, jint mode) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_set_hw_mode(s->handle, mode) : -1;
#else
  (void)id;
  (void)mode;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSetHdrOutputMode(JNIEnv*, jclass, jlong id, jint mode) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_set_hdr_output_mode(s->handle, mode) : -1;
#else
  (void)id;
  (void)mode;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSetToneMapCurve(JNIEnv*, jclass, jlong id, jint curve) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_set_tone_map_curve(s->handle, curve) : -1;
#else
  (void)id;
  (void)curve;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSetFitMode(JNIEnv*, jclass, jlong id, jint fit) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  if (!s) return -1;
  s->SetFit(fit);
  return 0;
#else
  (void)id;
  (void)fit;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSetSubtitleDelay(JNIEnv*, jclass, jlong id, jdouble sec) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_set_subtitle_delay(s->handle, sec) : -1;
#else
  (void)id;
  (void)sec;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSelectTrack(
    JNIEnv*, jclass, jlong id, jint track_type, jint stream_idx) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_select_track(s->handle, track_type, stream_idx) : -1;
#else
  (void)id;
  (void)track_type;
  (void)stream_idx;
  return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeSelectTitle(JNIEnv*, jclass, jlong id, jint title_idx) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  return (s && s->handle) ? dw_player_select_title(s->handle, title_idx) : -1;
#else
  (void)id;
  (void)title_idx;
  return -1;
#endif
}

JNIEXPORT jbyteArray JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativeCaptureLowResRgba(
    JNIEnv* env, jclass, jlong id, jint w, jint h) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  if (!s || !s->handle || w <= 0 || h <= 0) return nullptr;
  const int32_t bytes = w * h * 4;
  std::vector<uint8_t> rgba(static_cast<size_t>(bytes));
  if (dw_player_capture_low_res_rgba(s->handle, w, h, rgba.data(), bytes) != 1) {
    return nullptr;
  }
  jbyteArray arr = env->NewByteArray(bytes);
  if (arr) {
    env->SetByteArrayRegion(arr, 0, bytes, reinterpret_cast<const jbyte*>(rgba.data()));
  }
  return arr;
#else
  (void)env;
  (void)id;
  (void)w;
  (void)h;
  return nullptr;
#endif
}

JNIEXPORT jobject JNICALL
Java_cc_dongwen_core_DongwenCorePlugin_nativePollSnapshot(
    JNIEnv* env,
    jclass,
    jlong id,
    jboolean include_tracks,
    jboolean include_titles,
    jboolean include_chapters,
    jboolean include_video_info,
    jlong last_sub_bmp_seq) {
#ifdef DONGWEN_CORE_HAS_NATIVE
  auto s = FindSession(id);
  if (!s || !s->handle || s->closing.load()) return nullptr;

  jclass map_cls = env->FindClass("java/util/HashMap");
  jmethodID map_init = env->GetMethodID(map_cls, "<init>", "()V");
  jmethodID map_put =
      env->GetMethodID(map_cls, "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;");

  jclass list_cls = env->FindClass("java/util/ArrayList");
  jmethodID list_init = env->GetMethodID(list_cls, "<init>", "()V");
  jmethodID list_add = env->GetMethodID(list_cls, "add", "(Ljava/lang/Object;)Z");

  jobject snap = env->NewObject(map_cls, map_init);
  PutMapEntry(env, snap, map_put, "state", BoxInt(env, dw_player_get_state(s->handle)));
  PutMapEntry(
      env,
      snap,
      map_put,
      "hasFirstFrame",
      BoxBool(env, dw_player_has_first_frame(s->handle) != 0));
  PutMapEntry(env, snap, map_put, "positionUs", BoxLong(env, dw_player_get_position_us(s->handle)));
  PutMapEntry(env, snap, map_put, "durationUs", BoxLong(env, dw_player_get_duration_us(s->handle)));
  PutMapEntry(env, snap, map_put, "bufferedUs", BoxLong(env, dw_player_get_buffered_us(s->handle)));
  PutMapEntry(env, snap, map_put, "activeTitle", BoxInt(env, dw_player_get_active_title(s->handle)));

  char sub_buf[2048]{};
  const int32_t sub_len =
      dw_player_get_active_subtitle(s->handle, sub_buf, static_cast<int32_t>(sizeof(sub_buf)));
  PutMapEntry(env, snap, map_put, "activeSubtitle", env->NewStringUTF(sub_len > 0 ? sub_buf : ""));

  dw_subtitle_bitmap_t bmp_meta{};
  const int32_t probe = dw_player_copy_active_subtitle_bitmap(s->handle, nullptr, 0, &bmp_meta);
  if (probe == 0 || bmp_meta.bitmap_seq == 0 || bmp_meta.width <= 0 || bmp_meta.height <= 0) {
    PutMapEntry(env, snap, map_put, "subtitleBitmapSeq", BoxLong(env, 0));
  } else {
    PutMapEntry(
        env, snap, map_put, "subtitleBitmapSeq", BoxLong(env, static_cast<int64_t>(bmp_meta.bitmap_seq)));
    if (static_cast<uint64_t>(std::max<jlong>(0, last_sub_bmp_seq)) != bmp_meta.bitmap_seq) {
      const size_t rgba_bytes =
          static_cast<size_t>(bmp_meta.width) * static_cast<size_t>(bmp_meta.height) * 4u;
      if (rgba_bytes > 0 && rgba_bytes <= 32u * 1024u * 1024u) {
        std::vector<uint8_t> rgba(rgba_bytes);
        if (dw_player_copy_active_subtitle_bitmap(
                s->handle, rgba.data(), static_cast<int32_t>(rgba_bytes), &bmp_meta) == 1) {
          jobject bm = env->NewObject(map_cls, map_init);
          PutMapEntry(env, bm, map_put, "seq", BoxLong(env, static_cast<int64_t>(bmp_meta.bitmap_seq)));
          PutMapEntry(env, bm, map_put, "canvasWidth", BoxInt(env, bmp_meta.canvas_width));
          PutMapEntry(env, bm, map_put, "canvasHeight", BoxInt(env, bmp_meta.canvas_height));
          PutMapEntry(env, bm, map_put, "x", BoxInt(env, bmp_meta.x));
          PutMapEntry(env, bm, map_put, "y", BoxInt(env, bmp_meta.y));
          PutMapEntry(env, bm, map_put, "width", BoxInt(env, bmp_meta.width));
          PutMapEntry(env, bm, map_put, "height", BoxInt(env, bmp_meta.height));
          jbyteArray jrgba = env->NewByteArray(static_cast<jsize>(rgba_bytes));
          if (jrgba) {
            env->SetByteArrayRegion(
                jrgba, 0, static_cast<jsize>(rgba_bytes), reinterpret_cast<const jbyte*>(rgba.data()));
            PutMapEntry(env, bm, map_put, "rgba", jrgba);
          }
          PutMapEntry(env, snap, map_put, "subtitleBitmap", bm);
        }
      }
    }
  }

  bool want_vi = (include_video_info == JNI_TRUE);
  bool want_tracks = (include_tracks == JNI_TRUE);
  bool want_titles = (include_titles == JNI_TRUE);
  bool want_chapters = (include_chapters == JNI_TRUE);

  jobject events_list = env->NewObject(list_cls, list_init);
  dw_event_t ev{};
  while (dw_player_poll_event(s->handle, &ev) == 1) {
    if (ev.type == DW_EVENT_VIDEO_INFO_CHANGED || ev.type == DW_EVENT_OPENED) want_vi = true;
    if (ev.type == DW_EVENT_TRACKS_CHANGED || ev.type == DW_EVENT_OPENED) want_tracks = true;
    if (ev.type == DW_EVENT_TITLES_CHANGED || ev.type == DW_EVENT_OPENED) want_titles = true;
    if (ev.type == DW_EVENT_CHAPTERS_CHANGED || ev.type == DW_EVENT_OPENED) want_chapters = true;

    jobject em = env->NewObject(map_cls, map_init);
    PutMapEntry(env, em, map_put, "type", BoxInt(env, ev.type));
    PutMapEntry(env, em, map_put, "code", BoxInt(env, ev.code));
    PutMapEntry(env, em, map_put, "timestampUs", BoxLong(env, ev.timestamp_us));
    PutMapEntry(env, em, map_put, "message", env->NewStringUTF(ev.message));
    env->CallBooleanMethod(events_list, list_add, em);
    env->DeleteLocalRef(em);
  }
  PutMapEntry(env, snap, map_put, "events", events_list);

  if (want_vi) {
    dw_video_info_t vi{};
    if (dw_player_get_video_info(s->handle, &vi) == 0 && vi.width > 0 && vi.height > 0) {
      jobject vm = env->NewObject(map_cls, map_init);
      PutMapEntry(env, vm, map_put, "width", BoxInt(env, vi.width));
      PutMapEntry(env, vm, map_put, "height", BoxInt(env, vi.height));
      PutMapEntry(env, vm, map_put, "frameRate", BoxDouble(env, vi.frame_rate));
      PutMapEntry(env, vm, map_put, "bitDepth", BoxInt(env, vi.bit_depth));
      PutMapEntry(env, vm, map_put, "hdrFormat", BoxInt(env, vi.hdr_format));
      PutMapEntry(env, vm, map_put, "isSoftwareDecode", BoxBool(env, vi.is_software_decode != 0));
      PutMapEntry(env, vm, map_put, "maxCllNits", BoxDouble(env, vi.max_cll_nits));
      PutMapEntry(env, vm, map_put, "maxFallNits", BoxDouble(env, vi.max_fall_nits));
      PutMapEntry(env, vm, map_put, "masteringMinNits", BoxDouble(env, vi.mastering_min_nits));
      PutMapEntry(env, vm, map_put, "masteringMaxNits", BoxDouble(env, vi.mastering_max_nits));
      PutMapEntry(env, vm, map_put, "displayMaxNits", BoxDouble(env, vi.display_max_nits));
      PutMapEntry(env, vm, map_put, "hdrPassthroughActive", BoxBool(env, vi.hdr_passthrough_active != 0));
      PutMapEntry(env, vm, map_put, "doviProfile", BoxInt(env, vi.dovi_profile));
      PutMapEntry(env, vm, map_put, "doviRpuActive", BoxBool(env, vi.dovi_rpu_active != 0));
      PutMapEntry(env, vm, map_put, "isIsoDisc", BoxBool(env, vi.is_iso_disc != 0));
      PutMapEntry(env, vm, map_put, "colorInfo", env->NewStringUTF(vi.color_info));
      PutMapEntry(env, vm, map_put, "decoderLabel", env->NewStringUTF(vi.decoder_label));
      PutMapEntry(env, vm, map_put, "pipelineLabel", env->NewStringUTF(vi.pipeline_label));
      PutMapEntry(env, snap, map_put, "videoInfo", vm);
    }
  }

  if (want_tracks) {
    jobject tl = env->NewObject(list_cls, list_init);
    const int32_t cnt = dw_player_get_track_count(s->handle);
    for (int32_t i = 0; i < cnt; ++i) {
      dw_track_info_t ti{};
      if (dw_player_get_track_info(s->handle, i, &ti) != 0) continue;
      jobject tm = env->NewObject(map_cls, map_init);
      PutMapEntry(env, tm, map_put, "streamIndex", BoxInt(env, ti.stream_index));
      PutMapEntry(env, tm, map_put, "type", BoxInt(env, ti.type));
      PutMapEntry(env, tm, map_put, "title", env->NewStringUTF(ti.title));
      PutMapEntry(env, tm, map_put, "language", env->NewStringUTF(ti.language));
      PutMapEntry(env, tm, map_put, "codec", env->NewStringUTF(ti.codec));
      PutMapEntry(env, tm, map_put, "channels", BoxInt(env, ti.channels));
      PutMapEntry(env, tm, map_put, "sampleRate", BoxInt(env, ti.sample_rate));
      PutMapEntry(env, tm, map_put, "width", BoxInt(env, ti.width));
      PutMapEntry(env, tm, map_put, "height", BoxInt(env, ti.height));
      PutMapEntry(env, tm, map_put, "bitDepth", BoxInt(env, ti.bit_depth));
      PutMapEntry(env, tm, map_put, "isDefault", BoxBool(env, ti.is_default != 0));
      PutMapEntry(env, tm, map_put, "isBitmap", BoxBool(env, ti.is_bitmap != 0));
      env->CallBooleanMethod(tl, list_add, tm);
      env->DeleteLocalRef(tm);
    }
    PutMapEntry(env, snap, map_put, "tracks", tl);
  }

  if (want_titles) {
    jobject tl = env->NewObject(list_cls, list_init);
    const int32_t cnt = dw_player_get_title_count(s->handle);
    for (int32_t i = 0; i < cnt; ++i) {
      dw_title_info_t ti{};
      if (dw_player_get_title_info(s->handle, i, &ti) != 0) continue;
      jobject tm = env->NewObject(map_cls, map_init);
      PutMapEntry(env, tm, map_put, "index", BoxInt(env, ti.index));
      PutMapEntry(env, tm, map_put, "playlistId", BoxInt(env, ti.playlist_id));
      PutMapEntry(env, tm, map_put, "durationUs", BoxLong(env, ti.duration_us));
      PutMapEntry(env, tm, map_put, "sizeBytes", BoxLong(env, static_cast<int64_t>(ti.size_bytes)));
      PutMapEntry(env, tm, map_put, "chapterCount", BoxInt(env, ti.chapter_count));
      PutMapEntry(env, tm, map_put, "clipCount", BoxInt(env, ti.clip_count));
      PutMapEntry(env, tm, map_put, "name", env->NewStringUTF(ti.name));
      env->CallBooleanMethod(tl, list_add, tm);
      env->DeleteLocalRef(tm);
    }
    PutMapEntry(env, snap, map_put, "titles", tl);
  }

  if (want_chapters) {
    jobject cl = env->NewObject(list_cls, list_init);
    const int32_t cnt = dw_player_get_chapter_count(s->handle);
    for (int32_t i = 0; i < cnt; ++i) {
      dw_chapter_info_t ci{};
      if (dw_player_get_chapter_info(s->handle, i, &ci) != 0) continue;
      jobject cm = env->NewObject(map_cls, map_init);
      PutMapEntry(env, cm, map_put, "index", BoxInt(env, ci.index));
      PutMapEntry(env, cm, map_put, "startUs", BoxLong(env, ci.start_us));
      PutMapEntry(env, cm, map_put, "endUs", BoxLong(env, ci.end_us));
      PutMapEntry(env, cm, map_put, "title", env->NewStringUTF(ci.title));
      env->CallBooleanMethod(cl, list_add, cm);
      env->DeleteLocalRef(cm);
    }
    PutMapEntry(env, snap, map_put, "chapters", cl);
  }

  env->DeleteLocalRef(map_cls);
  env->DeleteLocalRef(list_cls);
  return snap;
#else
  (void)env;
  (void)id;
  (void)include_tracks;
  (void)include_titles;
  (void)include_chapters;
  (void)include_video_info;
  (void)last_sub_bmp_seq;
  return nullptr;
#endif
}

}  // extern "C"
