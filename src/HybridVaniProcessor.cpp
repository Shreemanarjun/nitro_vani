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

// Decoder-only miniaudio (WAV/MP3/FLAC) for getAudioInfo()/transcodeToWav().
// The implementation is compiled once in third_party/miniaudio_decoder_impl.cpp.
#include "third_party/miniaudio_config.h"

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

// Lower-cased file extension (for AudioInfo.format), or "unknown".
std::string extFormat(const std::string& path) {
    const size_t dot = path.find_last_of('.');
    if (dot == std::string::npos || dot + 1 >= path.size()) return "unknown";
    std::string ext = path.substr(dot + 1);
    for (char& c : ext) {
        if (c >= 'A' && c <= 'Z') c = (char)(c + 32);
    }
    return ext;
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

// RIFF sizes are 32-bit: saturate rather than wrap for >4 GiB payloads.
uint32_t clampU32(uint64_t v) { return v > UINT32_MAX ? UINT32_MAX : (uint32_t)v; }

// ── Streaming WAV writer state ───────────────────────────────────────────────

// Each writer has its own mutex so slow disk I/O on one file never blocks the
// others; g_writersMutex only guards the handle map.
struct WavWriter {
    std::mutex mutex;
    FILE* fp = nullptr;
    std::string path;
    uint32_t sampleRate = 0;
    uint16_t channels = 0;
    uint64_t dataBytes = 0;

    ~WavWriter() { if (fp) std::fclose(fp); }
};

std::mutex g_writersMutex;
std::unordered_map<int64_t, std::shared_ptr<WavWriter>> g_writers;
std::atomic<int64_t> g_nextHandle{1};

std::shared_ptr<WavWriter> findWriter(int64_t handle, bool remove) {
    std::lock_guard<std::mutex> lock(g_writersMutex);
    auto it = g_writers.find(handle);
    if (it == g_writers.end()) {
        throw std::runtime_error("Invalid or already-closed WAV writer handle: " +
                                 std::to_string(handle));
    }
    auto writer = it->second;
    if (remove) g_writers.erase(it);
    return writer;
}

// Removes the writer and waits for any in-flight append/checkpoint on it.
std::shared_ptr<WavWriter> takeWriter(int64_t handle) {
    auto writer = findWriter(handle, true);
    std::lock_guard<std::mutex> lock(writer->mutex);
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
        auto writer = std::make_shared<WavWriter>();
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
        auto writerPtr = findWriter(handle, false);
        WavWriter& writer = *writerPtr;
        std::lock_guard<std::mutex> lock(writer.mutex);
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
            uint8_t header[kWavHeaderSize];
            buildWavHeader(header, writer->sampleRate, writer->channels, 16,
                           clampU32(dataBytes));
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

    int64_t wavWriterCheckpoint(int64_t handle) override {
        auto writerPtr = findWriter(handle, false);
        WavWriter& writer = *writerPtr;
        std::lock_guard<std::mutex> lock(writer.mutex);
        const uint64_t dataBytes = writer.dataBytes;
        uint8_t header[kWavHeaderSize];
        buildWavHeader(header, writer.sampleRate, writer.channels, 16,
                       clampU32(dataBytes));
        // Patch the header in place, then return to the append position so the
        // file stays valid+playable after a crash without disturbing writes.
        const long resume = std::ftell(writer.fp);
        if (std::fflush(writer.fp) != 0 ||
            std::fseek(writer.fp, 0, SEEK_SET) != 0 ||
            std::fwrite(header, 1, kWavHeaderSize, writer.fp) != kWavHeaderSize ||
            std::fflush(writer.fp) != 0 ||
            std::fseek(writer.fp, resume, SEEK_SET) != 0) {
            throw std::runtime_error("wavWriterCheckpoint: header patch failed");
        }
#if defined(_WIN32)
        _commit(_fileno(writer.fp));
#else
        fsync(fileno(writer.fp));
#endif
        return (int64_t)dataBytes;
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

    // ── Any-format decode (WAV / MP3 / FLAC via miniaudio) ──

    NitroCppBuffer getAudioInfo(const std::string& path) override {
        ma_decoder decoder;
        // format s16, channels/rate 0 → report the file's NATIVE layout.
        ma_decoder_config config = ma_decoder_config_init(ma_format_s16, 0, 0);
        if (ma_decoder_init_file(path.c_str(), &config, &decoder) != MA_SUCCESS) {
            throw std::runtime_error("Cannot decode audio file: " + path);
        }
        ma_uint64 totalFrames = 0;
        ma_decoder_get_length_in_pcm_frames(&decoder, &totalFrames);
        const ma_uint32 sr = decoder.outputSampleRate;
        const ma_uint32 ch = decoder.outputChannels;
        ma_decoder_uninit(&decoder);

        AudioInfo info;
        info.sampleRate = (int64_t)sr;
        info.channels = (int64_t)ch;
        info.totalFrames = (int64_t)totalFrames;
        info.durationMs = sr == 0 ? 0 : (int64_t)(totalFrames * 1000 / sr);
        info.format = extFormat(path);
        return info.toNativeBuffer();
    }

    void transcodeToWav(const std::string& inPath, const std::string& outPath,
                        int64_t sampleRate, NitroError* _nitro_err,
                        int64_t dartPort) override {
        std::thread([inPath, outPath, sampleRate, _nitro_err, dartPort] {
            bool outCreated = false; // only delete a file we created
            try {
                if (sampleRate <= 0) {
                    throw std::runtime_error("transcodeToWav: sampleRate must be > 0");
                }
                // Decode to 16-bit MONO at the requested rate.
                ma_decoder decoder;
                ma_decoder_config config = ma_decoder_config_init(
                    ma_format_s16, 1, (ma_uint32)sampleRate);
                if (ma_decoder_init_file(inPath.c_str(), &config, &decoder) !=
                    MA_SUCCESS) {
                    throw std::runtime_error("Cannot decode audio file: " + inPath);
                }
                struct DecoderCloser {
                    ma_decoder* d;
                    ~DecoderCloser() { ma_decoder_uninit(d); }
                } closer{&decoder};

                auto out = openFile(outPath, "wb");
                outCreated = true;
                uint8_t header[kWavHeaderSize];
                buildWavHeader(header, (uint32_t)sampleRate, 1, 16, 0); // patched below
                if (std::fwrite(header, 1, kWavHeaderSize, out.get()) !=
                    kWavHeaderSize) {
                    throw std::runtime_error("transcodeToWav: header write failed");
                }

                std::vector<int16_t> buf(8192);
                uint64_t totalFrames = 0;
                while (true) {
                    ma_uint64 got = 0;
                    const ma_result r = ma_decoder_read_pcm_frames(
                        &decoder, buf.data(), buf.size(), &got);
                    if (got > 0) {
                        if (std::fwrite(buf.data(), sizeof(int16_t), (size_t)got,
                                        out.get()) != (size_t)got) {
                            throw std::runtime_error("transcodeToWav: write failed");
                        }
                        totalFrames += got;
                    }
                    if (r != MA_SUCCESS || got == 0) break; // EOF (MA_AT_END) or error
                }

                // Patch the header now that the length is known.
                buildWavHeader(header, (uint32_t)sampleRate, 1, 16,
                               clampU32(totalFrames * 2));
                if (std::fflush(out.get()) != 0 ||
                    std::fseek(out.get(), 0, SEEK_SET) != 0 ||
                    std::fwrite(header, 1, kWavHeaderSize, out.get()) !=
                        kWavHeaderSize ||
                    std::fflush(out.get()) != 0) {
                    throw std::runtime_error("transcodeToWav: header patch failed");
                }
                out.reset(); // close + flush before waking Dart
                postInt64(dartPort, (int64_t)totalFrames);
            } catch (const std::exception& e) {
                // `out` is already closed (scope exit): drop the truncated file.
                if (outCreated) std::remove(outPath.c_str());
                fillError(_nitro_err, "IOError", e.what());
                postNull(dartPort);
            }
        }).detach();
    }

    NitroCppBuffer wavReadPcm(const std::string& path) override {
        auto file = openFile(path, "rb");
        const ParsedWav wav = parseWavHeader(file.get(), path);
        if (wav.audioFormat != 1 || wav.bitsPerSample != 16 || wav.channels != 1) {
            // The DSP functions all take 16-bit mono PCM.
            throw std::runtime_error("Only 16-bit mono PCM WAV is supported: " + path);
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

    // ── File editing ─────────────────────────────────────────────────────────

    void trimWav(const std::string& inPath, int64_t startMs, int64_t endMs,
                 const std::string& outPath, NitroError* _nitro_err,
                 int64_t dartPort) override {
        std::thread([inPath, startMs, endMs, outPath, _nitro_err, dartPort] {
            bool outCreated = false; // only delete a file we created
            try {
                auto in = openFile(inPath, "rb");
                const ParsedWav wav = parseWavHeader(in.get(), inPath);
                if (wav.audioFormat != 1 || wav.bitsPerSample != 16) {
                    throw std::runtime_error("Only 16-bit PCM WAV can be trimmed: " + inPath);
                }
                const uint64_t bytesPerMs =
                    (uint64_t)wav.sampleRate * wav.channels * 2 / 1000;
                const uint64_t frameSize = (uint64_t)wav.channels * 2;
                auto toOffset = [&](int64_t ms) {
                    uint64_t b = ms <= 0 ? 0 : (uint64_t)ms * bytesPerMs;
                    b = b / frameSize * frameSize;
                    return b > wav.dataBytes ? (uint64_t)wav.dataBytes : b;
                };
                const uint64_t begin = toOffset(startMs);
                const uint64_t end = toOffset(endMs);
                if (end <= begin) {
                    throw std::runtime_error("trimWav: empty range " +
                                             std::to_string(startMs) + ".." +
                                             std::to_string(endMs) + " ms");
                }
                const uint64_t rangeBytes = end - begin;

                auto out = openFile(outPath, "wb");
                outCreated = true;
                uint8_t header[kWavHeaderSize];
                buildWavHeader(header, wav.sampleRate, wav.channels, 16,
                               clampU32(rangeBytes));
                if (std::fwrite(header, 1, kWavHeaderSize, out.get()) != kWavHeaderSize) {
                    throw std::runtime_error("trimWav: header write failed");
                }
                if (std::fseek(in.get(), wav.dataOffset + (long)begin, SEEK_SET) != 0) {
                    throw std::runtime_error("trimWav: seek failed in " + inPath);
                }
                std::vector<uint8_t> buf(64 * 1024);
                uint64_t remaining = rangeBytes;
                while (remaining > 0) {
                    const size_t want =
                        remaining < buf.size() ? (size_t)remaining : buf.size();
                    const size_t got = std::fread(buf.data(), 1, want, in.get());
                    if (got == 0) throw std::runtime_error("trimWav: truncated input");
                    if (std::fwrite(buf.data(), 1, got, out.get()) != got) {
                        throw std::runtime_error("trimWav: write failed");
                    }
                    remaining -= got;
                }
                if (std::fflush(out.get()) != 0) {
                    throw std::runtime_error("trimWav: flush failed");
                }
                out.reset(); // close before waking Dart
                postInt64(dartPort, (int64_t)rangeBytes);
            } catch (const std::exception& e) {
                // `out` is already closed (scope exit): drop the truncated file.
                if (outCreated) std::remove(outPath.c_str());
                fillError(_nitro_err, "IOError", e.what());
                postNull(dartPort);
            }
        }).detach();
    }

    void appendWav(const std::string& dstPath, const std::string& srcPath,
                   NitroError* _nitro_err, int64_t dartPort) override {
        std::thread([dstPath, srcPath, _nitro_err, dartPort] {
            try {
                ParsedWav dst;
                {
                    auto probe = openFile(dstPath, "rb");
                    dst = parseWavHeader(probe.get(), dstPath);
                    std::fseek(probe.get(), 0, SEEK_END);
                    const long fileSize = std::ftell(probe.get());
                    if ((uint64_t)fileSize !=
                        (uint64_t)dst.dataOffset + dst.dataBytes) {
                        throw std::runtime_error(
                            "appendWav: data chunk is not last in " + dstPath);
                    }
                }
                auto src = openFile(srcPath, "rb");
                const ParsedWav srcWav = parseWavHeader(src.get(), srcPath);
                if (dst.audioFormat != 1 || srcWav.audioFormat != 1 ||
                    dst.bitsPerSample != 16 || srcWav.bitsPerSample != 16) {
                    throw std::runtime_error("appendWav: only 16-bit PCM WAV");
                }
                if (dst.sampleRate != srcWav.sampleRate ||
                    dst.channels != srcWav.channels) {
                    throw std::runtime_error(
                        "appendWav: format mismatch (" +
                        std::to_string(dst.sampleRate) + "Hz/" +
                        std::to_string(dst.channels) + "ch vs " +
                        std::to_string(srcWav.sampleRate) + "Hz/" +
                        std::to_string(srcWav.channels) + "ch)");
                }

                auto out = openFile(dstPath, "r+b");
                if (std::fseek(out.get(), dst.dataOffset + (long)dst.dataBytes,
                               SEEK_SET) != 0 ||
                    std::fseek(src.get(), srcWav.dataOffset, SEEK_SET) != 0) {
                    throw std::runtime_error("appendWav: seek failed");
                }
                std::vector<uint8_t> buf(64 * 1024);
                uint64_t remaining = srcWav.dataBytes;
                while (remaining > 0) {
                    const size_t want =
                        remaining < buf.size() ? (size_t)remaining : buf.size();
                    const size_t got = std::fread(buf.data(), 1, want, src.get());
                    if (got == 0) throw std::runtime_error("appendWav: truncated source");
                    if (std::fwrite(buf.data(), 1, got, out.get()) != got) {
                        throw std::runtime_error("appendWav: write failed");
                    }
                    remaining -= got;
                }
                const uint64_t newBytes =
                    (uint64_t)dst.dataBytes + srcWav.dataBytes;
                uint8_t header[kWavHeaderSize];
                buildWavHeader(header, dst.sampleRate, dst.channels, 16,
                               clampU32(newBytes));
                // Canonical 44-byte layout is required for the header patch.
                if (dst.dataOffset != (long)kWavHeaderSize) {
                    throw std::runtime_error(
                        "appendWav: non-canonical WAV header in " + dstPath);
                }
                if (std::fseek(out.get(), 0, SEEK_SET) != 0 ||
                    std::fwrite(header, 1, kWavHeaderSize, out.get()) !=
                        kWavHeaderSize ||
                    std::fflush(out.get()) != 0) {
                    throw std::runtime_error("appendWav: header patch failed");
                }
                out.reset(); // close before waking Dart
                postInt64(dartPort, (int64_t)newBytes);
            } catch (const std::exception& e) {
                fillError(_nitro_err, "IOError", e.what());
                postNull(dartPort);
            }
        }).detach();
    }

    // ── Buffer editing ───────────────────────────────────────────────────────

    NitroCppBuffer trimSilencePcm(const uint8_t* pcm, size_t pcm_length,
                                  int64_t sampleRate, int64_t windowMs,
                                  double thresholdDb) override {
        if (sampleRate <= 0 || windowMs <= 0) {
            throw std::runtime_error("Invalid sampleRate/windowMs for trimSilencePcm");
        }
        const size_t sampleCount = pcm_length / 2;
        const size_t windowSamples =
            (size_t)((int64_t)sampleRate * windowMs / 1000);
        if (windowSamples == 0) throw std::runtime_error("windowMs too small");
        const size_t windows =
            sampleCount == 0 ? 0 : (sampleCount + windowSamples - 1) / windowSamples;

        auto windowIsSpeech = [&](size_t w) {
            const size_t begin = w * windowSamples;
            const size_t end = begin + windowSamples < sampleCount
                ? begin + windowSamples
                : sampleCount;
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
            return db > thresholdDb;
        };

        size_t first = windows, last = 0;
        for (size_t w = 0; w < windows; w++) {
            if (windowIsSpeech(w)) {
                if (first == windows) first = w;
                last = w;
            }
        }
        if (first == windows) { // all silence
            uint8_t* out = (uint8_t*)std::malloc(1);
            if (!out) throw std::runtime_error("Out of memory in trimSilencePcm");
            return {out, 0};
        }
        const size_t beginSample = first * windowSamples;
        size_t endSample = (last + 1) * windowSamples;
        if (endSample > sampleCount) endSample = sampleCount;
        const size_t bytes = (endSample - beginSample) * 2;
        uint8_t* out = (uint8_t*)std::malloc(bytes ? bytes : 1);
        if (!out) throw std::runtime_error("Out of memory in trimSilencePcm");
        std::memcpy(out, pcm + beginSample * 2, bytes);
        return {out, bytes};
    }

    NitroCppBuffer normalizePcm(const uint8_t* pcm, size_t pcm_length,
                                double targetPeakDb) override {
        const size_t sampleCount = pcm_length / 2;
        double peak = 0.0;
        for (size_t i = 0; i < sampleCount; i++) {
            int16_t s;
            std::memcpy(&s, pcm + i * 2, 2);
            const double a = std::fabs((double)s / 32768.0);
            if (a > peak) peak = a;
        }
        uint8_t* out = (uint8_t*)std::malloc(pcm_length ? pcm_length : 1);
        if (!out) throw std::runtime_error("Out of memory in normalizePcm");
        if (peak <= 1e-6) { // silence: nothing to normalize
            std::memcpy(out, pcm, pcm_length);
            return {out, pcm_length};
        }
        const double target = std::pow(10.0, targetPeakDb / 20.0);
        const double gain = target / peak;
        for (size_t i = 0; i < sampleCount; i++) {
            int16_t s;
            std::memcpy(&s, pcm + i * 2, 2);
            double v = (double)s * gain;
            if (v > 32767.0) v = 32767.0;
            if (v < -32768.0) v = -32768.0;
            const int16_t scaled = (int16_t)v;
            std::memcpy(out + i * 2, &scaled, 2);
        }
        return {out, pcm_length};
    }

    // ── File analysis (streaming) ────────────────────────────────────────────

    NitroCppBuffer computePeaks(const std::string& path,
                                int64_t buckets) override {
        if (buckets <= 0 || buckets > 100000) {
            throw std::runtime_error("Invalid bucket count: " + std::to_string(buckets));
        }
        auto file = openFile(path, "rb");
        const ParsedWav wav = parseWavHeader(file.get(), path);
        if (wav.audioFormat != 1 || wav.bitsPerSample != 16) {
            throw std::runtime_error("Only 16-bit PCM WAV is supported: " + path);
        }
        if (std::fseek(file.get(), wav.dataOffset, SEEK_SET) != 0) {
            throw std::runtime_error("Seek failed in '" + path + "'");
        }
        const uint64_t totalSamples = wav.dataBytes / 2;
        float* out = (float*)std::calloc((size_t)buckets, sizeof(float));
        if (!out) throw std::runtime_error("Out of memory in computePeaks");
        if (totalSamples == 0) return {(const uint8_t*)out, (size_t)buckets * 4};

        std::vector<uint8_t> buf(64 * 1024);
        uint64_t sampleIndex = 0, remaining = wav.dataBytes;
        while (remaining > 0) {
            const size_t want =
                remaining < buf.size() ? (size_t)remaining : buf.size();
            const size_t got = std::fread(buf.data(), 1, want & ~(size_t)1, file.get());
            if (got < 2) break;
            const size_t samples = got / 2;
            for (size_t i = 0; i < samples; i++) {
                int16_t s;
                std::memcpy(&s, buf.data() + i * 2, 2);
                const float a = (float)std::fabs((double)s / 32768.0);
                const size_t b =
                    (size_t)((sampleIndex + i) * (uint64_t)buckets / totalSamples);
                const size_t idx = b < (size_t)buckets ? b : (size_t)buckets - 1;
                if (a > out[idx]) out[idx] = a;
            }
            sampleIndex += samples;
            remaining -= got;
        }
        return {(const uint8_t*)out, (size_t)buckets * 4};
    }

    NitroCppBuffer detectSpeechFile(const std::string& path, int64_t windowMs,
                                    double thresholdDb) override {
        auto file = openFile(path, "rb");
        const ParsedWav wav = parseWavHeader(file.get(), path);
        if (wav.audioFormat != 1 || wav.bitsPerSample != 16) {
            throw std::runtime_error("Only 16-bit PCM WAV is supported: " + path);
        }
        if (windowMs <= 0) throw std::runtime_error("Invalid windowMs");
        if (std::fseek(file.get(), wav.dataOffset, SEEK_SET) != 0) {
            throw std::runtime_error("Seek failed in '" + path + "'");
        }
        const uint64_t windowSamples =
            (uint64_t)wav.sampleRate * wav.channels * windowMs / 1000;
        if (windowSamples == 0) throw std::runtime_error("windowMs too small");
        const uint64_t totalSamples = wav.dataBytes / 2;
        const uint64_t windows =
            totalSamples == 0 ? 0 : (totalSamples + windowSamples - 1) / windowSamples;

        uint8_t* flags = (uint8_t*)std::malloc(windows ? (size_t)windows : 1);
        if (!flags) throw std::runtime_error("Out of memory in detectSpeechFile");
        std::vector<uint8_t> buf((size_t)windowSamples * 2);
        for (uint64_t w = 0; w < windows; w++) {
            const size_t got = std::fread(buf.data(), 1, buf.size(), file.get());
            const size_t samples = got / 2;
            double sumSquares = 0.0;
            for (size_t i = 0; i < samples; i++) {
                int16_t s;
                std::memcpy(&s, buf.data() + i * 2, 2);
                const double v = (double)s / 32768.0;
                sumSquares += v * v;
            }
            const double rms =
                samples ? std::sqrt(sumSquares / (double)samples) : 0.0;
            const double db = rms <= 1e-9 ? -180.0 : 20.0 * std::log10(rms);
            flags[w] = db > thresholdDb ? 1 : 0;
            if (got < buf.size()) {
                for (uint64_t rest = w + 1; rest < windows; rest++) flags[rest] = 0;
                break;
            }
        }
        for (uint64_t w = 1; w + 1 < windows; w++) {
            if (!flags[w] && flags[w - 1] && flags[w + 1]) flags[w] = 1;
        }
        return {flags, (size_t)windows};
    }

    NitroCppBuffer computeMelSpectrogram(const uint8_t* pcm, size_t pcm_length,
                                         int64_t sampleRate, int64_t fftSize,
                                         int64_t hopSize,
                                         int64_t melBands) override {
        if (fftSize < 64 || fftSize > 8192 || (fftSize & (fftSize - 1)) != 0) {
            throw std::runtime_error("fftSize must be a power of two in 64..8192");
        }
        if (sampleRate <= 0 || hopSize <= 0 || melBands < 4 || melBands > 128) {
            throw std::runtime_error("Invalid sampleRate/hopSize/melBands");
        }
        const size_t n = (size_t)fftSize;
        const size_t samples = pcm_length / 2;
        const size_t frames =
            samples >= n ? 1 + (samples - n) / (size_t)hopSize : 0;
        if (frames == 0) {
            uint8_t* empty = (uint8_t*)std::malloc(1);
            if (!empty) throw std::runtime_error("Out of memory");
            return {empty, 0};
        }

        // Hann window and triangular mel filterbank (HTK mel scale).
        std::vector<double> window(n);
        for (size_t i = 0; i < n; i++) {
            window[i] = 0.5 * (1.0 - std::cos(2.0 * 3.14159265358979323846 *
                                              (double)i / (double)(n - 1)));
        }
        auto hzToMel = [](double hz) { return 2595.0 * std::log10(1.0 + hz / 700.0); };
        auto melToHz = [](double mel) {
            return 700.0 * (std::pow(10.0, mel / 2595.0) - 1.0);
        };
        const size_t bins = n / 2;
        const double melLo = hzToMel(0.0);
        const double melHi = hzToMel((double)sampleRate / 2.0);
        std::vector<double> centerBin(melBands + 2);
        for (int64_t m = 0; m < melBands + 2; m++) {
            const double hz =
                melToHz(melLo + (melHi - melLo) * (double)m / (double)(melBands + 1));
            centerBin[(size_t)m] = hz * (double)n / (double)sampleRate;
        }

        float* out =
            (float*)std::malloc(frames * (size_t)melBands * sizeof(float));
        if (!out) throw std::runtime_error("Out of memory in computeMelSpectrogram");

        std::vector<double> re(n), im(n), power(bins);
        for (size_t f = 0; f < frames; f++) {
            const size_t start = f * (size_t)hopSize;
            for (size_t i = 0; i < n; i++) {
                int16_t s;
                std::memcpy(&s, pcm + (start + i) * 2, 2);
                re[i] = ((double)s / 32768.0) * window[i];
                im[i] = 0.0;
            }
            fftRadix2(re.data(), im.data(), n);
            for (size_t k = 0; k < bins; k++) {
                power[k] = re[k] * re[k] + im[k] * im[k];
            }
            for (int64_t m = 0; m < melBands; m++) {
                const double lo = centerBin[(size_t)m];
                const double mid = centerBin[(size_t)m + 1];
                const double hi = centerBin[(size_t)m + 2];
                double energy = 0.0;
                const size_t kLo = lo < 0 ? 0 : (size_t)lo;
                for (size_t k = kLo; k < bins && (double)k <= hi; k++) {
                    const double kk = (double)k;
                    double weight = 0.0;
                    if (kk >= lo && kk <= mid && mid > lo) {
                        weight = (kk - lo) / (mid - lo);
                    } else if (kk > mid && kk <= hi && hi > mid) {
                        weight = (hi - kk) / (hi - mid);
                    }
                    energy += weight * power[k];
                }
                double v = std::log(energy + 1e-10);
                if (v < -10.0) v = -10.0;
                out[f * (size_t)melBands + (size_t)m] = (float)v;
            }
        }
        return {(const uint8_t*)out, frames * (size_t)melBands * sizeof(float)};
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
