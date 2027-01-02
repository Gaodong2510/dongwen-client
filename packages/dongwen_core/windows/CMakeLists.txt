cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "dongwen_core")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "dongwen_core_plugin")

add_library(${PLUGIN_NAME} SHARED
  "include/dongwen_core/dongwen_core_plugin_c_api.h"
  "dongwen_core_plugin_c_api.cpp"
  "dongwen_core_plugin.h"
  "dongwen_core_plugin.cpp"
)

apply_standard_settings(${PLUGIN_NAME})
target_compile_options(${PLUGIN_NAME} PRIVATE /utf-8)
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin dwmapi gdi32 user32)

set(DONGWEN_FFMPEG_ROOT "")
if(DEFINED ENV{FFMPEG_ROOT})
  file(TO_CMAKE_PATH "$ENV{FFMPEG_ROOT}" _dw_env_ffmpeg_root)
  if(EXISTS "${_dw_env_ffmpeg_root}/include/libavformat/avformat.h")
    set(DONGWEN_FFMPEG_ROOT "${_dw_env_ffmpeg_root}")
  endif()
endif()

set(dongwen_core_bundled_libraries "" PARENT_SCOPE)

if(DONGWEN_FFMPEG_ROOT)
  message(STATUS "[dongwen_core] Building native Dongwen Core DLL with FFMPEG_ROOT=${DONGWEN_FFMPEG_ROOT}")
  set(DONGWEN_CORE_BUILD_SHARED ON CACHE BOOL "" FORCE)
  set(DONGWEN_CORE_BUILD_TESTS OFF CACHE BOOL "" FORCE)
  set(FFMPEG_ROOT "${DONGWEN_FFMPEG_ROOT}" CACHE PATH "" FORCE)
  add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../native" "${CMAKE_CURRENT_BINARY_DIR}/dongwen_core_native")

  target_compile_definitions(${PLUGIN_NAME} PRIVATE DONGWEN_CORE_HAS_NATIVE)
  target_include_directories(${PLUGIN_NAME} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../native/include")
  target_link_libraries(${PLUGIN_NAME} PRIVATE dongwen_core)

  file(GLOB DONGWEN_FFMPEG_DLLS "${DONGWEN_FFMPEG_ROOT}/bin/*.dll")
  set(dongwen_core_bundled_libraries
    "$<TARGET_FILE:dongwen_core>"
    ${DONGWEN_FFMPEG_DLLS}
    PARENT_SCOPE
  )
else()
  message(WARNING "[dongwen_core] FFMPEG_ROOT not set; building plugin without native decoder library")
endif()
