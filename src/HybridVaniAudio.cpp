// VaniAudio — desktop (Windows/Linux) implementation on vendored miniaudio.
//
// Capture: WASAPI / PulseAudio / ALSA capture device → 16-bit mono PCM chunks
// emitted on pcmStream. Replay: ma_decoder (WAV) → playback device, decoded
// chunks emitted on replayStream.
//
// When no audio device exists (CI runners) or NITRO_VANI_NULL_AUDIO=1 is set,
// the context falls back to miniaudio's null backend: capture delivers
// silence and playback is swallowed, keeping the full data path exercised.
//
// Buffer lifetime: emitted PcmChunk.pcmData pointers come from a bounded
// rotating pool (kPoolSlots buffers). The Nitro bridge contract keeps
// zero-copy buffers native-owned with no per-chunk release callback, so a
// pool bounds memory while giving Dart consumers several seconds to read a
// chunk before its slot is reused (dropLatest streams drain far faster).

#include "vani_audio.native.g.h"

#include "dart_api_dl.h"
#include "third_party/miniaudio.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>

namespace {

// ── Native-async helpers ─────────────────────────────────────────────────────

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

// ── Rotating chunk-buffer pool (see file header) ─────────────────────────────

class ChunkPool {
public:
    static constexpr size_t kPoolSlots = 64;

    uint8_t* acquire(size_t bytes) {
        const size_t slot = _next.fetch_add(1) % kPoolSlots;
        std::lock_guard<std::mutex> lock(_mutex);
        Slot& s = _slots[slot];
        if (s.capacity < bytes) {
            uint8_t* grown = (uint8_t*)std::realloc(s.data, bytes);
            if (!grown) return nullptr;
            s.data = grown;
            s.capacity = bytes;
        }
        return s.data;
    }

private:
    struct Slot {
        uint8_t* data = nullptr;
        size_t capacity = 0;
    };
    Slot _slots[kPoolSlots];
    std::mutex _mutex;
    std::atomic<size_t> _next{0};
};

int64_t nowMs() {
    return (int64_t)std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
}

bool nullAudioForced() {
    const char* env = std::getenv("NITRO_VANI_NULL_AUDIO");
    return env != nullptr && env[0] == '1';
}

// ── Implementation ───────────────────────────────────────────────────────────

class VaniAudioDesktopImpl final : public HybridVaniAudio {
public:
    // ── Capture ──────────────────────────────────────────────────────────────

    void startCapture(int64_t sampleRate, NitroError* _nitro_err,
                      int64_t dartPort) override {
        std::thread([this, sampleRate, _nitro_err, dartPort] {
            std::lock_guard<std::mutex> lock(_captureMutex);
            if (_isCapturing.load()) {
                postNull(dartPort);
                return;
            }
            if (sampleRate <= 0 || sampleRate > 768000) {
                fillError(_nitro_err, "ArgumentError",
                          "Invalid sample rate: " + std::to_string(sampleRate));
                postNull(dartPort);
                return;
            }

            if (!ensureContextLocked()) {
                fillError(_nitro_err, "DeviceError",
                          "Failed to initialize any audio backend");
                postNull(dartPort);
                return;
            }

            ma_device_config config = ma_device_config_init(ma_device_type_capture);
            config.capture.format = ma_format_s16;
            config.capture.channels = 1;
            config.sampleRate = (ma_uint32)sampleRate;
            config.dataCallback = &VaniAudioDesktopImpl::captureCallback;
            config.pUserData = this;

            ma_result result = ma_device_init(&_context, &config, &_captureDevice);
            if (result != MA_SUCCESS) {
                fillError(_nitro_err, "DeviceError",
                          std::string("Failed to open capture device: ") +
                              ma_result_description(result) +
                              " (check OS microphone privacy settings)");
                postNull(dartPort);
                return;
            }

            _captureSampleRate = sampleRate;
            _isCapturePaused.store(false);

            result = ma_device_start(&_captureDevice);
            if (result != MA_SUCCESS) {
                ma_device_uninit(&_captureDevice);
                fillError(_nitro_err, "DeviceError",
                          std::string("Failed to start capture device: ") +
                              ma_result_description(result));
                postNull(dartPort);
                return;
            }

            _isCapturing.store(true);
            postNull(dartPort);
        }).detach();
    }

    void stopCapture(NitroError* /*_nitro_err*/, int64_t dartPort) override {
        std::thread([this, dartPort] {
            std::lock_guard<std::mutex> lock(_captureMutex);
            if (_isCapturing.exchange(false)) {
                // Joins the audio thread — no more captureCallback invocations.
                ma_device_uninit(&_captureDevice);
            }
            _isCapturePaused.store(false);
            postNull(dartPort);
        }).detach();
    }

