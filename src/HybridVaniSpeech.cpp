// VaniSpeech — on-device transcription with an explicit model lifecycle,
// shared C++ on every platform.
//
// ── Engine architecture ──────────────────────────────────────────────────────
// The recognition engine is SWAPPABLE. VaniSpeech owns the model lifecycle,
// VAD-based utterance segmentation and timing, live streaming, threading, and
// Dart marshaling; an ENGINE only loads a model and transcribes one utterance
// of 16 kHz mono float32 audio to text.
//
// Built-in engines:
//   • "reference" — VAD timing with placeholder text ("[speech]"), available
//     in every build.
//   • "whisper"   — whisper.cpp (GGML/GGUF), compiled in with VANI_WHISPER.
//
// Any other runtime (LiteRT/TFLite, ONNX Runtime, sherpa, Vosk, …) plugs in
// through the stable C ABI in vani_speech_engine.h (registerEngine from Dart,
// or vani_speech_engine_register() from native code). loadModel() picks an
// engine by registered file extension, falling back to the default engine
// (whisper when compiled in, else reference); loadModelWithEngine() selects
// one explicitly.

#include "vani_speech.native.g.h"

#include "dart_api_dl.h"
#include "vani_speech_engine.h"

#ifdef VANI_WHISPER
#include "whisper.h"
#endif

#include <algorithm>
#include <atomic>
#include <cctype>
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

// ── VAD utterance segmentation ───────────────────────────────────────────────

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

// ── Engine registry & built-in engines ───────────────────────────────────────

char* dupString(const std::string& s) {
    char* out = (char*)std::malloc(s.size() + 1);
    if (!out) return nullptr;
    std::memcpy(out, s.c_str(), s.size() + 1);
    return out;
}

std::string trimWhitespace(const std::string& s) {
    const size_t b = s.find_first_not_of(" \t\r\n");
    if (b == std::string::npos) return "";
    const size_t e = s.find_last_not_of(" \t\r\n");
    return s.substr(b, e - b + 1);
}

std::string lowerAscii(std::string s) {
    for (char& c : s) {
        c = (char)std::tolower((unsigned char)c);
    }
    return s;
}

std::string extensionOf(const std::string& path) {
    const size_t slash = path.find_last_of("/\\");
    const size_t dot = path.find_last_of('.');
    if (dot == std::string::npos ||
        (slash != std::string::npos && dot < slash)) {
        return "";
    }
    return lowerAscii(path.substr(dot));
}

std::vector<float> resampleTo16k(const int16_t* samples, size_t count,
                                 int sampleRate) {
    std::vector<float> pcm;
    if (!samples || count == 0 || sampleRate <= 0) return pcm;
    if (sampleRate == 16000) {
        pcm.resize(count);
        for (size_t i = 0; i < count; i++) pcm[i] = samples[i] / 32768.0f;
        return pcm;
    }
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
    return pcm;
}

// Reference engine: VAD supplies real timing; text is a placeholder.
void* referenceLoad(const char* /*modelPath*/, char** /*error*/) {
    static int dummy = 1;
    return &dummy;
}
void referenceUnload(void* /*model*/) {}
char* referenceTranscribe(void* /*model*/, const float* /*pcm16k*/,
                          size_t /*count*/, const char* /*language*/) {
    return dupString("[speech]");
}
void referenceFreeText(char* text) { std::free(text); }

#ifdef VANI_WHISPER
void* whisperLoad(const char* modelPath, char** error) {
    whisper_context_params cparams = whisper_context_default_params();
    whisper_context* ctx =
        whisper_init_from_file_with_params(modelPath, cparams);
    if (!ctx) {
        if (error) {
            *error = dupString("whisper failed to load model: " +
                               std::string(modelPath));
        }
        return nullptr;
    }
    return ctx;
}

void whisperUnload(void* model) {
    if (model) whisper_free((whisper_context*)model);
}

