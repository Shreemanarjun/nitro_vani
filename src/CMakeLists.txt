cmake_minimum_required(VERSION 3.10)
project(nitro_vani_library VERSION 0.0.1 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(NITRO_NATIVE "${CMAKE_CURRENT_SOURCE_DIR}/native")
# NITRO_LINK_SPEC_CHECKSUM 93dbeb3fc41f835a
set(GENERATED_CPP "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp")

add_library(vani_permission SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp/vani_permission.bridge.g.cpp"
  "dart_api_dl.c"
)
if(NOT ANDROID)
  if(DEFINED NITRO_IMPL_SRC_vani_permission)
    target_sources(vani_permission PRIVATE "${NITRO_IMPL_SRC_vani_permission}")
  else()
    target_sources(vani_permission PRIVATE "HybridVaniPermission.cpp")
  endif()
endif()
target_include_directories(vani_permission PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp"
  "${NITRO_NATIVE}"
)
set_target_properties(vani_permission PROPERTIES OUTPUT_NAME "vani_permission")
target_compile_definitions(vani_permission PUBLIC DART_SHARED_LIB)
if(ANDROID)
  target_link_libraries(vani_permission PRIVATE android log)
  target_link_options(vani_permission PRIVATE "-Wl,-z,max-page-size=16384")
elseif(WIN32)
  target_link_libraries(vani_permission PRIVATE dbghelp)
elseif(UNIX AND NOT APPLE)
  target_link_libraries(vani_permission PRIVATE dl pthread)
endif()

add_library(vani_processor SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp/vani_processor.bridge.g.cpp"
  "dart_api_dl.c"
)
if(DEFINED NITRO_IMPL_SRC_vani_processor)
  target_sources(vani_processor PRIVATE "${NITRO_IMPL_SRC_vani_processor}")
else()
  target_sources(vani_processor PRIVATE "HybridVaniProcessor.cpp")
endif()
target_include_directories(vani_processor PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp"
  "${NITRO_NATIVE}"
)
set_target_properties(vani_processor PROPERTIES OUTPUT_NAME "vani_processor")
target_compile_definitions(vani_processor PUBLIC DART_SHARED_LIB)
if(ANDROID)
  target_link_libraries(vani_processor PRIVATE android log)
  target_link_options(vani_processor PRIVATE "-Wl,-z,max-page-size=16384")
elseif(WIN32)
  target_link_libraries(vani_processor PRIVATE dbghelp)
elseif(UNIX AND NOT APPLE)
  target_link_libraries(vani_processor PRIVATE dl pthread)
endif()

add_library(vani_audio SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp/vani_audio.bridge.g.cpp"
  "dart_api_dl.c"
)
if(NOT ANDROID)
  if(DEFINED NITRO_IMPL_SRC_vani_audio)
    target_sources(vani_audio PRIVATE "${NITRO_IMPL_SRC_vani_audio}")
  else()
    target_sources(vani_audio PRIVATE "HybridVaniAudio.cpp")
  endif()
  # Vendored miniaudio backend (WASAPI / PulseAudio / ALSA) — desktop only.
  target_sources(vani_audio PRIVATE "third_party/miniaudio_impl.cpp")
endif()
target_include_directories(vani_audio PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp"
  "${NITRO_NATIVE}"
)
set_target_properties(vani_audio PROPERTIES OUTPUT_NAME "vani_audio")
target_compile_definitions(vani_audio PUBLIC DART_SHARED_LIB)
if(ANDROID)
  target_link_libraries(vani_audio PRIVATE android log)
  target_link_options(vani_audio PRIVATE "-Wl,-z,max-page-size=16384")
elseif(WIN32)
  target_link_libraries(vani_audio PRIVATE dbghelp)
elseif(UNIX AND NOT APPLE)
  # miniaudio dlopen()s ALSA/PulseAudio at runtime — only dl/pthread/m needed.
  target_link_libraries(vani_audio PRIVATE dl pthread m)
endif()

add_library(vani_speech SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp/vani_speech.bridge.g.cpp"
  "dart_api_dl.c"
)
if(DEFINED NITRO_IMPL_SRC_vani_speech)
  target_sources(vani_speech PRIVATE "${NITRO_IMPL_SRC_vani_speech}")
else()
  target_sources(vani_speech PRIVATE "HybridVaniSpeech.cpp")
endif()
target_include_directories(vani_speech PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp"
  "${NITRO_NATIVE}"
)
set_target_properties(vani_speech PROPERTIES OUTPUT_NAME "vani_speech")
target_compile_definitions(vani_speech PUBLIC DART_SHARED_LIB)
if(ANDROID)
  target_link_libraries(vani_speech PRIVATE android log)
  target_link_options(vani_speech PRIVATE "-Wl,-z,max-page-size=16384")
elseif(WIN32)
  target_link_libraries(vani_speech PRIVATE dbghelp)
elseif(UNIX AND NOT APPLE)
  target_link_libraries(vani_speech PRIVATE dl pthread)
endif()
