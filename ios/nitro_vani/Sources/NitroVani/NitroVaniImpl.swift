import Foundation
import AVFoundation
import Combine
import NitroVaniCpp

public class NitroVaniImpl: NSObject, HybridNitroVaniProtocol {
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var captureFormat: AVAudioFormat?
    private var _isCapturing = false
    private var _isCapturePaused = false
    private var _isReplaying = false
    private var isReplayPaused = false

    private var wavFile: FileHandle?
    private var captureSampleRate: Int64 = 0
    private var totalDataBytes: Int = 0

    public var isCapturing: Bool { return _isCapturing }
    public var isReplaying: Bool { return _isReplaying }

    private let _permissionSubject = CurrentValueSubject<MicPermissionStatus, Never>(.notDetermined)
    public var permissionStream: AnyPublisher<MicPermissionStatus, Never> {
        _permissionSubject.eraseToAnyPublisher()
    }

    private let _pcmSubject = PassthroughSubject<PcmChunk, Never>()
    public var pcmStream: AnyPublisher<PcmChunk, Never> {
        _pcmSubject.eraseToAnyPublisher()
    }

    private let _replaySubject = PassthroughSubject<PcmChunk, Never>()
    public var replayStream: AnyPublisher<PcmChunk, Never> {
        _replaySubject.eraseToAnyPublisher()
    }

