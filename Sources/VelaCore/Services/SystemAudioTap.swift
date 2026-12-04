import AudioToolbox
@preconcurrency import AVFoundation
import CoreAudio
import Darwin
import Foundation

/// Pure, allocation-safe PCM conversion and RMS helpers shared by the CoreAudio tap, microphone tap,
/// ScreenCaptureKit fallback, permission probe, and self-tests.
public enum MeetingAudioBufferMath {
    /// Downmixes a raw CoreAudio `AudioBufferList` (interleaved or non-interleaved Float32 / Int16)
    /// into a freshly owned, non-interleaved 1-channel Float32 `AVAudioPCMBuffer` (`floatChannelData![0]` always valid).
    ///
    /// - Parameters:
    ///   - list: Raw CoreAudio buffer list (valid only during the IOProc / tap callback).
    ///   - sourceFormat: Format reported by the tap or stream ( after any nominal sample-rate override ).
    ///   - skipping: Number of leading device input buffers to skip as fallback when channel-matching is ambiguous.
    ///   - firstChannelOnly: `true` for microphones (avoids halving gain on multi-input USB interfaces);
    ///     `false` for system audio (averages stereo L+R equally).
    public static func downmixToMono(
        _ list: UnsafePointer<AudioBufferList>,
        sourceFormat: AVAudioFormat,
        skipping: Int = 0,
        firstChannelOnly: Bool = false
    ) -> AVAudioPCMBuffer? {
        let sampleRate = sourceFormat.sampleRate
        guard sampleRate > 0 else { return nil }
        let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard !all.isEmpty else { return nil }

        let expectedChannels = max(1, Int(sourceFormat.channelCount))
        let isFloat32 = sourceFormat.commonFormat == .pcmFormatFloat32
        let isInt16 = sourceFormat.commonFormat == .pcmFormatInt16
        guard isFloat32 || isInt16 else { return nil }
        let sampleByteSize = isFloat32 ? MemoryLayout<Float>.size : MemoryLayout<Int16>.size

        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            return nil
        }

