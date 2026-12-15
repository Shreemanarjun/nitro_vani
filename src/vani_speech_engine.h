// vani_speech_engine.h — the plug-in ABI for VaniSpeech recognition engines.
//
// VaniSpeech owns everything around recognition — model lifecycle, VAD
// utterance segmentation and timing, live streaming, threading, Dart
// marshaling — and asks an ENGINE for one thing: the text of one utterance.
// Built-in engines: "reference" (VAD-only placeholder text, always available)
// and "whisper" (whisper.cpp, when compiled in with VANI_WHISPER). Any other
// runtime (LiteRT/TFLite, ONNX Runtime, sherpa, Vosk, a cloud client…) plugs
// in by filling this C struct — no fork of nitro_vani needed:
//
//   // your_engine.c  (in your own plugin / app native code)
//   #include "vani_speech_engine.h"
//   static void* load(const char* path, char** err) { ... }
//   static void unload(void* model) { ... }
//   static char* transcribe(void* model, const float* pcm, size_t n,
//                           const char* lang) { ... return strdup(text); }
//   static void free_text(char* t) { free(t); }
//   VANI_ENGINE_EXPORT const VaniSpeechEngine* my_litert_engine(void) {
//     static const VaniSpeechEngine e = {VANI_SPEECH_ENGINE_ABI, "litert",
//         ".tflite,.lite", load, unload, transcribe, free_text};
//     return &e;
//   }
//
// Register it either natively (before any Dart runs — best for statically
// linked plugins, including iOS):
//
//   vani_speech_engine_register(my_litert_engine());
//
// or from Dart (best for a separate shared library on desktop/Android):
//
//   final lib = DynamicLibrary.open('libmy_engine.so');
//   final fn = lib.lookupFunction<Pointer<Void> Function(),
//       Pointer<Void> Function()>('my_litert_engine');
//   vani.speech.registerEngine(fn().address);
//   await vani.speech.loadModel('/path/model.tflite'); // picked by extension
//
// Contract:
//   • The struct and its strings must outlive registration (static storage).
//   • load() may be slow (runs on a worker thread). Return NULL + a malloc'd
//     *error message on failure (VaniSpeech frees it with free()).
//   • transcribe() receives ONE utterance as mono float32 in [-1, 1] at
//     16 kHz (VaniSpeech resamples). It is never called concurrently for the
//     same model. Return a malloc'd UTF-8 string ("" or NULL = no speech —
//     the segment is dropped); VaniSpeech releases it with free_text().
//   • unload() is called once per successful load().
//   • "extensions" is a comma-separated list (e.g. ".tflite,.lite") used by
//     loadModel() to pick an engine for a file. A later-registered engine
//     overrides built-ins for the same extension; unknown extensions fall
//     back to the default engine (whisper when compiled in, else reference).
#ifndef VANI_SPEECH_ENGINE_H
#define VANI_SPEECH_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VANI_SPEECH_ENGINE_ABI 2u
#define VANI_SPEECH_ENGINE_ABI_V1 1u

#if defined(_WIN32)
#define VANI_ENGINE_EXPORT __declspec(dllexport)
#else
#define VANI_ENGINE_EXPORT __attribute__((visibility("default"), used))
#endif

typedef void (*VaniSpeechStreamUpdateCallback)(
    void* user_data,
    const char* text,       // full text of the current/final segment (borrowed)
    int64_t start_ms,       // segment start relative to the stream, ms
    int64_t end_ms,         // segment end relative to the stream, ms
    double confidence,      // 0.0-1.0
    int is_final);          // nonzero commits this segment

typedef struct VaniSpeechEngine {
  uint32_t abi_version;   // VANI_SPEECH_ENGINE_ABI or VANI_SPEECH_ENGINE_ABI_V1
  const char* name;       // unique id, e.g. "litert"; re-registering replaces
  const char* extensions; // comma-separated, e.g. ".tflite,.lite" ("" = none)
  void* (*load)(const char* model_path, char** error);
  void (*unload)(void* model);
  char* (*transcribe)(void* model, const float* pcm16k, size_t count,
                      const char* language);
  void (*free_text)(char* text);

  // ABI 2 — optional true token streaming (all four NULL = not supported).
  // Returns NULL + malloc'd *error on failure (VaniSpeech frees it).
  void* (*stream_begin)(void* model, int sample_rate, const char* language,
                        VaniSpeechStreamUpdateCallback on_update,
                        void* user_data, char** error);
  void (*stream_feed)(void* stream, const float* pcm16k, size_t count);
  void (*stream_finish)(void* stream); // flush + emit final trailing segment
  void (*stream_free)(void* stream);
} VaniSpeechEngine;

// Registers (or replaces an external engine of the same name) from the
// vani_speech native library. Accepts ABI 1 (offline) and ABI 2 (adds optional
// streaming callbacks). Returns 1 on success, 0 on an invalid engine (wrong
// ABI, missing callbacks/name, partial streaming set) or an attempt to replace
// a built-in.
VANI_ENGINE_EXPORT int vani_speech_engine_register(
    const VaniSpeechEngine* engine);

// Removes a previously registered external engine. Returns 1 if removed, 0
// when unknown or built-in. Unload the active model before unregistering its
// engine.
VANI_ENGINE_EXPORT int vani_speech_engine_unregister(const char* name);

#ifdef __cplusplus
}
#endif

#endif // VANI_SPEECH_ENGINE_H