    public var currentPermissionStatus: MicPermissionStatus {
        let status = AVAudioSession.sharedInstance().recordPermission
        print("[NitroVani-iOS] currentPermissionStatus: \(status.rawValue)")
        switch status {
        case .granted: return .granted
        case .denied: return .denied
        case .undetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    public func add(a: Double, b: Double) -> Double {
        return a + b
    }

    public func getGreeting(name: String) async throws -> String {
        return "Hello, \(name)!"
    }

    // MARK: - Permission

    public func checkPermission() async throws -> MicPermissionStatus {
        let status = AVAudioSession.sharedInstance().recordPermission
        print("[NitroVani-iOS] checkPermission status: \(status.rawValue)")
        switch status {
        case .granted: return .granted
        case .denied: return .denied
        case .undetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    public func requestPermission() async throws -> MicPermissionStatus {
        print("[NitroVani-iOS] requestPermission called")
        return try await withCheckedThrowingContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                print("[NitroVani-iOS] requestPermission result: \(granted)")
                let status: MicPermissionStatus = granted ? .granted : .denied
                self._permissionSubject.send(status)
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: - Capture

    public func startCapture(sampleRate: Int64, outputFile: String?) async throws -> Void {
        guard !_isCapturing else { 
            print("[NitroVani-iOS] startCapture: already capturing, returning")
            return 
        }

        print("[NitroVani-iOS] startCapture called with sampleRate: \(sampleRate), outputFile: \(outputFile ?? "nil")")

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try audioSession.setActive(true)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)

        captureFormat = format
        captureSampleRate = sampleRate
        totalDataBytes = 0

        if let filePath = outputFile, !filePath.isEmpty {
            let success = FileManager.default.createFile(atPath: filePath, contents: nil, attributes: nil)
            guard success else { 
                print("[NitroVani-iOS] Failed to create output file")
                throw NSError(domain: "NitroVani", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create output file"]) 
            }

            let wavFile = FileHandle(forWritingAtPath: filePath)
            writeWavHeader(wavFile!, sampleRate: Int(sampleRate), dataBytes: 0)
            self.wavFile = wavFile
        }

        _isCapturing = true
        _isCapturePaused = false
        self.audioEngine = engine

        let bufferSize: AVAudioFrameCount = 4096

        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: format) { [weak self] buffer, time in
            guard let self = self else { return }
            guard !self._isCapturePaused else { return }

            let frameCount = Int(buffer.frameLength)
            guard let channelData = buffer.floatChannelData?[0] else { return }

            let bytesPerSample = 2
            let dataBytes = frameCount * bytesPerSample

            let pcmPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: dataBytes)
            pcmPtr.withMemoryRebound(to: Int16.self, capacity: frameCount) { shortPtr in
                for i in 0..<frameCount {
                    let sample = Int16(channelData[i] * 32767)
                    shortPtr[i] = sample
                }
            }

            if let wav = self.wavFile {
                let data = Data(bytes: pcmPtr, count: dataBytes)
                wav.write(data)
                self.totalDataBytes += dataBytes
            }

            let chunk = PcmChunk(
                pcmData: pcmPtr,
                pcmDataLength: Int64(dataBytes),
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
                sampleRate: sampleRate
            )

            self._pcmSubject.send(chunk)
        }

        try engine.start()
        print("[NitroVani-iOS] startCapture success, engine started")
    }

    public func stopCapture() -> Void {
        guard _isCapturing else { return }

        _isCapturing = false
        _isCapturePaused = false

        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        captureFormat = nil

        if let wav = wavFile, totalDataBytes > 0 {
            wav.seek(toFileOffset: 0)
            writeWavHeader(wav, sampleRate: Int(captureSampleRate), dataBytes: totalDataBytes)
            wav.closeFile()
        }
        wavFile = nil
        totalDataBytes = 0
        print("[NitroVani-iOS] stopCapture complete")
    }

    public func pauseCapture() -> Void {
        guard _isCapturing else { return }
        _isCapturePaused = true
    }

    public func resumeCapture() -> Void {
        guard _isCapturing else { return }
        _isCapturePaused = false
    }

    // MARK: - Replay

    public func startReplay(filePath: String) async throws -> Void {
        guard !_isReplaying else { 
            print("[NitroVani-iOS] startReplay: already replaying, returning")
            return 
        }
        guard FileManager.default.fileExists(atPath: filePath) else {
            print("[NitroVani-iOS] startReplay file not found: \(filePath)")
            throw NSError(domain: "NitroVani", code: 2, userInfo: [NSLocalizedDescriptionKey: "Replay file not found: \(filePath)"])
        }
        print("[NitroVani-iOS] startReplay called with filePath: \(filePath)")

        let url = URL(fileURLWithPath: filePath)
        print("[NitroVani-iOS] startReplay: creating AVAudioFile")
        let audioFile = try AVAudioFile(forReading: url)
        print("[NitroVani-iOS] startReplay: audioFile format: \(audioFile.processingFormat)")
        let format = audioFile.processingFormat

        print("[NitroVani-iOS] startReplay: setting up audio session")
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playback, mode: .default)
        try audioSession.setActive(true)
        print("[NitroVani-iOS] startReplay: audio session active")

        print("[NitroVani-iOS] startReplay: creating engine and player")
        let engine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        print("[NitroVani-iOS] startReplay: engine configured")

        _isReplaying = true
        isReplayPaused = false
        self.audioEngine = engine
        self.playerNode = playerNode

        print("[NitroVani-iOS] startReplay: scheduling file")
        playerNode.scheduleFile(audioFile, at: nil) { [weak self] in
            self?._isReplaying = false
            self?.isReplayPaused = false
            self?.playerNode = nil
            print("[NitroVani-iOS] startReplay: playback completed")
        }

        print("[NitroVani-iOS] startReplay: starting engine")
        try engine.start()
        playerNode.play()
        print("[NitroVani-iOS] startReplay success, playing")
    }

    public func stopReplay() -> Void {
        guard _isReplaying else { return }

        _isReplaying = false
        isReplayPaused = false

        playerNode?.stop()
        audioEngine?.stop()

        playerNode = nil
        audioEngine = nil
        print("[NitroVani-iOS] stopReplay complete")
    }

    public func pauseReplay() -> Void {
        guard _isReplaying else { return }
        isReplayPaused = true
        playerNode?.pause()
    }

    public func resumeReplay() -> Void {
        guard _isReplaying else { return }
        isReplayPaused = false
        playerNode?.play()
    }

    // MARK: - WAV Helpers

    private func writeWavHeader(_ file: FileHandle, sampleRate: Int, dataBytes: Int) {
        let byteRate = sampleRate * 2
        let chunkSize = UInt32(dataBytes + 36)
        let subchunk2Size = UInt32(dataBytes)

        var header = Data()

        header.append(contentsOf: "RIFF".utf8)
        header.append(contentsOf: withUnsafeBytes(of: chunkSize.littleEndian) { Data($0) })
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        header.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: Int16(1).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: Int16(1).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt32(byteRate).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: Int16(2).littleEndian) { Data($0) })
        header.append(contentsOf: withUnsafeBytes(of: Int16(16).littleEndian) { Data($0) })
        header.append(contentsOf: "data".utf8)
        header.append(contentsOf: withUnsafeBytes(of: subchunk2Size.littleEndian) { Data($0) })

        file.write(header)
        file.seekToEndOfFile()
    }
}
