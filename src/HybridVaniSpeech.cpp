// VaniSpeech — on-device transcription with an explicit model lifecycle,
// shared C++ on every platform.
//
// ── Engine architecture ──────────────────────────────────────────────────────
// The recognition engine is SWAPPABLE. This reference build ships real
// VAD-based utterance segmentation: it locates speech regions and assigns each
// accurate start/end timing and a confidence from its energy. The recognized
// TEXT is a documented placeholder ("[speech]") — a real acoustic model plugs
// in at `transcribeSamples()`:
//
//   To integrate whisper.cpp (GGML):
//     • loadModel(): whisper_init_from_file_with_params(modelPath) → store ctx.
//     • unloadModel(): whisper_free(ctx).
//     • transcribeSamples(): convert the segment's Int16 PCM to float32,
//       resample to 16 kHz, whisper_full(...), then read whisper_full_n_segments
//       / whisper_full_get_segment_text / _t0 / _t1 for word-level timing.
//   The lifecycle, threading, streaming, and record marshaling below are
//   production-shaped and stay unchanged.

#include "vani_speech.native.g.h"

#include "dart_api_dl.h"

// Real speech-to-text backend (opt-in). Build the vani_speech target with
// -DVANI_WITH_WHISPER=ON (see src/CMakeLists.txt) to link whisper.cpp and
// define VANI_WHISPER — then loadModel() loads a GGML/GGUF whisper model and
// transcribeSamples() returns real recognized text. Without it, the reference
// VAD segmenter runs (placeholder text).
#ifdef VANI_WHISPER
#include "whisper.h"
#endif

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#if defined(_WIN32)
#include <io.h>
#else
#include <unistd.h>
#endif

namespace {

// ── Native-async post helpers ────────────────────────────────────────────────

void postBool(int64_t dartPort, bool value) {
    Dart_CObject obj;
    obj.type = Dart_CObject_kBool;
    obj.value.as_bool = value;
    Dart_PostCObject_DL(dartPort, &obj);
}

void postNull(int64_t dartPort) {
    Dart_CObject obj;
    obj.type = Dart_CObject_kNull;
    Dart_PostCObject_DL(dartPort, &obj);
}

// Posts a record's malloc'd [4B len][payload] buffer as a pointer; Dart
// decodes it and frees via the <lib>_nitro_free export.
void postRecord(int64_t dartPort, NitroCppBuffer buffer) {
    if (!buffer.data) {
        postNull(dartPort);
        return;
    }
    Dart_CObject obj;
    obj.type = Dart_CObject_kInt64;
    obj.value.as_int64 = (int64_t)(intptr_t)buffer.data;
    Dart_PostCObject_DL(dartPort, &obj);
}

void fillError(NitroError* err, const char* name, const std::string& message) {
    if (!err) return;
    err->hasError = 1;
    err->name = strdup(name);
    err->message = strdup(message.c_str());
    err->code = nullptr;
    err->stackTrace = nullptr;
}

// ── Minimal 16-bit PCM WAV reader ────────────────────────────────────────────

struct DecodedWav {
    std::vector<int16_t> samples; // mono (first channel)
    int sampleRate = 0;
};

uint32_t readU32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}
uint16_t readU16(const uint8_t* p) {
    return (uint16_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8));
}

