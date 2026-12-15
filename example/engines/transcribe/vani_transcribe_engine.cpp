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

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <unordered_map>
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
    std::timed_mutex sessionMutex;
    transcribe_session* session = nullptr;
    bool supportsStreaming = false;
    bool ignoreLanguage = true;
    size_t totalFrames = 0;

    ~TranscribeModel() {
        if (session) {
            transcribe_session_free(session);
            session = nullptr;
        }
    }
};

// The host keeps its VaniSpeech engine singleton alive until process exit, so
// an active model may still be loaded when the app quits. Free any remaining
// transcribe sessions via atexit before ggml's static Metal teardown runs;
// otherwise ggml aborts because residency-set buffers were not released.
struct LiveModelRegistry {
    std::mutex mutex;
    std::atomic<bool> shuttingDown{false};
    std::unordered_map<void*, std::shared_ptr<TranscribeModel>> models;
};

LiveModelRegistry& liveModels() {
    // Intentionally immortal: safe during static/atexit teardown ordering.
    static LiveModelRegistry* registry = new LiveModelRegistry();
    return *registry;
}

std::shared_ptr<TranscribeModel> lookupModel(void* handle) {
    auto& registry = liveModels();
    if (registry.shuttingDown.load(std::memory_order_acquire)) return {};
    std::lock_guard<std::mutex> lock(registry.mutex);
    if (registry.shuttingDown.load(std::memory_order_acquire)) return {};
    const auto it = registry.models.find(handle);
    return it == registry.models.end() ? nullptr : it->second;
}

void releaseSessionSafely(const std::shared_ptr<TranscribeModel>& model,
                          bool boundedWait) {
    if (!model) return;
    if (boundedWait) {
        // Wait for an in-flight stream_feed/finalize kernel to exit so we don't
        // free Metal buffers underneath it, while avoiding hanging forever on exit.
        std::unique_lock<std::timed_mutex> lock(model->sessionMutex,
                                                std::chrono::seconds(2));
        if (lock.owns_lock() && model->session) {
            transcribe_session_free(model->session);
            model->session = nullptr;
        }
        return;
    }
    std::lock_guard<std::timed_mutex> lock(model->sessionMutex);
    if (model->session) {
        transcribe_session_free(model->session);
        model->session = nullptr;
    }
}

void cleanupLiveModelsAtExit() {
    auto& registry = liveModels();
    registry.shuttingDown.store(true, std::memory_order_release);
    std::vector<std::shared_ptr<TranscribeModel>> remaining;
    {
        std::lock_guard<std::mutex> lock(registry.mutex);
        remaining.reserve(registry.models.size());
        for (auto& kv : registry.models) remaining.push_back(std::move(kv.second));
        registry.models.clear();
    }
    for (const auto& model : remaining) {
        releaseSessionSafely(model, /*boundedWait=*/true);
    }
}

struct TranscribeStream {
    std::shared_ptr<TranscribeModel> model;
    VaniSpeechStreamUpdateCallback onUpdate = nullptr;
    void* userData = nullptr;
    size_t totalSamples = 0;
    int32_t lastInputMs = 0;
    size_t committedOffsetBytes = 0;
    int64_t segmentStartMs = 0;
    std::string lastEmittedTentative;
    bool failed = false;
};

std::string trimSlice(const char* data, size_t len) {
    if (!data || len == 0) return {};
    size_t start = 0;
    while (start < len &&
           std::isspace(static_cast<unsigned char>(data[start]))) {
        ++start;
    }
    size_t end = len;
    while (end > start &&
           std::isspace(static_cast<unsigned char>(data[end - 1]))) {
        --end;
    }
    return std::string(data + start, end - start);
}

// Finds a UTF-8-safe word/sentence boundary in newly committed bytes so long
// sessions emit stable incremental final cards without mid-word splits.
size_t findCommitFlushBoundary(const char* data, size_t offset,
                               size_t totalBytes) {
    if (!data || offset >= totalBytes) return offset;
    constexpr size_t kMaxCommittedChunkBytes = 90;

    // Prefer flushing after sentence-ending punctuation followed by whitespace.
    size_t sentenceBoundary = offset;
    for (size_t i = offset; i < totalBytes; ++i) {
        const char ch = data[i];
        if (ch == '\n') {
            sentenceBoundary = i + 1;
        } else if ((ch == '.' || ch == '?' || ch == '!') &&
                   i + 1 < totalBytes &&
                   std::isspace(static_cast<unsigned char>(data[i + 1]))) {
            size_t end = i + 1;
            while (end < totalBytes &&
                   std::isspace(static_cast<unsigned char>(data[end]))) {
                ++end;
            }
            sentenceBoundary = end;
        }
    }
    if (sentenceBoundary > offset) return sentenceBoundary;

    // Fallback: once unemitted committed text exceeds threshold, flush at last space.
    if (totalBytes - offset >= kMaxCommittedChunkBytes) {
        for (size_t i = totalBytes; i > offset; --i) {
            if (std::isspace(static_cast<unsigned char>(data[i - 1]))) {
                return i;
            }
        }
    }
    return offset;
}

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

