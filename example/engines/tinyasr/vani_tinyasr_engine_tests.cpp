// Focused tests for the TinyASR plug-in. The E2E block runs when
// TINYASR_TEST_MODEL_DIR and TINYASR_TEST_SPEECH are set; the rest is
// always-on and needs no model.

#include "vani_tinyasr_engine.cpp"

#include <fstream>

namespace {

int gFailures = 0;

void check(bool ok, const std::string& message) {
    if (ok) return;
    std::fprintf(stderr, "FAIL: %s\n", message.c_str());
    ++gFailures;
}

void writeBytes(const std::filesystem::path& path, const std::string& bytes) {
    std::ofstream out(path, std::ios::binary);
    out.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
}

struct TempDir {
    std::filesystem::path path;

    TempDir() {
        const auto stamp =
            std::chrono::steady_clock::now().time_since_epoch().count();
        path = std::filesystem::temp_directory_path() /
               ("vani_tinyasr_test_" + std::to_string(stamp));
        std::filesystem::create_directories(path);
    }

    ~TempDir() {
        std::error_code ec;
        std::filesystem::remove_all(path, ec);
    }
};

void testJsonParser() {
    const char* json =
        "[{\"type\":\"commit\",\"words\":[{\"text\":\"hi\",\"start\":0.00,"
        "\"end\":1.24,\"join\":true},{\"text\":\"there\",\"start\":1.3,"
        "\"end\":2.0}]},{\"type\":\"partial\",\"open\":[{\"text\":\"a\\\"b\","
        "\"start\":0.1,\"end\":0.2}],\"tail\":[{\"text\":\"\\u00e9\","
        "\"start\":0.3,\"end\":0.4}]},{\"type\":\"eou\",\"at\":1.5,"
        "\"p\":0.93},{\"type\":\"replace\",\"words\":[{\"text\":\"x\","
        "\"start\":0,\"end\":1}]}]";
    std::vector<TinyEvent> events;
    JsonParser parser(json);
    check(parser.parseEvents(events), "JSON events parse");
    check(events.size() == 4, "JSON event count");
    if (events.size() == 4) {
        check(events[0].type == "commit", "commit type");
        check(events[0].words.size() == 2, "commit words");
        check(events[0].words[0].text == "hi" && events[0].words[0].join,
              "commit word text/join");
        check(events[0].words[0].start == 0.0 &&
                  events[0].words[0].end == 1.24,
              "commit word times");
        check(events[1].type == "partial", "partial type");
        check(events[1].open.size() == 1 && events[1].open[0].text == "a\"b",
              "partial open escape");
        check(events[1].tail.size() == 1 && events[1].tail[0].text == "\xC3\xA9",
              "partial tail unicode escape");
        check(events[2].type == "eou", "eou type");
        check(events[3].type == "replace" && events[3].words.size() == 1,
              "replace type/words");
    }

    std::vector<TinyWord> words;
    JsonParser wordParser(
        "[{\"text\":\"hello\",\"start\":0.5,\"end\":0.9},"
        "{\"text\":\"world\",\"start\":1.0,\"end\":1.4,\"join\":true}]");
    check(wordParser.parseWords(words), "JSON word array parse");
    check(words.size() == 2 && words[0].text == "hello" &&
              !words[0].join && words[1].join,
          "word fields");

    std::vector<TinyEvent> bad;
    JsonParser badParser("[{\"type\":\"commit\",\"words\":[");
    check(!badParser.parseEvents(bad), "malformed JSON rejected");
}

void testLanguageSelection() {
    const std::string codes[] = {"en", "es", "it", "pt"};
    std::vector<std::string> languages(codes, codes + 4);
    check(pickLanguageFromCodes(languages, "auto") == "en",
          "auto picks first language");
    check(pickLanguageFromCodes(languages, "") == "en",
          "empty picks first language");
    check(pickLanguageFromCodes(languages, "ES") == "es",
          "case-insensitive language");
    check(pickLanguageFromCodes(languages, "en-US") == "en",
          "region tag falls back to base");
    check(pickLanguageFromCodes(languages, "fr") == "fr",
          "unknown passes through for TinyASR error");
    std::vector<std::string> variants = {"uz-Latn", "uz-Cyrl"};
    check(pickLanguageFromCodes(variants, "uz") == "uz-Latn",
          "plain language uses first variant");
    check(pickLanguageFromCodes(variants, "uz-cyrl") == "uz-Cyrl",
          "variant exact match");
}

void testModelPaths() {
    TempDir tmp;
    ModelFiles files;
    std::string error;

    check(!resolveModelFiles("", files, error) &&
              error.find("empty") != std::string::npos,
          "empty model path rejected");

    const auto gzFile = tmp.path / "model.tzf.gz";
    writeBytes(gzFile, "x");
    check(!resolveModelFiles(gzFile.string().c_str(), files, error) &&
              error.find("uncompressed") != std::string::npos,
          "direct gz model rejected");

    const auto gzDir = tmp.path / "gzdir";
    std::filesystem::create_directories(gzDir);
    writeBytes(gzDir / "only.tzf.gz", "x");
    check(!resolveModelFiles(gzDir.string().c_str(), files, error) &&
              error.find("compressed") != std::string::npos,
          "gz-only directory rejected");

    const auto dir = tmp.path / "model";
    std::filesystem::create_directories(dir);
    writeBytes(dir / "model.tzf", "model");
    writeBytes(dir / "silero_vad.onnx", "vad");
    writeBytes(dir / "tinylid.bin", "lid");
    writeBytes(dir / "tinypar.tpar", "para");
    writeBytes(dir / "a.tzf", "other");
    check(resolveModelFiles(dir.string().c_str(), files, error),
          "valid directory resolves: " + error);
    check(std::filesystem::path(files.asr).filename() == "model.tzf",
          "model.tzf preferred in directory");
    check(files.vad == (dir / "silero_vad.onnx").string(),
          "VAD beside directory model");
    check(files.lid == (dir / "tinylid.bin").string(), "optional tinylid found");
    check(files.para == (dir / "tinypar.tpar").string(),
          "optional tinypar found");

    const auto filePath = dir / "model.tzf";
    check(resolveModelFiles(filePath.string().c_str(), files, error),
          "valid file path resolves: " + error);
    check(files.asr == filePath.string(), "file path kept");
    check(files.vad == (dir / "silero_vad.onnx").string(),
          "VAD beside file model");

    const auto noVad = tmp.path / "novad";
    std::filesystem::create_directories(noVad);
    writeBytes(noVad / "model.tzf", "model");
    check(!resolveModelFiles(noVad.string().c_str(), files, error) &&
              error.find("silero_vad.onnx") != std::string::npos,
          "missing VAD rejected");

    writeBytes(noVad / "silero_vad.onnx.gz", "vadgz");
    check(!resolveModelFiles(noVad.string().c_str(), files, error) &&
              error.find("silero_vad.onnx.gz") != std::string::npos &&
              error.find("decompress") != std::string::npos,
          "gz VAD asks to decompress");

    writeBytes(noVad / "silero_vad.onnx", "vad");
    writeBytes(noVad / "tinypar.tpar.gz", "paragz");
    check(!resolveModelFiles(noVad.string().c_str(), files, error) &&
              error.find("tinypar.tpar.gz") != std::string::npos,
          "gz tinypar asks to decompress");
}

void testEventFlush() {
    auto model = std::make_shared<TinyModel>();
    model->paraEnabled = true;
    TinyStream stream;
    stream.model = model;
    struct Capture {
        std::vector<std::string> finals;
        std::vector<int64_t> ends;
        int partials = 0;
    } capture;
    stream.onUpdate = [](void* user, const char* text, int64_t, int64_t endMs,
                         double, int isFinal) {
        auto* c = static_cast<Capture*>(user);
        if (isFinal) {
            c->finals.emplace_back(text ? text : "");
            c->ends.push_back(endMs);
        } else {
            ++c->partials;
        }
    };
    stream.userData = &capture;

    TinyEvent commit;
    commit.type = "commit";
    commit.words = {{"one", 0, 1, false}, {"two", 1, 2, false}};
    emitEvent(&stream, commit);
    check(capture.finals.size() == 1 && capture.finals[0] == "one two",
          "tinypar still emits live commit finals");

    TinyEvent replace;
    replace.type = "replace";
    replace.words = {{"one", 0, 1, false},
                     {"\\n", 1, 1, true},
                     {"two", 1, 2, true}};
    replace.words[1].text = "\n";
    emitEvent(&stream, replace);
    check(capture.finals.size() == 1,
          "replace does not duplicate already-emitted live finals");

    TinyStream replaceOnly;
    replaceOnly.model = model;
    replaceOnly.onUpdate = stream.onUpdate;
    replaceOnly.userData = &capture;
    emitEvent(&replaceOnly, replace);
    check(capture.finals.size() == 2 &&
              capture.finals.back().find("one") != std::string::npos &&
              capture.finals.back().find("\n") != std::string::npos,
          "replace emits once when no live finals were emitted");

    TinyStream plain;
    plain.model = std::make_shared<TinyModel>();
    plain.onUpdate = stream.onUpdate;
    plain.userData = &capture;
    TinyEvent partial;
    partial.type = "partial";
    partial.open = {{"hel", 0, 1, false}};
    emitEvent(&plain, partial);
    TinyEvent finalCommit;
    finalCommit.type = "commit";
    finalCommit.words = {{"hello", 0, 2, false}};
    emitEvent(&plain, finalCommit);
    flushFinalEvents(&plain);
    check(capture.partials == 1, "partial emitted");
    check(capture.finals.size() == 3 && capture.finals.back() == "hello",
          "plain commit emits final");
}

bool readWav16kMono(const char* path, std::vector<float>& out) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return false;
    std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(in)),
                               std::istreambuf_iterator<char>());
    if (bytes.size() < 12 || std::memcmp(bytes.data(), "RIFF", 4) != 0 ||
        std::memcmp(bytes.data() + 8, "WAVE", 4) != 0) {
        return false;
    }
    size_t pos = 12;
    int channels = 0, bits = 0, format = 0;
    uint32_t rate = 0;
    const int16_t* samples = nullptr;
    size_t frames = 0;
    while (pos + 8 <= bytes.size()) {
        uint32_t size = 0;
        std::memcpy(&size, bytes.data() + pos + 4, 4);
        if (std::memcmp(bytes.data() + pos, "fmt ", 4) == 0 &&
            pos + 24 <= bytes.size()) {
            const uint8_t* fmt = bytes.data() + pos + 8;
            std::memcpy(&format, fmt, 2);
            std::memcpy(&channels, fmt + 2, 2);
            std::memcpy(&rate, fmt + 4, 4);
            std::memcpy(&bits, fmt + 14, 2);
        } else if (std::memcmp(bytes.data() + pos, "data", 4) == 0) {
            samples = reinterpret_cast<const int16_t*>(bytes.data() + pos + 8);
            frames = std::min<size_t>(size, bytes.size() - pos - 8) / 2;
            break;
        }
        pos += 8 + size + (size & 1);
    }
    if (!samples || format != 1 || channels != 1 || bits != 16 ||
        rate != 16000) {
        return false;
    }
    out.resize(frames);
    for (size_t i = 0; i < frames; ++i) out[i] = samples[i] / 32768.0f;
    return true;
}

