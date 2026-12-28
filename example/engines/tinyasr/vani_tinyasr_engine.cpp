// VaniSpeech engine plug-in backed by TinyASR (GPL-3.0-or-later).
//
// Model path: a .tzf file with silero_vad.onnx beside it, or a directory
// containing both. Optional siblings: tinylid.bin (language auto-detection),
// tinypar.tpar (paragraph formatting). TinyASR recognizes one language per
// session: pass the model's language code (for example "en"); "auto"/empty
// uses tinylid when available and the model has multiple languages.

#if defined(__ANDROID__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#endif

#include "vani_speech_engine.h"

#include "tinyasr.h"
#include "tinylid.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <iterator>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#if defined(__APPLE__)
#include <dispatch/dispatch.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#endif
#if defined(__ANDROID__)
#include <sched.h>
#endif

namespace {

#if defined(__APPLE__)
// TinyASR's GCD parallel-for: use the system thread pool on Apple so the
// bigger matrix products land on the performance cores automatically.
void appleParallelFor(void* user, size_t count, tinyasr_task task,
                      void* context) {
    (void)user;
    dispatch_apply_f(
        count,
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), context, task);
}
#endif

#if defined(__ANDROID__)
// Big.LITTLE homes: pin each calling thread to the big cluster so TinyASR's
// worker threads inherit the same affinity (see tinyasr.h).
int androidBigCoreCount() {
    int capacity[CPU_SETSIZE];
    int count = 0;
    int maxCapacity = 0;
    for (; count < CPU_SETSIZE; ++count) {
        char path[64];
        std::snprintf(path, sizeof(path),
                      "/sys/devices/system/cpu/cpu%d/cpu_capacity", count);
        FILE* file = std::fopen(path, "r");
        if (!file) break;
        if (std::fscanf(file, "%d", &capacity[count]) != 1) {
            capacity[count] = 0;
        }
        std::fclose(file);
        if (capacity[count] > maxCapacity) maxCapacity = capacity[count];
    }
    int big = 0;
    for (int i = 0; i < count; ++i) {
        if (maxCapacity > 0 && capacity[i] * 10 >= maxCapacity * 9) ++big;
    }
    return big;
}

void pinCurrentThreadToBigCores() {
    thread_local bool pinned = false;
    if (pinned) return;
    pinned = true;
    int capacity[CPU_SETSIZE];
    int count = 0;
    int maxCapacity = 0;
    for (; count < CPU_SETSIZE; ++count) {
        char path[64];
        std::snprintf(path, sizeof(path),
                      "/sys/devices/system/cpu/cpu%d/cpu_capacity", count);
        FILE* file = std::fopen(path, "r");
        if (!file) break;
        if (std::fscanf(file, "%d", &capacity[count]) != 1) {
            capacity[count] = 0;
        }
        std::fclose(file);
        if (capacity[count] > maxCapacity) maxCapacity = capacity[count];
    }
    if (count <= 0 || maxCapacity <= 0) return;
    cpu_set_t set;
    CPU_ZERO(&set);
    int big = 0;
    for (int i = 0; i < count; ++i) {
        if (capacity[i] * 10 >= maxCapacity * 9) {
            CPU_SET(i, &set);
            ++big;
        }
    }
    if (big > 0) sched_setaffinity(0, sizeof(set), &set);
}
#else
void pinCurrentThreadToBigCores() {}
#endif

uint32_t performanceCoreCount() {
#if defined(__APPLE__)
    int cores = 0;
    size_t size = sizeof(cores);
    if (sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nullptr, 0) ==
            0 &&
        cores > 0) {
        return static_cast<uint32_t>(cores);
    }
#elif defined(__ANDROID__)
    const int big = androidBigCoreCount();
    if (big > 0) return static_cast<uint32_t>(big);
#endif
    const unsigned hw = std::thread::hardware_concurrency();
    return hw ? hw : 1u;
}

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

struct TinyWord {
    std::string text;
    double start = 0.0;
    double end = 0.0;
    bool join = false;
};

struct TinyEvent {
    std::string type;
    std::vector<TinyWord> words;
    std::vector<TinyWord> open;
    std::vector<TinyWord> tail;
};

class JsonParser {
public:
    explicit JsonParser(const char* text)
        : _p(text ? text : ""), _end(_p + (text ? std::strlen(text) : 0)) {}

