# Keep LiteRT / TensorFlow Lite JNI & reflection classes intact under R8 release shrinking
-keep class org.tensorflow.lite.** { *; }
-keep interface org.tensorflow.lite.** { *; }
-keep class com.google.ai.edge.litert.** { *; }
-dontwarn org.tensorflow.lite.**
-dontwarn com.google.ai.edge.litert.**

# Keep Dongwen Core 3.0 JNI & AI danmaku mask bridge classes
-keep class cc.dongwen.core.** { *; }
-keep class cc.dongwen.dongwen.DanmakuMaskEngine { *; }
