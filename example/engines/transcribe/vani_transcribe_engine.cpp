// VaniSpeech engine plug-in backed by transcribe.cpp (MIT, ggml/GGUF).
//
// Exposes both one-shot transcription and true token streaming for any
// transcribe.cpp model that advertises supports_streaming, including:
//   • Moonshine Streaming Tiny / Small / Medium  (MIT, English)
//   • Nemotron 3.5 ASR Streaming 0.6B            (OpenMDW-1.1, multilingual)
//
// Build as a standalone shared library with scripts/build_transcribe_plugin.sh;
// register the exported `vani_transcribe_engine` symbol from Dart with
// VaniSpeech.registerEngine, or call vani_speech_engine_register() natively.
//
// The plugin is deliberately a separate shared library: transcribe.cpp vendors
// its own ggml, so keeping it out of libvani_speech avoids colliding with the
// built-in whisper.cpp ggml copy. Hidden visibility keeps its internals private.

#include "vani_speech_engine.h"

#include "transcribe.h"

#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <new>
#include <string>
#include <vector>

namespace {

char* dupText(const char* s) {
    if (!s) return nullptr;
    const size_t n = std::strlen(s);
    char* out = static_cast<char*>(std::malloc(n + 1));
    if (!out) return nullptr;
    std::memcpy(out, s, n + 1);
    return out;
}

void setError(char** error, const std::string& message) {
    if (error) *error = dupText(message.c_str());
}

struct TranscribeModel {
    transcribe_session* session = nullptr;
    bool supportsStreaming = false;
    bool ignoreLanguage = true;
    size_t totalFrames = 0;
};

struct TranscribeStream {
    TranscribeModel* model = nullptr;
    VaniSpeechStreamUpdateCallback onUpdate = nullptr;
    void* userData = nullptr;
    size_t totalSamples = 0;
    int32_t lastInputMs = 0;
    bool failed = false;
};

void initRunParams(transcribe_run_params* params, const TranscribeModel* model,
                   const std::string& language, std::string& languageStorage) {
    transcribe_run_params_init(params);
    if (model->ignoreLanguage || language.empty() || language == "auto") {
        params->language = nullptr;
    } else {
        languageStorage = language;
        params->language = languageStorage.c_str();
    }
}

void emitText(TranscribeStream* stream, int64_t endMs, bool isFinal) {
    if (!stream || !stream->onUpdate) return;
    transcribe_stream_text text;
    transcribe_stream_text_init(&text);
    if (transcribe_stream_get_text(stream->model->session, &text) !=
        TRANSCRIBE_OK) {
        return;
    }
    const char* full = text.full_text ? text.full_text : "";
    if (*full == '\0' && !isFinal) return;
    stream->onUpdate(stream->userData, full, 0, endMs, 1.0, isFinal ? 1 : 0);
}

void* transcribeLoad(const char* modelPath, char** error) {
    if (!modelPath || !modelPath[0]) {
        setError(error, "transcribe: empty model path");
        return nullptr;
    }
    transcribe_session* session = nullptr;
    const transcribe_status st =
        transcribe_open(modelPath, nullptr, nullptr, &session);
    if (st != TRANSCRIBE_OK || !session) {
        setError(error, std::string("transcribe_open failed: ") +
                            transcribe_status_string(st));
        if (session) transcribe_session_free(session);
        return nullptr;
    }
    transcribe_capabilities caps;
    transcribe_capabilities_init(&caps);
    const transcribe_model* model = transcribe_get_model(session);
    if (!model ||
        transcribe_model_get_capabilities(model, &caps) != TRANSCRIBE_OK) {
        setError(error, "transcribe: cannot read model capabilities");
        transcribe_session_free(session);
        return nullptr;
    }
    auto* out = new (std::nothrow) TranscribeModel();
    if (!out) {
        setError(error, "transcribe: out of memory");
        transcribe_session_free(session);
        return nullptr;
    }
    out->session = session;
    out->supportsStreaming = caps.supports_streaming;
    out->ignoreLanguage = caps.n_languages <= 0;
    return out;
}

void transcribeUnload(void* handle) {
    auto* model = static_cast<TranscribeModel*>(handle);
    if (!model) return;
    if (model->session) transcribe_session_free(model->session);
    delete model;
}

char* transcribeOneShot(void* handle, const float* pcm16k, size_t count,
                        const char* language) {
    auto* model = static_cast<TranscribeModel*>(handle);
    if (!model || !model->session || !pcm16k || count == 0) return nullptr;
    transcribe_stream_reset(model->session);
    transcribe_run_params params;
    std::string languageStorage;
    initRunParams(&params, model, language ? language : "",
                  languageStorage);
    const transcribe_status st = transcribe_run(
        model->session, pcm16k, static_cast<int>(count), &params);
    if (st != TRANSCRIBE_OK) return nullptr;
    const char* text = transcribe_full_text(model->session);
    if (!text || !text[0]) return nullptr;
    return dupText(text);
}

void transcribeFreeText(char* text) { std::free(text); }

void* transcribeStreamBegin(void* handle, int sampleRate, const char* language,
                            VaniSpeechStreamUpdateCallback onUpdate,
                            void* userData, char** error) {
    (void)sampleRate; // transcribe.cpp streaming input is always 16 kHz mono.
    auto* model = static_cast<TranscribeModel*>(handle);
    if (!model || !model->session) {
        setError(error, "transcribe: no loaded model");
        return nullptr;
    }
    if (!model->supportsStreaming) {
        setError(error,
                 "transcribe: loaded model does not support true streaming");
        return nullptr;
    }
    if (!onUpdate) {
        setError(error, "transcribe: missing stream callback");
        return nullptr;
    }
    transcribe_stream_reset(model->session);
    transcribe_run_params params;
    std::string languageStorage;
    initRunParams(&params, model, language ? language : "", languageStorage);
    transcribe_stream_params streamParams;
    transcribe_stream_params_init(&streamParams);
    const transcribe_status st =
        transcribe_stream_begin(model->session, &params, &streamParams);
    if (st != TRANSCRIBE_OK) {
        setError(error, std::string("transcribe_stream_begin failed: ") +
                            transcribe_status_string(st));
        return nullptr;
    }
    auto* stream = new (std::nothrow) TranscribeStream();
    if (!stream) {
        transcribe_stream_reset(model->session);
        setError(error, "transcribe: out of memory");
        return nullptr;
    }
    stream->model = model;
    stream->onUpdate = onUpdate;
    stream->userData = userData;
    return stream;
}

void transcribeStreamFeed(void* streamHandle, const float* pcm16k,
                          size_t count) {
    auto* stream = static_cast<TranscribeStream*>(streamHandle);
    if (!stream || !stream->model || !stream->model->session || !pcm16k ||
        count == 0 || stream->failed) {
        return;
    }
    stream->totalSamples += count;
    transcribe_stream_update update;
    transcribe_stream_update_init(&update);
    const transcribe_status st = transcribe_stream_feed(
        stream->model->session, pcm16k, static_cast<int>(count), &update);
    if (st != TRANSCRIBE_OK) {
        stream->failed = true;
        return;
    }
    stream->lastInputMs = update.input_received_ms;
    if (update.result_changed) {
        emitText(stream, update.input_received_ms, false);
    }
}

void transcribeStreamFinish(void* streamHandle) {
    auto* stream = static_cast<TranscribeStream*>(streamHandle);
    if (!stream || !stream->model || !stream->model->session) return;
    if (!stream->failed) {
        transcribe_stream_update update;
        transcribe_stream_update_init(&update);
        const transcribe_status st = transcribe_stream_finalize(
            stream->model->session, &update);
        if (st == TRANSCRIBE_OK) {
            stream->lastInputMs = update.input_received_ms;
            emitText(stream, update.input_received_ms, true);
            return;
        }
        stream->failed = true;
    }
    // Best-effort flush of whatever text was already produced.
    const int64_t fallbackMs =
        stream->lastInputMs > 0
            ? stream->lastInputMs
            : static_cast<int64_t>(stream->totalSamples * 1000 / 16000);
    emitText(stream, fallbackMs, true);
}

void transcribeStreamFree(void* streamHandle) {
    auto* stream = static_cast<TranscribeStream*>(streamHandle);
    if (stream && stream->model && stream->model->session) {
        // Return the session to IDLE so a subsequent stream/one-shot starts
        // cleanly even if the stream was not finalized.
        transcribe_stream_reset(stream->model->session);
    }
    delete stream;
}

const VaniSpeechEngine kTranscribeEngine = {
    VANI_SPEECH_ENGINE_ABI,
    "transcribe",
    ".gguf",
    transcribeLoad,
    transcribeUnload,
    transcribeOneShot,
    transcribeFreeText,
    transcribeStreamBegin,
    transcribeStreamFeed,
    transcribeStreamFinish,
    transcribeStreamFree,
};

} // namespace

extern "C" VANI_ENGINE_EXPORT const VaniSpeechEngine* vani_transcribe_engine(
    void) {
    return &kTranscribeEngine;
}
