import AVFoundation
import CoreAudio
import CoreAudioTapCompat
import Foundation

// CoreAudio process-tap setup adapted from Whytap v2.2.33,
// Sources/Sidekey/Meetings/CoreAudioSystemAudioSource.swift.
//
// MIT License
// Copyright (c) 2026 Maxim Butorin and Whytap contributors
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

enum MeetingCaptureError: LocalizedError {
    case microphoneDenied
    case microphoneUnavailable
    case systemAudioUnavailable(String, OSStatus)
    case unsupportedSystemAudio
    case requiresNewerSystem
    case noAudio

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return VoiceCopy.text("Разреши доступ к микрофону в настройках конфиденциальности macOS.", "Allow microphone access in macOS Privacy & Security settings.")
        case .microphoneUnavailable:
            return VoiceCopy.text("Не удалось открыть вход микрофона.", "Couldn't open the microphone input.")
        case let .systemAudioUnavailable(operation, status):
            return VoiceCopy.text("Не удалось открыть системный звук (\(operation), \(status)).", "Couldn't open system audio (\(operation), \(status)).")
        case .unsupportedSystemAudio:
            return VoiceCopy.text("Формат системного звука не поддерживается.", "The system audio format isn't supported.")
        case .requiresNewerSystem:
            return VoiceCopy.text("Для записи системного звука нужна macOS 14.4 или новее.", "Recording system audio requires macOS 14.4 or later.")
        case .noAudio:
            return VoiceCopy.text("Запись не содержит звуковых данных.", "The recording contains no audio.")
        }
    }
}

@MainActor
final class MeetingAudioCapture {
    private let microphone = AVAudioEngine()
    private let microphoneWriter: MeetingTrackWriter
    private let systemWriter: MeetingTrackWriter
    private var systemTap: AnyObject?
    private var hasMicrophoneTap = false
    private var microphoneObserver: NSObjectProtocol?

    init(directory: URL) {
        let start = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        microphoneWriter = MeetingTrackWriter(directory: directory, track: .microphone, epoch: start)
        systemWriter = MeetingTrackWriter(directory: directory, track: .system, epoch: start)
    }

    func start(onRouteChange: @escaping @Sendable () -> Void) throws {
        guard #available(macOS 14.4, *) else { throw MeetingCaptureError.requiresNewerSystem }
        let input = microphone.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw MeetingCaptureError.microphoneUnavailable
        }

        let writer = microphoneWriter
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, time in
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            // Capture the primary microphone channel (many headsets expose a second, silent channel).
            let samples = Array(UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength)))
            let hostTime = time.isHostTimeValid ? time.hostTime : nil
            writer.submit(samples, sampleRate: buffer.format.sampleRate, hostTime: hostTime)
        }
        hasMicrophoneTap = true
        do {
            try microphone.start()
            let tap = MeetingSystemAudioTap(writer: systemWriter)
            try tap.start(onRouteChange: onRouteChange)
            systemTap = tap
            microphoneObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: microphone, queue: nil
            ) { _ in onRouteChange() }
        } catch {
            releaseInputs()
            _ = microphoneWriter.finish()
            _ = systemWriter.finish()
            throw error
        }
    }

    func stop() async -> [MeetingTrackResult] {
        releaseInputs()
        let microphoneWriter = self.microphoneWriter
        let systemWriter = self.systemWriter
        return await Task.detached(priority: .utility) {
            [microphoneWriter.finish(), systemWriter.finish()]
        }.value
    }

    private func releaseInputs() {
        if let microphoneObserver {
            NotificationCenter.default.removeObserver(microphoneObserver)
            self.microphoneObserver = nil
        }
        if #available(macOS 14.4, *) {
            (systemTap as? MeetingSystemAudioTap)?.stop()
        }
        systemTap = nil
        if hasMicrophoneTap {
            microphone.inputNode.removeTap(onBus: 0)
            microphone.stop()
            hasMicrophoneTap = false
        }
    }
}

@available(macOS 14.4, *)
private final class MeetingSystemAudioTap {
    private let writer: MeetingTrackWriter
    private let ioQueue = DispatchQueue(label: "VorssaintVoice.MeetingAudio")
    private let routeQueue = DispatchQueue(label: "VorssaintVoice.MeetingAudio.Route")
    private var routeObserver: AudioObjectPropertyListenerBlock?
    private var tapID: AudioObjectID = 0
    private var aggregateID: AudioObjectID = 0
    private var ioProcID: AudioDeviceIOProcID?

