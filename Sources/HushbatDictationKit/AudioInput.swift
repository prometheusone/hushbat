import Foundation
import CoreAudio
import AudioToolbox

/// Channel numbers match the one-based labels used by audio interfaces.
public enum AudioInputChannel: Codable, Equatable, Hashable, Sendable {
    case automatic
    case number(Int)
}

public struct AudioInputSelection: Codable, Equatable, Hashable, Sendable {
    public var deviceUID: String?
    public var channel: AudioInputChannel

    public init(deviceUID: String? = nil, channel: AudioInputChannel = .automatic) {
        self.deviceUID = deviceUID
        self.channel = channel
    }

    public static let systemDefault = AudioInputSelection()

    /// Both preflight and the final hardware lookup use exactly the same selection.
    /// Only an unpinned selection may follow a change of system input.
    public func resolve(in devices: [AudioInputDevice]) throws -> AudioInputDevice {
        guard let device = devices.first(where: { deviceUID == nil ? $0.isSystemDefault : $0.uid == deviceUID }),
              !device.channels.isEmpty else {
            throw LocalFlowError.message("The selected microphone is unavailable. Reconnect it or choose another input.")
        }
        if case .number(let number) = channel,
           !device.channels.contains(where: { $0.number == number }) {
            throw LocalFlowError.message("Input channel \(number) is unavailable on \(device.name). Choose another channel.")
        }
        return device
    }
}

public struct AudioInputChannelInfo: Equatable, Identifiable, Sendable {
    public let number: Int
    public let name: String
    public var id: Int { number }

    public init(number: Int, name: String) {
        self.number = number
        self.name = name
    }
}

public struct AudioInputDevice: Equatable, Identifiable, Sendable {
    public let uid: String
    public let name: String
    public let channels: [AudioInputChannelInfo]
    public let isSystemDefault: Bool
    public var id: String { uid }

    public init(uid: String, name: String, channels: [AudioInputChannelInfo], isSystemDefault: Bool) {
        self.uid = uid
        self.name = name
        self.channels = channels
        self.isSystemDefault = isSystemDefault
    }

    /// Input metadata only. Speaker changes never replace a pinned selection.
    public static func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let system = AudioObjectID(kAudioObjectSystemObject)
            let listener: @Sendable (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void = { _, _ in
                continuation.yield(())
            }
            let properties = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]
            let observed = properties.filter { selector in
                var address = AudioObjectPropertyAddress(mSelector: selector,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                return AudioObjectAddPropertyListenerBlock(system, &address, .main, listener) == noErr
            }
            continuation.onTermination = { _ in
                for selector in observed {
                    var address = AudioObjectPropertyAddress(mSelector: selector,
                        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                    AudioObjectRemovePropertyListenerBlock(system, &address, .main, listener)
                }
            }
        }
    }
}

/// HAL identifiers are resolved afresh for each session; only the stable UID is
/// persisted. A missing explicit device never falls back to another microphone.
public enum AudioInputCatalog {
    public struct ResolvedDevice {
        public let id: AudioDeviceID
        public let info: AudioInputDevice
    }

    static func devices() throws -> [ResolvedDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size % UInt32(MemoryLayout<AudioDeviceID>.size) == 0 else {
            throw LocalFlowError.message("The Mac's microphones could not be listed.")
        }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard !ids.isEmpty else { return [] }
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { throw LocalFlowError.message("The Mac's microphones could not be listed.") }
        let defaultID = defaultDeviceID()
        return ids.compactMap { id in
            guard isAlive(id), let uid = string(id, selector: kAudioDevicePropertyDeviceUID),
                  let count = channelCount(id), count > 0 else { return nil }
            let channels = (1...count).map { number in
                AudioInputChannelInfo(number: number,
                    name: string(id, selector: kAudioObjectPropertyElementName,
                                 scope: kAudioDevicePropertyScopeInput, element: UInt32(number)) ?? "Input \(number)")
            }
            return ResolvedDevice(id: id, info: AudioInputDevice(uid: uid,
                name: string(id, selector: kAudioObjectPropertyName) ?? "Microphone", channels: channels,
                isSystemDefault: id == defaultID))
        }
    }

    public static func resolve(_ selection: AudioInputSelection) throws -> ResolvedDevice {
        let available = try devices()
        let selected = try selection.resolve(in: available.map(\.info))
        guard let device = available.first(where: { $0.info == selected }) else {
            throw LocalFlowError.message("The microphone changed. Check the selected input and try again.")
        }
        return device
    }

    static func isAlive(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    private static func defaultDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &value) == noErr,
              value != kAudioObjectUnknown else { return nil }
        return value
    }

    private static func channelCount(_ device: AudioDeviceID) -> Int? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return nil }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, storage) == noErr else { return nil }
        let list = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ device: AudioDeviceID, selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                               element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