DecodedWav decodeWav(const std::string& path) {
    FILE* fp = std::fopen(path.c_str(), "rb");
    if (!fp) throw std::runtime_error("Cannot open '" + path + "'");
    struct Closer {
        FILE* f;
        ~Closer() { std::fclose(f); }
    } closer{fp};

    uint8_t riff[12];
    if (std::fread(riff, 1, 12, fp) != 12 || std::memcmp(riff, "RIFF", 4) != 0 ||
        std::memcmp(riff + 8, "WAVE", 4) != 0) {
        throw std::runtime_error("Not a WAV file: " + path);
    }
    uint16_t channels = 0, bits = 0, format = 0;
    uint32_t rate = 0;
    DecodedWav out;
    bool haveFmt = false;
    while (true) {
        uint8_t head[8];
        if (std::fread(head, 1, 8, fp) != 8) break;
        const uint32_t size = readU32(head + 4);
        if (std::memcmp(head, "fmt ", 4) == 0) {
            uint8_t fmt[16];
            if (size < 16 || std::fread(fmt, 1, 16, fp) != 16) {
                throw std::runtime_error("Malformed fmt chunk: " + path);
            }
            format = readU16(fmt);
            channels = readU16(fmt + 2);
            rate = readU32(fmt + 4);
            bits = readU16(fmt + 14);
            if (size > 16) std::fseek(fp, (long)(size - 16 + (size & 1)), SEEK_CUR);
            haveFmt = true;
        } else if (std::memcmp(head, "data", 4) == 0) {
            if (!haveFmt) throw std::runtime_error("Missing fmt before data: " + path);
            if (format != 1 || bits != 16 || channels == 0) {
                throw std::runtime_error("Only 16-bit PCM WAV is supported: " + path);
            }
            const size_t frames = size / (channels * 2);
            out.samples.resize(frames);
            std::vector<int16_t> frame(channels);
            for (size_t i = 0; i < frames; i++) {
                if (std::fread(frame.data(), 2, channels, fp) != channels) break;
                out.samples[i] = frame[0]; // downmix to first channel
            }
            out.sampleRate = (int)rate;
            return out;
        } else {
            std::fseek(fp, (long)(size + (size & 1)), SEEK_CUR);
        }
    }
    throw std::runtime_error("Missing data chunk in WAV: " + path);
}

// ── VAD utterance segmentation (the reference engine core) ────────────────────

struct Utterance {
    int64_t startMs;
    int64_t endMs;
    double confidence;
};

// Groups 20 ms speech windows into utterances, bridging gaps < mergeGapMs and
// dropping utterances shorter than minMs.
std::vector<Utterance> segment(const int16_t* samples, size_t count,
                               int sampleRate) {
    std::vector<Utterance> result;
    if (sampleRate <= 0 || count == 0) return result;

    const double thresholdDb = -45.0;
    const int windowMs = 20;
    const int64_t mergeGapMs = 300;
    const int64_t minMs = 100;
    const size_t windowSamples = (size_t)(sampleRate * windowMs / 1000);
    if (windowSamples == 0) return result;

    int64_t curStart = -1, curEnd = -1, gapMs = 0;
    double curEnergySum = 0.0;
    int curWindows = 0;

    auto flush = [&]() {
        if (curStart >= 0 && curEnd - curStart >= minMs) {
            const double meanDb = curWindows ? curEnergySum / curWindows : -80.0;
            const double conf = std::min(std::max((meanDb + 60.0) / 45.0, 0.0), 1.0);
            result.push_back({curStart, curEnd, conf});
        }
        curStart = curEnd = -1;
        curEnergySum = 0.0;
        curWindows = 0;
    };

    const size_t windows = (count + windowSamples - 1) / windowSamples;
    for (size_t w = 0; w < windows; w++) {
        const size_t begin = w * windowSamples;
        const size_t end = begin + windowSamples < count ? begin + windowSamples : count;
        double sumSquares = 0.0;
        for (size_t i = begin; i < end; i++) {
            const double v = (double)samples[i] / 32768.0;
            sumSquares += v * v;
        }
        const size_t n = end - begin;
        const double rms = n ? std::sqrt(sumSquares / (double)n) : 0.0;
        const double db = rms <= 1e-9 ? -180.0 : 20.0 * std::log10(rms);
        const int64_t tMs = (int64_t)w * windowMs;
        if (db > thresholdDb) {
            if (curStart < 0) curStart = tMs;
            curEnd = tMs + windowMs;
            curEnergySum += db;
            curWindows++;
            gapMs = 0;
        } else if (curStart >= 0) {
            gapMs += windowMs;
            if (gapMs >= mergeGapMs) flush();
        }
    }
    flush();
    return result;
}