char* whisperTranscribe(void* model, const float* pcm16k, size_t count,
                        const char* language) {
    if (!model) return nullptr;
    std::vector<float> padded;
    const float* samples = pcm16k;
    size_t sampleCount = count;
    // whisper_full bails on audio shorter than 1 s ("input is too short … <
    // 1000 ms. consider padding the input audio with silence") and returns no
    // segments — which is why short live-VAD utterances came back empty. Pad
    // with trailing silence so every utterance clears whisper's 1 s floor.
    const size_t kMinSamples = 16000 + 1600; // ~1.1 s @ 16 kHz, safely over 1 s
    if (sampleCount < kMinSamples) {
        if (pcm16k && sampleCount > 0) {
            padded.assign(pcm16k, pcm16k + sampleCount);
        }
        padded.resize(kMinSamples, 0.0f);
        samples = padded.data();
        sampleCount = padded.size();
    }

    whisper_full_params p =
        whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.print_progress = false;
    p.print_realtime = false;
    p.print_timestamps = false;
    p.no_timestamps = true; // per-utterance text; VAD supplies the timing
    p.single_segment = true;
    p.translate = false;
    if (language && language[0] && std::strcmp(language, "auto") != 0) {
        p.language = language;
    }
    if (whisper_full((whisper_context*)model, p, samples,
                     (int)sampleCount) != 0) {
        return nullptr;
    }
    std::string text;
    const int n = whisper_full_n_segments((whisper_context*)model);
    for (int i = 0; i < n; i++) {
        const char* seg =
            whisper_full_get_segment_text((whisper_context*)model, i);
        if (seg) text += seg;
    }
    text = trimWhitespace(text);
    if (text.empty()) return nullptr;
    // Silence-padded non-speech makes whisper emit bracketed annotations like
    // "[BLANK_AUDIO]", "(silence)", "[ Silence ]" — drop those so noise/short
    // blips render as empty rather than junk tokens.
    if ((text.front() == '[' || text.front() == '(') &&
        (text.back() == ']' || text.back() == ')')) {
        return nullptr;
    }
    return dupString(text);
}

void whisperFreeText(char* text) { std::free(text); }
#endif

const VaniSpeechEngine kReferenceEngineDef = {
    VANI_SPEECH_ENGINE_ABI,
    "reference",
    "",
    referenceLoad,
    referenceUnload,
    referenceTranscribe,
    referenceFreeText,
};

#ifdef VANI_WHISPER
const VaniSpeechEngine kWhisperEngineDef = {
    VANI_SPEECH_ENGINE_ABI,
    "whisper",
    ".bin,.gguf",
    whisperLoad,
    whisperUnload,
    whisperTranscribe,
    whisperFreeText,
};
#endif

struct RegisteredEngine {
    std::string name;
    std::vector<std::string> extensions;
    void* (*load)(const char*, char**) = nullptr;
    void (*unload)(void*) = nullptr;
    char* (*transcribe)(void*, const float*, size_t, const char*) = nullptr;
    void (*free_text)(char*) = nullptr;
    // ABI 2 optional true-streaming callbacks.
    void* (*stream_begin)(void*, int, const char*,
                          VaniSpeechStreamUpdateCallback, void*, char**) =
        nullptr;
    void (*stream_feed)(void*, const float*, size_t) = nullptr;
    void (*stream_finish)(void*) = nullptr;
    void (*stream_free)(void*) = nullptr;
    bool builtIn = false;

    bool hasStreaming() const { return stream_begin != nullptr; }
};

std::vector<std::string> parseExtensions(const char* csv) {
    std::vector<std::string> out;
    if (!csv) return out;
    std::string cur;
    for (const char* p = csv;; ++p) {
        if (*p == ',' || *p == '\0') {
            std::string ext = lowerAscii(trimWhitespace(cur));
            if (!ext.empty()) {
                if (ext[0] != '.') ext.insert(ext.begin(), '.');
                if (std::find(out.begin(), out.end(), ext) == out.end()) {
                    out.push_back(ext);
                }
            }
            cur.clear();
            if (*p == '\0') break;
        } else {
            cur.push_back(*p);
        }
    }
    return out;
}