    bool parseEvents(std::vector<TinyEvent>& out) {
        ws();
        if (!consume('[')) return false;
        ws();
        if (consume(']')) return atEnd();
        while (true) {
            TinyEvent event;
            if (!parseEvent(event)) return false;
            out.push_back(std::move(event));
            ws();
            if (consume(',')) continue;
            if (consume(']')) return atEnd();
            return false;
        }
    }

    bool parseWords(std::vector<TinyWord>& out) {
        if (!parseWordArray(out)) return false;
        ws();
        return atEnd();
    }

private:
    bool atEnd() const { return _p == _end; }

    void ws() {
        while (_p < _end &&
               std::isspace(static_cast<unsigned char>(*_p))) {
            ++_p;
        }
    }

    bool consume(char c) {
        ws();
        if (_p < _end && *_p == c) {
            ++_p;
            return true;
        }
        return false;
    }

    bool parseString(std::string& out) {
        ws();
        if (_p >= _end || *_p != '"') return false;
        ++_p;
        out.clear();
        while (_p < _end) {
            unsigned char ch = static_cast<unsigned char>(*_p++);
            if (ch == '"') return true;
            if (ch != '\\') {
                out.push_back(static_cast<char>(ch));
                continue;
            }
            if (_p >= _end) return false;
            const char esc = *_p++;
            switch (esc) {
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case '/': out.push_back('/'); break;
                case 'b': out.push_back('\b'); break;
                case 'f': out.push_back('\f'); break;
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                case 'u': {
                    unsigned cp = 0;
                    for (int i = 0; i < 4; ++i) {
                        if (_p >= _end) return false;
                        const char h = *_p++;
                        cp <<= 4;
                        if (h >= '0' && h <= '9') {
                            cp |= static_cast<unsigned>(h - '0');
                        } else if (h >= 'a' && h <= 'f') {
                            cp |= static_cast<unsigned>(h - 'a' + 10);
                        } else if (h >= 'A' && h <= 'F') {
                            cp |= static_cast<unsigned>(h - 'A' + 10);
                        } else {
                            return false;
                        }
                    }
                    if (cp < 0x80) {
                        out.push_back(static_cast<char>(cp));
                    } else if (cp < 0x800) {
                        out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
                        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
                    } else {
                        out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
                        out.push_back(
                            static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
                        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
                    }
                    break;
                }
                default: return false;
            }
        }
        return false;
    }

    bool parseNumber(double& out) {
        ws();
        if (_p >= _end) return false;
        char* endPtr = nullptr;
        const char* start = _p;
        out = std::strtod(start, &endPtr);
        if (endPtr == start || endPtr > _end) return false;
        _p = endPtr;
        return true;
    }

    bool parseBool(bool& out) {
        ws();
        if (_p + 4 <= _end && std::strncmp(_p, "true", 4) == 0) {
            _p += 4;
            out = true;
            return true;
        }
        if (_p + 5 <= _end && std::strncmp(_p, "false", 5) == 0) {
            _p += 5;
            out = false;
            return true;
        }
        return false;
    }

    bool skipValue() {
        ws();
        if (_p >= _end) return false;
        const char c = *_p;
        if (c == '"') {
            std::string ignored;
            return parseString(ignored);
        }
        if (c == '{') {
            ++_p;
            ws();
            if (consume('}')) return true;
            while (true) {
                std::string key;
                if (!parseString(key) || !consume(':')) return false;
                if (!skipValue()) return false;
                ws();
                if (consume(',')) continue;
                if (consume('}')) return true;
                return false;
            }
        }
        if (c == '[') {
            ++_p;
            ws();
            if (consume(']')) return true;
            while (true) {
                if (!skipValue()) return false;
                ws();
                if (consume(',')) continue;
                if (consume(']')) return true;
                return false;
            }
        }
        if (c == 't' || c == 'f') {
            bool ignored = false;
            return parseBool(ignored);
        }
        if (c == 'n') {
            ws();
            if (_p + 4 <= _end && std::strncmp(_p, "null", 4) == 0) {
                _p += 4;
                return true;
            }
            return false;
        }
        double ignored = 0.0;
        return parseNumber(ignored);
    }

    bool parseWord(TinyWord& word) {
        if (!consume('{')) return false;
        ws();
        if (consume('}')) return true;
        while (true) {
            std::string key;
            if (!parseString(key) || !consume(':')) return false;
            if (key == "text") {
                if (!parseString(word.text)) return false;
            } else if (key == "start") {
                if (!parseNumber(word.start)) return false;
            } else if (key == "end") {
                if (!parseNumber(word.end)) return false;
            } else if (key == "join") {
                if (!parseBool(word.join)) return false;
            } else if (!skipValue()) {
                return false;
            }
            ws();
            if (consume(',')) continue;
            if (consume('}')) return true;
            return false;
        }
    }

    bool parseWordArray(std::vector<TinyWord>& out) {
        if (!consume('[')) return false;
        ws();
        if (consume(']')) return true;
        while (true) {
            TinyWord word;
            if (!parseWord(word)) return false;
            out.push_back(std::move(word));
            ws();
            if (consume(',')) continue;
            if (consume(']')) return true;
            return false;
        }
    }

    bool parseEvent(TinyEvent& event) {
        if (!consume('{')) return false;
        ws();
        if (consume('}')) return true;
        while (true) {
            std::string key;
            if (!parseString(key) || !consume(':')) return false;
            if (key == "type") {
                if (!parseString(event.type)) return false;
            } else if (key == "words") {
                if (!parseWordArray(event.words)) return false;
            } else if (key == "open") {
                if (!parseWordArray(event.open)) return false;
            } else if (key == "tail") {
                if (!parseWordArray(event.tail)) return false;
            } else if (!skipValue()) {
                return false;
            }
            ws();
            if (consume(',')) continue;
            if (consume('}')) return true;
            return false;
        }
    }

    const char* _p;
    const char* _end;
};

struct TinyModel {
    tinyasr_models* models = nullptr;
    TinylidModel* lid = nullptr;
    bool paraEnabled = false;
    std::timed_mutex mutex;

