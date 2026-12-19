import Foundation
import AVFoundation
import AudioToolbox
import CoreAudio

public enum CaptureIncompleteReason: Equatable, Sendable {
    case drainDeadline
    case missingAudioTimestamp
    case audioGap
    case deviceDisconnected
    case deviceConfigurationChanged
    case maximumDurationReached
    case conversionFailed(String)

    public var message: String {
        switch self {
        case .drainDeadline: "The microphone did not deliver the end of the recording in time."
        case .missingAudioTimestamp: "The end of the recording could not be verified."
        case .audioGap: "The microphone left a gap at the end of the recording."
        case .deviceDisconnected: "The selected microphone disconnected."
        case .deviceConfigurationChanged: "The microphone's configuration changed during recording."
        case .maximumDurationReached: "Recording stopped at the five-minute limit."
        case .conversionFailed(let detail): detail
        }
    }
}

public enum CaptureStopResult: Equatable, Sendable {
    case complete
    case incomplete(CaptureIncompleteReason)
    case cancelled
}

public enum CapturePurpose: Sendable { case dictation, microphoneTest }

/// What an "audio configuration changed" notice means for a recording bound to one
/// microphone. macOS also posts the notice when that microphone is not the system's
/// input, as after connecting headphones that bring their own: measured on 2026-12-06 it
/// arrives about 0.09 s after the start while the bound microphone keeps delivering the
/// same audio. Only a microphone that is gone or really changed ends a recording.
public enum ConfigurationNotice: Equatable, Sendable {
    case unaffected
    case disconnected
    case changed

    public init(deviceAlive: Bool, stillBound: Bool, engineRunning: Bool, formatKept: Bool) {
        if !deviceAlive { self = .disconnected }
        else if stillBound && engineRunning && formatKept { self = .unaffected }
        else { self = .changed }
    }
}

/// The event-tap timestamp is diagnostic only. Previously streamed audio is
/// never trimmed retroactively to a physical button-release timestamp.
public struct CaptureStopBoundary: Equatable, Sendable {
    public static let tailSeconds = 0.150
    public static let drainSeconds = 0.450
    public let acceptedHostTime: UInt64
    public let physicalStopHostTime: UInt64?
    public let cutoffHostTime: UInt64
    public let deadlineHostTime: UInt64

    public init(acceptedHostTime: UInt64, physicalStopHostTime: UInt64? = nil,
                maximumCaptureHostTime: UInt64 = .max) {
        self.acceptedHostTime = acceptedHostTime
        self.physicalStopHostTime = physicalStopHostTime
        let tail = AVAudioTime.hostTime(forSeconds: Self.tailSeconds)
        let drain = AVAudioTime.hostTime(forSeconds: Self.drainSeconds)
        let (cutoff, overflow) = acceptedHostTime.addingReportingOverflow(tail)
        cutoffHostTime = min(overflow ? .max : cutoff, maximumCaptureHostTime)
        let (deadline, deadlineOverflow) = cutoffHostTime.addingReportingOverflow(drain)
        deadlineHostTime = deadlineOverflow ? .max : deadline
    }
}

public struct CaptureDiagnostics: Sendable {
    public let sessionID: UUID
    public let purpose: CapturePurpose
    public let deviceUID: String
    public let deviceName: String
    public let channel: AudioInputChannel
    public let startedHostTime: UInt64
    public internal(set) var stopBoundary: CaptureStopBoundary?
    public internal(set) var finishedHostTime: UInt64?
}
