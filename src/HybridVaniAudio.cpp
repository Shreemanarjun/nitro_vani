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
#include <vector>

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
    static constexpr size_t kPoolSlots = 128;
    static constexpr size_t kMinSlotCapacity = 16384;

    ~ChunkPool() {
        for (Slot& s : _slots) std::free(s.data);
        for (uint8_t* p : _retired) std::free(p);
    }

    uint8_t* acquire(size_t bytes) {
        const size_t slot = _next.fetch_add(1) % kPoolSlots;
        std::lock_guard<std::mutex> lock(_mutex);
        Slot& s = _slots[slot];
        if (s.capacity < bytes) {
            const size_t allocBytes =
                bytes > kMinSlotCapacity ? bytes : kMinSlotCapacity;
            auto* fresh = static_cast<uint8_t*>(std::malloc(allocBytes));
            if (!fresh) return nullptr;
            if (s.data) {
                // Keep superseded buffer alive until pool teardown so older
                // zero-copy Dart views never hit UAF on slot growth.
                _retired.push_back(s.data);
            }
            s.data = fresh;
            s.capacity = allocBytes;
        }
        return s.data;
    }

private:
    struct Slot {
        uint8_t* data = nullptr;
        size_t capacity = 0;
    };
    Slot _slots[kPoolSlots];
    std::vector<uint8_t*> _retired;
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
            config.notificationCallback = &VaniAudioDesktopImpl::deviceNotification;
            config.pUserData = this;
            {
                std::lock_guard<std::mutex> ctxLock(_contextMutex);
                if (_hasSelectedCapture) {
                    config.capture.pDeviceID = &_selectedCaptureId;
                }
            }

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
            // WAV only, matching the spec and the Android/Apple backends —
            // other formats go through VaniProcessor.transcodeToWav first.
            ma_decoder_config decoderConfig =
                ma_decoder_config_init(ma_format_s16, 1, 0);
            decoderConfig.encodingFormat = ma_encoding_format_wav;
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
            config.notificationCallback = &VaniAudioDesktopImpl::deviceNotification;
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
            _replayPendingSeekFrame.store(-1);
            _replayFramesPlayed.store(0);
            postNull(dartPort);
        }).detach();
    }

    void pauseReplay() override { _isReplayPaused.store(true); }
    void resumeReplay() override { _isReplayPaused.store(false); }

    void setReplaySpeed(double speed, NitroError* /*_nitro_err*/,
                        int64_t dartPort) override {
        double clamped = speed;
        if (clamped < 0.5) clamped = 0.5;
        if (clamped > 2.0) clamped = 2.0;
        _replaySpeedMilli.store((int)(clamped * 1000.0));
        postNull(dartPort);
    }

    void setReplayVolume(double volume) override {
        double clamped = volume;
        if (clamped < 0.0) clamped = 0.0;
        if (clamped > 1.0) clamped = 1.0;
        _replayVolumeMilli.store((int)(clamped * 1000.0));
    }

    void getInputDevices(NitroError* _nitro_err, int64_t dartPort) override {
        std::thread([this, _nitro_err, dartPort] {
            std::lock_guard<std::mutex> lock(_captureMutex);
            if (!ensureContextLocked()) {
                fillError(_nitro_err, "DeviceError",
                          "Failed to initialize any audio backend");
                postNull(dartPort);
                return;
            }
            ma_device_info* captureInfos = nullptr;
            ma_uint32 captureCount = 0;
            {
                std::lock_guard<std::mutex> ctxLock(_contextMutex);
                if (ma_context_get_devices(&_context, nullptr, nullptr,
                                           &captureInfos,
                                           &captureCount) != MA_SUCCESS) {
                    fillError(_nitro_err, "DeviceError",
                              "Failed to enumerate capture devices");
                    postNull(dartPort);
                    return;
                }
                _knownCaptureIds.clear();
                ::AudioDeviceList list;
                list.defaultIndex = -1;
                for (ma_uint32 i = 0; i < captureCount; i++) {
                    _knownCaptureIds.push_back(captureInfos[i].id);
                    list.ids.push_back(std::to_string(i));
                    list.names.push_back(captureInfos[i].name);
                    if (captureInfos[i].isDefault && list.defaultIndex < 0) {
                        list.defaultIndex = (int64_t)i;
                    }
                }
                const NitroCppBuffer buffer = list.toNativeBuffer();
                Dart_CObject obj;
                obj.type = Dart_CObject_kInt64;
                obj.value.as_int64 = (int64_t)(intptr_t)buffer.data;
                Dart_PostCObject_DL(dartPort, &obj);
            }
        }).detach();
    }

    void setInputDevice(const std::string& deviceId, NitroError* _nitro_err,
                        int64_t dartPort) override {
        std::lock_guard<std::mutex> lock(_captureMutex);
        if (deviceId.empty()) {
            _hasSelectedCapture = false;
            postNull(dartPort);
            return;
        }
        std::lock_guard<std::mutex> ctxLock(_contextMutex);
        char* endPtr = nullptr;
        const long index = std::strtol(deviceId.c_str(), &endPtr, 10);
        if (endPtr == deviceId.c_str() || index < 0 ||
            (size_t)index >= _knownCaptureIds.size()) {
            fillError(_nitro_err, "ArgumentError",
                      "Unknown device id '" + deviceId +
                          "' — call getInputDevices() first");
            postNull(dartPort);
            return;
        }
        _selectedCaptureId = _knownCaptureIds[(size_t)index];
        _hasSelectedCapture = true;
        postNull(dartPort);
    }

    void setCaptureProcessing(bool /*noiseSuppression*/,
                              bool /*echoCancellation*/,
                              bool /*autoGain*/) override {
        // No portable capture-effects API in miniaudio — documented no-op.
    }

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
        return _isReplaying.load() && _replaySampleRate > 0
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

        const double speed = self->_replaySpeedMilli.load() / 1000.0;
        int16_t* outSamples = (int16_t*)output;
        ma_uint64 srcFramesRead = 0;
        ma_result result;
        if (speed > 0.999 && speed < 1.001) {
            result = ma_decoder_read_pcm_frames(&self->_decoder, output,
                                                frameCount, &srcFramesRead);
            if (srcFramesRead < frameCount) {
                std::memset((uint8_t*)output + srcFramesRead * 2, 0,
                            (size_t)(frameCount - srcFramesRead) * 2);
            }
        } else {
            // Varispeed: read speed×frames and linearly resample into the
            // device buffer (pitch shifts with speed — documented).
            const ma_uint64 want =
                (ma_uint64)((double)frameCount * speed) + 2;
            std::vector<int16_t>& src = self->_speedScratch;
            if (src.size() < want) src.resize((size_t)want);
            result = ma_decoder_read_pcm_frames(&self->_decoder, src.data(),
                                                want, &srcFramesRead);
            const double step = srcFramesRead > 0
                ? (double)srcFramesRead / (double)frameCount
                : 0.0;
            for (ma_uint32 i = 0; i < frameCount; i++) {
                if (srcFramesRead == 0) {
                    outSamples[i] = 0;
                    continue;
                }
                const double pos = (double)i * step;
                size_t i0 = (size_t)pos;
                if (i0 >= (size_t)srcFramesRead) i0 = (size_t)srcFramesRead - 1;
                const size_t i1 = i0 + 1 < (size_t)srcFramesRead ? i0 + 1 : i0;
                const double frac = pos - (double)i0;
                outSamples[i] = (int16_t)((double)src[i0] +
                                          ((double)src[i1] - (double)src[i0]) *
                                              frac);
            }
        }
        self->_replayFramesPlayed.fetch_add((int64_t)srcFramesRead);

        // Volume applies after resampling, to the device buffer.
        const double volume = self->_replayVolumeMilli.load() / 1000.0;
        if (volume < 0.999) {
            for (ma_uint32 i = 0; i < frameCount; i++) {
                outSamples[i] = (int16_t)((double)outSamples[i] * volume);
            }
        }

        if (srcFramesRead > 0) {
            self->emitChunk(self->_replayPool, (const uint8_t*)output,
                            (size_t)frameCount * 2, self->_replaySampleRate,
                            /*isReplay=*/true);
        }
        if (result == MA_AT_END || srcFramesRead == 0) {
            self->_replayFinished.store(true);
        }
    }

    static void deviceNotification(const ma_device_notification* notification) {
        if (!notification || !notification->pDevice) return;
        auto* self =
            (VaniAudioDesktopImpl*)notification->pDevice->pUserData;
        if (!self) return;
        switch (notification->type) {
            case ma_device_notification_type_rerouted:
                self->emit_audioEvents(NITRO_VANI_AUDIO_AUDIOSESSIONEVENT_ROUTE_CHANGED);
                break;
            case ma_device_notification_type_interruption_began:
                self->emit_audioEvents(NITRO_VANI_AUDIO_AUDIOSESSIONEVENT_INTERRUPTION_BEGAN);
                break;
            case ma_device_notification_type_interruption_ended:
                self->emit_audioEvents(NITRO_VANI_AUDIO_AUDIOSESSIONEVENT_INTERRUPTION_ENDED);
                break;
            case ma_device_notification_type_stopped:
                // stopCapture() clears _isCapturing before uninit, so a stop
                // while still capturing means the device went away (unplug).
                // ponytail: miniaudio has no hot-plug-in event, so
                // deviceConnected is not reported on Windows/Linux.
                if (notification->pDevice == &self->_captureDevice &&
                    self->_isCapturing.load()) {
                    self->emit_audioEvents(NITRO_VANI_AUDIO_AUDIOSESSIONEVENT_DEVICE_DISCONNECTED);
                }
                break;
            default:
                break;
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
    std::atomic<int> _replaySpeedMilli{1000};
    std::atomic<int> _replayVolumeMilli{1000};
    std::vector<int16_t> _speedScratch; // audio-callback only
    int64_t _replaySampleRate = 0;
    ChunkPool _replayPool;

    // Device selection (guarded by _contextMutex).
    std::vector<ma_device_id> _knownCaptureIds;
    ma_device_id _selectedCaptureId{};
    bool _hasSelectedCapture = false;

    // Shared context
    std::mutex _contextMutex;
    ma_context _context{};
    bool _contextReady = false;
};

// Immortal: detached async/watcher threads capture `this`, so the singleton
// must outlive static destruction at process exit.
// Constructed inside the registrar below, never as a namespace-scope
// reference: __attribute__((constructor)) can run before dynamic initializers,
// which registered a null impl (NotInitialized on Android).

} // namespace

#if defined(_WIN32) || (defined(__linux__) && !defined(__ANDROID__))
#if defined(_MSC_VER)
static int _vani_audio_autoregister = (vani_audio_register_impl(new VaniAudioDesktopImpl()), 0);
#else
__attribute__((constructor)) static void _vani_audio_autoregister() {
    vani_audio_register_impl(new VaniAudioDesktopImpl());
}
#endif
#endif
