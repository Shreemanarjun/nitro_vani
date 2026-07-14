// VaniProcessor — shared C++ implementation for ALL platforms.
//
// Pure PCM/WAV math: streaming WAV writer (handle-based), WAV reader,
// level metering, linear resampling. No device or OS dependencies, so this
// single translation unit compiles unchanged on Android/iOS/macOS/Windows/Linux.

#include "vani_processor.native.g.h"

#include "dart_api_dl.h"

#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

#if defined(_WIN32)
#include <io.h>
#else
#include <unistd.h>
#endif

namespace {

// ── WAV container helpers ────────────────────────────────────────────────────

constexpr size_t kWavHeaderSize = 44;

void writeU32LE(uint8_t* p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)((v >> 8) & 0xFF);
    p[2] = (uint8_t)((v >> 16) & 0xFF);
    p[3] = (uint8_t)((v >> 24) & 0xFF);
}

void writeU16LE(uint8_t* p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)((v >> 8) & 0xFF);
}

uint32_t readU32LE(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

uint16_t readU16LE(const uint8_t* p) {
    return (uint16_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8));
}

// Builds a canonical 44-byte PCM WAV header.
void buildWavHeader(uint8_t out[kWavHeaderSize], uint32_t sampleRate,
                    uint16_t channels, uint16_t bitsPerSample,
                    uint32_t dataBytes) {
    const uint16_t blockAlign = (uint16_t)(channels * (bitsPerSample / 8));
    const uint32_t byteRate = sampleRate * blockAlign;
    std::memcpy(out, "RIFF", 4);
    writeU32LE(out + 4, 36 + dataBytes);
    std::memcpy(out + 8, "WAVE", 4);
    std::memcpy(out + 12, "fmt ", 4);
    writeU32LE(out + 16, 16);          // fmt chunk size
    writeU16LE(out + 20, 1);           // PCM
    writeU16LE(out + 22, channels);
    writeU32LE(out + 24, sampleRate);
    writeU32LE(out + 28, byteRate);
    writeU16LE(out + 32, blockAlign);
    writeU16LE(out + 34, bitsPerSample);
    std::memcpy(out + 36, "data", 4);
    writeU32LE(out + 40, dataBytes);
}

struct ParsedWav {
    uint16_t audioFormat = 0;
    uint16_t channels = 0;
    uint32_t sampleRate = 0;
    uint16_t bitsPerSample = 0;
    long dataOffset = 0;
    uint32_t dataBytes = 0;
};

// Chunk-scanning WAV header parser (tolerates LIST/INFO chunks etc.).
// Throws std::runtime_error on malformed input; leaves fp positioned anywhere.
ParsedWav parseWavHeader(FILE* fp, const std::string& path) {
    uint8_t riff[12];
    if (std::fread(riff, 1, 12, fp) != 12 || std::memcmp(riff, "RIFF", 4) != 0 ||
        std::memcmp(riff + 8, "WAVE", 4) != 0) {
        throw std::runtime_error("Not a WAV file: " + path);
    }
    ParsedWav wav;
    bool haveFmt = false, haveData = false;
    while (!(haveFmt && haveData)) {
        uint8_t chunkHead[8];
        if (std::fread(chunkHead, 1, 8, fp) != 8) break;
        const uint32_t chunkSize = readU32LE(chunkHead + 4);
        if (std::memcmp(chunkHead, "fmt ", 4) == 0) {
            uint8_t fmt[16];
            if (chunkSize < 16 || std::fread(fmt, 1, 16, fp) != 16) {
                throw std::runtime_error("Malformed fmt chunk: " + path);
            }
            wav.audioFormat = readU16LE(fmt);
            wav.channels = readU16LE(fmt + 2);
            wav.sampleRate = readU32LE(fmt + 4);
            wav.bitsPerSample = readU16LE(fmt + 14);
            if (chunkSize > 16 &&
                std::fseek(fp, (long)(chunkSize - 16 + (chunkSize & 1)), SEEK_CUR) != 0) {
                throw std::runtime_error("Malformed fmt chunk: " + path);
            }
            haveFmt = true;
        } else if (std::memcmp(chunkHead, "data", 4) == 0) {
            wav.dataOffset = std::ftell(fp);
            wav.dataBytes = chunkSize;
            haveData = true;
            if (std::fseek(fp, (long)(chunkSize + (chunkSize & 1)), SEEK_CUR) != 0) {
                break; // truncated data chunk is tolerated; size is header-declared
            }
        } else {
            if (std::fseek(fp, (long)(chunkSize + (chunkSize & 1)), SEEK_CUR) != 0) break;
        }
    }
    if (!haveFmt || !haveData) {
        throw std::runtime_error("Missing fmt/data chunk in WAV: " + path);
    }
    if (wav.channels == 0 || wav.sampleRate == 0 || wav.bitsPerSample == 0) {
        throw std::runtime_error("Invalid WAV format fields: " + path);
    }
    return wav;
}