        if sourceFormat.isInterleaved || expectedChannels == 1 {
            // CoreAudio process taps append their interleaved stereo buffer AFTER any input streams
            // contributed by the output device (e.g. AirPods or USB monitor mics). Prefer the last
            // buffer matching the tap's channel count, falling back to `skipping`.
            let chosen: AudioBuffer? = all.last(where: {
                Int($0.mNumberChannels) == expectedChannels && $0.mData != nil && $0.mDataByteSize > 0
            }) ?? (skipping < all.count ? all[skipping] : all.last)

            guard let tapBuf = chosen, let rawData = tapBuf.mData, tapBuf.mDataByteSize > 0 else {
                return nil
            }
            let channels = max(1, Int(tapBuf.mNumberChannels))
            let bytesPerFrame = channels * sampleByteSize
            let frames = Int(tapBuf.mDataByteSize) / bytesPerFrame
            guard frames > 0,
                  let out = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
                  let dst = out.floatChannelData?[0] else {
                return nil
            }
            out.frameLength = AVAudioFrameCount(frames)
            let useChannels = firstChannelOnly ? 1 : channels
            let inv = 1.0 / Float(useChannels)

            if isFloat32 {
                let src = rawData.assumingMemoryBound(to: Float.self)
                if useChannels == 1 && channels == 1 {
                    memcpy(dst, src, frames * MemoryLayout<Float>.size)
                } else {
                    for i in 0..<frames {
                        var sum: Float = 0
                        let base = i * channels
                        for c in 0..<useChannels {
                            sum += src[base + c]
                        }
                        dst[i] = sum * inv
                    }
                }
            } else {
                let src = rawData.assumingMemoryBound(to: Int16.self)
                let scale: Float = inv / 32768.0
                for i in 0..<frames {
                    var sum: Float = 0
                    let base = i * channels
                    for c in 0..<useChannels {
                        sum += Float(src[base + c])
                    }
                    dst[i] = sum * scale
                }
            }
            return out
        } else {
            // Non-interleaved multi-channel: one AudioBuffer per channel.
            let start = (skipping + expectedChannels <= all.count)
                ? skipping
                : max(0, all.count - expectedChannels)
            let slice = Array(all[start..<min(all.count, start + expectedChannels)])
            guard let first = slice.first, first.mData != nil, first.mDataByteSize > 0 else {
                return nil
            }
            let frames = Int(first.mDataByteSize) / sampleByteSize
            guard frames > 0,
                  let out = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
                  let dst = out.floatChannelData?[0] else {
                return nil
            }
            out.frameLength = AVAudioFrameCount(frames)
            let useChannels = firstChannelOnly ? 1 : slice.count
            let inv = 1.0 / Float(useChannels)

            if isFloat32 {
                if useChannels == 1, let src = slice[0].mData {
                    memcpy(dst, src, frames * MemoryLayout<Float>.size)
                } else {
                    memset(dst, 0, frames * MemoryLayout<Float>.size)
                    for c in 0..<useChannels {
                        guard let raw = slice[c].mData else { continue }
                        let chFrames = min(frames, Int(slice[c].mDataByteSize) / MemoryLayout<Float>.size)
                        let src = raw.assumingMemoryBound(to: Float.self)
                        for i in 0..<chFrames {
                            dst[i] += src[i] * inv
                        }
                    }
                }
            } else {
                memset(dst, 0, frames * MemoryLayout<Float>.size)
                let scale: Float = inv / 32768.0
                for c in 0..<useChannels {
                    guard let raw = slice[c].mData else { continue }
                    let chFrames = min(frames, Int(slice[c].mDataByteSize) / MemoryLayout<Int16>.size)
                    let src = raw.assumingMemoryBound(to: Int16.self)
                    for i in 0..<chFrames {
                        dst[i] += Float(src[i]) * scale
                    }
                }
            }
            return out
        }
    }

    /// Converts any `AVAudioPCMBuffer` (including interleaved stereo where `floatChannelData` is `nil`)
    /// into a freshly owned non-interleaved Float32 1-channel mono `AVAudioPCMBuffer`.
    public static func toNonInterleavedMono(
        _ buffer: AVAudioPCMBuffer,
        firstChannelOnly: Bool = false
    ) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0 else { return nil }
        return downmixToMono(
            buffer.audioBufferList,
            sourceFormat: buffer.format,
            skipping: 0,
            firstChannelOnly: firstChannelOnly
        )
    }

    /// Computes RMS safely across both non-interleaved and interleaved PCM buffers.
    public static func computeRMS(from buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }

        if !buffer.format.isInterleaved, let channel0 = buffer.floatChannelData?[0] {
            let channels = max(1, Int(buffer.format.channelCount))
            if channels == 1 {
                var sumSquares: Float = 0
                for i in 0..<frames {
                    let s = channel0[i]
                    sumSquares += s * s
                }
                return sqrt(sumSquares / Float(frames))
            } else if let channelPtrs = buffer.floatChannelData {
                let inv = 1.0 / Float(channels)
                var sumSquares: Float = 0
                for i in 0..<frames {
                    var mixed: Float = 0
                    for c in 0..<channels { mixed += channelPtrs[c][i] }
                    let s = mixed * inv
                    sumSquares += s * s
                }
                return sqrt(sumSquares / Float(frames))
            }
        }

        // Fallback for interleaved Float32 / Int16 buffers where `floatChannelData` is nil
        guard let mono = toNonInterleavedMono(buffer, firstChannelOnly: false),
              let dst = mono.floatChannelData?[0] else {
            return 0
        }
        let n = Int(mono.frameLength)
        guard n > 0 else { return 0 }
        var sumSquares: Float = 0
        for i in 0..<n {
            let s = dst[i]
            sumSquares += s * s
        }
        return sqrt(sumSquares / Float(n))
    }
}

