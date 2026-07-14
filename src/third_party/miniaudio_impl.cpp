// Single-TU implementation of the vendored miniaudio library (desktop only).
//
// miniaudio v0.11.22 — https://github.com/mackron/miniaudio (MIT-0 / public
// domain). Vendored unmodified as third_party/miniaudio.h; see the license
// text at the end of that file.
//
// Only the low-level device + decoder APIs are used (capture, playback, WAV
// decode). The high-level engine/graph/generation layers are compiled out.

#define MINIAUDIO_IMPLEMENTATION
#define MA_NO_ENGINE
#define MA_NO_NODE_GRAPH
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_GENERATION
#define MA_NO_ENCODING

#include "miniaudio.h"
