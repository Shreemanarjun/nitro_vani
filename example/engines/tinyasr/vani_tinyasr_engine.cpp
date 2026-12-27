// VaniSpeech engine plug-in backed by TinyASR (GPL-3.0-or-later).
//
// Model path: a .tzf file with silero_vad.onnx beside it, or a directory
// containing both. TinyASR recognizes one language per session: pass the
// model's language code (for example "en"); "auto"/empty picks its first.

#include "vani_speech_engine.h"

#include "tinyasr.h"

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
    std::timed_mutex mutex;

    ~TinyModel() {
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

std::string pickLanguage(const tinyasr_models* model, const char* language) {
    const std::string requested = trim(language ? language : "");
    const uint32_t count = tinyasr_lang_count(model);
    if (requested.empty() || sameLangCode(requested, "auto")) {
        if (count > 0) {
            const char* code = tinyasr_lang(model, 0);
            if (code) return code;
        }
        return requested;
    }
    for (uint32_t i = 0; i < count; ++i) {
        const char* code = tinyasr_lang(model, i);
        if (code && sameLangCode(requested, code)) return code;
    }
    const size_t sep = requested.find_first_of("-_");
    if (sep != std::string::npos) {
        const std::string base = requested.substr(0, sep);
        for (uint32_t i = 0; i < count; ++i) {
            const char* code = tinyasr_lang(model, i);
            if (!code) continue;
            const std::string codeStr(code);
            const size_t codeSep = codeStr.find_first_of("-_");
            const std::string codeBase =
                codeSep == std::string::npos ? codeStr
                                             : codeStr.substr(0, codeSep);
            if (sameLangCode(base, codeBase)) return codeStr;
        }
    }
    return requested;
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

struct TinyStream {
    std::shared_ptr<TinyModel> model;
    tinyasr_session* session = nullptr;
    VaniSpeechStreamUpdateCallback onUpdate = nullptr;
    void* userData = nullptr;
    std::string lastPartial;
    int64_t lastStartMs = 0;
    int64_t lastEndMs = 0;
    bool emittedFinal = false;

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
        stream->emittedFinal = true;
        stream->onUpdate(stream->userData, text.c_str(), startMs, endMs, 1.0,
                         1);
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

struct ModelFiles {
    std::string asr;
    std::string vad;
};

std::string lowerPathExt(const std::filesystem::path& path) {
    return lowerAscii(path.extension().string());
}

std::string lowerPathStemExt(const std::filesystem::path& path) {
    return lowerAscii(path.stem().extension().string());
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
    const unsigned hw = std::thread::hardware_concurrency();
    const uint32_t threads = std::max(1u, std::min(4u, hw ? hw : 1u));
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
    auto model = lookupModel(handle);
    if (!model || !model->models) return nullptr;
    std::unique_lock<std::timed_mutex> lock(model->mutex,
                                            std::chrono::seconds(30));
    if (!lock.owns_lock()) return nullptr;
    const std::string lang = pickLanguage(model->models, language);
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

void* tinyasrStreamBegin(void* handle, int sampleRate, const char* language,
                         VaniSpeechStreamUpdateCallback onUpdate,
                         void* userData, char** error) {
    (void)sampleRate;
    auto model = lookupModel(handle);
    if (!model || !model->models) {
        setError(error, "tinyasr: no loaded model");
        return nullptr;
    }
    if (!onUpdate) {
        setError(error, "tinyasr: missing stream callback");
        return nullptr;
    }
    const std::string lang = pickLanguage(model->models, language);
    if (lang.empty()) {
        setError(error, "tinyasr: no language selected");
        return nullptr;
    }
    char err[512] = {};
    tinyasr_session* session = nullptr;
    {
        std::unique_lock<std::timed_mutex> lock(model->mutex,
                                                std::chrono::seconds(30));
        if (!lock.owns_lock()) {
            setError(error, "tinyasr: timed out waiting for model");
            return nullptr;
        }
        session = tinyasr_session_new(model->models, lang.c_str(), nullptr, 0,
                                     0, err, sizeof(err));
    }
    if (!session) {
        setError(error, err[0] ? std::string("tinyasr: ") + err
                               : std::string("tinyasr: failed to start session"));
        return nullptr;
    }
    auto* stream = new (std::nothrow) TinyStream();
    if (!stream) {
        tinyasr_session_free(session);
        setError(error, "tinyasr: out of memory");
        return nullptr;
    }
    stream->model = std::move(model);
    stream->session = session;
    stream->onUpdate = onUpdate;
    stream->userData = userData;
    return stream;
}

void tinyasrStreamFeed(void* streamHandle, const float* pcm16k, size_t count) {
    auto* stream = static_cast<TinyStream*>(streamHandle);
    if (!stream || !stream->session || !pcm16k || count == 0) return;
    std::unique_lock<std::timed_mutex> lock(stream->model->mutex,
                                            std::chrono::seconds(30));
    if (!lock.owns_lock()) return;
    consumeEvents(stream, tinyasr_session_push(stream->session, pcm16k, count));
}

void tinyasrStreamFinish(void* streamHandle) {
    auto* stream = static_cast<TinyStream*>(streamHandle);
    if (!stream || !stream->session) return;
    std::unique_lock<std::timed_mutex> lock(stream->model->mutex,
                                            std::chrono::seconds(30));
    if (!lock.owns_lock()) return;
    consumeEvents(stream, tinyasr_session_finish(stream->session));
    if (!stream->emittedFinal && !stream->lastPartial.empty()) {
        stream->onUpdate(stream->userData, stream->lastPartial.c_str(),
                         stream->lastStartMs, stream->lastEndMs, 1.0, 1);
        stream->emittedFinal = true;
    }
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