void emitText(TranscribeStream* stream, int64_t endMs, int64_t committedMs,
              bool isFinal) {
    if (!stream || !stream->onUpdate || !stream->model ||
        !stream->model->session) {
        return;
    }
    transcribe_stream_text text;
    transcribe_stream_text_init(&text);
    if (transcribe_stream_get_text(stream->model->session, &text) !=
        TRANSCRIBE_OK) {
        return;
    }
    const char* committed = text.committed_text ? text.committed_text : "";
    const size_t committedBytes =
        text.committed_text ? static_cast<size_t>(text.committed_text_bytes)
                            : 0;
    const char* tentative = text.tentative_text ? text.tentative_text : "";
    const size_t tentativeBytes =
        text.tentative_text ? static_cast<size_t>(text.tentative_text_bytes)
                            : 0;
    const char* full = text.full_text ? text.full_text : "";
    const size_t fullBytes =
        text.full_text ? static_cast<size_t>(text.full_text_bytes) : 0;

    stream->committedOffsetBytes =
        std::min(stream->committedOffsetBytes, committedBytes);
    const int64_t clampedEndMs = std::max(stream->segmentStartMs, endMs);
    const int64_t committedEndMs =
        (committedMs > stream->segmentStartMs && committedMs <= clampedEndMs)
            ? committedMs
            : clampedEndMs;

    if (isFinal) {
        if (stream->committedOffsetBytes == 0) {
            const std::string finalAll =
                fullBytes > 0 ? trimSlice(full, fullBytes)
                              : trimSlice(committed, committedBytes);
            stream->lastEmittedTentative.clear();
            stream->onUpdate(stream->userData, finalAll.c_str(), 0,
                             std::max<int64_t>(0, endMs), 1.0, 1);
            return;
        }
        std::string tail;
        if (committedBytes > stream->committedOffsetBytes) {
            tail.append(committed + stream->committedOffsetBytes,
                        committedBytes - stream->committedOffsetBytes);
            stream->committedOffsetBytes = committedBytes;
        }
        if (tentativeBytes > 0) {
            tail.append(tentative, tentativeBytes);
        }
        const std::string cleanedTail = trimSlice(tail.data(), tail.size());
        stream->lastEmittedTentative.clear();
        stream->onUpdate(stream->userData, cleanedTail.c_str(),
                         stream->segmentStartMs, clampedEndMs, 1.0, 1);
        stream->segmentStartMs = clampedEndMs;
        return;
    }

    const size_t flushEnd = findCommitFlushBoundary(
        committed, stream->committedOffsetBytes, committedBytes);
    if (flushEnd > stream->committedOffsetBytes) {
        const std::string committedChunk = trimSlice(
            committed + stream->committedOffsetBytes,
            flushEnd - stream->committedOffsetBytes);
        stream->committedOffsetBytes = flushEnd;
        if (!committedChunk.empty()) {
            stream->onUpdate(stream->userData, committedChunk.c_str(),
                             stream->segmentStartMs, committedEndMs, 1.0, 1);
            stream->segmentStartMs = committedEndMs;
            stream->lastEmittedTentative.clear();
        }
    }

    std::string combinedTentative;
    if (committedBytes > stream->committedOffsetBytes) {
        combinedTentative.append(committed + stream->committedOffsetBytes,
                                 committedBytes - stream->committedOffsetBytes);
    }
    if (tentativeBytes > 0) {
        combinedTentative.append(tentative, tentativeBytes);
    }
    if (combinedTentative.empty() && committedBytes == 0 && fullBytes > 0) {
        combinedTentative.assign(full, fullBytes);
    }
    const std::string cleanedPartial =
        trimSlice(combinedTentative.data(), combinedTentative.size());
    if (cleanedPartial.empty()) {
        if (!stream->lastEmittedTentative.empty()) {
            stream->lastEmittedTentative.clear();
            stream->onUpdate(stream->userData, "", stream->segmentStartMs,
                             clampedEndMs, 1.0, 0);
        }
        return;
    }
    if (cleanedPartial == stream->lastEmittedTentative) return;
    stream->lastEmittedTentative = cleanedPartial;
    stream->onUpdate(stream->userData, cleanedPartial.c_str(),
                     stream->segmentStartMs, clampedEndMs, 1.0, 0);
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
    auto out = std::make_shared<TranscribeModel>();
    out->session = session;
    out->supportsStreaming = caps.supports_streaming;
    out->ignoreLanguage = caps.n_languages <= 0;
    auto& registry = liveModels();
    if (registry.shuttingDown.load(std::memory_order_acquire)) {
        transcribe_session_free(session);
        setError(error, "transcribe: shutting down");
        return nullptr;
    }
    {
        std::lock_guard<std::mutex> lock(registry.mutex);
        if (registry.shuttingDown.load(std::memory_order_acquire)) {
            transcribe_session_free(session);
            setError(error, "transcribe: shutting down");
            return nullptr;
        }
        const bool first = registry.models.empty();
        registry.models.emplace(out.get(), out);
        if (first) {
            static std::once_flag atexitOnce;
            std::call_once(atexitOnce,
                           []() { std::atexit(cleanupLiveModelsAtExit); });
        }
    }
    return out.get();
}

