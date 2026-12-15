cmake_minimum_required(VERSION 3.14)
project(vani_transcribe_engine LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(TRANSCRIBE_CPP_DIR "" CACHE PATH "Vendored transcribe.cpp checkout")
if(NOT TRANSCRIBE_CPP_DIR)
  message(FATAL_ERROR "Pass -DTRANSCRIBE_CPP_DIR=/path/to/transcribe.cpp")
endif()

# Build transcribe.cpp as a static library inside this plugin. The plugin
# target hides all symbols except vani_transcribe_engine().
set(TRANSCRIBE_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(TRANSCRIBE_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(TRANSCRIBE_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(TRANSCRIBE_BUILD_SHARED OFF CACHE BOOL "" FORCE)
# Keep transcribe.cpp's platform default (Metal on Apple Silicon, CPU
# elsewhere) unless the caller explicitly overrides VANI_TRANSCRIBE_METAL.
if(DEFINED VANI_TRANSCRIBE_METAL AND NOT VANI_TRANSCRIBE_METAL STREQUAL "")
  set(TRANSCRIBE_METAL ${VANI_TRANSCRIBE_METAL} CACHE BOOL "" FORCE)
endif()
# Embed Metal shaders into the plug-in dylib so it stays a single standalone
# artifact (no sidecar .metallib to locate at runtime).
set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "" FORCE)
set(TRANSCRIBE_X86_CONSERVATIVE ON CACHE BOOL "" FORCE)

add_subdirectory("${TRANSCRIBE_CPP_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/transcribe_cpp")

add_library(vani_transcribe_engine SHARED vani_transcribe_engine.cpp)
target_include_directories(vani_transcribe_engine PRIVATE
  "${TRANSCRIBE_CPP_DIR}/include"
  "${CMAKE_CURRENT_SOURCE_DIR}/../../../src"
)
target_link_libraries(vani_transcribe_engine PRIVATE transcribe)
target_compile_definitions(vani_transcribe_engine PRIVATE TRANSCRIBE_STATIC)
if(APPLE)
  target_link_options(vani_transcribe_engine PRIVATE
    "-Wl,-exported_symbol,_vani_transcribe_engine")
elseif(UNIX)
  set(_exports "${CMAKE_CURRENT_BINARY_DIR}/vani_transcribe_engine.map")
  file(WRITE "${_exports}"
    "{\n  global: vani_transcribe_engine;\n  local: *;\n};\n")
  target_link_options(vani_transcribe_engine PRIVATE
    "-Wl,--version-script=${_exports}")
endif()
set_target_properties(vani_transcribe_engine PROPERTIES
  CXX_VISIBILITY_PRESET hidden
  VISIBILITY_INLINES_HIDDEN YES
)