struct FileCloser {
    void operator()(FILE* fp) const { if (fp) std::fclose(fp); }
};
using FilePtr = std::unique_ptr<FILE, FileCloser>;

FilePtr openFile(const std::string& path, const char* mode) {
    FILE* fp = std::fopen(path.c_str(), mode);
    if (!fp) {
        throw std::runtime_error("Cannot open '" + path + "': " + std::strerror(errno));
    }
    return FilePtr(fp);
}

// ── DSP helpers ──────────────────────────────────────────────────────────────

// In-place iterative radix-2 complex FFT (re/im interleaved pairs).
// n must be a power of two. Plenty fast for visualization-sized inputs.
void fftRadix2(double* re, double* im, size_t n) {
    // Bit-reversal permutation.
    for (size_t i = 1, j = 0; i < n; i++) {
        size_t bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            std::swap(re[i], re[j]);
            std::swap(im[i], im[j]);
        }
    }
    for (size_t len = 2; len <= n; len <<= 1) {
        const double angle = -2.0 * 3.14159265358979323846 / (double)len;
        const double wRe = std::cos(angle), wIm = std::sin(angle);
        for (size_t i = 0; i < n; i += len) {
            double curRe = 1.0, curIm = 0.0;
            for (size_t k = 0; k < len / 2; k++) {
                const size_t a = i + k, b = i + k + len / 2;
                const double tRe = re[b] * curRe - im[b] * curIm;
                const double tIm = re[b] * curIm + im[b] * curRe;
                re[b] = re[a] - tRe;
                im[b] = im[a] - tIm;
                re[a] += tRe;
                im[a] += tIm;
                const double nextRe = curRe * wRe - curIm * wIm;
                curIm = curRe * wIm + curIm * wRe;
                curRe = nextRe;
            }
        }
    }
}

// ── Streaming WAV writer state ───────────────────────────────────────────────

struct WavWriter {
    FILE* fp = nullptr;
    std::string path;
    uint32_t sampleRate = 0;
    uint16_t channels = 0;
    uint64_t dataBytes = 0;

    ~WavWriter() { if (fp) std::fclose(fp); }
};

std::mutex g_writersMutex;
std::unordered_map<int64_t, std::unique_ptr<WavWriter>> g_writers;
std::atomic<int64_t> g_nextHandle{1};

std::unique_ptr<WavWriter> takeWriter(int64_t handle) {
    std::lock_guard<std::mutex> lock(g_writersMutex);
    auto it = g_writers.find(handle);
    if (it == g_writers.end()) {
        throw std::runtime_error("Invalid or already-closed WAV writer handle: " +
                                 std::to_string(handle));
    }
    auto writer = std::move(it->second);
    g_writers.erase(it);
    return writer;
}

// ── Native-async helpers ─────────────────────────────────────────────────────

void postInt64(int64_t dartPort, int64_t value) {
    Dart_CObject obj;
    obj.type = Dart_CObject_kInt64;
    obj.value.as_int64 = value;
    Dart_PostCObject_DL(dartPort, &obj);
}

