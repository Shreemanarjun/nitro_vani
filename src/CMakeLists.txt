cmake_minimum_required(VERSION 3.10)
project(nitro_vani_library VERSION 0.0.1 LANGUAGES C CXX)

# ── Optimization guard ───────────────────────────────────────────────────────
# The Android Gradle Plugin passes the VARIANT name (e.g. "profile") as
# CMAKE_BUILD_TYPE. CMake only defines per-config flags for
# Debug/Release/RelWithDebInfo/MinSizeRel — an unknown config has EMPTY flag
# sets, so every native source silently compiles at -O0. Flutter's release
# variant maps to RELEASE and is unaffected, but profile builds shipped
# unoptimized native code. Give any non-standard config Release-grade flags.
string(TOUPPER "${CMAKE_BUILD_TYPE}" _NITRO_CFG)
if(NOT "${_NITRO_CFG}" MATCHES "^(DEBUG|RELEASE|RELWITHDEBINFO|MINSIZEREL|)$")
  set(CMAKE_C_FLAGS_${_NITRO_CFG} "-O2 -DNDEBUG")
  set(CMAKE_CXX_FLAGS_${_NITRO_CFG} "-O2 -DNDEBUG")
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(NITRO_NATIVE "${CMAKE_CURRENT_SOURCE_DIR}/native")
# NITRO_LINK_SPEC_CHECKSUM 2a7acf95148d60c2
set(GENERATED_CPP "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp")

# ── Android: keep the static libc++ private ──────────────────────────────────
# The NDK links libc++ statically into each library below and by default
# re-exports every libc++ symbol from it, which also stops the linker dropping
# the unused ones (about 150 KB per ABI). The included file hides them, but
# only in a project whose libraries share their libc++ with no other library.
# Comment the include out to keep them exported.
include("${CMAKE_CURRENT_SOURCE_DIR}/native/nitro_libcxx.cmake" OPTIONAL)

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
# Decoder-only miniaudio (WAV/MP3/FLAC) — device-free, so it builds on every
# platform for getAudioInfo()/transcodeToWav().
target_sources(vani_processor PRIVATE "third_party/miniaudio_decoder_impl.cpp")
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

# ── Real speech-to-text (opt-in) ─────────────────────────────────────────────
# Configure with -DVANI_WITH_WHISPER=ON to link vendored whisper.cpp so
# VaniSpeech returns real transcriptions. Requires the whisper sources at
# src/third_party/whisper (run scripts/fetch_whisper.sh once). OFF by default —
# the default build ships the light VAD segmenter and stays dependency-free.
option(VANI_WITH_WHISPER "Link whisper.cpp into vani_speech for real STT" OFF)
if(VANI_WITH_WHISPER AND NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/third_party/whisper/CMakeLists.txt")
  # Requested but not vendored — fall back to the reference engine so a fresh
  # checkout still builds. Run scripts/fetch_whisper.sh to enable real STT.
  message(WARNING
    "VANI_WITH_WHISPER=ON but src/third_party/whisper is missing — "
    "building the reference (VAD) engine. Run scripts/fetch_whisper.sh for "
    "real speech-to-text.")
  set(VANI_WITH_WHISPER OFF)
endif()
if(VANI_WITH_WHISPER)
  set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
  set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
  set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
  # CPU-only + no OpenMP so it links cleanly across the NDK and desktop
  # toolchains without extra runtime deps.
  set(GGML_METAL OFF CACHE BOOL "" FORCE)
  set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
  set(GGML_BLAS OFF CACHE BOOL "" FORCE)
  set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE) # static whisper/ggml into vani_speech
  add_subdirectory(third_party/whisper "${CMAKE_CURRENT_BINARY_DIR}/whisper" EXCLUDE_FROM_ALL)
  target_compile_definitions(vani_speech PRIVATE VANI_WHISPER)
  target_link_libraries(vani_speech PRIVATE whisper)
endif()