// ── The swappable recognition seam ───────────────────────────────────────────

#ifdef VANI_WHISPER
// Whisper context, owned by loadModel/unloadModel; guarded by g_whisperMutex.
static std::mutex g_whisperMutex;
static whisper_context* g_whisperCtx = nullptr;

// Runs whisper on one utterance's PCM (int16 mono @ sampleRate). Whisper needs
// 16 kHz float32, so we resample + convert, then join its output segments.
std::string transcribeSamples(const int16_t* samples, size_t count,
                              int sampleRate, const std::string& language) {
    std::lock_guard<std::mutex> lock(g_whisperMutex);
    if (!g_whisperCtx || count == 0 || sampleRate <= 0) return "";

    std::vector<float> pcm;
    if (sampleRate == 16000) {
        pcm.resize(count);
        for (size_t i = 0; i < count; i++) pcm[i] = samples[i] / 32768.0f;
    } else {
        const size_t out = (size_t)((uint64_t)count * 16000 / sampleRate);
        pcm.resize(out);
        const double step = (double)sampleRate / 16000.0;
        for (size_t i = 0; i < out; i++) {
            const double pos = i * step;
            const size_t i0 = (size_t)pos;
            const size_t i1 = i0 + 1 < count ? i0 + 1 : count - 1;
            const double f = pos - i0;
            pcm[i] = (float)(((double)samples[i0] +
                              ((double)samples[i1] - samples[i0]) * f) / 32768.0);
        }
    }

    // whisper_full BAILS on audio shorter than 1 s ("input is too short … <
    // 1000 ms. consider padding the input audio with silence") and returns no
    // segments — which is why short live-VAD utterances came back empty. Pad
    // with trailing silence so every utterance clears whisper's 1 s floor.
    const size_t kMinSamples = 16000 + 1600; // ~1.1 s @ 16 kHz, safely over 1 s
    if (pcm.size() < kMinSamples) pcm.resize(kMinSamples, 0.0f);

    whisper_full_params p =
        whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.print_progress = false;
    p.print_realtime = false;
    p.print_timestamps = false;
    p.no_timestamps = true; // per-utterance text; VAD supplies the timing
    p.single_segment = true;
    p.translate = false;
    if (!language.empty() && language != "auto") {
        p.language = language.c_str();
    }
    if (whisper_full(g_whisperCtx, p, pcm.data(), (int)pcm.size()) != 0) {
        return "";
    }
    std::string text;
    const int n = whisper_full_n_segments(g_whisperCtx);
    for (int i = 0; i < n; i++) {
        const char* seg = whisper_full_get_segment_text(g_whisperCtx, i);
        if (seg) text += seg;
    }
    // Trim surrounding whitespace whisper prepends.
    const size_t b = text.find_first_not_of(" \t\r\n");
    if (b == std::string::npos) return "";
    const size_t e = text.find_last_not_of(" \t\r\n");
    text = text.substr(b, e - b + 1);
    // Silence-padded non-speech makes whisper emit bracketed annotations like
    // "[BLANK_AUDIO]", "(silence)", "[ Silence ]" — drop those so noise/short
    // blips render as empty rather than junk tokens.
    if (!text.empty() && (text.front() == '[' || text.front() == '(') &&
        (text.back() == ']' || text.back() == ')')) {
        return "";
    }
    return text;
}
#else
// Reference build: real VAD timing, placeholder text. Replace by building with
// VANI_WITH_WHISPER (see this file's header).
std::string transcribeSamples(const int16_t* /*samples*/, size_t /*count*/,
                              int /*sampleRate*/, const std::string& /*language*/) {
    return "[speech]";
}
#endif

