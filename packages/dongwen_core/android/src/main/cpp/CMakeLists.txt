cmake_minimum_required(VERSION 3.18)
project(dongwen_core_android LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(FFMPEG_ANDROID_ROOT "" CACHE PATH "Root directory containing per-ABI Android FFmpeg SDK (<abi>/include and <abi>/lib)")
if(NOT FFMPEG_ANDROID_ROOT AND DEFINED ENV{FFMPEG_ANDROID_ROOT})
  file(TO_CMAKE_PATH "$ENV{FFMPEG_ANDROID_ROOT}" FFMPEG_ANDROID_ROOT)
endif()
if(NOT FFMPEG_ANDROID_ROOT)
  file(TO_CMAKE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/../../../ffmpeg" FFMPEG_ANDROID_ROOT)
endif()

set(FFMPEG_ABI_DIR "${FFMPEG_ANDROID_ROOT}/${ANDROID_ABI}")

add_library(dongwen_core_jni SHARED
  dongwen_core_jni.cpp
)
target_link_options(dongwen_core_jni PRIVATE "-Wl,-z,max-page-size=16384")
target_link_libraries(dongwen_core_jni PRIVATE android log)

if(EXISTS "${FFMPEG_ABI_DIR}/include/libavformat/avformat.h")
  message(STATUS "Dongwen Core Android [${ANDROID_ABI}]: Found FFmpeg SDK at ${FFMPEG_ABI_DIR}")
  set(FFMPEG_ROOT "${FFMPEG_ABI_DIR}" CACHE PATH "" FORCE)
  set(DONGWEN_CORE_BUILD_SHARED ON CACHE BOOL "" FORCE)
  set(DONGWEN_CORE_BUILD_TESTS OFF CACHE BOOL "" FORCE)
  add_subdirectory(
    "${CMAKE_CURRENT_SOURCE_DIR}/../../../../native"
    "${CMAKE_CURRENT_BINARY_DIR}/dongwen_core_native"
  )
  target_compile_definitions(dongwen_core_jni PRIVATE DONGWEN_CORE_HAS_NATIVE=1)
  target_include_directories(dongwen_core_jni PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/../../../../native/include"
  )
  target_link_libraries(dongwen_core_jni PRIVATE dongwen_core)
else()
  message(WARNING "Dongwen Core Android [${ANDROID_ABI}]: No FFmpeg SDK at ${FFMPEG_ABI_DIR}; building stub JNI.")
endif()
