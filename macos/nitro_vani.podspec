Pod::Spec.new do |s|
  s.name             = 'nitro_vani'
  s.version          = '0.4.0'
  s.summary          = 'Audio capture, playback, PCM/WAV processing and on-device speech-to-text on Nitro FFI.'
  s.description      = <<-DESC
Native mic capture and WAV replay, a shared C++ PCM/WAV processing core, and
whisper.cpp speech-to-text, exposed to Flutter through Nitro FFI.
                       DESC
  s.homepage         = 'https://github.com/Shreemanarjun/nitro_vani'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Shreeman Arjun Sahu' => 'shreemansdev@gmail.com' }

  s.source           = { :path => '.' }
  # Classes/ holds forwarders into ../src and symlinks into ios/Classes.
  s.source_files     = 'Classes/**/*'
  s.dependency 'FlutterMacOS'
  s.platform = :osx, '10.15'

  # Same whisper.cpp artifact the SwiftPM build links (scripts/build_whisper_apple.sh).
  s.vendored_frameworks = 'nitro_vani/whisper.xcframework'
  s.frameworks       = 'Accelerate'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'CLANG_CXX_LIBRARY' => 'libc++',
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) VANI_WHISPER=1',
    'HEADER_SEARCH_PATHS' => '$(inherited) "${PODS_TARGET_SRCROOT}/../src/native" "${PODS_TARGET_SRCROOT}/../src" "${PODS_TARGET_SRCROOT}/../lib/src/generated/cpp" "${PODS_TARGET_SRCROOT}/nitro_vani/Sources/VaniSpeechCpp/include"',
  }
  s.swift_version = '5.9'
end
