import AVFoundation
import Combine
import Foundation
#if os(macOS)
import AudioToolbox
import CoreAudio
#endif

/// Native implementation of HybridVaniAudioProtocol (iOS + macOS).
/// Single source: macos/Classes and both SPM Sources dirs symlink here.
///
/// Capture: AVAudioEngine input tap → AVAudioConverter to 16-bit mono PCM at
/// the *requested* sample rate (the hardware rate is usually 44.1/48 kHz).
/// Replay: AVAudioPlayerNode with a tap on its output feeding replayStream.
/// No file writing here — WAV files are owned by the shared C++ VaniProcessor.
///
/// Buffer lifetime: emitted PcmChunk.pcmData pointers come from a bounded
/// rotating pool. The Nitro bridge keeps zero-copy buffers native-owned with
/// no per-chunk release callback, so the pool bounds memory while giving Dart
/// consumers seconds to read a chunk before its slot is reused.
final class ChunkBufferPool {
    private static let slotCount = 128
    private static let minSlotCapacity = 16384
    private var slots: [(pointer: UnsafeMutablePointer<UInt8>?, capacity: Int)] =
        Array(repeating: (nil, 0), count: ChunkBufferPool.slotCount)
    private var retiredPointers: [UnsafeMutablePointer<UInt8>] = []
    private var nextSlot = 0
    private let lock = NSLock()

    func acquire(_ bytes: Int) -> UnsafeMutablePointer<UInt8> {
        lock.lock()
        defer { lock.unlock() }
        let index = nextSlot % ChunkBufferPool.slotCount
        nextSlot += 1
        if slots[index].capacity < bytes {
            if let old = slots[index].pointer {
                // Keep old allocations alive until pool teardown so an
                // older zero-copy Data/Uint8List view never hits UAF on growth.
                retiredPointers.append(old)
            }
            let allocBytes = max(bytes, ChunkBufferPool.minSlotCapacity)
            slots[index] = (
                UnsafeMutablePointer<UInt8>.allocate(capacity: allocBytes),
                allocBytes
            )
        }
        return slots[index].pointer!
    }

    deinit {
        for slot in slots { slot.pointer?.deallocate() }
        for old in retiredPointers { old.deallocate() }
    }
}

/// A value guarded by its own lock, so audio-tap and pump threads can read
/// state flags without contending on (or racing past) `stateLock`.
final class Locked<T> {
    private var stored: T
    private let lock = NSLock()
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

@objc(VaniAudioImpl)
public class VaniAudioImpl: NSObject, HybridVaniAudioProtocol, VaniAudioImplementationProvider {

    /// The bridge finds this provider on first use, including under DartNative
    /// where no Flutter plugin registrar runs.
    public static func registerVaniAudioImplementation() {
        VaniAudioRegistry.register(VaniAudioImpl())
    }

    private let pcmPool = ChunkBufferPool()
    private let replayPool = ChunkBufferPool()

    private let stateLock = NSLock()

    // Capture state
    private var captureEngine: AVAudioEngine?
    private var captureConverter: AVAudioConverter?
    private let _isCapturing = Locked(false)
    private let _isCapturePaused = Locked(false)

    // Replay state
    private var replayEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private let currentPlaybackSessionId = Locked<UUID?>(nil)
    private let _isReplaying = Locked(false)
    private let _isReplayPaused = Locked(false)
    private let replayPumpQueue = DispatchQueue(label: "dev.shreeman.nitro_vani.replay")
    private var currentPumpContext: ReplayPumpContext?

    // Playback position = replayBaseFrame (start/seek target) + the player
    // node's own sample clock. Completion counting is NOT used for position —
    // completions can arrive late and are now consumption-based.
    private let positionLock = NSLock()
    private var replayBaseFrame: Int64 = 0
    private var replayLastKnownFrame: Int64 = 0
    private var replayFileSampleRate: Double = 0

    private let _pcmSubject = PassthroughSubject<PcmChunk, Never>()
    private let _replaySubject = PassthroughSubject<PcmChunk, Never>()
    private let _audioEventsSubject = PassthroughSubject<AudioSessionEvent, Never>()

    // Player options (apply to the active and future replays).
    private var replaySpeedValue: Double = 1.0
    private var replayVolumeValue: Double = 1.0
    private var timePitchNode: AVAudioUnitTimePitch?

    // Capture options.
    private var selectedInputUid: String?
    private var wantVoiceProcessing = false

    private var observers: [NSObjectProtocol] = []

