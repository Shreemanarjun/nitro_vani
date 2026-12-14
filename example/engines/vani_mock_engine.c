// A minimal external VaniSpeech engine plug-in, used by the E2E suite to
// exercise the vani_speech_engine.h ABI end to end. It accepts any model file
// whose path does not contain "fail" and returns fixed text per utterance.
//
// Build (desktop): cc -shared -fPIC -I <repo>/src -o libvani_mock_engine.so \
//     example/engines/vani_mock_engine.c
// Or compile it straight into an app and call:
//   vani_speech_engine_register(vani_mock_engine());
#include "vani_speech_engine.h"

#include <stdlib.h>
#include <string.h>

typedef struct {
  int loaded;
} MockModel;

static void* mock_load(const char* path, char** error) {
  if (path && strstr(path, "fail") != NULL) {
    if (error) {
      const char* msg = "mock engine refused the model path";
      char* copy = (char*)malloc(strlen(msg) + 1);
      if (copy) strcpy(copy, msg);
      *error = copy;
    }
    return NULL;
  }
  MockModel* model = (MockModel*)calloc(1, sizeof(MockModel));
  if (!model) return NULL;
  model->loaded = 1;
  return model;
}

static void mock_unload(void* model) { free(model); }

static char* mock_transcribe(void* model, const float* pcm, size_t count,
                             const char* language) {
  (void)model;
  (void)pcm;
  (void)language;
  if (count == 0) return NULL;
  const char* text = "plugin says hi";
  char* out = (char*)malloc(strlen(text) + 1);
  if (out) strcpy(out, text);
  return out;
}

static void mock_free_text(char* text) { free(text); }

VANI_ENGINE_EXPORT const VaniSpeechEngine* vani_mock_engine(void) {
  static const VaniSpeechEngine engine = {
      VANI_SPEECH_ENGINE_ABI,
      "mock",
      ".mock,.fake",
      mock_load,
      mock_unload,
      mock_transcribe,
      mock_free_text,
  };
  return &engine;
}