    ~TinyModel() {
        if (lid) {
            tinylid_free(lid);
            lid = nullptr;
        }
        if (models) {
            tinyasr_free(models);
            models = nullptr;
        }
    }
};

struct ModelRegistry {
    std::mutex mutex;
    std::unordered_map<void*, std::shared_ptr<TinyModel>> models;
};

ModelRegistry& models() {
    static ModelRegistry* registry = new ModelRegistry();
    return *registry;
}

std::shared_ptr<TinyModel> lookupModel(void* handle) {
    auto& registry = models();
    std::lock_guard<std::mutex> lock(registry.mutex);
    const auto it = registry.models.find(handle);
    return it == registry.models.end() ? nullptr : it->second;
}

std::string trim(const std::string& s) {
    size_t begin = 0;
    while (begin < s.size() &&
           std::isspace(static_cast<unsigned char>(s[begin]))) {
        ++begin;
    }
    size_t end = s.size();
    while (end > begin &&
           std::isspace(static_cast<unsigned char>(s[end - 1]))) {
        --end;
    }
    return s.substr(begin, end - begin);
}

std::string lowerAscii(std::string s) {
    for (char& c : s) {
        c = static_cast<char>(
            std::tolower(static_cast<unsigned char>(c)));
    }
    return s;
}

bool sameLangCode(const std::string& a, const std::string& b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); ++i) {
        const char ca = static_cast<char>(
            std::tolower(static_cast<unsigned char>(a[i])));
        const char cb = static_cast<char>(
            std::tolower(static_cast<unsigned char>(b[i])));
        if (ca == cb) continue;
        if ((ca == '-' || ca == '_') && (cb == '-' || cb == '_')) continue;
        return false;
    }
    return true;
}

std::vector<std::string> languageCodes(const tinyasr_models* model) {
    std::vector<std::string> codes;
    if (!model) return codes;
    const uint32_t count = tinyasr_lang_count(model);
    for (uint32_t i = 0; i < count; ++i) {
        const char* code = tinyasr_lang(model, i);
        if (code && code[0]) codes.emplace_back(code);
    }
    return codes;
}

