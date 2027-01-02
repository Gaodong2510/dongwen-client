require 'fileutils'

Pod::Spec.new do |s|
  s.name             = 'dongwen_core'
  s.version          = '3.0.0'
  s.summary          = 'Dongwen Core 3.0 — Commercial Native Cinema Playback Engine for iOS (VideoToolbox + Metal 16-bit EDR + DV P5/P8 + Blu-ray ISO)'
  s.description      = <<-DESC
Self-owned Dongwen Core 3.0 playback engine featuring VideoToolbox 10-bit zero-copy Metal EDR HDR10 / Dolby Vision P5 & P8 shader rendering, AudioUnit RemoteIO output, PGS bitmap subtitles, and UDF 2.50 Blu-ray ISO support.
                       DESC
  s.homepage         = 'https://www.dongwen.cc'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'Dongwen' => 'support@dongwen.cc' }
  s.source           = { :path => '.' }

  # Copy ../native/{include,src} as real directories inside ios/NativeCore so CocoaPods PathList
  # (Ruby Find.find, which skips directory symlinks) indexes and compiles every C++/ObjC++ source.
  native_dir = File.join(__dir__, 'NativeCore')
  native_target = File.expand_path('../native', __dir__)
  if File.directory?(native_target)
    FileUtils.rm_rf(native_dir)
    FileUtils.mkdir_p(native_dir)
    FileUtils.cp_r(File.join(native_target, 'include'), native_dir)
    FileUtils.cp_r(File.join(native_target, 'src'), native_dir)
  end

  ffmpeg_root = ENV['FFMPEG_IOS_ROOT']
  if ffmpeg_root.nil? || ffmpeg_root.strip.empty?
    ffmpeg_root = File.expand_path('FFmpeg', __dir__)
  end
  has_ffmpeg = File.exist?(File.join(ffmpeg_root, 'include', 'libavformat', 'avformat.h'))

  src_files = ['Classes/**/*.{h,m,mm}']
  if has_ffmpeg
    src_files += [
      'NativeCore/include/*.h',
      'NativeCore/src/*.hpp',
      'NativeCore/src/hwaccel.cpp',
      'NativeCore/src/hdr_dovi_metadata.cpp',
      'NativeCore/src/iso_bluray.cpp',
      'NativeCore/src/media_info.cpp',
      'NativeCore/src/subtitle_parser.cpp',
      'NativeCore/src/player_engine.cpp',
      'NativeCore/src/c_api.cpp',
      'NativeCore/src/audio_sink_audiounit.cpp',
      'NativeCore/src/metal_edr_video_renderer.mm',
    ]
  end

  s.source_files = src_files
  s.public_header_files = 'Classes/**/*.h'
  s.private_header_files = has_ffmpeg ? ['NativeCore/include/*.h', 'NativeCore/src/*.hpp'] : []
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

  s.frameworks = [
    'AudioToolbox',
    'AVFoundation',
    'CFNetwork',
    'CoreFoundation',
    'CoreGraphics',
    'CoreImage',
    'CoreMedia',
    'CoreVideo',
    'Foundation',
    'Metal',
    'QuartzCore',
    'Security',
    'UIKit',
    'VideoToolbox',
  ]
  s.libraries = 'c++', 'z', 'bz2', 'iconv'

  xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'CLANG_CXX_LIBRARY' => 'libc++',
    'GCC_OPTIMIZATION_LEVEL' => '3',
  }

  if has_ffmpeg
    xcconfig['GCC_PREPROCESSOR_DEFINITIONS'] = '$(inherited) DONGWEN_CORE_HAS_NATIVE=1 DONGWEN_CORE_EXPORTS=1'
    xcconfig['HEADER_SEARCH_PATHS'] = "$(inherited) \"$(PODS_TARGET_SRCROOT)/NativeCore/include\" \"$(PODS_TARGET_SRCROOT)/NativeCore/src\" \"#{ffmpeg_root}/include\""
    xcconfig['LIBRARY_SEARCH_PATHS'] = "$(inherited) \"#{ffmpeg_root}/lib\""
    xcconfig['OTHER_LDFLAGS'] = "$(inherited) \"#{ffmpeg_root}/lib/libavformat.a\" \"#{ffmpeg_root}/lib/libavcodec.a\" \"#{ffmpeg_root}/lib/libswresample.a\" \"#{ffmpeg_root}/lib/libswscale.a\" \"#{ffmpeg_root}/lib/libavutil.a\""
  end

  s.pod_target_xcconfig = xcconfig
end