void transcribeUnload(void* handle) {
    if (!handle) return;
    std::shared_ptr<TranscribeModel> model;
    {
        auto& registry = liveModels();
        std::lock_guard<std::mutex> lock(registry.mutex);
        const auto it = registry.models.find(handle);
        if (it == registry.models.end()) return;
        model = std::move(it->second);
        registry.models.erase(it);
    }
    releaseSessionSafely(model, /*boundedWait=*/false);
}

char* transcribeOneShot(void* handle, const float* pcm16k, size_t count,
                        const char* language) {
    if (!handle || !pcm16k || count == 0) return nullptr;
    auto model = lookupModel(handle);
    if (!model) return nullptr;
    std::lock_guard<std::timed_mutex> lock(model->sessionMutex);
    if (!model->session ||
        liveModels().shuttingDown.load(std::memory_order_acquire)) {
        return nullptr;
    }
    transcribe_stream_reset(model->session);
    transcribe_run_params params;
    std::string languageStorage;
    initRunParams(&params, model.get(), language ? language : "",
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
    auto model = lookupModel(handle);
    if (!model) {
        setError(error, "transcribe: no loaded model");
        return nullptr;
    }
    if (!onUpdate) {
        setError(error, "transcribe: missing stream callback");
        return nullptr;
    }
    std::lock_guard<std::timed_mutex> lock(model->sessionMutex);
    if (!model->session ||
        liveModels().shuttingDown.load(std::memory_order_acquire)) {
        setError(error, "transcribe: no loaded model");
        return nullptr;
    }
    if (!model->supportsStreaming) {
        setError(error,
                 "transcribe: loaded model does not support true streaming");
        return nullptr;
    }
    transcribe_stream_reset(model->session);
    transcribe_run_params params;
    std::string languageStorage;
    initRunParams(&params, model.get(), language ? language : "",
                  languageStorage);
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
    stream->model = std::move(model);
    stream->onUpdate = onUpdate;
    stream->userData = userData;
    return stream;
}

void transcribeStreamFeed(void* streamHandle, const float* pcm16k,
                          size_t count) {
    auto* stream = static_cast<TranscribeStream*>(streamHandle);
    if (!stream || !stream->model || !pcm16k || count == 0 || stream->failed) {
        return;
    }
    auto& registry = liveModels();
    if (registry.shuttingDown.load(std::memory_order_acquire)) return;
    std::lock_guard<std::timed_mutex> lock(stream->model->sessionMutex);
    if (registry.shuttingDown.load(std::memory_order_acquire) ||
        !stream->model->session) {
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
        emitText(stream, update.input_received_ms, update.audio_committed_ms,
                 false);
    }
}

void transcribeStreamFinish(void* streamHandle) {
    auto* stream = static_cast<TranscribeStream*>(streamHandle);
    if (!stream || !stream->model) return;
    auto& registry = liveModels();
    if (registry.shuttingDown.load(std::memory_order_acquire)) return;
    std::lock_guard<std::timed_mutex> lock(stream->model->sessionMutex);
    if (registry.shuttingDown.load(std::memory_order_acquire) ||
        !stream->model->session) {
        return;
    }
    if (!stream->failed) {
        transcribe_stream_update update;
        transcribe_stream_update_init(&update);
        const transcribe_status st = transcribe_stream_finalize(
            stream->model->session, &update);
        if (st == TRANSCRIBE_OK) {
            stream->lastInputMs = update.input_received_ms;
            emitText(stream, update.input_received_ms,
                     update.audio_committed_ms, true);
            return;
        }
        stream->failed = true;
    }
    // Best-effort flush of whatever text was already produced.
    const int64_t fallbackMs =
        stream->lastInputMs > 0
            ? stream->lastInputMs
            : static_cast<int64_t>(stream->totalSamples * 1000 / 16000);
    emitText(stream, fallbackMs, fallbackMs, true);
}

void transcribeStreamFree(void* streamHandle) {
    auto* stream = static_cast<TranscribeStream*>(streamHandle);
    if (stream && stream->model) {
        auto& registry = liveModels();
        if (!registry.shuttingDown.load(std::memory_order_acquire)) {
            std::lock_guard<std::timed_mutex> lock(stream->model->sessionMutex);
            if (!registry.shuttingDown.load(std::memory_order_acquire) &&
                stream->model->session) {
                // Return the session to IDLE so a subsequent stream/one-shot starts
                // cleanly even if the stream was not finalized.
                transcribe_stream_reset(stream->model->session);
            }
        }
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