    public override init() {
        super.init()
        let center = NotificationCenter.default
        #if os(iOS)
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil,
            queue: nil
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey]
                    as? UInt,
                  let kind = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }
            self?._audioEventsSubject.send(
                kind == .began ? .interruptionBegan : .interruptionEnded)
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil,
            queue: nil
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey]
                as? UInt ?? 0
            switch AVAudioSession.RouteChangeReason(rawValue: raw) {
            case .newDeviceAvailable:
                self?._audioEventsSubject.send(.deviceConnected)
            case .oldDeviceUnavailable:
                self?._audioEventsSubject.send(.deviceDisconnected)
            default:
                self?._audioEventsSubject.send(.routeChanged)
            }
        })
        #elseif os(macOS)
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil,
            queue: nil
        ) { [weak self] _ in
            self?._audioEventsSubject.send(.routeChanged)
        })
        #endif
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    public var isCapturing: Bool { _isCapturing.value }
    public var isReplaying: Bool { _isReplaying.value }

    public var replayPositionMs: Int64 {
        guard _isReplaying.value, replayFileSampleRate > 0 else { return 0 }
        positionLock.lock()
        defer { positionLock.unlock() }
        if let player = playerNode,
           let nodeTime = player.lastRenderTime,
           let playerTime = player.playerTime(forNodeTime: nodeTime) {
            replayLastKnownFrame = replayBaseFrame + playerTime.sampleTime
        }
        return Int64(Double(replayLastKnownFrame) / replayFileSampleRate * 1000)
    }

    public var pcmStream: AnyPublisher<PcmChunk, Never> {
        _pcmSubject.eraseToAnyPublisher()
    }

    public var replayStream: AnyPublisher<PcmChunk, Never> {
        _replaySubject.eraseToAnyPublisher()
    }

    public var audioEvents: AnyPublisher<AudioSessionEvent, Never> {
        _audioEventsSubject.eraseToAnyPublisher()
    }

    // MARK: - Player options

    public func setReplaySpeed(speed: Double) async throws {
        setReplaySpeedBlocking(speed)
    }

    private func setReplaySpeedBlocking(_ speed: Double) {
        stateLock.lock()
        defer { stateLock.unlock() }
        replaySpeedValue = min(max(speed, 0.5), 2.0)
        timePitchNode?.rate = Float(replaySpeedValue)
        timePitchNode?.bypass = abs(replaySpeedValue - 1.0) < 0.01
    }

    public func setReplayVolume(volume: Double) {
        stateLock.lock()
        defer { stateLock.unlock() }
        replayVolumeValue = min(max(volume, 0.0), 1.0)
        playerNode?.volume = Float(replayVolumeValue)
    }

    // MARK: - Devices & capture options

    public func getInputDevices() async throws -> AudioDeviceList {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let inputs = session.availableInputs ?? []
        let currentUid = session.currentRoute.inputs.first?.uid
        let defaultIndex =
            inputs.firstIndex { $0.uid == currentUid } ?? (inputs.isEmpty ? -1 : 0)
        return AudioDeviceList(
            ids: inputs.map { $0.uid },
            names: inputs.map { $0.portName },
            defaultIndex: Int64(defaultIndex)
        )
        #else
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInMicrophone, .externalUnknown],
            mediaType: .audio,
            position: .unspecified
        )
        let devices = discovery.devices
        let defaultUid = AVCaptureDevice.default(for: .audio)?.uniqueID
        let defaultIndex =
            devices.firstIndex { $0.uniqueID == defaultUid }
                ?? (devices.isEmpty ? -1 : 0)
        return AudioDeviceList(
            ids: devices.map { $0.uniqueID },
            names: devices.map { $0.localizedName },
            defaultIndex: Int64(defaultIndex)
        )
        #endif
    }

    public func setInputDevice(deviceId: String) async throws {
        setInputDeviceBlocking(deviceId)
    }

    private func setInputDeviceBlocking(_ deviceId: String) {
        stateLock.lock()
        defer { stateLock.unlock() }
        selectedInputUid = deviceId.isEmpty ? nil : deviceId
    }

    public func setCaptureProcessing(
        noiseSuppression: Bool, echoCancellation: Bool, autoGain: Bool
    ) {
        // Apple exposes one combined voice-processing mode.
        stateLock.lock()
        defer { stateLock.unlock() }
        wantVoiceProcessing = noiseSuppression || echoCancellation || autoGain
    }

    #if os(macOS)
    private func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var uidCF = uid as CFString
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &uidCF) { uidPtr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), uidPtr, &size, &deviceID
            )
        }
        return status == noErr && deviceID != 0 ? deviceID : nil
    }
    #endif

    // MARK: - Capture

    public func startCapture(sampleRate: Int64) async throws {
        try startCaptureBlocking(sampleRate: sampleRate)
    }

    // Synchronous body: NSLock must not be used directly in async contexts
    // (Swift 6 error). Nothing here suspends while the lock is held.
    private func startCaptureBlocking(sampleRate: Int64) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !_isCapturing.value else { return }

        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw NSError(
                domain: "NitroVani", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Microphone permission not granted"]
            )
        }

        #if os(iOS)
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(
            .playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth]
        )
        try audioSession.setActive(true)
        #endif

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        // Selected input device (set before reading the hardware format).
        #if os(iOS)
        if let uid = selectedInputUid {
            let session = AVAudioSession.sharedInstance()
            if let port = session.availableInputs?.first(where: { $0.uid == uid }) {
                try? session.setPreferredInput(port)
            }
        }
        #elseif os(macOS)
        if let uid = selectedInputUid,
           let deviceID = audioDeviceID(forUID: uid),
           let unit = inputNode.audioUnit {
            var device = deviceID
            AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global, 0, &device,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }
        #endif

        // Combined NS/AEC/AGC — Apple's voice-processing mode (best effort).
        if wantVoiceProcessing {
            try? inputNode.setVoiceProcessingEnabled(true)
        }

        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw NSError(
                domain: "NitroVani", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "No audio input device available"]
            )
        }

        guard
            let outFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate),
                channels: 1, interleaved: true
            ),
            let converter = AVAudioConverter(from: hwFormat, to: outFormat)
        else {
            throw NSError(
                domain: "NitroVani", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Unsupported capture sample rate: \(sampleRate)"]
            )
        }

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) {
            [weak self] buffer, _ in
            guard let self, self._isCapturing.value, !self._isCapturePaused.value else { return }
            self.convertAndEmit(
                buffer: buffer, converter: converter, outFormat: outFormat,
                subject: self._pcmSubject, chunkSampleRate: sampleRate,
                pool: self.pcmPool
            )
        }

        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw error
        }

        captureEngine = engine
        captureConverter = converter
        _isCapturePaused.value = false
        _isCapturing.value = true
    }

    public func stopCapture() async throws {
        stopCaptureBlocking()
    }

    private func stopCaptureBlocking() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard _isCapturing.value else { return }

        _isCapturing.value = false
        _isCapturePaused.value = false
        captureEngine?.inputNode.removeTap(onBus: 0)
        captureEngine?.stop()
        captureEngine = nil
        captureConverter = nil
    }

    public func pauseCapture() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard _isCapturing.value else { return }
        _isCapturePaused.value = true
    }

    public func resumeCapture() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard _isCapturing.value else { return }
        _isCapturePaused.value = false
    }

    // MARK: - Replay

    public func startReplay(filePath: String) async throws {
        try startReplayBlocking(filePath: filePath)
    }

    private func startReplayBlocking(filePath: String) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !_isReplaying.value else { return }

        guard FileManager.default.fileExists(atPath: filePath) else {
            throw NSError(
                domain: "NitroVani", code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Replay file not found: \(filePath)"]
            )
        }

        // WAV only, matching the spec and the Android/desktop backends —
        // other formats go through VaniProcessor.transcodeToWav first.
        let magic = FileHandle(forReadingAtPath: filePath)?.readData(ofLength: 12) ?? Data()
        guard magic.count == 12,
              String(decoding: magic.prefix(4), as: UTF8.self) == "RIFF",
              String(decoding: magic.suffix(4), as: UTF8.self) == "WAVE"
        else {
            throw NSError(
                domain: "NitroVani", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Not a WAV file: \(filePath)"]
            )
        }

        let url = URL(fileURLWithPath: filePath)
        let audioFile = try AVAudioFile(forReading: url)
        let format = audioFile.processingFormat

        #if os(iOS)
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playback, mode: .default)
        try audioSession.setActive(true)
        #endif

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = Float(replaySpeedValue)
        timePitch.bypass = abs(replaySpeedValue - 1.0) < 0.01
        player.volume = Float(replayVolumeValue)
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)

        let fileSampleRate = Int64(format.sampleRate)
        let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: format.sampleRate,
            channels: 1, interleaved: true
        )
        let converter = outFormat.flatMap { AVAudioConverter(from: format, to: $0) }

        let sessionId = UUID()
        currentPlaybackSessionId.value = sessionId

        do {
            try engine.start()
        } catch {
            currentPlaybackSessionId.value = nil
            throw error
        }

        replayEngine = engine
        playerNode = player
        timePitchNode = timePitch
        _isReplayPaused.value = false
        _isReplaying.value = true
        positionLock.lock()
        replayBaseFrame = 0
        replayLastKnownFrame = 0
        replayFileSampleRate = format.sampleRate
        positionLock.unlock()
        player.play()

        // Buffer pump: read → scheduleBuffer(.dataPlayedBack) → on played,
        // emit the decoded chunk and schedule the next read. Two buffers stay
        // queued so playback never starves. All pump state lives on
        // replayPumpQueue; completion handlers only dispatch there, so they
        // never block AVAudioPlayerNode's completion queue (the documented
        // stop()-from-completion deadlock).
        let context = ReplayPumpContext(
            sessionId: sessionId,
            audioFile: audioFile,
            player: player,
            converter: converter,
            outFormat: outFormat,
            fileSampleRate: fileSampleRate
        )
        currentPumpContext = context
        replayPumpQueue.async {
            for _ in 0..<ReplayPumpContext.queueDepth {
                self.pumpNextReplayBuffer(context)
            }
        }
    }

    /// Immutable per-session pump inputs.
    private final class ReplayPumpContext {
        /// ~1 s of pre-rolled audio at 16 kHz (4 × 4096 frames) — late
        /// completions must never be able to drain the queue.
        static let queueDepth = 4

        let sessionId: UUID
        let audioFile: AVAudioFile
        let player: AVAudioPlayerNode
        let converter: AVAudioConverter?
        let outFormat: AVAudioFormat?
        let fileSampleRate: Int64
        var outstanding = 0 // buffers scheduled, not yet consumed (pump queue only)
        var reachedEnd = false // pump queue only
        var framesScheduled: Int64 = 0 // pump queue only
        var endWatchTicks = 0 // pump queue only

        init(
            sessionId: UUID, audioFile: AVAudioFile, player: AVAudioPlayerNode,
            converter: AVAudioConverter?, outFormat: AVAudioFormat?,
            fileSampleRate: Int64
        ) {
            self.sessionId = sessionId
            self.audioFile = audioFile
            self.player = player
            self.converter = converter
            self.outFormat = outFormat
            self.fileSampleRate = fileSampleRate
        }
    }

    /// Runs on replayPumpQueue only.
    private func pumpNextReplayBuffer(_ context: ReplayPumpContext) {
        guard _isReplaying.value, currentPlaybackSessionId.value == context.sessionId,
              !context.reachedEnd
        else { return }

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: context.audioFile.processingFormat, frameCapacity: 4096
        ) else { return }
        do {
            try context.audioFile.read(into: buffer)
        } catch {
            buffer.frameLength = 0
        }

        if buffer.frameLength == 0 {
            context.reachedEnd = true
            finishReplayIfDrained(context)
            return
        }

        // Under stateLock: a node detached by teardownReplayLocked() raises an
        // ObjC exception (abort) on scheduleBuffer/lastRenderTime.
        stateLock.lock()
        defer { stateLock.unlock() }
        guard currentPlaybackSessionId.value == context.sessionId else { return }
        context.outstanding += 1
        context.framesScheduled += Int64(buffer.frameLength)
        context.player.scheduleBuffer(
            buffer, completionCallbackType: .dataConsumed
        ) { [weak self] _ in
            self?.replayPumpQueue.async {
                guard let self else { return }
                context.outstanding -= 1
                if self._isReplaying.value,
                   self.currentPlaybackSessionId.value == context.sessionId,
                   !self._isReplayPaused.value,
                   let converter = context.converter,
                   let outFormat = context.outFormat {
                    self.convertAndEmit(
                        buffer: buffer, converter: converter, outFormat: outFormat,
                        subject: self._replaySubject,
                        chunkSampleRate: context.fileSampleRate,
                        pool: self.replayPool
                    )
                }
                self.pumpNextReplayBuffer(context)
                self.finishReplayIfDrained(context)
            }
        }
    }

    /// Runs on replayPumpQueue only. Once the file is fully read and every
    /// buffer consumed, waits for the player clock to reach the scheduled
    /// total (consumption runs ~1 s ahead of the speaker) before teardown.
    private func finishReplayIfDrained(_ context: ReplayPumpContext) {
        guard context.reachedEnd, context.outstanding <= 0 else { return }

        // Same detached-node hazard as in pumpNextReplayBuffer: a stale
        // session's completions can arrive after stop/seek tore it down.
        stateLock.lock()
        guard currentPlaybackSessionId.value == context.sessionId else {
            stateLock.unlock()
            return
        }
        let playedFrames: Int64
        if let nodeTime = context.player.lastRenderTime,
           let playerTime = context.player.playerTime(forNodeTime: nodeTime) {
            playedFrames = playerTime.sampleTime
        } else {
            playedFrames = context.framesScheduled
        }
        stateLock.unlock()
        context.endWatchTicks += 1
        // 100 ms polls; cap prevents a paused-at-EOF session from spinning
        // forever (stop/seek still tear it down via their own paths).
        if playedFrames < context.framesScheduled && context.endWatchTicks < 150 {
            replayPumpQueue.asyncAfter(deadline: .now() + .milliseconds(100)) {
                [weak self] in
                guard let self,
                      self.currentPlaybackSessionId.value == context.sessionId
                else { return }
                self.finishReplayIfDrained(context)
            }
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            defer { self.stateLock.unlock() }
            guard self.currentPlaybackSessionId.value == context.sessionId else { return }
            self.teardownReplayLocked()
        }
    }

    public func stopReplay() async throws {
        stopReplayBlocking()
    }

    private func stopReplayBlocking() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard _isReplaying.value else { return }
        teardownReplayLocked()
    }

    public func seekReplay(positionMs: Int64) async throws {
        seekReplayBlocking(positionMs)
    }

    private func seekReplayBlocking(_ positionMs: Int64) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard _isReplaying.value, let oldContext = currentPumpContext,
              let player = playerNode
        else { return }

        let audioFile = oldContext.audioFile
        let rate = audioFile.processingFormat.sampleRate
        var frame = AVAudioFramePosition(Double(max(positionMs, 0)) / 1000.0 * rate)
        frame = min(frame, audioFile.length)

        // New session: queued buffers are dropped and the old pump's
        // completions become no-ops via the session guard.
        let sessionId = UUID()
        currentPlaybackSessionId.value = sessionId
        let newContext = ReplayPumpContext(
            sessionId: sessionId,
            audioFile: audioFile,
            player: player,
            converter: oldContext.converter,
            outFormat: oldContext.outFormat,
            fileSampleRate: oldContext.fileSampleRate
        )
        currentPumpContext = newContext
        positionLock.lock()
        replayBaseFrame = Int64(frame)
        replayLastKnownFrame = Int64(frame)
        positionLock.unlock()

        let wasPaused = _isReplayPaused.value
        player.stop() // drops scheduled buffers; engine keeps running
        audioFile.framePosition = frame
        replayPumpQueue.async {
            for _ in 0..<ReplayPumpContext.queueDepth {
                self.pumpNextReplayBuffer(newContext)
            }
        }
        if !wasPaused { player.play() }
    }

    public func pauseReplay() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard _isReplaying.value else { return }
        _isReplayPaused.value = true
        playerNode?.pause()
    }

    public func resumeReplay() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard _isReplaying.value else { return }
        _isReplayPaused.value = false
        playerNode?.play()
    }

    /// Must be called with stateLock held.
    private func teardownReplayLocked() {
        _isReplaying.value = false
        _isReplayPaused.value = false
        currentPlaybackSessionId.value = nil
        currentPumpContext = nil
        playerNode?.stop()
        replayEngine?.stop()
        playerNode = nil
        timePitchNode = nil
        replayEngine = nil
    }

    // MARK: - Conversion

    /// Converts a float32 hardware-format buffer to 16-bit mono PCM at the
    /// converter's output rate and emits it as a zero-copy PcmChunk whose
    /// buffer comes from [pool] (see ChunkBufferPool lifetime notes).
    private func convertAndEmit(
        buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        outFormat: AVAudioFormat,
        subject: PassthroughSubject<PcmChunk, Never>,
        chunkSampleRate: Int64,
        pool: ChunkBufferPool
    ) {
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity)
        else { return }

        var consumed = false
        let status = converter.convert(to: outBuffer, error: nil) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, outBuffer.frameLength > 0,
              let samples = outBuffer.int16ChannelData?[0]
        else { return }

        let frameCount = Int(outBuffer.frameLength)
        let byteCount = frameCount * 2
        let pcmPtr = pool.acquire(byteCount)
        pcmPtr.withMemoryRebound(to: Int16.self, capacity: frameCount) { dst in
            dst.update(from: samples, count: frameCount)
        }

        subject.send(
            PcmChunk(
                pcmData: pcmPtr,
                pcmDataLength: Int64(byteCount),
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
                sampleRate: chunkSampleRate
            )
        )
    }
}
