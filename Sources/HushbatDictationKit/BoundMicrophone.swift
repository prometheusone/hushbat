import AudioToolbox
import CoreAudio
import Foundation
@preconcurrency import AVFoundation

/// One input-only AUHAL per session. In particular there is no AVAudioEngine
/// output graph from which a Bluetooth format can leak into the input tap.
public final class BoundMicrophone {
    public let format: AVAudioFormat
    private let unit: AudioUnit
    private let device: AudioDeviceID
    private var pump: InputPump?

    public convenience init(_ selected: AudioInputCatalog.ResolvedDevice) throws {
        try self.init(inputDevice: selected.id, channels: selected.info.channels.count)
    }

    /// For an input-only HAL device that is not in the microphone list, such as an audio tap.
    public init(inputDevice: AudioDeviceID, channels: Int) throws {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        var instance: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &desc),
              AudioComponentInstanceNew(component, &instance) == noErr, let instance else {
            throw LocalFlowError.message("The Mac could not create a microphone input.")
        }
        do {
            // AUHAL bus 1 is capture. Disable playback (bus 0) before setting
            // CurrentDevice, then ask bus 1 for the selected hardware's format.
            try Self.set(instance, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1))
            try Self.set(instance, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0))
            try Self.set(instance, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, inputDevice)
            let hardware = try Self.hardware(instance)
            let client = try AudioInputDevice.captureFormat(hardware: hardware, channels: channels)
            try Self.set(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                         client.streamDescription.pointee)
            unit = instance
            device = inputDevice
            format = client
        } catch {
            AudioComponentInstanceDispose(instance)
            throw error
        }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else {
            throw LocalFlowError.message("Could not open the selected microphone (Core Audio \(status)). Check the input and try again.")
        }
    }

    private static func set<T: BitwiseCopyable>(_ unit: AudioUnit, _ property: AudioUnitPropertyID,
        _ scope: AudioUnitScope, _ bus: UInt32, _ value: T) throws {
        try withUnsafeBytes(of: value) { bytes in
            try check(AudioUnitSetProperty(unit, property, scope, bus, bytes.baseAddress!, UInt32(bytes.count)))
        }
    }

    private static func hardware(_ unit: AudioUnit) throws -> AudioStreamBasicDescription {
        var stream = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: stream))
        try check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &stream, &size))
        return stream
    }

    public func start(receive: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void,
                      failed: @escaping @Sendable (CaptureIncompleteReason) -> Void) throws {
        precondition(pump == nil)
        var capacity: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: capacity))
        try Self.check(AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice,
                                            kAudioUnitScope_Global, 0, &capacity, &size))
        let input = try InputPump(unit: unit, device: device, format: format, capacity: capacity,
                                  receive: receive, failed: failed)
        pump = input
        let callback = AURenderCallbackStruct(inputProc: { context, flags, timestamp, _, frames, _ in
            let input = Unmanaged<InputPump>.fromOpaque(context).takeUnretainedValue()
            return input.render(flags, timestamp, frames)
        }, inputProcRefCon: Unmanaged.passUnretained(input).toOpaque())
        do {
            try Self.set(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, callback)
            try Self.check(AudioUnitInitialize(unit))
            guard input.configuration(running: true) == .unaffected else {
                throw LocalFlowError.message("The selected microphone changed during setup. Try again.")
            }
            try Self.check(AudioOutputUnitStart(unit))
            input.monitor()
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        guard let pump else { return }
        AudioOutputUnitStop(unit)
        pump.stop()
        AudioUnitUninitialize(unit)
        self.pump = nil
    }

    deinit {
        stop()
        AudioComponentInstanceDispose(unit)
    }

    /// AUHAL produces into preallocated slots. Only the serial consumer does
    /// conversion, metering and delivery. A slot is reused only after consumption.
    private final class InputPump: @unchecked Sendable {
        private let unit: AudioUnit
        private let device: AudioDeviceID
        private let queue = DispatchQueue(label: "LocalFlow.pinned-input", qos: .userInitiated)
        private let ready: DispatchSourceUserDataAdd
        private let watchdog: DispatchSourceTimer
        private let receive: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void
        private let failed: @Sendable (CaptureIncompleteReason) -> Void
        private final class Slot {
            let pcm: AVAudioPCMBuffer
            var host: UInt64 = 0
            init(_ buffer: AVAudioPCMBuffer) { pcm = buffer }
        }
        private let slots: [Slot]
        private let available: DispatchSemaphore
        private var writer = 0 // AUHAL callback only
        private var reader = 0 // consumer queue only
        private var lastPacket = DispatchTime.now()
        private var ended = false

        init(unit: AudioUnit, device: AudioDeviceID, format: AVAudioFormat, capacity: UInt32,
             receive: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void,
             failed: @escaping @Sendable (CaptureIncompleteReason) -> Void) throws {
            self.unit = unit
            self.device = device
            self.receive = receive
            self.failed = failed
            let count = 32
            guard capacity > 0, UInt64(capacity) * UInt64(format.channelCount) <= 524_288 else {
                throw LocalFlowError.message("Unsupported microphone buffer size.")
            }
            slots = try (0..<count).map { _ in
                guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                    throw LocalFlowError.message("The microphone buffers could not be allocated.")
                }
                return Slot(pcm)
            }
            available = DispatchSemaphore(value: count)
            ready = DispatchSource.makeUserDataAddSource(queue: queue)
            watchdog = DispatchSource.makeTimerSource(queue: queue)
            ready.setEventHandler { [weak self] in self?.deliver() }
            watchdog.setEventHandler { [weak self] in self?.checkInput() }
            ready.activate()
            watchdog.activate()
        }

        func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                    _ stamp: UnsafePointer<AudioTimeStamp>, _ frames: UInt32) -> OSStatus {
            guard frames > 0 else { return noErr }
            guard stamp.pointee.mFlags.contains(.hostTimeValid) else {
                queue.async { self.end(.missingAudioTimestamp) }
                return noErr
            }
            let slot = slots[writer % slots.count]
            guard frames <= slot.pcm.frameCapacity, available.wait(timeout: .now()) == .success else {
                queue.async { self.end(.audioGap) }
                return noErr
            }
            slot.pcm.frameLength = frames
            let status = AudioUnitRender(unit, flags, stamp, 1, frames, slot.pcm.mutableAudioBufferList)
            guard status == noErr else {
                available.signal()
                queue.async { self.end(AudioInputCatalog.isAlive(self.device) ? .deviceConfigurationChanged : .deviceDisconnected) }
                return status
            }
            slot.host = stamp.pointee.mHostTime
            writer += 1
            ready.add(data: 1)
            return noErr
        }

        private func deliver() {
            for _ in 0..<ready.data {
                let slot = slots[reader % slots.count]
                if !ended {
                    lastPacket = .now()
                    receive(slot.pcm, AVAudioTime(hostTime: slot.host))
                }
                reader += 1
                available.signal()
            }
        }

        func configuration(running: Bool) -> ConfigurationNotice {
            var current = AudioDeviceID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout.size(ofValue: current))
            let bound = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                             kAudioUnitScope_Global, 0, &current, &size) == noErr && current == device
            let hw = try? hardware(unit)
            let client = slots[0].pcm.format
            return ConfigurationNotice(deviceAlive: AudioInputCatalog.isAlive(device), stillBound: bound,
                engineRunning: running, formatKept: hw?.mSampleRate == client.sampleRate &&
                    hw?.mChannelsPerFrame == client.channelCount)
        }

        func monitor() {
            watchdog.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        }

        private func checkInput() {
            guard !ended else { return }
            // Count callbacks, not signal amplitude. A quiet microphone is healthy.
            let recent = DispatchTime.now() <= lastPacket + .seconds(3)
            switch configuration(running: recent) {
            case .unaffected: break
            case .disconnected: end(.deviceDisconnected)
            case .changed:
                end(recent ? .deviceConfigurationChanged :
                    .conversionFailed("The selected microphone stopped delivering audio. Check the input and retry."))
            }
        }

        private func end(_ reason: CaptureIncompleteReason) {
            guard !ended else { return }
            ended = true
            failed(reason)
        }

        func stop() {
            watchdog.cancel()
            ready.cancel()
            // AudioOutputUnitStop has joined the producer. Cancelling a dispatch
            // source can discard pending notifications, so return those slots too.
            queue.sync {
                ended = true
                while reader < writer {
                    reader += 1
                    available.signal()
                }
            }
        }
    }
}

extension AudioInputDevice {
    /// The client uses all input channels. Explicit channel selection and the
    /// automatic strongest-input rule run downstream, before 16 kHz conversion.
    public static func captureFormat(hardware: AudioStreamBasicDescription, channels: Int) throws -> AVAudioFormat {
        // A USB audio interface exposes independent inputs. AVAudioFormat's channel-count
        // initializer cannot infer a speaker layout for four discrete channels.
        guard hardware.mSampleRate.isFinite, (8_000...384_000).contains(hardware.mSampleRate),
              (1...65535).contains(channels), channels == Int(hardware.mChannelsPerFrame),
              let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | hardware.mChannelsPerFrame) else {
            throw LocalFlowError.message("The selected microphone has no stable input format. Reconnect it or try again.")
        }
        return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hardware.mSampleRate,
                             interleaved: false, channelLayout: layout)
    }
}
