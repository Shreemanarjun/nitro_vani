#pragma once
// Decoder-only miniaudio configuration for VaniProcessor.
//
// The processor only DECODES files (WAV / MP3 / FLAC) — it never opens an audio
// device. MA_NO_DEVICE_IO compiles out every platform backend (WASAPI, CoreAudio,
// ALSA, PulseAudio, AAudio, …), so this same TU builds on all 5 platforms with
// no audio-framework link dependency, and doesn't collide with the full
// miniaudio build used by VaniAudio on desktop (separate shared libraries).
#define MA_NO_DEVICE_IO
#define MA_NO_ENGINE
#define MA_NO_NODE_GRAPH
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_GENERATION
#define MA_NO_ENCODING

#include "miniaudio.h"
