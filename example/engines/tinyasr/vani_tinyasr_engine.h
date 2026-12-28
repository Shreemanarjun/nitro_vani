#ifndef VANI_TINYASR_ENGINE_H
#define VANI_TINYASR_ENGINE_H

#include "vani_speech_engine.h"

#ifdef __cplusplus
extern "C" {
#endif

const VaniSpeechEngine* vani_tinyasr_engine(void);

#ifdef __cplusplus
}
#endif

// Convenience for statically linked native apps (Android/iOS): registers the
// plug-in with libvani_speech. Header-only so the shared-library build does not
// depend on the host's register symbol.
static inline int vani_tinyasr_register_engine(void) {
    return vani_speech_engine_register(vani_tinyasr_engine());
}

#endif