class EngineRegistry {
public:
    bool add(const VaniSpeechEngine* e, bool builtIn) {
        if (!e) return false;
        const uint32_t abi = e->abi_version;
        if (abi != VANI_SPEECH_ENGINE_ABI && abi != VANI_SPEECH_ENGINE_ABI_V1) {
            return false;
        }
        if (!e->name || !e->name[0]) return false;
        if (!e->load || !e->unload || !e->transcribe || !e->free_text) {
            return false;
        }
        RegisteredEngine eng;
        eng.name = e->name;
        eng.extensions = parseExtensions(e->extensions);
        eng.load = e->load;
        eng.unload = e->unload;
        eng.transcribe = e->transcribe;
        eng.free_text = e->free_text;
        // Only read the appended ABI-2 fields when the caller's struct actually
        // has them (a prebuilt ABI-1 plugin struct ends after free_text).
        if (abi >= VANI_SPEECH_ENGINE_ABI) {
            eng.stream_begin = e->stream_begin;
            eng.stream_feed = e->stream_feed;
            eng.stream_finish = e->stream_finish;
            eng.stream_free = e->stream_free;
            const bool anyStream = eng.stream_begin || eng.stream_feed ||
                                   eng.stream_finish || eng.stream_free;
            if (anyStream && !(eng.stream_begin && eng.stream_feed &&
                               eng.stream_finish && eng.stream_free)) {
                return false;
            }
        }
        eng.builtIn = builtIn;

        std::lock_guard<std::mutex> lock(_mutex);
        for (auto& existing : _engines) {
            if (existing.name != eng.name) continue;
            if (existing.builtIn) return builtIn; // built-ins are not replaced
            existing = std::move(eng);
            return true;
        }
        _engines.push_back(std::move(eng));
        return true;
    }

    bool remove(const std::string& name) {
        std::lock_guard<std::mutex> lock(_mutex);
        for (auto it = _engines.begin(); it != _engines.end(); ++it) {
            if (it->name != name) continue;
            if (it->builtIn) return false;
            _engines.erase(it);
            return true;
        }
        return false;
    }

    bool find(const std::string& name, RegisteredEngine& out) const {
        std::lock_guard<std::mutex> lock(_mutex);
        for (const auto& e : _engines) {
            if (e.name == name) {
                out = e;
                return true;
            }
        }
        return false;
    }

    bool findByExtension(const std::string& ext,
                         RegisteredEngine& out) const {
        std::lock_guard<std::mutex> lock(_mutex);
        // Later registrations win, so an external engine can claim an
        // extension a built-in also lists.
        for (auto it = _engines.rbegin(); it != _engines.rend(); ++it) {
            for (const auto& e : it->extensions) {
                if (e == ext) {
                    out = *it;
                    return true;
                }
            }
        }
        return false;
    }

    std::string defaultName() const {
        std::lock_guard<std::mutex> lock(_mutex);
        auto has = [this](const char* name) {
            for (const auto& e : _engines) {
                if (e.name == name) return true;
            }
            return false;
        };
#ifdef VANI_WHISPER
        if (has("whisper")) return "whisper";
#endif
        if (has("reference")) return "reference";
        return _engines.empty() ? std::string() : _engines.front().name;
    }

    std::vector<std::string> names() const {
        std::lock_guard<std::mutex> lock(_mutex);
        std::vector<std::string> out;
        out.reserve(_engines.size());
        for (const auto& e : _engines) out.push_back(e.name);
        return out;
    }

private:
    mutable std::mutex _mutex;
    std::vector<RegisteredEngine> _engines;
};

EngineRegistry& registry() {
    static EngineRegistry* r = [] {
        auto* reg = new EngineRegistry();
        reg->add(&kReferenceEngineDef, true);
#ifdef VANI_WHISPER
        reg->add(&kWhisperEngineDef, true);
#endif
        return reg;
    }();
    return *r;
}

// ── Implementation ───────────────────────────────────────────────────────────

class VaniSpeechImpl final : public HybridVaniSpeech {
public:
    // ── Engine discovery / registration ──

    NitroCppBuffer listEngines() override {
        const std::vector<std::string> names = registry().names();
        nitro_writer_v2::NitroRecordWriter w;
        w.writeInt32((int32_t)names.size());
        for (const auto& name : names) w.writeString(name);
        return w.takeNativeBuffer();
    }

    std::string get_activeEngine() const override {
        std::lock_guard<std::mutex> lock(_engineMutex);
        return _modelLoaded.load() ? _activeEngineName : std::string();
    }