/// System-wide output audio via a Core Audio process tap (public API, macOS 14.2+).
///
/// Key guarantees (modeled on Yogurt's `SystemAudio`):
/// 1. Clocked by `kAudioHardwarePropertyDefaultOutputDevice` (actual call/media output — AirPods, earphones,
///    speakers — not alert sound effects), with `kAudioAggregateDeviceTapAutoStartKey: false` so the clock
///    never stalls during pauses in remote speech.
/// 2. Overrides the tap's `48 kHz` nominal format when Bluetooth hands-free headsets run the aggregate device
///    at `16 kHz`, preventing 3x speed distortion.
/// 3. Immediately downmixes interleaved stereo into an owned non-interleaved Float32 mono `AVAudioPCMBuffer`
///    inside the IOProc before CoreAudio recycles the callback buffer.
/// 4. Watches output-device switches and sample-rate changes mid-call so callers can seamlessly rebuild.
final class SystemAudioTap: @unchecked Sendable {
    struct TapError: Error, CustomStringConvertible {
        let stage: String
        let status: OSStatus
        var description: String { "\(stage) failed (OSStatus \(status))" }
    }

    private let queue = DispatchQueue(label: "com.local.vela.system-audio-tap", qos: .userInitiated)
    private let listenerQueue = DispatchQueue(label: "com.local.vela.system-audio-tap.events", qos: .utility)
    private let timedHandler: @Sendable (AVAudioPCMBuffer, UInt64?) -> Void
    private let onConfigurationChanged: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var isRunning = false

    convenience init(handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.init(onConfigurationChanged: nil) { buffer, _ in
            handler(buffer)
        }
    }