std::string pickLanguageFromCodes(const std::vector<std::string>& codes,
                                  const char* language) {
    const std::string requested = trim(language ? language : "");
    if (requested.empty() || sameLangCode(requested, "auto")) {
        return codes.empty() ? requested : codes.front();
    }
    for (const auto& code : codes) {
        if (sameLangCode(requested, code)) return code;
    }
    const size_t sep = requested.find_first_of("-_");
    const std::string requestedBase =
        sep == std::string::npos ? requested : requested.substr(0, sep);
    for (const auto& code : codes) {
        const size_t codeSep = code.find_first_of("-_");
        const std::string codeBase =
            codeSep == std::string::npos ? code : code.substr(0, codeSep);
        if (sameLangCode(requestedBase, codeBase)) return code;
    }
    return requested;
}

std::string pickLanguage(const tinyasr_models* model, const char* language) {
    return pickLanguageFromCodes(languageCodes(model), language);
}

bool wantsAutoDetect(const TinyModel& model, const char* language) {
    if (!model.lid) return false;
    const std::string requested = trim(language ? language : "");
    if (!requested.empty() && !sameLangCode(requested, "auto")) return false;
    return languageCodes(model.models).size() > 1;
}

std::string detectLanguage(const TinyModel& model, const float* pcm,
                           size_t count) {
    const std::vector<std::string> codes = languageCodes(model.models);
    if (codes.empty()) return {};
    if (model.lid && codes.size() > 1 && pcm && count > 0) {
        std::string candidates;
        for (size_t i = 0; i < codes.size(); ++i) {
            if (i > 0) candidates.push_back(',');
            candidates += codes[i];
        }
        char lang[32] = {};
        float probability = 0.0f;
        const size_t n =
            std::min<size_t>(count, static_cast<size_t>(16000) * 30);
        if (tinylid_detect(model.lid, pcm, n, candidates.c_str(), lang,
                           sizeof(lang), &probability) == 1 &&
            lang[0]) {
            return pickLanguageFromCodes(codes, lang);
        }
    }
    return codes.front();
}

std::string joinWords(const std::vector<TinyWord>& words) {
    std::string text;
    for (const auto& word : words) {
        if (!text.empty() && !word.join) text.push_back(' ');
        text += word.text;
    }
    return text;
}

void wordTimes(const std::vector<TinyWord>& words, int64_t& startMs,
               int64_t& endMs) {
    if (words.empty()) {
        startMs = 0;
        endMs = 0;
        return;
    }
    double firstStart = words.front().start;
    double lastEnd = words.front().end;
    for (const auto& word : words) {
        firstStart = std::min(firstStart, word.start);
        lastEnd = std::max(lastEnd, word.end);
    }
    startMs = std::max<int64_t>(0, static_cast<int64_t>(
                                       std::llround(firstStart * 1000.0)));
    endMs = std::max<int64_t>(0, static_cast<int64_t>(
                                     std::llround(lastEnd * 1000.0)));
    if (endMs < startMs) endMs = startMs;
}

struct DeferredFinal {
    std::string text;
    int64_t startMs = 0;
    int64_t endMs = 0;
};

struct TinyStream {
    std::shared_ptr<TinyModel> model;
    tinyasr_session* session = nullptr;
    VaniSpeechStreamUpdateCallback onUpdate = nullptr;
    void* userData = nullptr;
    std::string lastPartial;
    int64_t lastStartMs = 0;
    int64_t lastEndMs = 0;
    bool emittedFinal = false;
    bool autoDetect = false;
    std::string requestedLanguage;
    std::vector<float> pendingAudio;
    std::vector<DeferredFinal> deferredFinals;
    std::vector<TinyWord> replaceWords;
    bool hasReplace = false;
    std::string streamError;

    ~TinyStream() {
        if (session) {
            tinyasr_session_free(session);
            session = nullptr;
        }
    }
};