    std::string engineForPath(const std::string& path) override {
        const std::string ext = extensionOf(path);
        RegisteredEngine engine;
        if (!ext.empty() && registry().findByExtension(ext, engine)) {
            return engine.name;
        }
        return registry().defaultName();
    }

    bool registerEngine(int64_t engineAddress) override {
        if (engineAddress == 0) return false;
        const auto* engine = reinterpret_cast<const VaniSpeechEngine*>(
            static_cast<intptr_t>(engineAddress));
        return registry().add(engine, false);
    }

    bool unregisterEngine(const std::string& engineName) override {
        if (engineName.empty()) return false;
        {
            std::lock_guard<std::mutex> lock(_engineMutex);
            if (_modelLoaded.load() && _activeEngineName == engineName) {
                return false; // active engine's model must be unloaded first
            }
        }
        return registry().remove(engineName);
    }

    // ── Model lifecycle ──

    void loadModel(const std::string& modelPath, NitroError* _nitro_err,
                   int64_t dartPort) override {
        loadModelWithEngine(engineForPath(modelPath), modelPath, _nitro_err,
                            dartPort);
    }

    void loadModelWithEngine(const std::string& engineName,
                             const std::string& modelPath,
                             NitroError* _nitro_err,
                             int64_t dartPort) override {
        RegisteredEngine engine;
        if (!registry().find(engineName, engine)) {
            fillError(_nitro_err, "StateError",
                      engineName.empty()
                          ? "No recognition engine available"
                          : "Recognition engine not registered: " + engineName);
            postNull(dartPort);
            return;
        }
        std::thread([this, engine, modelPath, _nitro_err, dartPort] {
            if (_transcribing.load()) {
                fillError(_nitro_err, "StateError",
                          "Stop the live session before loading a model");
                postNull(dartPort);
                return;
            }
            // Built-in engines load local model files; external engines own
            // their path contract (model directories, URLs, cloud handles…),
            // so only validate files for built-ins and let plugins decide.
            if (engine.builtIn) {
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
            }

            char* engineError = nullptr;
            void* handle = engine.load(modelPath.c_str(), &engineError);
            if (!handle) {
                std::string message =
                    engineError ? std::string(engineError)
                                : ("engine '" + engine.name +
                                   "' failed to load model: " + modelPath);
                std::free(engineError);
                fillError(_nitro_err, "ModelError", message);
                postNull(dartPort);
                return;
            }

            RegisteredEngine oldEngine;
            void* oldHandle = nullptr;
            void* rejectedHandle = nullptr;
            std::string rejectMessage;
            {
                std::lock_guard<std::mutex> sessionLock(_mutex);
                if (_transcribing.load()) {
                    rejectedHandle = handle;
                    rejectMessage = "Stop the live session before loading a model";
                } else {
                    RegisteredEngine still;
                    if (!registry().find(engine.name, still) ||
                        still.transcribe != engine.transcribe) {
                        rejectedHandle = handle;
                        rejectMessage =
                            "Recognition engine was unregistered while loading: " +
                            engine.name;
                    } else {
                        std::lock_guard<std::mutex> engineLock(_engineMutex);
                        if (_activeHandle) {
                            oldEngine = _activeEngine;
                            oldHandle = _activeHandle;
                        }
                        _activeEngine = engine;
                        _activeHandle = handle;
                        _activeEngineName = engine.name;
                        _modelPath = modelPath;
                        _modelLoaded.store(true);
                    }
                }
            }
            if (!rejectMessage.empty()) {
                if (rejectedHandle && engine.unload) {
                    engine.unload(rejectedHandle);
                }
                fillError(_nitro_err, "StateError", rejectMessage);
                postNull(dartPort);
                return;
            }
            if (oldHandle && oldEngine.unload) oldEngine.unload(oldHandle);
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
        RegisteredEngine oldEngine;
        void* oldHandle = nullptr;
        {
            std::lock_guard<std::mutex> engineLock(_engineMutex);
            _modelLoaded.store(false);
            _activeEngineName.clear();
            _modelPath.clear();
            oldEngine = _activeEngine;
            oldHandle = _activeHandle;
            _activeEngine = RegisteredEngine{};
            _activeHandle = nullptr;
        }
        if (oldHandle && oldEngine.unload) oldEngine.unload(oldHandle);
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
    // shared buffer and wakes the worker. All VAD segmentation and engine
    // inference happen on a single dedicated worker thread, so the calling
    // isolate never stalls (no main-thread jank) and segments surface as soon
    // as inference finishes rather than on the next feed.

    void startLiveTranscription(int64_t sampleRate,
                                const std::string& language) override {
        if (sampleRate <= 0) {
            throw std::runtime_error(
                "Invalid live transcription sample rate (must be > 0)");
        }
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
        {
            std::lock_guard<std::mutex> finalizedLock(_finalizedMutex);
            _liveFinalized.clear();
        }
        _liveBaseMs = 0;
        _liveEmittedUpToMs = 0;
        _liveNewData = false;
        _liveStop.store(false);
        _liveStreamingEngine = false;
        _liveStreamError.clear();
        _liveTotalSamples = 0;
        _transcribing.store(true);

        RegisteredEngine engine;
        void* handle = nullptr;
        {
            std::lock_guard<std::mutex> engineLock(_engineMutex);
            engine = _activeEngine;
            handle = _activeHandle;
        }
        // The worker blocks on _liveCv until data arrives; safe to spawn while
        // holding _mutex (it just waits to acquire the lock we hold).
        if (engine.hasStreaming() && handle) {
            _liveStreamingEngine = true;
            // The worker resamples incoming capture-rate PCM to 16 kHz before
            // handing it to stream_feed (which itself expects 16 kHz float32).
            const int inputRate = _liveSampleRate;
            _liveWorker = std::thread(
                [this, engine, handle, inputRate, language]() mutable {
                    liveStreamWorkerLoop(engine, handle, inputRate, language);
                });
        } else {
            _liveWorker = std::thread(&VaniSpeechImpl::liveWorkerLoop, this);
        }
    }

    void feedAudio(const uint8_t* pcm, size_t pcm_length) override {
        if (!_transcribing.load()) return;
        if (pcm == nullptr || pcm_length < 2) return;
        const int16_t* in = (const int16_t*)pcm;
        const size_t n = pcm_length / 2;
        {
            std::lock_guard<std::mutex> lock(_mutex);
            // A stopping session or failed stream_begin leaves cleanup to
            // stopLiveTranscription; don't keep growing the buffer meanwhile.
            if (_liveStopping || !_liveStreamError.empty()) return;
            // Copy the borrowed PCM (only valid for this call) and wake the
            // worker. This is the ONLY work done on the caller's thread.
            _liveSamples.insert(_liveSamples.end(), in, in + n);
            if (_liveStreamingEngine) _liveTotalSamples += n;
            _liveNewData = true;
        }
        _liveCv.notify_one();
    }

    void stopLiveTranscription(NitroError* _nitro_err,
                               int64_t dartPort) override {
        bool noSession = false;
        {
            std::lock_guard<std::mutex> lock(_mutex);
            if (!_transcribing.load()) {
                noSession = true;
            } else if (_liveStopping) {
                // Coalesce concurrent stops: wait for the in-flight flush and
                // return an empty transcript to the late caller. The caller
                // that initiated the stop still receives the finalized result.
                std::thread([this, dartPort] {
                    {
                        std::unique_lock<std::mutex> waitLock(_mutex);
                        _liveStoppedCv.wait(waitLock,
                                            [this] { return !_liveStopping; });
                    }
                    Transcript t{};
                    postRecord(dartPort, t.toNativeBuffer());
                }).detach();
                return;
            } else {
                _liveStopping = true;
                _liveStop.store(true);
            }
        }
        if (noSession) {
            Transcript t{}; // no active session — empty, zero-initialized
            postRecord(dartPort, t.toNativeBuffer());
            return;
        }
        // Signal the worker to exit; do the join + final flush on a detached
        // thread so the calling isolate is never blocked by inference/join.
        _liveCv.notify_all();
        std::thread([this, dartPort, _nitro_err] {
            auto resetLiveState = [this] {
                {
                    std::lock_guard<std::mutex> lock(_mutex);
                    {
                        std::lock_guard<std::mutex> finalizedLock(
                            _finalizedMutex);
                        _liveFinalized.clear();
                    }
                    _liveSamples.clear();
                    _liveBaseMs = 0;
                    _liveEmittedUpToMs = 0;
                    _liveNewData = false;
                    _liveStop.store(false);
                    _liveStreamingEngine = false;
                    _liveStreamError.clear();
                    _liveTotalSamples = 0;
                    _transcribing.store(false);
                    _liveStopping = false;
                }
                _liveStoppedCv.notify_all();
            };

            joinWorkerOnce();

            bool streaming = false;
            std::string streamError;
            std::vector<int16_t> samples;
            int rate = 16000;
            int64_t base = 0;
            int64_t emittedUpTo = 0;
            size_t totalSamples = 0;
            std::string lang;
            std::vector<TranscriptSegment> finalized;
            {
                std::lock_guard<std::mutex> lock(_mutex);
                streaming = _liveStreamingEngine;
                streamError = _liveStreamError;
                rate = _liveSampleRate;
                _liveSamples.swap(samples);
                base = _liveBaseMs;
                emittedUpTo = _liveEmittedUpToMs;
                totalSamples = _liveTotalSamples;
                lang = _liveLanguage;
            }
            {
                std::lock_guard<std::mutex> finalizedLock(_finalizedMutex);
                finalized.swap(_liveFinalized);
            }

            if (streaming) {
                if (!streamError.empty()) {
                    resetLiveState();
                    fillError(_nitro_err, "ModelError", streamError);
                    postNull(dartPort);
                    return;
                }
                Transcript t;
                std::string full;
                for (const auto& s : finalized) {
                    if (!full.empty()) full += " ";
                    full += s.text;
                    t.segments.push_back(s);
                }
                t.fullText = full;
                t.durationMs =
                    rate > 0 ? (int64_t)totalSamples * 1000 / rate : 0;
                resetLiveState();
                postRecord(dartPort, t.toNativeBuffer());
                return;
            }

            const int64_t totalMs =
                base + (rate > 0
                            ? (int64_t)samples.size() * 1000 / rate
                            : 0);

            // Finalize any trailing (in-progress) utterance left in the buffer.
            const auto utterances =
                segment(samples.data(), samples.size(), rate);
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
            resetLiveState();
            postRecord(dartPort, t.toNativeBuffer());
        }).detach();
    }

    bool get_isTranscribing() const override { return _transcribing.load(); }

private:
    // ── Engine invocation ──

    // Converts one utterance to 16 kHz mono float32 and asks the active engine
    // for its text. Serialized by _engineMutex: the ABI promises an engine's
    // transcribe() is never called concurrently for the same model.
    std::string transcribeSamples(const int16_t* samples, size_t count,
                                  int sampleRate,
                                  const std::string& language) {
        const std::vector<float> pcm =
            resampleTo16k(samples, count, sampleRate);
        std::lock_guard<std::mutex> lock(_engineMutex);
        if (!_activeHandle || !_activeEngine.transcribe) return "";
        char* out = _activeEngine.transcribe(
            _activeHandle, pcm.data(), pcm.size(), language.c_str());
        if (!out) return "";
        std::string text(out);
        _activeEngine.free_text(out);
        return trimWhitespace(text);
    }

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
            std::chrono::duration_cast<std::chrono::milliseconds>(t1 - t0)
                .count();
        seg.startMs = u.startMs;
        seg.endMs = u.endMs;
        seg.confidence = u.confidence;
        seg.isFinal = isFinal;
        return seg;
    }

    Transcript buildTranscript(const int16_t* samples, size_t count,
                               int sampleRate, const std::string& language) {
        const auto utterances = segment(samples, count, sampleRate);
        Transcript t;
        std::string full;
        for (const auto& u : utterances) {
            auto seg = toSegment(u, samples, count, sampleRate, language, true);
            if (seg.text.empty()) continue; // engine dropped non-speech
            if (!full.empty()) full += " ";
            full += seg.text;
            t.segments.push_back(std::move(seg));
        }
        t.fullText = full;
        t.durationMs =
            sampleRate ? (int64_t)count * 1000 / sampleRate : 0;
        return t;
    }

    // ── True token-streaming engine path (ABI 2) ──

    static void onStreamUpdate(void* userData, const char* text, int64_t startMs,
                               int64_t endMs, double confidence, int isFinal) {
        if (userData) {
            static_cast<VaniSpeechImpl*>(userData)->handleStreamUpdate(
                text, startMs, endMs, confidence, isFinal);
        }
    }

    // Engine callbacks run synchronously on the live worker thread during
    // stream_begin/feed/finish. `text` is the full text of the current (or
    // finalized) segment; VaniSpeech copies it immediately.
    void handleStreamUpdate(const char* text, int64_t startMs, int64_t endMs,
                            double confidence, int isFinal) {
        if (!text) return;
        const std::string cleaned = trimWhitespace(text);
        const bool finalSegment = isFinal != 0;
        // Empty non-final updates clear any stale partial hypothesis on the
        // Dart side; empty finals shouldn't pollute _liveFinalized.
        if (cleaned.empty() && finalSegment) return;
        TranscriptSegment seg;
        seg.text = cleaned;
        seg.startMs = startMs;
        seg.endMs = endMs;
        seg.confidence = confidence;
        seg.isFinal = finalSegment;
        const auto nowMs =
            std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now().time_since_epoch())
                .count();
        const int64_t startedMs =
            _liveFeedStartedEpochMs.load(std::memory_order_relaxed);
        seg.inferenceMs = startedMs > 0 ? (nowMs - startedMs) : 0;
        if (seg.inferenceMs < 0) seg.inferenceMs = 0;
        if (seg.isFinal) {
            std::lock_guard<std::mutex> lock(_finalizedMutex);
            _liveFinalized.push_back(seg);
        }
        emit_liveSegments(seg.toNativeBuffer());
    }

    // Dedicated worker for ABI-2 streaming engines: consumes raw capture-rate
    // PCM chunks fed by feedAudio(), resamples them to 16 kHz, calls
    // stream_feed(), and lets the engine emit partial/final segment updates
    // through onStreamUpdate(). On stop it calls stream_finish() to flush the
    // active trailing segment before freeing the stream. Engine calls are
    // serialized with one-shot transcribe() by _engineMutex (never held while
    // waiting on _liveCv or inside callbacks that re-enter handleStreamUpdate
    // -> _mutex).
    void liveStreamWorkerLoop(RegisteredEngine engine, void* modelHandle,
                              int sampleRate, std::string language) {
        void* stream = nullptr;
        char* beginError = nullptr;
        {
            std::lock_guard<std::mutex> lock(_engineMutex);
            _liveFeedStartedEpochMs.store(
                std::chrono::duration_cast<std::chrono::milliseconds>(
                    std::chrono::steady_clock::now().time_since_epoch())
                    .count(),
                std::memory_order_relaxed);
            stream = engine.stream_begin(modelHandle, sampleRate, language.c_str(),
                                         &VaniSpeechImpl::onStreamUpdate, this,
                                         &beginError);
        }
        if (!stream) {
            const std::string msg =
                beginError ? std::string(beginError)
                           : "Streaming engine failed to start";
            std::free(beginError);
            std::lock_guard<std::mutex> lock(_mutex);
            _liveStreamError = msg;
            return;
        }
        while (true) {
            std::vector<int16_t> chunk;
            {
                std::unique_lock<std::mutex> lock(_mutex);
                _liveCv.wait(lock, [this] {
                    return _liveNewData || _liveStop.load();
                });
                if (_liveStop.load() && !_liveNewData) break;
                if (_liveNewData) {
                    _liveNewData = false;
                    chunk.swap(_liveSamples);
                }
            }
            if (!chunk.empty()) {
                const std::vector<float> pcm =
                    resampleTo16k(chunk.data(), chunk.size(), sampleRate);
                if (!pcm.empty()) {
                    std::lock_guard<std::mutex> lock(_engineMutex);
                    _liveFeedStartedEpochMs.store(
                        std::chrono::duration_cast<std::chrono::milliseconds>(
                            std::chrono::steady_clock::now()
                                .time_since_epoch())
                            .count(),
                        std::memory_order_relaxed);
                    engine.stream_feed(stream, pcm.data(), pcm.size());
                }
            }
        }
        {
            std::lock_guard<std::mutex> lock(_engineMutex);
            _liveFeedStartedEpochMs.store(
                std::chrono::duration_cast<std::chrono::milliseconds>(
                    std::chrono::steady_clock::now().time_since_epoch())
                    .count(),
                std::memory_order_relaxed);
            engine.stream_finish(stream);
        }
        {
            std::lock_guard<std::mutex> lock(_engineMutex);
            engine.stream_free(stream);
        }
    }

    // Joins the worker at most once even if the stop-flush thread and the
    // destructor race — a second std::thread::join() would std::terminate().
    void joinWorkerOnce() {
        std::lock_guard<std::mutex> lock(_joinMutex);
        if (_liveWorker.joinable()) _liveWorker.join();
    }

    // Dedicated inference thread: waits for fed audio, segments the accumulated
    // buffer, runs the active engine on completed utterances (emitting them
    // final) and on the trailing utterance (emitting throttled partials).
    // Finalized audio is dropped from the front so the buffer and the
    // per-iteration segmentation stay bounded during long sessions.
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
                // A trailing utterance may be followed by up to mergeGapMs of
                // silence before segment() considers it complete; don't chop it
                // on a brief inter-syllable pause.
                const bool trailing =
                    (k + 1 == utterances.size()) && (u.endMs > tailMs - 300);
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
                        if (speech) {
                            std::lock_guard<std::mutex> finalizedLock(
                                _finalizedMutex);
                            _liveFinalized.push_back(seg);
                        }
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

    mutable std::mutex _mutex;
    mutable std::mutex _engineMutex; // guards active engine handle + calls
    mutable std::mutex _finalizedMutex; // guards _liveFinalized only
    std::atomic<bool> _modelLoaded{false};
    std::atomic<bool> _transcribing{false};
    RegisteredEngine _activeEngine;
    void* _activeHandle = nullptr;
    std::string _activeEngineName;
    std::string _modelPath;

    // Live session state (guarded by _mutex unless noted).
    std::vector<int16_t> _liveSamples; // un-dropped tail of fed audio
    std::vector<TranscriptSegment> _liveFinalized; // completed segments so far
    int _liveSampleRate = 16000;
    std::string _liveLanguage;
    int64_t _liveBaseMs = 0;        // ms dropped before _liveSamples[0]
    int64_t _liveEmittedUpToMs = 0; // absolute end ms of the last final segment
    std::condition_variable _liveCv;
    std::condition_variable _liveStoppedCv;
    bool _liveStopping = false;
    std::thread _liveWorker;
    std::mutex _joinMutex; // serializes joinWorkerOnce()
    bool _liveNewData = false;
    std::atomic<bool> _liveStop{false};
    bool _liveStreamingEngine = false;
    std::string _liveStreamError;
    size_t _liveTotalSamples = 0;
    // Monotonic timestamp (ms since steady_clock epoch) of the latest
    // stream_begin / stream_feed / stream_finish call.
    std::atomic<int64_t> _liveFeedStartedEpochMs{0};
};

} // namespace

// ── Public C ABI for native engine plug-ins ─────────────────────────────────

extern "C" {

VANI_ENGINE_EXPORT int vani_speech_engine_register(
    const VaniSpeechEngine* engine) {
    return registry().add(engine, false) ? 1 : 0;
}

VANI_ENGINE_EXPORT int vani_speech_engine_unregister(const char* name) {
    if (!name || !name[0]) return 0;
    return registry().remove(name) ? 1 : 0;
}

} // extern "C"

// Immortal: detached load/transcribe/flush threads and the live worker capture
// `this`; destroying the singleton at exit() would race them (and destroying a
// joinable std::thread member calls std::terminate()).
// Constructed inside the registrar below, never as a namespace-scope
// reference: __attribute__((constructor)) can run before dynamic initializers,
// which registered a null impl (NotInitialized on Android).

#if defined(_MSC_VER)
static int _vani_speech_autoregister = (vani_speech_register_impl(new VaniSpeechImpl()), 0);
#else
__attribute__((constructor)) static void _vani_speech_autoregister() {
    vani_speech_register_impl(new VaniSpeechImpl());
}
#endif