TranscriptSegment toSegment(const Utterance& u, const int16_t* samples,
                            size_t count, int sampleRate,
                            const std::string& language, bool isFinal) {
    const size_t begin =
        (size_t)std::min((int64_t)count, u.startMs * sampleRate / 1000);
    const size_t end =
        (size_t)std::min((int64_t)count, u.endMs * sampleRate / 1000);
    TranscriptSegment seg;
    const auto t0 = std::chrono::steady_clock::now();
    seg.text = transcribeSamples(samples + begin,
                                 end > begin ? end - begin : 0, sampleRate,
                                 language);
    const auto t1 = std::chrono::steady_clock::now();
    seg.inferenceMs =
        std::chrono::duration_cast<std::chrono::milliseconds>(t1 - t0).count();
    seg.startMs = u.startMs;
    seg.endMs = u.endMs;
    seg.confidence = u.confidence;
    seg.isFinal = isFinal;
    return seg;
}

Transcript buildTranscript(const int16_t* samples, size_t count, int sampleRate,
                           const std::string& language) {
    const auto utterances = segment(samples, count, sampleRate);
    Transcript t;
    std::string full;
    for (const auto& u : utterances) {
        auto seg = toSegment(u, samples, count, sampleRate, language, true);
        if (seg.text.empty()) continue; // whisper dropped non-speech
        if (!full.empty()) full += " ";
        full += seg.text;
        t.segments.push_back(std::move(seg));
    }
    t.fullText = full;
    t.durationMs =
        sampleRate ? (int64_t)count * 1000 / sampleRate : 0;
    return t;
}

// ── Implementation ───────────────────────────────────────────────────────────

class VaniSpeechImpl final : public HybridVaniSpeech {
public:
    // ── Model lifecycle ──

    void loadModel(const std::string& modelPath, NitroError* _nitro_err,
                   int64_t dartPort) override {
        std::thread([this, modelPath, _nitro_err, dartPort] {
            FILE* fp = std::fopen(modelPath.c_str(), "rb");
            if (!fp) {
                fillError(_nitro_err, "IOError",
                          "Model file not found: " + modelPath);
                postNull(dartPort);
                return;
            }
            std::fseek(fp, 0, SEEK_END);
            const long size = std::ftell(fp);
            std::fclose(fp);
            if (size <= 0) {
                fillError(_nitro_err, "ArgumentError",
                          "Model file is empty: " + modelPath);
                postNull(dartPort);
                return;
            }
#ifdef VANI_WHISPER
            // Real backend: load the whisper GGML/GGUF weights.
            whisper_context_params cparams = whisper_context_default_params();
            whisper_context* ctx =
                whisper_init_from_file_with_params(modelPath.c_str(), cparams);
            if (!ctx) {
                fillError(_nitro_err, "ModelError",
                          "whisper failed to load model: " + modelPath);
                postNull(dartPort);
                return;
            }
            {
                std::lock_guard<std::mutex> lock(g_whisperMutex);
                if (g_whisperCtx) whisper_free(g_whisperCtx);
                g_whisperCtx = ctx;
            }
#endif
            {
                std::lock_guard<std::mutex> lock(_mutex);
                _modelPath = modelPath;
                _modelLoaded.store(true);
            }
            postBool(dartPort, true);
        }).detach();
    }

    bool get_isModelLoaded() const override { return _modelLoaded.load(); }

    void unloadModel() override {
        std::lock_guard<std::mutex> lock(_mutex);
        if (_transcribing.load()) {
            throw std::runtime_error(
                "Stop the live session before unloading the model");
        }
        _modelLoaded.store(false);
        _modelPath.clear();
#ifdef VANI_WHISPER
        std::lock_guard<std::mutex> wlock(g_whisperMutex);
        if (g_whisperCtx) {
            whisper_free(g_whisperCtx);
            g_whisperCtx = nullptr;
        }
#endif
    }

    // ── One-shot transcription ──

