import AudioToolbox
@preconcurrency import AVFoundation
import CoreAudio
import Foundation

/// System-wide output audio via a Core Audio process tap (public API, macOS 14.2+).
///
/// A global stereo tap that excludes Vela's own process feeds a private aggregate device; an IOProc on that
/// device hands PCM buffers to `handler`. First use makes macOS show its "System Audio Recording" prompt (it
/// needs `NSAudioCaptureUsageDescription`). Nothing exists until `start()`, and `stop()` (also run from
/// `deinit`) destroys the IOProc, aggregate device, and tap in that order, so an idle app costs nothing.
///
/// Denied permission does not fail creation: macOS delivers zero-filled buffers, which callers detect via
/// `SystemAudioHealthEvaluator`.
final class SystemAudioTap: @unchecked Sendable {
    struct TapError: Error, CustomStringConvertible {
        let stage: String
        let status: OSStatus
        var description: String { "\(stage) failed (OSStatus \(status))" }
    }

    private let queue = DispatchQueue(label: "com.local.vela.system-audio-tap", qos: .userInitiated)
    private let handler: @Sendable (AVAudioPCMBuffer) -> Void
    private let lock = NSLock()
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var isRunning = false

    init(handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.handler = handler
    }

    deinit { stop() }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isRunning else { return }
        SystemAudioDiagnostics.reset()
        do {
            try startLocked()
            isRunning = true
        } catch {
            SystemAudioDiagnostics.update { $0.lastError = "\(error)" }
            teardownLocked()
            throw error
        }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        teardownLocked()
        isRunning = false
    }

    // MARK: - Setup

    private func startLocked() throws {
        let excluded: [AudioObjectID] = Self.processObject(for: ProcessInfo.processInfo.processIdentifier).map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.uuid = UUID()
        description.name = "Vela Meeting Audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &newTap)
        guard status == noErr else { throw TapError(stage: "AudioHardwareCreateProcessTap", status: status) }
        tapID = newTap

        guard let format = Self.tapFormat(tapID) else {
            throw TapError(stage: "kAudioTapPropertyFormat", status: kAudioHardwareUnspecifiedError)
        }
        SystemAudioDiagnostics.update { $0.tapCreated = true; $0.tapFormat = "\(format)" }

        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Vela Meeting Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        // The default output device supplies the clock, as in Apple's tap sample.
        // The tap's stream follows the output device's own input streams (AirPods, monitors with a mic, audio
        // interfaces), so the IOProc must skip those instead of assuming the tap is the first buffer.
        var tapStreamIndex = 0
        if let outputUID = Self.defaultOutputDeviceUID() {
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
            tapStreamIndex = Self.defaultOutputDevice().map(Self.inputStreamCount) ?? 0
        }
        let skip = tapStreamIndex
        SystemAudioDiagnostics.update {
            $0.outputDeviceUID = aggregate[kAudioAggregateDeviceMainSubDeviceKey] as? String
            $0.deviceInputStreams = skip
            $0.tapStreamIndex = skip
        }

        var newAggregate = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &newAggregate)
        guard status == noErr else { throw TapError(stage: "AudioHardwareCreateAggregateDevice", status: status) }
        aggregateID = newAggregate

        let handler = self.handler
        var newProc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&newProc, aggregateID, queue) { _, inInputData, _, _, _ in
            if let buffer = Self.copyBuffer(inInputData, format: format, skipping: skip) {
                Self.recordLevels(buffer, streams: Int(inInputData.pointee.mNumberBuffers))
                handler(buffer)
            }
        }
        guard status == noErr, let proc = newProc else { throw TapError(stage: "AudioDeviceCreateIOProcIDWithBlock", status: status) }
        procID = proc

        status = AudioDeviceStart(aggregateID, proc)
        guard status == noErr else { throw TapError(stage: "AudioDeviceStart", status: status) }
        SystemAudioDiagnostics.update { $0.deviceStarted = true }
    }

    private static func recordLevels(_ buffer: AVAudioPCMBuffer, streams: Int) {
        var peak: Float = 0
        if let channels = buffer.floatChannelData {
            let n = Int(buffer.frameLength)
            for c in 0..<Int(buffer.format.channelCount) {
                for i in 0..<n { peak = max(peak, abs(channels[c][i])) }
            }
        }
        let playing = isDefaultOutputPlaying()
        SystemAudioDiagnostics.update {
            $0.buffers += 1
            if peak > 0 { $0.nonSilentBuffers += 1 }
            $0.peak = max($0.peak, peak)
            $0.callbackStreams = streams
            $0.outputPlaying = playing
        }
    }

    /// Number of input streams a device contributes to the aggregate (0 for plain speakers).
    private static func inputStreamCount(_ device: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    private func teardownLocked() {
        if aggregateID != kAudioObjectUnknown, let proc = procID {
            AudioDeviceStop(aggregateID, proc)
            AudioDeviceDestroyIOProcID(aggregateID, proc)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: - Core Audio helpers

    private static func processObject(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static func tapFormat(_ tap: AudioObjectID) -> AVAudioFormat? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd) == noErr else { return nil }
        return AVAudioFormat(streamDescription: &asbd)
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func defaultOutputDeviceUID() -> String? {
        guard let device = defaultOutputDevice() else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    /// True while the default output device is playing audio for any process.
    static func isDefaultOutputPlaying() -> Bool {
        guard let device = defaultOutputDevice() else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    /// The IOProc buffer is only valid during the callback, so copy it into an owned AVAudioPCMBuffer.
    private static func copyBuffer(_ list: UnsafePointer<AudioBufferList>, format: AVAudioFormat, skipping: Int) -> AVAudioPCMBuffer? {
        let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        // Tap streams come after the output device's own input streams; fall back to the first if the count is off.
        let start = skipping < all.count ? skipping : 0
        let source = Array(all[start...])
        guard source.count > 0, bytesPerFrame > 0 else { return nil }
        let frames = AVAudioFrameCount(Int(source[0].mDataByteSize) / bytesPerFrame)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let destination = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for i in 0..<min(source.count, destination.count) {
            guard let src = source[i].mData, let dst = destination[i].mData else { continue }
            memcpy(dst, src, min(Int(source[i].mDataByteSize), Int(destination[i].mDataByteSize)))
        }
        return buffer
    }
}