    void pauseCapture() override { _isCapturePaused.store(true); }
    void resumeCapture() override { _isCapturePaused.store(false); }

    bool get_isCapturing() const override { return _isCapturing.load(); }

    // ── Replay ───────────────────────────────────────────────────────────────

    void startReplay(const std::string& filePath, NitroError* _nitro_err,
                     int64_t dartPort) override {
        std::thread([this, filePath, _nitro_err, dartPort] {
            std::lock_guard<std::mutex> lock(_replayMutex);
            if (_isReplaying.load()) {
                postNull(dartPort);
                return;
            }

            if (!ensureContextLocked()) {
                fillError(_nitro_err, "DeviceError",
                          "Failed to initialize any audio backend");
                postNull(dartPort);
                return;
            }

            // Decode to 16-bit mono at the file's own sample rate.
            ma_decoder_config decoderConfig =
                ma_decoder_config_init(ma_format_s16, 1, 0);
            ma_result result =
                ma_decoder_init_file(filePath.c_str(), &decoderConfig, &_decoder);
            if (result != MA_SUCCESS) {
                fillError(_nitro_err, "IOError",
                          "Cannot open replay file '" + filePath +
                              "': " + ma_result_description(result));
                postNull(dartPort);
                return;
            }
            _replaySampleRate = (int64_t)_decoder.outputSampleRate;
            _replayPendingSeekFrame.store(-1);
            _replayFramesPlayed.store(0);

            ma_device_config config = ma_device_config_init(ma_device_type_playback);
            config.playback.format = ma_format_s16;
            config.playback.channels = 1;
            config.sampleRate = _decoder.outputSampleRate;
            config.dataCallback = &VaniAudioDesktopImpl::replayCallback;
            config.pUserData = this;

            result = ma_device_init(&_context, &config, &_replayDevice);
            if (result != MA_SUCCESS) {
                ma_decoder_uninit(&_decoder);
                fillError(_nitro_err, "DeviceError",
                          std::string("Failed to open playback device: ") +
                              ma_result_description(result));
                postNull(dartPort);
                return;
            }

            _isReplayPaused.store(false);
            _replayFinished.store(false);
            const uint64_t session = ++_replaySession;

            result = ma_device_start(&_replayDevice);
            if (result != MA_SUCCESS) {
                ma_device_uninit(&_replayDevice);
                ma_decoder_uninit(&_decoder);
                fillError(_nitro_err, "DeviceError",
                          std::string("Failed to start playback device: ") +
                              ma_result_description(result));
                postNull(dartPort);
                return;
            }

            _isReplaying.store(true);

            // Watcher: tears the session down when the file ends naturally.
            std::thread([this, session] {
                while (_isReplaying.load() && _replaySession.load() == session &&
                       !_replayFinished.load()) {
                    std::this_thread::sleep_for(std::chrono::milliseconds(50));
                }
                std::lock_guard<std::mutex> watcherLock(_replayMutex);
                if (_replaySession.load() == session && _isReplaying.exchange(false)) {
                    ma_device_uninit(&_replayDevice);
                    ma_decoder_uninit(&_decoder);
                    _isReplayPaused.store(false);
                }
            }).detach();

            postNull(dartPort);
        }).detach();
    }

    void stopReplay(NitroError* /*_nitro_err*/, int64_t dartPort) override {
        std::thread([this, dartPort] {
            std::lock_guard<std::mutex> lock(_replayMutex);
            ++_replaySession; // invalidate the natural-completion watcher
            if (_isReplaying.exchange(false)) {
                ma_device_uninit(&_replayDevice);
                ma_decoder_uninit(&_decoder);
            }
            _isReplayPaused.store(false);
            postNull(dartPort);
        }).detach();
    }

    void pauseReplay() override { _isReplayPaused.store(true); }
    void resumeReplay() override { _isReplayPaused.store(false); }

    void seekReplay(int64_t positionMs, NitroError* /*_nitro_err*/,
                    int64_t dartPort) override {
        if (_isReplaying.load() && _replaySampleRate > 0) {
            const int64_t frame =
                positionMs < 0 ? 0 : positionMs * _replaySampleRate / 1000;
            // Applied by the audio callback (the decoder is not thread-safe
            // against concurrent reads); works while paused too.
            _replayPendingSeekFrame.store(frame);
        }
        postNull(dartPort);
    }

    bool get_isReplaying() const override { return _isReplaying.load(); }

    int64_t get_replayPositionMs() const override {
        return _replaySampleRate > 0
            ? _replayFramesPlayed.load() * 1000 / _replaySampleRate
            : 0;
    }

private:
    // ── miniaudio callbacks (audio thread) ───────────────────────────────────

