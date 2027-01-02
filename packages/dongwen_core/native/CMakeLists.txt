cmake_minimum_required(VERSION 3.16)
project(dongwen_core VERSION 3.0.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(Threads REQUIRED)

option(DONGWEN_CORE_BUILD_SHARED "Build libdongwen_core as a shared library" ON)
option(DONGWEN_CORE_BUILD_TESTS "Build dongwen_core unit and integration tests" ON)

set(DONGWEN_CORE_SOURCES
  src/hwaccel.cpp
  src/hdr_dovi_metadata.cpp
  src/iso_bluray.cpp
  src/media_info.cpp
  src/subtitle_parser.cpp
  src/player_engine.cpp
  src/c_api.cpp
)

if(WIN32)
  list(APPEND DONGWEN_CORE_SOURCES
    src/audio_sink_wasapi.cpp
    src/d3d11_video_renderer.cpp
  )
elseif(ANDROID)
  list(APPEND DONGWEN_CORE_SOURCES
    src/audio_sink_aaudio.cpp
    src/egl_gles_video_renderer.cpp
  )
elseif(APPLE)
  enable_language(OBJCXX)
  list(APPEND DONGWEN_CORE_SOURCES
    src/audio_sink_audiounit.cpp
    src/metal_edr_video_renderer.mm
  )
endif()

if(DONGWEN_CORE_BUILD_SHARED)
  add_library(dongwen_core SHARED ${DONGWEN_CORE_SOURCES})
  target_compile_definitions(dongwen_core PRIVATE DONGWEN_CORE_EXPORTS)
else()
  add_library(dongwen_core STATIC ${DONGWEN_CORE_SOURCES})
endif()

if(WIN32)
  target_compile_definitions(dongwen_core PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _CRT_SECURE_NO_WARNINGS)
endif()

target_include_directories(dongwen_core
  PUBLIC
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
    $<INSTALL_INTERFACE:include>
  PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)

set(FFMPEG_ROOT "" CACHE PATH "Path to prebuilt FFmpeg dev SDK containing include/ and lib/")
if(NOT FFMPEG_ROOT AND DEFINED ENV{FFMPEG_ROOT})
  file(TO_CMAKE_PATH "$ENV{FFMPEG_ROOT}" FFMPEG_ROOT)
endif()
if(FFMPEG_ROOT)
  file(TO_CMAKE_PATH "${FFMPEG_ROOT}" FFMPEG_ROOT)
endif()

if(FFMPEG_ROOT)
  message(STATUS "Using FFmpeg SDK from FFMPEG_ROOT=${FFMPEG_ROOT}")
  target_include_directories(dongwen_core PRIVATE "${FFMPEG_ROOT}/include")
  foreach(fflib avformat avcodec avutil swresample swscale)
    find_library(FFMPEG_${fflib}_LIB
      NAMES ${fflib}
      PATHS "${FFMPEG_ROOT}/lib" "${FFMPEG_ROOT}/bin"
      NO_DEFAULT_PATH
      NO_CMAKE_FIND_ROOT_PATH
      REQUIRED
    )
    target_link_libraries(dongwen_core PRIVATE "${FFMPEG_${fflib}_LIB}")
  endforeach()
else()
  find_package(PkgConfig REQUIRED)
  pkg_check_modules(FFMPEG REQUIRED IMPORTED_TARGET
    libavformat
    libavcodec
    libavutil
    libswresample
    libswscale
  )
  target_link_libraries(dongwen_core PRIVATE PkgConfig::FFMPEG)
endif()

if(WIN32)
  target_link_libraries(dongwen_core PRIVATE d3d11 dxgi d3dcompiler dwmapi user32 gdi32 ole32 uuid)
elseif(ANDROID)
  target_link_libraries(dongwen_core PRIVATE android EGL GLESv3 log dl)
  target_link_options(dongwen_core PRIVATE "-Wl,-z,max-page-size=16384")
elseif(APPLE)
  target_link_libraries(dongwen_core PRIVATE
    "-framework AudioToolbox"
    "-framework CoreGraphics"
    "-framework CoreMedia"
    "-framework CoreVideo"
    "-framework Foundation"
    "-framework Metal"
    "-framework QuartzCore"
    "-framework VideoToolbox"
  )
endif()

target_link_libraries(dongwen_core PRIVATE Threads::Threads)

if(MSVC)
  target_compile_options(dongwen_core PRIVATE /W4 /EHsc /utf-8)
else()
  target_compile_options(dongwen_core PRIVATE -Wall -Wextra -Wpedantic -fvisibility=hidden)
endif()

set_target_properties(dongwen_core PROPERTIES
  VERSION ${PROJECT_VERSION}
  SOVERSION 3
)
if(ANDROID)
  # Android System.loadLibrary requires plain libdongwen_core.so without versioned SONAME suffix
  set_target_properties(dongwen_core PROPERTIES NO_SONAME OFF VERSION "" SOVERSION "")
endif()

if(DONGWEN_CORE_BUILD_TESTS)
  enable_testing()
  add_executable(test_dongwen_core
    tests/test_dongwen_core.cpp
    src/hdr_dovi_metadata.cpp
    src/media_info.cpp
  )
  target_include_directories(test_dongwen_core PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
    ${CMAKE_CURRENT_SOURCE_DIR}/src
  )
  if(FFMPEG_ROOT)
    target_include_directories(test_dongwen_core PRIVATE "${FFMPEG_ROOT}/include")
    foreach(fflib avformat avcodec avutil)
      target_link_libraries(test_dongwen_core PRIVATE "${FFMPEG_${fflib}_LIB}")
    endforeach()
  else()
    target_link_libraries(test_dongwen_core PRIVATE PkgConfig::FFMPEG)
  endif()
  target_link_libraries(test_dongwen_core PRIVATE dongwen_core Threads::Threads)
  if(WIN32)
    target_compile_definitions(test_dongwen_core PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _CRT_SECURE_NO_WARNINGS)
    target_compile_options(test_dongwen_core PRIVATE /W4 /EHsc /utf-8)
    if(FFMPEG_ROOT)
      file(GLOB FFMPEG_RUNTIME_DLLS "${FFMPEG_ROOT}/bin/*.dll")
      foreach(dll ${FFMPEG_RUNTIME_DLLS})
        add_custom_command(TARGET test_dongwen_core POST_BUILD
          COMMAND ${CMAKE_COMMAND} -E copy_if_different "${dll}" "$<TARGET_FILE_DIR:test_dongwen_core>"
        )
      endforeach()
    endif()
  else()
    target_compile_options(test_dongwen_core PRIVATE -Wall -Wextra)
  endif()
  add_test(NAME dongwen_core_suite COMMAND test_dongwen_core)
endif()
