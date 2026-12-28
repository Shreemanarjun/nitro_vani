cmake_minimum_required(VERSION 3.14)
project(vani_tinyasr_engine LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(TINYASR_DIR "" CACHE PATH "Vendored tinyasr checkout")
if(NOT TINYASR_DIR)
  message(FATAL_ERROR "Pass -DTINYASR_DIR=/path/to/tinyasr")
endif()

if(WIN32)
  set(_tinyasr_default_lib "${TINYASR_DIR}/target/release/tinyasr.lib")
else()
  set(_tinyasr_default_lib "${TINYASR_DIR}/target/release/libtinyasr.a")
endif()
set(TINYASR_LIB "${_tinyasr_default_lib}" CACHE FILEPATH
    "Path to the TinyASR static library")
if(NOT EXISTS "${TINYASR_LIB}")
  message(FATAL_ERROR "TinyASR static library not found: ${TINYASR_LIB}")
endif()

find_package(Threads REQUIRED)

add_library(vani_tinyasr_engine SHARED vani_tinyasr_engine.cpp)
target_include_directories(vani_tinyasr_engine PRIVATE
  "${TINYASR_DIR}/include"
  "${CMAKE_CURRENT_SOURCE_DIR}/../../../src"
)
target_link_libraries(vani_tinyasr_engine PRIVATE
  "${TINYASR_LIB}"
  Threads::Threads
)
if(WIN32)
  target_link_libraries(vani_tinyasr_engine PRIVATE
    advapi32 ws2_32 userenv bcrypt ntdll)
elseif(UNIX AND NOT APPLE)
  target_link_libraries(vani_tinyasr_engine PRIVATE ${CMAKE_DL_LIBS} m)
endif()
if(APPLE)
  target_link_options(vani_tinyasr_engine PRIVATE
    "-Wl,-exported_symbol,_vani_tinyasr_engine")
elseif(UNIX)
  set(_exports "${CMAKE_CURRENT_BINARY_DIR}/vani_tinyasr_engine.map")
  file(WRITE "${_exports}"
    "{\n  global: vani_tinyasr_engine;\n  local: *;\n};\n")
  target_link_options(vani_tinyasr_engine PRIVATE
    "-Wl,--version-script=${_exports}")
endif()
set_target_properties(vani_tinyasr_engine PROPERTIES
  CXX_VISIBILITY_PRESET hidden
  VISIBILITY_INLINES_HIDDEN YES
)

option(VANI_TINYASR_BUILD_TESTS "Build focused TinyASR plug-in tests" OFF)
if(VANI_TINYASR_BUILD_TESTS)
  add_executable(vani_tinyasr_engine_tests vani_tinyasr_engine_tests.cpp)
  target_include_directories(vani_tinyasr_engine_tests PRIVATE
    "${TINYASR_DIR}/include"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../../src"
  )
  target_link_libraries(vani_tinyasr_engine_tests PRIVATE
    "${TINYASR_LIB}"
    Threads::Threads
  )
  if(WIN32)
    target_link_libraries(vani_tinyasr_engine_tests PRIVATE
      advapi32 ws2_32 userenv bcrypt ntdll)
  elseif(UNIX AND NOT APPLE)
    target_link_libraries(vani_tinyasr_engine_tests PRIVATE
      ${CMAKE_DL_LIBS} m)
  endif()
endif()