    init(writer: MeetingTrackWriter) {
        self.writer = writer
    }

    deinit { stop() }

    func start(onRouteChange: @escaping @Sendable () -> Void) throws {
        let name = "Chota Meetings"
        var createdTap: AudioObjectID = 0
        let excluded = Self.currentProcessID().map { [NSNumber(value: $0)] } ?? []
        guard let tapUUID = createPrivateAudioTap(.monoGlobalExcluding, processes: excluded, deviceUID: nil,
                                                 name: name, muteBehavior: .unmuted, id: &createdTap) else {
            throw MeetingCaptureError.systemAudioUnavailable("Process Tap", kAudioHardwareUnspecifiedError)
        }
        tapID = createdTap

        do {
            let uid = try Self.defaultOutputUID()
            let device: [String: Any] = [
                kAudioAggregateDeviceNameKey: name,
                kAudioAggregateDeviceUIDKey: "VorssaintVoice.MeetingAudio.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID.uuidString
                ]]
            ]
            var aggregate: AudioObjectID = 0
            try Self.check(AudioHardwareCreateAggregateDevice(device as CFDictionary, &aggregate), "Aggregate Device")
            aggregateID = aggregate

            let tapFormat = try Self.get(aggregateOrTap: tapID, selector: kAudioTapPropertyFormat,
                                         scope: kAudioObjectPropertyScopeGlobal, initial: AudioStreamBasicDescription())
            let aggregateFormat = try Self.get(aggregateOrTap: aggregate, selector: kAudioDevicePropertyStreamFormat,
                                               scope: kAudioObjectPropertyScopeInput, initial: AudioStreamBasicDescription())
            // The aggregate drives callback cadence. The tap describes the actual bytes of its mono mix.
            let rate = aggregateFormat.mSampleRate
            guard rate.isFinite, rate > 0, tapFormat.mFormatID == kAudioFormatLinearPCM,
                  tapFormat.mBitsPerChannel == 32, tapFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  tapFormat.mChannelsPerFrame == 1 else {
                throw MeetingCaptureError.unsupportedSystemAudio
            }

            var ioProc: AudioDeviceIOProcID?
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, ioQueue) { [writer] _, input, time, _, _ in
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                guard let tapBuffer = buffers.last, tapBuffer.mNumberChannels == 1, let bytes = tapBuffer.mData else { return }
                let count = Int(tapBuffer.mDataByteSize) / MemoryLayout<Float>.size
                guard count > 0 else { return }
                let samples = Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Float.self), count: count))
                let hasHostTime = time.pointee.mFlags.contains(.hostTimeValid)
                writer.submit(samples, sampleRate: rate, hostTime: hasHostTime ? time.pointee.mHostTime : nil)
            }, "I/O callback")
            ioProcID = ioProc
            try Self.check(AudioDeviceStart(aggregate, ioProc), "Audio Device Start")

            var address = Self.defaultOutputAddress
            let observer: AudioObjectPropertyListenerBlock = { _, _ in onRouteChange() }
            if AudioObjectAddPropertyListenerBlock(Self.systemObject, &address, routeQueue, observer) == noErr {
                routeObserver = observer
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let routeObserver {
            var address = Self.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(Self.systemObject, &address, routeQueue, routeObserver)
            self.routeObserver = nil
        }
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        if aggregateID != 0 {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = 0
        }
        if tapID != 0 {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = 0
        }
    }

    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    private static var defaultOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutputUID() throws -> String {
        let output = try get(aggregateOrTap: systemObject, selector: kAudioHardwarePropertyDefaultOutputDevice,
                            scope: kAudioObjectPropertyScopeGlobal, initial: AudioObjectID(0))
        let uid = try get(aggregateOrTap: output, selector: kAudioDevicePropertyDeviceUID,
                         scope: kAudioObjectPropertyScopeGlobal, initial: nil as CFString?)
        guard let uid else { throw MeetingCaptureError.unsupportedSystemAudio }
        return uid as String
    }

    private static func currentProcessID() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var pid = getpid()
        var id: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func get<T>(aggregateOrTap device: AudioObjectID, selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope, initial: T) throws -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try withUnsafeMutablePointer(to: &value) { pointer in
            try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer), "Audio Property \(selector)")
        }
        return value
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw MeetingCaptureError.systemAudioUnavailable(operation, status) }
    }
}