void emitEvent(TinyStream* stream, const TinyEvent& event) {
    if (!stream || !stream->onUpdate) return;
    if (event.type == "commit") {
        if (event.words.empty()) return;
        const std::string text = trim(joinWords(event.words));
        if (text.empty()) return;
        int64_t startMs = 0, endMs = 0;
        wordTimes(event.words, startMs, endMs);
        stream->lastPartial.clear();
        if (stream->model && stream->model->paraEnabled) {
            stream->deferredFinals.push_back({text, startMs, endMs});
            return;
        }
        stream->emittedFinal = true;
        stream->onUpdate(stream->userData, text.c_str(), startMs, endMs, 1.0,
                         1);
        return;
    }
    if (event.type == "replace") {
        if (!stream->model || !stream->model->paraEnabled ||
            event.words.empty()) {
            return;
        }
        stream->replaceWords = event.words;
        stream->hasReplace = true;
        stream->lastPartial.clear();
        return;
    }
    if (event.type == "partial") {
        std::vector<TinyWord> combined = event.open;
        combined.insert(combined.end(), event.tail.begin(), event.tail.end());
        if (combined.empty()) {
            if (!stream->lastPartial.empty()) {
                stream->lastPartial.clear();
                stream->onUpdate(stream->userData, "", stream->lastStartMs,
                                 stream->lastEndMs, 1.0, 0);
            }
            return;
        }
        const std::string text = trim(joinWords(combined));
        if (text.empty() || text == stream->lastPartial) return;
        int64_t startMs = 0, endMs = 0;
        wordTimes(combined, startMs, endMs);
        stream->lastPartial = text;
        stream->lastStartMs = startMs;
        stream->lastEndMs = endMs;
        stream->onUpdate(stream->userData, text.c_str(), startMs, endMs, 1.0,
                         0);
    }
}

void consumeEvents(TinyStream* stream, const char* json) {
    if (!json || !json[0]) return;
    std::vector<TinyEvent> events;
    JsonParser parser(json);
    if (!parser.parseEvents(events)) return;
    for (const auto& event : events) emitEvent(stream, event);
}

void flushFinalEvents(TinyStream* stream) {
    if (!stream || !stream->onUpdate) return;
    if (stream->model && stream->model->paraEnabled) {
        if (stream->hasReplace && !stream->replaceWords.empty()) {
            const std::string text = trim(joinWords(stream->replaceWords));
            if (!text.empty()) {
                int64_t startMs = 0, endMs = 0;
                wordTimes(stream->replaceWords, startMs, endMs);
                stream->emittedFinal = true;
                stream->onUpdate(stream->userData, text.c_str(), startMs, endMs,
                                 1.0, 1);
            }
        } else if (!stream->emittedFinal) {
            for (const auto& finalSegment : stream->deferredFinals) {
                stream->emittedFinal = true;
                stream->onUpdate(stream->userData, finalSegment.text.c_str(),
                                 finalSegment.startMs, finalSegment.endMs, 1.0,
                                 1);
            }
            if (!stream->emittedFinal && !stream->lastPartial.empty()) {
                stream->emittedFinal = true;
                stream->onUpdate(stream->userData, stream->lastPartial.c_str(),
                                 stream->lastStartMs, stream->lastEndMs, 1.0,
                                 1);
            }
        }
        stream->deferredFinals.clear();
        stream->replaceWords.clear();
        stream->hasReplace = false;
        return;
    }
    if (!stream->emittedFinal && !stream->lastPartial.empty()) {
        stream->emittedFinal = true;
        stream->onUpdate(stream->userData, stream->lastPartial.c_str(),
                         stream->lastStartMs, stream->lastEndMs, 1.0, 1);
    }
}

struct ModelFiles {
    std::string asr;
    std::string vad;
    std::string lid;
    std::string para;
};

std::string lowerPathExt(const std::filesystem::path& path) {
    return lowerAscii(path.extension().string());
}

std::string lowerPathStemExt(const std::filesystem::path& path) {
    return lowerAscii(path.stem().extension().string());
}

bool resolveOptionalFile(const std::filesystem::path& dir,
                         const std::string& name, std::string& out,
                         std::string& error) {
    std::error_code ec;
    const std::filesystem::path file = dir / name;
    if (std::filesystem::is_regular_file(file, ec)) {
        out = file.string();
        return true;
    }
    const std::filesystem::path gz = dir / (name + ".gz");
    if (std::filesystem::is_regular_file(gz, ec)) {
        error = "tinyasr: found " + name +
                ".gz but not " + name + "; decompress it first: " + gz.string();
        return false;
    }
    return true;
}

