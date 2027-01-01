cmake_minimum_required(VERSION 3.16)
project(dongwen_core VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(Threads REQUIRED)
find_package(PkgConfig REQUIRED)

pkg_check_modules(FFMPEG REQUIRED IMPORTED_TARGET
  libavformat
  libavcodec
  libavutil
  libswresample
  libswscale
)

option(DONGWEN_CORE_BUILD_SHARED "Build libdongwen_core as a shared library" ON)
option(DONGWEN_CORE_BUILD_TESTS "Build dongwen_core unit and integration tests" ON)

set(DONGWEN_CORE_SOURCES
  src/hwaccel.cpp
  src/media_info.cpp
  src/subtitle_parser.cpp
  src/player_engine.cpp
  src/c_api.cpp
)

if(DONGWEN_CORE_BUILD_SHARED)
  add_library(dongwen_core SHARED ${DONGWEN_CORE_SOURCES})
  target_compile_definitions(dongwen_core PRIVATE DONGWEN_CORE_EXPORTS)
else()
  add_library(dongwen_core STATIC ${DONGWEN_CORE_SOURCES})
endif()

target_include_directories(dongwen_core
  PUBLIC
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
    $<INSTALL_INTERFACE:include>
  PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)

target_link_libraries(dongwen_core
  PRIVATE
    PkgConfig::FFMPEG
    Threads::Threads
)

if(MSVC)
  target_compile_options(dongwen_core PRIVATE /W4 /EHsc)
else()
  target_compile_options(dongwen_core PRIVATE -Wall -Wextra -Wpedantic -fvisibility=hidden)
endif()

set_target_properties(dongwen_core PROPERTIES
  VERSION ${PROJECT_VERSION}
  SOVERSION 0
)

if(DONGWEN_CORE_BUILD_TESTS)
  enable_testing()
  add_executable(test_dongwen_core tests/test_dongwen_core.cpp)
  target_include_directories(test_dongwen_core PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/include)
  target_link_libraries(test_dongwen_core PRIVATE dongwen_core Threads::Threads)
  if(NOT MSVC)
    target_compile_options(test_dongwen_core PRIVATE -Wall -Wextra)
  endif()
  add_test(NAME dongwen_core_suite COMMAND test_dongwen_core)
endif()