    void transcribeFile(const std::string& path, const std::string& language,
                        NitroError* _nitro_err, int64_t dartPort) override {
        std::thread([this, path, language, _nitro_err, dartPort] {
            if (!_modelLoaded.load()) {
                fillError(_nitro_err, "StateError",
                          "No model loaded — call loadModel() first");
                postNull(dartPort);
                return;
            }
            try {
                const DecodedWav wav = decodeWav(path);
                const Transcript t = buildTranscript(
                    wav.samples.data(), wav.samples.size(), wav.sampleRate,
                    language);
                postRecord(dartPort, t.toNativeBuffer());
            } catch (const std::exception& e) {
                fillError(_nitro_err, "IOError", e.what());
                postNull(dartPort);
            }
        }).detach();
    }

    void transcribePcm(const uint8_t* pcm, size_t pcm_length, int64_t sampleRate,
                       const std::string& language, NitroError* _nitro_err,
                       int64_t dartPort) override {
        if (!_modelLoaded.load()) {
            fillError(_nitro_err, "StateError",
                      "No model loaded — call loadModel() first");
            postNull(dartPort);
            return;
        }
        if (sampleRate <= 0 || (pcm == nullptr && pcm_length > 0)) {
            fillError(_nitro_err, "ArgumentError",
                      "Invalid PCM input (sampleRate must be > 0)");
            postNull(dartPort);
            return;
        }
        // Copy the borrowed param before leaving the call (it is non-owning).
        auto samples = std::make_shared<std::vector<int16_t>>(
            (const int16_t*)pcm, (const int16_t*)(pcm + (pcm_length & ~(size_t)1)));
        std::thread([this, samples, sampleRate, language, dartPort] {
            const Transcript t = buildTranscript(
                samples->data(), samples->size(), (int)sampleRate, language);
            postRecord(dartPort, t.toNativeBuffer());
        }).detach();
    }

    // ── Live transcription ──
    //
    // Threading model: feedAudio() runs on the Dart isolate that pumps the mic
    // stream, so it MUST NOT block — it only copies the borrowed PCM into the
    // shared buffer and wakes the worker. All VAD segmentation and whisper
    // inference happen on a single dedicated worker thread, so the calling
    // isolate never stalls (no main-thread jank) and segments surface as soon
    // as inference finishes rather than on the next feed.

    void startLiveTranscription(int64_t sampleRate,
                                const std::string& language) override {
        std::lock_guard<std::mutex> lock(_mutex);
        if (!_modelLoaded.load()) {
            throw std::runtime_error("No model loaded — call loadModel() first");
        }
        if (_transcribing.load()) {
            throw std::runtime_error("A live session is already active");
        }
        _liveSampleRate = (int)sampleRate;
        _liveLanguage = language;
        _liveSamples.clear();
        _liveFinalized.clear();
        _liveBaseMs = 0;
        _liveEmittedUpToMs = 0;
        _liveNewData = false;
        _liveStop.store(false);
        _transcribing.store(true);
        // The worker blocks on _liveCv until data arrives; safe to spawn while
        // holding _mutex (it just waits to acquire the lock we hold).
        _liveWorker = std::thread(&VaniSpeechImpl::liveWorkerLoop, this);
    }

    void feedAudio(const uint8_t* pcm, size_t pcm_length) override {
        if (!_transcribing.load()) return;
        const int16_t* in = (const int16_t*)pcm;
        const size_t n = pcm_length / 2;
        {
            std::lock_guard<std::mutex> lock(_mutex);
            // Copy the borrowed PCM (only valid for this call) and wake the
            // worker. This is the ONLY work done on the caller's thread.
            _liveSamples.insert(_liveSamples.end(), in, in + n);
            _liveNewData = true;
        }
        _liveCv.notify_one();
    }

