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
