cmake_minimum_required(VERSION 3.10)
project(nitro_vani_library VERSION 0.0.1 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(NITRO_NATIVE "/Users/shreemanarjunsahu/.puro/shared/pub_cache/hosted/pub.dev/nitro-0.4.0/src/native")
set(GENERATED_CPP "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp")

add_library(nitro_vani SHARED
  "nitro_vani.cpp"
  "${CMAKE_CURRENT_SOURCE_DIR}/../lib/src/generated/cpp/nitro_vani.bridge.g.cpp"
  "dart_api_dl.c"
)

if(NOT ANDROID)
  target_sources(nitro_vani PRIVATE "HybridNitroVani.cpp")
endif()
target_include_directories(nitro_vani PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${GENERATED_CPP}"
  "${NITRO_NATIVE}"
)

target_compile_definitions(nitro_vani PUBLIC DART_SHARED_LIB)

if(ANDROID)
  target_link_libraries(nitro_vani PRIVATE android log)
  target_link_options(nitro_vani PRIVATE "-Wl,-z,max-page-size=16384")
endif()