struct E2ECapture {
    std::vector<std::string> finals;
    int partials = 0;
};

void captureUpdate(void* user, const char* text, int64_t, int64_t, double,
                   int isFinal) {
    auto* capture = static_cast<E2ECapture*>(user);
    if (isFinal) {
        capture->finals.emplace_back(text ? text : "");
    } else {
        ++capture->partials;
    }
}

void testE2E() {
    const char* modelDir = std::getenv("TINYASR_TEST_MODEL_DIR");
    const char* speechPath = std::getenv("TINYASR_TEST_SPEECH");
    if (!modelDir || !modelDir[0] || !speechPath || !speechPath[0]) return;

    std::vector<float> pcm;
    check(readWav16kMono(speechPath, pcm), "E2E speech WAV readable");
    if (pcm.empty()) return;

    const VaniSpeechEngine* engine = vani_tinyasr_engine();
    char* error = nullptr;
    void* model = engine->load(modelDir, &error);
    check(model != nullptr,
          std::string("E2E load: ") + (error ? error : "unknown"));
    if (error) std::free(error);
    if (!model) return;

    const std::filesystem::path modelPath(modelDir);
    const auto loaded = lookupModel(model);
    if (std::filesystem::exists(modelPath / "tinylid.bin")) {
        check(loaded && loaded->lid != nullptr,
              "E2E tinylid.bin loaded for auto language");
    }
    if (std::filesystem::exists(modelPath / "tinypar.tpar")) {
        check(loaded && loaded->paraEnabled,
              "E2E tinypar.tpar loaded for paragraph formatting");
    }

    char* text = engine->transcribe(model, pcm.data(), pcm.size(), "en");
    check(text && std::string(text).find("Hello") != std::string::npos,
          std::string("E2E one-shot: ") + (text ? text : "(null)"));
    if (text) engine->free_text(text);

    text = engine->transcribe(model, pcm.data(), pcm.size(), "auto");
    check(text && std::string(text).find("Hello") != std::string::npos,
          std::string("E2E auto one-shot: ") + (text ? text : "(null)"));
    if (text) engine->free_text(text);

    E2ECapture capture;
    error = nullptr;
    void* stream =
        engine->stream_begin(model, 16000, "auto", captureUpdate, &capture,
                             &error);
    check(stream != nullptr,
          std::string("E2E stream begin: ") + (error ? error : "unknown"));
    if (error) std::free(error);
    if (stream) {
        const size_t chunk = 3200;
        for (size_t i = 0; i < pcm.size(); i += chunk) {
            const size_t n = std::min(chunk, pcm.size() - i);
            engine->stream_feed(stream, pcm.data() + i, n);
        }
        engine->stream_finish(stream);
        engine->stream_free(stream);
        check(capture.partials > 0, "E2E stream emits partials");
        bool hasHello = false;
        for (const auto& finalText : capture.finals) {
            if (finalText.find("Hello") != std::string::npos) hasHello = true;
        }
        check(hasHello, "E2E stream emits final with Hello");
    }

    engine->unload(model);
}

} // namespace

int main() {
    testJsonParser();
    testLanguageSelection();
    testModelPaths();
    testEventFlush();
    testE2E();
    if (gFailures != 0) {
        std::fprintf(stderr, "%d TinyASR test(s) failed\n", gFailures);
        return 1;
    }
    std::printf("TinyASR plug-in tests passed\n");
    return 0;
}