    void stopLiveTranscription(NitroError* /*_nitro_err*/,
                               int64_t dartPort) override {
        if (!_transcribing.load()) {
            Transcript t{}; // no active session — empty, zero-initialized
            postRecord(dartPort, t.toNativeBuffer());
            return;
        }
        // Signal the worker to exit; do the join + final flush on a detached
        // thread so the calling isolate is never blocked by inference/join.
        {
            std::lock_guard<std::mutex> lock(_mutex);
            _liveStop.store(true);
        }
        _liveCv.notify_all();
        std::thread([this, dartPort] {
            joinWorkerOnce();

            std::vector<int16_t> samples;
            int rate;
            int64_t base, emittedUpTo;
            std::string lang;
            std::vector<TranscriptSegment> finalized;
            {
                std::lock_guard<std::mutex> lock(_mutex);
                samples.swap(_liveSamples);
                rate = _liveSampleRate;
                base = _liveBaseMs;
                emittedUpTo = _liveEmittedUpToMs;
                lang = _liveLanguage;
                finalized.swap(_liveFinalized);
            }
            const int64_t totalMs =
                base + (rate > 0 ? (int64_t)samples.size() * 1000 / rate : 0);

            // Finalize any trailing (in-progress) utterance left in the buffer.
            const auto utterances = segment(samples.data(), samples.size(), rate);
            for (const auto& u : utterances) {
                const int64_t absEnd = base + u.endMs;
                if (absEnd <= emittedUpTo) continue;
                auto seg = toSegment(u, samples.data(), samples.size(), rate,
                                     lang, true);
                emittedUpTo = absEnd;
                if (seg.text.empty()) continue;
                seg.startMs = base + u.startMs;
                seg.endMs = absEnd;
                emit_liveSegments(seg.toNativeBuffer());
                finalized.push_back(seg);
            }

            Transcript t;
            std::string full;
            for (const auto& s : finalized) {
                if (!full.empty()) full += " ";
                full += s.text;
                t.segments.push_back(s);
            }
            t.fullText = full;
            t.durationMs = totalMs;

            {
                std::lock_guard<std::mutex> lock(_mutex);
                _liveSamples.clear();
                _liveFinalized.clear();
                _liveBaseMs = 0;
                _liveEmittedUpToMs = 0;
                _liveStop.store(false);
                _transcribing.store(false);
            }
            postRecord(dartPort, t.toNativeBuffer());
        }).detach();
    }

    bool get_isTranscribing() const override { return _transcribing.load(); }

private:
    // Joins the worker at most once even if the stop-flush thread and the
    // destructor race — a second std::thread::join() would std::terminate().
    void joinWorkerOnce() {
        std::lock_guard<std::mutex> lock(_joinMutex);
        if (_liveWorker.joinable()) _liveWorker.join();
    }

