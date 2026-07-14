#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint nitro_vani.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'nitro_vani'
  s.version          = '0.0.1'
  s.summary          = 'A new Flutter FFI plugin project.'
  s.description      = <<-DESC
A new Flutter FFI plugin project.
                       DESC
  s.homepage         = 'http://example.com'
  s.license         = { :file => '../LICENSE' }
  s.author          = { 'Your Company' => 'email@example.com' }

  s.source           = { :path => '.' }
  s.source_files = 'Classes/**/*', 'lib/src/generated/swift/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'

  s.dependency 'nitro'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'CLANG_CXX_LIBRARY' => 'libc++',
    'HEADER_SEARCH_PATHS' => '$(inherited) "${PODS_ROOT}/../.symlinks/plugins/nitro/src/native" "${PODS_TARGET_SRCROOT}/../src" "${PODS_TARGET_SRCROOT}/../lib/src/generated/cpp" "${PODS_TARGET_SRCROOT}/whisper_include"',
    # Real whisper.cpp STT — scoped to the iOS SIMULATOR SDK, where a prebuilt
    # arm64 static lib is vendored (see scripts/build_whisper_ios_sim.sh).
    # Device builds keep the reference engine (add a device slice / xcframework
    # for production). Defining VANI_WHISPER only for the sim compiles the
    # whisper path in HybridVaniSpeech.cpp there.
    'GCC_PREPROCESSOR_DEFINITIONS[sdk=iphonesimulator*]' => '$(inherited) VANI_WHISPER=1',
    'LIBRARY_SEARCH_PATHS[sdk=iphonesimulator*]' => '$(inherited) "${PODS_TARGET_SRCROOT}/Frameworks"',
    'OTHER_LDFLAGS[sdk=iphonesimulator*]' => '$(inherited) -lwhisper_ios_sim -framework Accelerate',
  }
  s.swift_version = '5.9'
end