bool resolveModelFiles(const char* modelPath, ModelFiles& files,
                       std::string& error) {
    namespace fs = std::filesystem;
    if (!modelPath || !modelPath[0]) {
        error = "tinyasr: empty model path";
        return false;
    }
    std::error_code ec;
    const fs::path input(modelPath);
    if (lowerPathExt(input) == ".gz") {
        error = "tinyasr: pass an uncompressed .tzf model (decompress .tzf.gz "
                "first): " + input.string();
        return false;
    }
    if (fs::is_directory(input, ec)) {
        std::vector<fs::path> models;
        bool hasGzModel = false;
        for (const auto& entry : fs::directory_iterator(input, ec)) {
            if (ec) break;
            if (!entry.is_regular_file(ec)) continue;
            const auto ext = lowerPathExt(entry.path());
            if (ext == ".tzf") {
                models.push_back(entry.path());
            } else if (ext == ".gz" &&
                       lowerPathStemExt(entry.path()) == ".tzf") {
                hasGzModel = true;
            }
        }
        if (ec || models.empty()) {
            error = hasGzModel
                ? "tinyasr: found a compressed .tzf.gz model but no "
                  "uncompressed .tzf; decompress it first: " + input.string()
                : "tinyasr: no .tzf model found in directory: " +
                      input.string();
            return false;
        }
        std::sort(models.begin(), models.end());
        fs::path chosen = models.front();
        for (const auto& candidate : models) {
            if (candidate.filename() == "model.tzf") {
                chosen = candidate;
                break;
            }
        }
        files.asr = chosen.string();
        files.vad = (input / "silero_vad.onnx").string();
    } else {
        files.asr = input.string();
        files.vad = (input.parent_path() / "silero_vad.onnx").string();
    }
    if (!fs::is_regular_file(files.asr, ec)) {
        error = "tinyasr: recognizer model not found: " + files.asr;
        return false;
    }
    if (!fs::is_regular_file(files.vad, ec)) {
        const fs::path vadGz = fs::path(files.vad).string() + ".gz";
        error = fs::is_regular_file(vadGz, ec)
            ? "tinyasr: found silero_vad.onnx.gz but not silero_vad.onnx; "
              "decompress it first: " + vadGz.string()
            : "tinyasr: silero_vad.onnx not found beside model: " + files.vad;
        return false;
    }
    const fs::path baseDir = fs::path(files.asr).parent_path();
    if (!resolveOptionalFile(baseDir, "tinylid.bin", files.lid, error)) {
        return false;
    }
    if (!resolveOptionalFile(baseDir, "tinypar.tpar", files.para, error)) {
        return false;
    }
    return true;
}

bool readFileBytes(const std::string& path, std::vector<uint8_t>& out) {
    FILE* file = std::fopen(path.c_str(), "rb");
    if (!file) return false;
    if (std::fseek(file, 0, SEEK_END) != 0) {
        std::fclose(file);
        return false;
    }
    const long size = std::ftell(file);
    if (size < 0 || std::fseek(file, 0, SEEK_SET) != 0) {
        std::fclose(file);
        return false;
    }
    out.resize(static_cast<size_t>(size));
    const size_t read =
        size > 0 ? std::fread(out.data(), 1, static_cast<size_t>(size), file)
                 : 0;
    std::fclose(file);
    if (read != static_cast<size_t>(size)) {
        out.clear();
        return false;
    }
    return true;
}