    // Dedicated inference thread: waits for fed audio, segments the accumulated
    // buffer, runs whisper on completed utterances (emitting them final) and on
    // the trailing utterance (emitting throttled partials). Finalized audio is
    // dropped from the front so the buffer and the per-iteration segmentation
    // stay bounded during long sessions.
    void liveWorkerLoop() {
        using clock = std::chrono::steady_clock;
        clock::time_point lastPartial{}; // epoch → first partial emits promptly
        const auto partialInterval = std::chrono::milliseconds(600);

        while (true) {
            std::vector<int16_t> samples;
            int rate;
            int64_t base, emittedUpTo;
            std::string lang;
            {
                std::unique_lock<std::mutex> lock(_mutex);
                _liveCv.wait(lock,
                             [this] { return _liveNewData || _liveStop.load(); });
                if (_liveStop.load()) return; // stop/dtor flushes or discards
                _liveNewData = false;
                samples = _liveSamples; // snapshot; inference runs unlocked
                rate = _liveSampleRate;
                base = _liveBaseMs;
                emittedUpTo = _liveEmittedUpToMs;
                lang = _liveLanguage;
            }
            if (rate <= 0 || samples.empty()) continue;

            const auto utterances = segment(samples.data(), samples.size(), rate);
            if (utterances.empty()) continue;
            const int64_t tailMs = (int64_t)samples.size() * 1000 / rate;

            // Cap a single utterance so continuous speech with no pause can't
            // grow the buffer (and each partial pass) without bound: past this
            // length the trailing utterance is force-finalized and compacted,
            // and speech continues as a fresh utterance.
            const int64_t maxUtteranceMs = 20000;

            int64_t finalizedRelEnd = -1; // relative ms we can safely drop
            for (size_t k = 0; k < utterances.size(); k++) {
                if (_liveStop.load()) return; // bail fast on stop/shutdown
                const auto& u = utterances[k];
                // The last utterance is "trailing" (in progress) only if it runs
                // up to the buffer tail; anything before it is followed by
                // silence and is complete.
                const bool trailing =
                    (k + 1 == utterances.size()) && (u.endMs >= tailMs - 40);
                const bool finalize =
                    !trailing || (u.endMs - u.startMs >= maxUtteranceMs);
                const int64_t absStart = base + u.startMs;
                const int64_t absEnd = base + u.endMs;

                if (finalize) {
                    if (absEnd <= emittedUpTo) continue;
                    auto seg = toSegment(u, samples.data(), samples.size(), rate,
                                         lang, true);
                    seg.startMs = absStart;
                    seg.endMs = absEnd;
                    const bool speech = !seg.text.empty();
                    if (speech) emit_liveSegments(seg.toNativeBuffer());
                    {
                        std::lock_guard<std::mutex> lock(_mutex);
                        if (speech) _liveFinalized.push_back(seg);
                        _liveEmittedUpToMs = absEnd;
                    }
                    emittedUpTo = absEnd;
                    finalizedRelEnd = u.endMs;
                } else {
                    const auto now = clock::now();
                    if (now - lastPartial < partialInterval) continue;
                    lastPartial = now;
                    auto seg = toSegment(u, samples.data(), samples.size(), rate,
                                         lang, false);
                    if (seg.text.empty()) continue;
                    seg.startMs = absStart;
                    seg.endMs = absEnd;
                    emit_liveSegments(seg.toNativeBuffer());
                }
            }

            // Drop finalized audio from the front so the buffer stays bounded.
            if (finalizedRelEnd > 0) {
                std::lock_guard<std::mutex> lock(_mutex);
                const size_t drop = std::min(
                    _liveSamples.size(),
                    (size_t)(finalizedRelEnd * rate / 1000));
                if (drop > 0) {
                    _liveSamples.erase(_liveSamples.begin(),
                                       _liveSamples.begin() + drop);
                    _liveBaseMs = base + (int64_t)drop * 1000 / rate;
                }
            }
        }
    }

    std::mutex _mutex;
    std::atomic<bool> _modelLoaded{false};
    std::atomic<bool> _transcribing{false};
    std::string _modelPath;

    // Live session state (guarded by _mutex unless noted).
    std::vector<int16_t> _liveSamples; // un-dropped tail of fed audio
    std::vector<TranscriptSegment> _liveFinalized; // completed segments so far
    int _liveSampleRate = 16000;
    std::string _liveLanguage;
    int64_t _liveBaseMs = 0;        // ms dropped before _liveSamples[0]
    int64_t _liveEmittedUpToMs = 0; // absolute end ms of the last final segment
    std::condition_variable _liveCv;
    std::thread _liveWorker;
    std::mutex _joinMutex; // serializes joinWorkerOnce()
    bool _liveNewData = false;
    std::atomic<bool> _liveStop{false};
};

// Immortal: detached load/transcribe/flush threads and the live worker capture
// `this`; destroying the singleton at exit() would race them (and destroying a
// joinable std::thread member calls std::terminate()).
// Constructed inside the registrar below, never as a namespace-scope
// reference: __attribute__((constructor)) can run before dynamic initializers,
// which registered a null impl (NotInitialized on Android).

} // namespace

#if defined(_MSC_VER)
static int _vani_speech_autoregister = (vani_speech_register_impl(new VaniSpeechImpl()), 0);
#else
__attribute__((constructor)) static void _vani_speech_autoregister() {
    vani_speech_register_impl(new VaniSpeechImpl());
}
#endif