    init(
        onConfigurationChanged: (@Sendable () -> Void)? = nil,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, UInt64?) -> Void
    ) {
        self.onConfigurationChanged = onConfigurationChanged
        self.timedHandler = onBuffer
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
        let excluded = Self.velaProcessObjects()
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.uuid = UUID()
        description.name = "Vela Meeting Audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &newTap)
        guard status == noErr else { throw TapError(stage: "AudioHardwareCreateProcessTap", status: status) }
        tapID = newTap

        guard var asbd = Self.tapStreamDescription(tapID) else {
            throw TapError(stage: "kAudioTapPropertyFormat", status: kAudioHardwareUnspecifiedError)
        }
        let initialTapRate = asbd.mSampleRate

        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Vela Meeting Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]

        let outputDevice = Self.defaultOutputDevice()
        let outputUID = outputDevice.flatMap(Self.deviceUID)
        var tapStreamIndex = 0
        if let outputUID {
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
            tapStreamIndex = outputDevice.map(Self.inputStreamCount) ?? 0
        }
        let skip = tapStreamIndex

        var newAggregate = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &newAggregate)
        guard status == noErr else { throw TapError(stage: "AudioHardwareCreateAggregateDevice", status: status) }
        aggregateID = newAggregate

        // When Bluetooth headphones/AirPods activate their hands-free mic, the aggregate device runs at 16 kHz
        // while `kAudioTapPropertyFormat` still claims 48 kHz. Always trust the aggregate device's nominal rate.
        if let deviceRate = Self.nominalSampleRate(aggregateID), deviceRate > 0, deviceRate != asbd.mSampleRate {
            asbd.mSampleRate = deviceRate
        }
        let activeRate = asbd.mSampleRate

        guard let sourceFormat = AVAudioFormat(streamDescription: &asbd) else {
            throw TapError(stage: "AVAudioFormat(streamDescription:)", status: kAudioHardwareUnspecifiedError)
        }

        SystemAudioDiagnostics.update {
            $0.tapCreated = true
            $0.tapFormat = "\(sourceFormat)"
            $0.outputDeviceUID = outputUID
            $0.deviceInputStreams = skip
            $0.tapStreamIndex = skip
        }

        if let onChange = onConfigurationChanged {
            let capturedAgg = aggregateID
            let capturedTap = tapID
            let capturedOutputUID = outputUID

            watchProperty(on: capturedAgg, selector: kAudioDevicePropertyNominalSampleRate) {
                guard let newRate = Self.nominalSampleRate(capturedAgg), newRate != activeRate else { return }
                onChange()
            }
            watchProperty(on: capturedTap, selector: kAudioTapPropertyFormat) {
                guard let newTapRate = Self.tapStreamDescription(capturedTap)?.mSampleRate,
                      newTapRate > 0,
                      newTapRate != initialTapRate else { return }
                onChange()
            }
            watchProperty(on: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDefaultOutputDevice) {
                let currentUID = Self.defaultOutputDevice().flatMap(Self.deviceUID)
                guard currentUID != capturedOutputUID else { return }
                onChange()
            }
        }

        let timedHandler = self.timedHandler
        var newProc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&newProc, aggregateID, queue) { _, inInputData, inInputTime, _, _ in
            guard let monoBuffer = MeetingAudioBufferMath.downmixToMono(
                inInputData,
                sourceFormat: sourceFormat,
                skipping: skip,
                firstChannelOnly: false
            ) else {
                return
            }
            let hostTime: UInt64? = inInputTime.pointee.mFlags.contains(.hostTimeValid)
                ? inInputTime.pointee.mHostTime
                : nil
            Self.recordLevels(monoBuffer, streams: Int(inInputData.pointee.mNumberBuffers))
            timedHandler(monoBuffer, hostTime)
        }
        guard status == noErr, let proc = newProc else {
            throw TapError(stage: "AudioDeviceCreateIOProcIDWithBlock", status: status)
        }
        procID = proc

        status = AudioDeviceStart(aggregateID, proc)
        guard status == noErr else { throw TapError(stage: "AudioDeviceStart", status: status) }
        SystemAudioDiagnostics.update { $0.deviceStarted = true }
    }

    private func watchProperty(
        on objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        callback: @escaping @Sendable () -> Void
    ) {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            callback()
        }
        if AudioObjectAddPropertyListenerBlock(objectID, &address, listenerQueue, block) == noErr {
            listeners.append((objectID, address, block))
        }
    }

    private static func recordLevels(_ buffer: AVAudioPCMBuffer, streams: Int) {
        var peak: Float = 0
        if let channel = buffer.floatChannelData?[0] {
            let n = Int(buffer.frameLength)
            for i in 0..<n {
                peak = max(peak, abs(channel[i]))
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
        for (objectID, var address, block) in listeners {
            AudioObjectRemovePropertyListenerBlock(objectID, &address, listenerQueue, block)
        }
        listeners.removeAll()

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

    private static func velaProcessObjects() -> [AudioObjectID] {
        let me = getpid()
        var excluded = Set<AudioObjectID>()
        if let own = processObject(for: me) {
            excluded.insert(own)
        }
        for obj in allAudioProcessObjects() {
            let pid = pidOfProcessObject(obj)
            if pid == me || parentPID(of: pid) == me {
                excluded.insert(obj)
            }
        }
        return Array(excluded)
    }

    private static func allAudioProcessObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    private static func pidOfProcessObject(_ object: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        _ = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid)
        return pid
    }

    private static func parentPID(of pid: pid_t) -> pid_t {
        guard pid > 0 else { return 0 }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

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

    private static func tapStreamDescription(_ tap: AudioObjectID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd) == noErr,
              asbd.mSampleRate > 0 else { return nil }
        return asbd
    }

    private static func nominalSampleRate(_ device: AudioObjectID) -> Float64? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr,
              rate > 0 else { return nil }
        return rate
    }

    /// Queries the active media/call output device (`DefaultOutputDevice` — AirPods, earphones, speakers),
    /// falling back to `DefaultSystemOutputDevice` only if needed.
    private static func defaultOutputDevice() -> AudioDeviceID? {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var device = AudioDeviceID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
               device != kAudioObjectUnknown {
                return device
            }
        }
        return nil
    }

    private static func deviceUID(_ device: AudioDeviceID) -> String? {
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

    /// True while the active output device is playing audio for any process.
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
}