void* tinyasrLoadPlugin(const char* modelPath, char** error) {
    ModelFiles files;
    std::string resolveError;
    if (!resolveModelFiles(modelPath, files, resolveError)) {
        setError(error, resolveError);
        return nullptr;
    }
    char err[512] = {};
    tinyasr_models* instance =
        tinyasr_load_file(files.asr.c_str(), files.vad.c_str(), err,
                          sizeof(err));
    if (!instance) {
        setError(error, err[0] ? std::string("tinyasr: ") + err
                               : std::string("tinyasr: failed to load model"));
        return nullptr;
    }
    auto model = std::make_shared<TinyModel>();
    model->models = instance;
    if (!files.para.empty()) {
        if (!tinyasr_set_para_file(model->models, files.para.c_str(), err,
                                   sizeof(err))) {
            setError(error, err[0] ? std::string("tinyasr tinypar: ") + err
                                   : std::string("tinyasr: failed to load "
                                                 "tinypar.tpar"));
            return nullptr;
        }
        model->paraEnabled = true;
    }
    const uint32_t threads =
        std::max(1u, std::min(4u, performanceCoreCount()));
    if (!files.lid.empty()) {
        std::vector<uint8_t> lidBytes;
        if (!readFileBytes(files.lid, lidBytes)) {
            setError(error, "tinyasr: cannot read " + files.lid);
            return nullptr;
        }
        model->lid = tinylid_load(lidBytes.data(), lidBytes.size());
        if (!model->lid) {
            setError(error, "tinyasr: invalid tinylid model: " + files.lid);
            return nullptr;
        }
        std::vector<uint8_t> vadBytes;
        if (readFileBytes(files.vad, vadBytes)) {
            tinylid_set_vad(model->lid, vadBytes.data(), vadBytes.size());
        }
#if defined(__APPLE__)
        tinylid_set_parallel_for(model->lid, appleParallelFor, nullptr,
                                 threads);
#else
        tinylid_set_threads(model->lid, threads);
#endif
    }
#if defined(__APPLE__)
    tinyasr_set_parallel_for(model->models, appleParallelFor, nullptr, threads);
#else
    tinyasr_set_threads(model->models, threads);
#endif
    auto& registry = models();
    {
        std::lock_guard<std::mutex> lock(registry.mutex);
        registry.models.emplace(model.get(), model);
    }
    return model.get();
}

void tinyasrUnloadPlugin(void* handle) {
    if (!handle) return;
    auto& registry = models();
    std::lock_guard<std::mutex> lock(registry.mutex);
    registry.models.erase(handle);
}

char* tinyasrOneShot(void* handle, const float* pcm16k, size_t count,
                     const char* language) {
    if (!handle || !pcm16k || count == 0) return nullptr;
    pinCurrentThreadToBigCores();
    auto model = lookupModel(handle);
    if (!model || !model->models) return nullptr;
    std::unique_lock<std::timed_mutex> lock(model->mutex,
                                            std::chrono::seconds(30));
    if (!lock.owns_lock()) return nullptr;
    std::string lang;
    if (wantsAutoDetect(*model, language)) {
        lang = detectLanguage(*model, pcm16k, count);
    } else {
        lang = pickLanguage(model->models, language);
    }
    if (lang.empty()) return nullptr;
    char err[512] = {};
    tinyasr_file* file = tinyasr_file_new(model->models, lang.c_str(), 0, err,
                                          sizeof(err));
    if (!file) return nullptr;
    tinyasr_file_push(file, pcm16k, count);
    tinyasr_file_finish(file);
    std::vector<TinyWord> words;
    while (const char* piece = tinyasr_file_next(file)) {
        std::vector<TinyWord> parsed;
        JsonParser parser(piece);
        if (parser.parseWords(parsed)) {
            words.insert(words.end(),
                         std::make_move_iterator(parsed.begin()),
                         std::make_move_iterator(parsed.end()));
        }
    }
    tinyasr_file_free(file);
    const std::string text = trim(joinWords(words));
    if (text.empty()) return nullptr;
    return dupText(text.c_str());
}

void tinyasrFreeText(char* text) { std::free(text); }

constexpr size_t kAutoDetectSamples = 16000 * 2;

bool createSessionLocked(TinyStream* stream, const std::string& language) {
    if (!stream || !stream->model || !stream->model->models ||
        language.empty()) {
        return false;
    }
    char err[512] = {};
    tinyasr_session* session = tinyasr_session_new(
        stream->model->models, language.c_str(), nullptr, 0, 0, err,
        sizeof(err));
    if (!session) {
        stream->streamError =
            err[0] ? err : "tinyasr: failed to start session";
        return false;
    }
    stream->session = session;
    return true;
}

bool ensureSessionLocked(TinyStream* stream) {
    if (!stream || !stream->model || !stream->model->models) return false;
    if (stream->session) return true;
    if (!stream->streamError.empty()) return false;
    if (!stream->autoDetect) {
        return createSessionLocked(
            stream, pickLanguage(stream->model->models,
                                 stream->requestedLanguage.c_str()));
    }
    std::string language = detectLanguage(
        *stream->model, stream->pendingAudio.data(),
        stream->pendingAudio.size());
    if (language.empty()) {
        language = pickLanguage(stream->model->models, nullptr);
    }
    if (!createSessionLocked(stream, language)) return false;
    if (!stream->pendingAudio.empty()) {
        const char* events = tinyasr_session_push(
            stream->session, stream->pendingAudio.data(),
            stream->pendingAudio.size());
        stream->pendingAudio.clear();
        consumeEvents(stream, events);
    }
    return true;
}