void postNull(int64_t dartPort) {
    Dart_CObject obj;
    obj.type = Dart_CObject_kNull;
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

// ── Implementation ───────────────────────────────────────────────────────────

class VaniProcessorImpl final : public HybridVaniProcessor {
public:
    int64_t wavWriterOpen(const std::string& path, int64_t sampleRate,
                          int64_t channels) override {
        if (sampleRate <= 0 || sampleRate > 768000) {
            throw std::runtime_error("Invalid sample rate: " + std::to_string(sampleRate));
        }
        if (channels <= 0 || channels > 8) {
            throw std::runtime_error("Invalid channel count: " + std::to_string(channels));
        }
        auto file = openFile(path, "wb");
        uint8_t header[kWavHeaderSize];
        buildWavHeader(header, (uint32_t)sampleRate, (uint16_t)channels, 16, 0);
        if (std::fwrite(header, 1, kWavHeaderSize, file.get()) != kWavHeaderSize) {
            throw std::runtime_error("Failed to write WAV header to '" + path + "'");
        }
        auto writer = std::make_unique<WavWriter>();
        writer->fp = file.release();
        writer->path = path;
        writer->sampleRate = (uint32_t)sampleRate;
        writer->channels = (uint16_t)channels;
        const int64_t handle = g_nextHandle.fetch_add(1);
        std::lock_guard<std::mutex> lock(g_writersMutex);
        g_writers.emplace(handle, std::move(writer));
        return handle;
    }

    void wavWriterAppend(int64_t handle, const uint8_t* pcm, size_t pcm_length) override {
        if (pcm_length == 0) return;
        if (!pcm) throw std::runtime_error("Null PCM buffer");
        std::lock_guard<std::mutex> lock(g_writersMutex);
        auto it = g_writers.find(handle);
        if (it == g_writers.end()) {
            throw std::runtime_error("Invalid or already-closed WAV writer handle: " +
                                     std::to_string(handle));
        }
        WavWriter& writer = *it->second;
        if (std::fwrite(pcm, 1, pcm_length, writer.fp) != pcm_length) {
            throw std::runtime_error("Failed to append PCM to '" + writer.path + "'");
        }
        writer.dataBytes += pcm_length;
    }

    void wavWriterFinalize(int64_t handle, NitroError* _nitro_err,
                           int64_t dartPort) override {
        // takeWriter throws synchronously for a bad handle — the generated
        // bridge converts that into _nitro_err + a null post.
        auto writerPtr = takeWriter(handle);
        // The NitroError slot stays alive until Dart receives the port message,
        // so the worker thread may safely fill it before posting.
        std::thread([writer = std::move(writerPtr), _nitro_err, dartPort]() mutable {
            const uint64_t dataBytes = writer->dataBytes;
            const uint32_t clamped =
                dataBytes > UINT32_MAX ? UINT32_MAX : (uint32_t)dataBytes;
            uint8_t header[kWavHeaderSize];
            buildWavHeader(header, writer->sampleRate, writer->channels, 16, clamped);
            bool ok = std::fflush(writer->fp) == 0 &&
                      std::fseek(writer->fp, 0, SEEK_SET) == 0 &&
                      std::fwrite(header, 1, kWavHeaderSize, writer->fp) == kWavHeaderSize &&
                      std::fflush(writer->fp) == 0;
            if (ok) {
#if defined(_WIN32)
                _commit(_fileno(writer->fp));
#else
                fsync(fileno(writer->fp));
#endif
            }
            const std::string path = writer->path;
            std::fclose(writer->fp);
            writer->fp = nullptr;
            if (!ok) {
                fillError(_nitro_err, "IOError",
                          "Failed to finalize WAV file '" + path + "'");
                postNull(dartPort);
                return;
            }
            postInt64(dartPort, (int64_t)dataBytes);
        }).detach();
    }

    void wavWriterAbort(int64_t handle) override {
        auto writer = takeWriter(handle);
        std::fclose(writer->fp);
        writer->fp = nullptr;
        std::remove(writer->path.c_str());
    }

    NitroCppBuffer wavInfo(const std::string& path) override {
        auto file = openFile(path, "rb");
        const ParsedWav wav = parseWavHeader(file.get(), path);
        const uint64_t byteRate =
            (uint64_t)wav.sampleRate * wav.channels * (wav.bitsPerSample / 8);
        ::WavInfo info;
        info.sampleRate = wav.sampleRate;
        info.channels = wav.channels;
        info.bitsPerSample = wav.bitsPerSample;
        info.dataBytes = wav.dataBytes;
        info.durationMs =
            byteRate == 0 ? 0 : (int64_t)((uint64_t)wav.dataBytes * 1000 / byteRate);
        return info.toNativeBuffer();
    }

    NitroCppBuffer wavReadPcm(const std::string& path) override {
        auto file = openFile(path, "rb");
        const ParsedWav wav = parseWavHeader(file.get(), path);
        if (wav.audioFormat != 1 || wav.bitsPerSample != 16) {
            throw std::runtime_error("Only 16-bit PCM WAV is supported: " + path);
        }
        if (std::fseek(file.get(), wav.dataOffset, SEEK_SET) != 0) {
            throw std::runtime_error("Seek failed in '" + path + "'");
        }
        // @zeroCopy return: malloc'd buffer, ownership transfers to the bridge.
        uint8_t* data = (uint8_t*)std::malloc(wav.dataBytes ? wav.dataBytes : 1);
        if (!data) throw std::runtime_error("Out of memory reading '" + path + "'");
        const size_t got = std::fread(data, 1, wav.dataBytes, file.get());
        if (got != wav.dataBytes) {
            std::free(data);
            throw std::runtime_error("Truncated WAV data in '" + path + "'");
        }
        return {data, wav.dataBytes};
    }

    NitroCppBuffer computeLevels(const uint8_t* pcm, size_t pcm_length) override {
        const size_t sampleCount = pcm_length / 2;
        double sumSquares = 0.0;
        double peak = 0.0;
        for (size_t i = 0; i < sampleCount; i++) {
            int16_t s;
            std::memcpy(&s, pcm + i * 2, 2);
            const double v = (double)s / 32768.0;
            sumSquares += v * v;
            const double a = std::fabs(v);
            if (a > peak) peak = a;
        }
        ::LevelInfo levels;
        levels.rms = sampleCount == 0 ? 0.0 : std::sqrt(sumSquares / (double)sampleCount);
        levels.peak = peak;
        return levels.toNativeBuffer();
    }

    NitroCppBuffer computeSpectrum(const uint8_t* pcm, size_t pcm_length,
                                   int64_t fftSize) override {
        if (fftSize < 64 || fftSize > 8192 || (fftSize & (fftSize - 1)) != 0) {
            throw std::runtime_error("fftSize must be a power of two in 64..8192, got " +
                                     std::to_string(fftSize));
        }
        const size_t n = (size_t)fftSize;
        const size_t sampleCount = pcm_length / 2;

        std::vector<double> re(n, 0.0), im(n, 0.0);
        // Use the most recent n samples, Hann-windowed (coherent gain 0.5).
        const size_t available = sampleCount < n ? sampleCount : n;
        const size_t start = sampleCount - available;
        for (size_t i = 0; i < available; i++) {
            int16_t s;
            std::memcpy(&s, pcm + (start + i) * 2, 2);
            const double w =
                0.5 * (1.0 - std::cos(2.0 * 3.14159265358979323846 * (double)i /
                                      (double)(n - 1)));
            re[i] = ((double)s / 32768.0) * w;
        }
        fftRadix2(re.data(), im.data(), n);

        const size_t bins = n / 2;
        float* out = (float*)std::malloc(bins * sizeof(float));
        if (!out) throw std::runtime_error("Out of memory in computeSpectrum");
        // Normalize so a full-scale sine reads ~1.0: 2/(N * hannGain).
        const double scale = 2.0 / ((double)n * 0.5);
        for (size_t k = 0; k < bins; k++) {
            const double mag = std::sqrt(re[k] * re[k] + im[k] * im[k]) * scale;
            out[k] = (float)(mag > 1.0 ? 1.0 : mag);
        }
        return {(const uint8_t*)out, bins * sizeof(float)};
    }

    NitroCppBuffer detectSpeech(const uint8_t* pcm, size_t pcm_length,
                                int64_t sampleRate, int64_t windowMs,
                                double thresholdDb) override {
        if (sampleRate <= 0 || windowMs <= 0) {
            throw std::runtime_error("Invalid sampleRate/windowMs for detectSpeech");
        }
        const size_t sampleCount = pcm_length / 2;
        const size_t windowSamples =
            (size_t)((int64_t)sampleRate * windowMs / 1000);
        if (windowSamples == 0) {
            throw std::runtime_error("windowMs too small for sample rate");
        }
        const size_t windows = (sampleCount + windowSamples - 1) / windowSamples;

        uint8_t* flags = (uint8_t*)std::malloc(windows ? windows : 1);
        if (!flags) throw std::runtime_error("Out of memory in detectSpeech");
        for (size_t w = 0; w < windows; w++) {
            const size_t begin = w * windowSamples;
            const size_t end =
                begin + windowSamples < sampleCount ? begin + windowSamples : sampleCount;
            double sumSquares = 0.0;
            for (size_t i = begin; i < end; i++) {
                int16_t s;
                std::memcpy(&s, pcm + i * 2, 2);
                const double v = (double)s / 32768.0;
                sumSquares += v * v;
            }
            const size_t count = end - begin;
            const double rms = count ? std::sqrt(sumSquares / (double)count) : 0.0;
            const double db = rms <= 1e-9 ? -180.0 : 20.0 * std::log10(rms);
            flags[w] = db > thresholdDb ? 1 : 0;
        }
        // One-window hangover: bridge single-window silence gaps inside speech.
        for (size_t w = 1; w + 1 < windows; w++) {
            if (!flags[w] && flags[w - 1] && flags[w + 1]) flags[w] = 1;
        }
        return {flags, windows};
    }

    NitroCppBuffer resamplePcm16(const uint8_t* pcm, size_t pcm_length,
                                 int64_t fromRate, int64_t toRate) override {
        if (fromRate <= 0 || toRate <= 0) {
            throw std::runtime_error("Invalid resample rates: " +
                                     std::to_string(fromRate) + " -> " +
                                     std::to_string(toRate));
        }
        const size_t inCount = pcm_length / 2;
        if (fromRate == toRate || inCount == 0) {
            const size_t bytes = inCount * 2;
            uint8_t* out = (uint8_t*)std::malloc(bytes ? bytes : 1);
            if (!out) throw std::runtime_error("Out of memory in resamplePcm16");
            if (bytes) std::memcpy(out, pcm, bytes);
            return {out, bytes};
        }
        const size_t outCount =
            (size_t)((uint64_t)inCount * (uint64_t)toRate / (uint64_t)fromRate);
        const size_t outBytes = outCount * 2;
        uint8_t* out = (uint8_t*)std::malloc(outBytes ? outBytes : 1);
        if (!out) throw std::runtime_error("Out of memory in resamplePcm16");
        const double step = (double)fromRate / (double)toRate;
        for (size_t i = 0; i < outCount; i++) {
            const double srcPos = (double)i * step;
            const size_t i0 = (size_t)srcPos;
            const size_t i1 = i0 + 1 < inCount ? i0 + 1 : inCount - 1;
            const double frac = srcPos - (double)i0;
            int16_t s0, s1;
            std::memcpy(&s0, pcm + i0 * 2, 2);
            std::memcpy(&s1, pcm + i1 * 2, 2);
            const double v = (double)s0 + ((double)s1 - (double)s0) * frac;
            const int16_t sample =
                (int16_t)(v < -32768.0 ? -32768.0 : (v > 32767.0 ? 32767.0 : v));
            std::memcpy(out + i * 2, &sample, 2);
        }
        return {out, outBytes};
    }
};

VaniProcessorImpl g_processorImpl;

} // namespace

// ── Registration (all platforms — runs when the shared library loads) ────────

#if defined(_MSC_VER)
static int _vani_processor_autoregister =
    (vani_processor_register_impl(&g_processorImpl), 0);
#else
__attribute__((constructor)) static void _vani_processor_autoregister() {
    vani_processor_register_impl(&g_processorImpl);
}
#endif