    static void captureCallback(ma_device* device, void* /*output*/,
                                const void* input, ma_uint32 frameCount) {
        auto* self = (VaniAudioDesktopImpl*)device->pUserData;
        if (!self || !input || frameCount == 0) return;
        if (!self->_isCapturing.load() || self->_isCapturePaused.load()) return;
        self->emitChunk(self->_pcmPool, (const uint8_t*)input,
                        (size_t)frameCount * 2, self->_captureSampleRate,
                        /*isReplay=*/false);
    }

    static void replayCallback(ma_device* device, void* output,
                               const void* /*input*/, ma_uint32 frameCount) {
        auto* self = (VaniAudioDesktopImpl*)device->pUserData;
        if (!self || !output || frameCount == 0) return;

        // Apply pending seeks even while paused so the position getter and
        // the resumed audio agree immediately.
        const int64_t seekFrame = self->_replayPendingSeekFrame.exchange(-1);
        if (seekFrame >= 0) {
            ma_decoder_seek_to_pcm_frame(&self->_decoder, (ma_uint64)seekFrame);
            self->_replayFramesPlayed.store(seekFrame);
        }

        if (self->_isReplayPaused.load() || !self->_isReplaying.load()) {
            std::memset(output, 0, (size_t)frameCount * 2);
            return;
        }

        ma_uint64 framesRead = 0;
        ma_result result = ma_decoder_read_pcm_frames(&self->_decoder, output,
                                                      frameCount, &framesRead);
        self->_replayFramesPlayed.fetch_add((int64_t)framesRead);
        if (framesRead < frameCount) {
            std::memset((uint8_t*)output + framesRead * 2, 0,
                        (size_t)(frameCount - framesRead) * 2);
        }
        if (framesRead > 0) {
            self->emitChunk(self->_replayPool, (const uint8_t*)output,
                            (size_t)framesRead * 2, self->_replaySampleRate,
                            /*isReplay=*/true);
        }
        if (result == MA_AT_END || framesRead == 0) {
            self->_replayFinished.store(true);
        }
    }

    void emitChunk(ChunkPool& pool, const uint8_t* data, size_t bytes,
                   int64_t sampleRate, bool isReplay) {
        uint8_t* buffer = pool.acquire(bytes);
        if (!buffer) return;
        std::memcpy(buffer, data, bytes);
        PcmChunk chunk;
        chunk.pcmData = buffer;
        chunk.pcmDataLength = (int64_t)bytes;
        chunk.timestampMs = nowMs();
        chunk.sampleRate = sampleRate;
        if (isReplay) {
            emit_replayStream(chunk);
        } else {
            emit_pcmStream(chunk);
        }
    }

    // Initializes the shared ma_context once; falls back to the null backend
    // when no real backend works or NITRO_VANI_NULL_AUDIO=1. Callers must hold
    // a device mutex.
    bool ensureContextLocked() {
        std::lock_guard<std::mutex> lock(_contextMutex);
        if (_contextReady) return true;

        if (!nullAudioForced()) {
            if (ma_context_init(nullptr, 0, nullptr, &_context) == MA_SUCCESS) {
                _contextReady = true;
                return true;
            }
        }
        ma_backend nullBackend[] = {ma_backend_null};
        if (ma_context_init(nullBackend, 1, nullptr, &_context) == MA_SUCCESS) {
            _contextReady = true;
            return true;
        }
        return false;
    }

    // Capture state
    std::mutex _captureMutex;
    ma_device _captureDevice{};
    std::atomic<bool> _isCapturing{false};
    std::atomic<bool> _isCapturePaused{false};
    int64_t _captureSampleRate = 0;
    ChunkPool _pcmPool;

    // Replay state
    std::mutex _replayMutex;
    ma_device _replayDevice{};
    ma_decoder _decoder{};
    std::atomic<bool> _isReplaying{false};
    std::atomic<bool> _isReplayPaused{false};
    std::atomic<bool> _replayFinished{false};
    std::atomic<uint64_t> _replaySession{0};
    std::atomic<int64_t> _replayPendingSeekFrame{-1};
    std::atomic<int64_t> _replayFramesPlayed{0};
    int64_t _replaySampleRate = 0;
    ChunkPool _replayPool;

    // Shared context
    std::mutex _contextMutex;
    ma_context _context{};
    bool _contextReady = false;
};

VaniAudioDesktopImpl g_audioImpl;

} // namespace

#if defined(_WIN32) || (defined(__linux__) && !defined(__ANDROID__))
#if defined(_MSC_VER)
static int _vani_audio_autoregister = (vani_audio_register_impl(&g_audioImpl), 0);
#else
__attribute__((constructor)) static void _vani_audio_autoregister() {
    vani_audio_register_impl(&g_audioImpl);
}
#endif
#endif