void* tinyasrStreamBegin(void* handle, int sampleRate, const char* language,
                         VaniSpeechStreamUpdateCallback onUpdate,
                         void* userData, char** error) {
    (void)sampleRate;
    pinCurrentThreadToBigCores();
    auto model = lookupModel(handle);
    if (!model || !model->models) {
        setError(error, "tinyasr: no loaded model");
        return nullptr;
    }
    if (!onUpdate) {
        setError(error, "tinyasr: missing stream callback");
        return nullptr;
    }
    auto* stream = new (std::nothrow) TinyStream();
    if (!stream) {
        setError(error, "tinyasr: out of memory");
        return nullptr;
    }
    stream->model = std::move(model);
    stream->onUpdate = onUpdate;
    stream->userData = userData;
    stream->requestedLanguage = language ? language : "";
    stream->autoDetect =
        wantsAutoDetect(*stream->model, stream->requestedLanguage.c_str());
    if (!stream->autoDetect) {
        std::unique_lock<std::timed_mutex> lock(stream->model->mutex,
                                                std::chrono::seconds(30));
        if (!lock.owns_lock()) {
            setError(error, "tinyasr: timed out waiting for model");
            delete stream;
            return nullptr;
        }
        if (!ensureSessionLocked(stream)) {
            setError(error, stream->streamError.empty()
                                ? "tinyasr: no language selected"
                                : stream->streamError);
            delete stream;
            return nullptr;
        }
    }
    return stream;
}

void tinyasrStreamFeed(void* streamHandle, const float* pcm16k, size_t count) {
    pinCurrentThreadToBigCores();
    auto* stream = static_cast<TinyStream*>(streamHandle);
    if (!stream || !pcm16k || count == 0) return;
    std::unique_lock<std::timed_mutex> lock(stream->model->mutex,
                                            std::chrono::seconds(30));
    if (!lock.owns_lock() || !stream->streamError.empty()) return;
    if (!stream->session) {
        if (!stream->autoDetect) return;
        stream->pendingAudio.insert(stream->pendingAudio.end(), pcm16k,
                                    pcm16k + count);
        if (stream->pendingAudio.size() < kAutoDetectSamples) return;
        ensureSessionLocked(stream);
        return;
    }
    consumeEvents(stream, tinyasr_session_push(stream->session, pcm16k, count));
}

void tinyasrStreamFinish(void* streamHandle) {
    pinCurrentThreadToBigCores();
    auto* stream = static_cast<TinyStream*>(streamHandle);
    if (!stream) return;
    std::unique_lock<std::timed_mutex> lock(stream->model->mutex,
                                            std::chrono::seconds(30));
    if (!lock.owns_lock()) return;
    if (!ensureSessionLocked(stream)) return;
    consumeEvents(stream, tinyasr_session_finish(stream->session));
    flushFinalEvents(stream);
}

void tinyasrStreamFree(void* streamHandle) {
    auto* stream = static_cast<TinyStream*>(streamHandle);
    if (!stream) return;
    if (stream->model) {
        std::unique_lock<std::timed_mutex> lock(stream->model->mutex,
                                                std::chrono::seconds(2));
        if (lock.owns_lock() && stream->session) {
            tinyasr_session_free(stream->session);
            stream->session = nullptr;
        }
    } else if (stream->session) {
        tinyasr_session_free(stream->session);
        stream->session = nullptr;
    }
    delete stream;
}

const VaniSpeechEngine kTinyAsrEngine = {
    VANI_SPEECH_ENGINE_ABI,
    "tinyasr",
    ".tzf",
    tinyasrLoadPlugin,
    tinyasrUnloadPlugin,
    tinyasrOneShot,
    tinyasrFreeText,
    tinyasrStreamBegin,
    tinyasrStreamFeed,
    tinyasrStreamFinish,
    tinyasrStreamFree,
};

} // namespace

extern "C" VANI_ENGINE_EXPORT const VaniSpeechEngine* vani_tinyasr_engine(
    void) {
    return &kTinyAsrEngine;
}
