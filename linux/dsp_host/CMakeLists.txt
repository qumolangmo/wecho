cmake_minimum_required(VERSION 3.16)

project(wecho_dsp_host VERSION 1.0.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# Shared DSP core (effects + AudioProcessor), built from the native submodule.
add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/../../native ${CMAKE_BINARY_DIR}/native)

# native sources use MSVC-style std::floorf etc., which libstdc++ does not
# declare; force-include the shim into every translation unit instead of
# touching the submodule sources.
target_compile_options(wecho_dsp PRIVATE
    "-include${CMAKE_CURRENT_SOURCE_DIR}/std_compat.hpp"
)

find_package(PkgConfig REQUIRED)
pkg_check_modules(PULSE REQUIRED libpulse)
pkg_check_modules(FFTW REQUIRED fftw3f)
pkg_check_modules(PIPEWIRE REQUIRED libpipewire-0.3)

# x86_64 libtcc built from the tcc 0.9.27 sources (see third_party/tcc).
set(TCC_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/tcc)
if (NOT EXISTS ${TCC_DIR}/libtcc.a)
    message(FATAL_ERROR "libtcc.a not found in ${TCC_DIR}; build tcc for x86_64 first")
endif()

add_executable(wecho_dsp_host
    main.cpp
    audio_engine.cpp
    tcc_compat.c
)

target_include_directories(wecho_dsp_host PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${TCC_DIR}
    ${PULSE_INCLUDE_DIRS}
    ${PIPEWIRE_INCLUDE_DIRS}
    ${SPA_INCLUDE_DIRS}
)

target_link_libraries(wecho_dsp_host PRIVATE
    wecho_dsp
    ${TCC_DIR}/libtcc.a
    ${FFTW_LIBRARIES}
    ${PULSE_LIBRARIES}
    ${PIPEWIRE_LIBRARIES}
    pthread
)

# Runtime asset locations staged into the cache dir at startup (main.cpp).
target_compile_definitions(wecho_dsp_host PRIVATE
    WECHO_HOST_TCC_DIR="${TCC_DIR}"
    WECHO_DSP_API_HEADER="${CMAKE_CURRENT_SOURCE_DIR}/../../native/scripting/wecho_dsp_c_api.h"
)

# tcc_compat.c adapts the legacy single-arg tcc API (used by native's
# ScriptEffect) onto the 0.9.27 two-arg ABI; see tcc_compat.c for details.
target_link_options(wecho_dsp_host PRIVATE
    "-Wl,--wrap=tcc_relocate"
    "-Wl,--wrap=tcc_set_options"
    "-Wl,--wrap=tcc_delete"
)
