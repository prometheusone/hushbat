import Foundation

/// Hardware estimates and measured throughput are deliberately separate: neither
/// available RAM nor one synthetic sentence certifies dictation quality.
public struct DeviceCapability: Equatable, Sendable {
    public enum Pressure: String, Sendable { case normal, warning, critical, unknown }
    public enum Thermal: String, Sendable { case nominal, fair, serious, critical, unknown }
    public enum Fit: String, Sendable {
        case estimated = "Estimated fit", constrained = "Test first"
        case notRecommended = "Not recommended", unsupported = "Unsupported"
    }
    public struct Assessment: Equatable, Sendable {
        public let fit: Fit
        public let explanation: String
        public init(fit: Fit, explanation: String) { self.fit = fit; self.explanation = explanation }
    }
    public let chip: String
    public let memoryBytes: UInt64
    public let appleSilicon: Bool
    public let metalAvailable: Bool
    public let pressure: Pressure
    public let thermal: Thermal
    public let lowPower: Bool
    public var memoryGiB: Double { Double(memoryBytes) / 1_073_741_824 }
    public init(chip: String, memoryBytes: UInt64, appleSilicon: Bool, metalAvailable: Bool,
                pressure: Pressure, thermal: Thermal, lowPower: Bool) {
        self.chip = chip; self.memoryBytes = memoryBytes; self.appleSilicon = appleSilicon
        self.metalAvailable = metalAvailable; self.pressure = pressure; self.thermal = thermal; self.lowPower = lowPower
    }
    public var shouldDeferBenchmark: Bool {
        pressure == .warning || pressure == .critical || thermal == .serious || thermal == .critical
    }
    public var speech: Assessment {
        guard appleSilicon && metalAvailable else {
            return .init(fit: .unsupported, explanation: "This build requires an Apple silicon Mac with Metal.")
        }
        guard memoryGiB >= 8 else {
            return .init(fit: .notRecommended, explanation: "The current speech engines have not been validated below 8 GB.")
        }
        if shouldDeferBenchmark {
            return .init(fit: .constrained, explanation: "This Mac is under memory or thermal pressure. Close heavy workloads or let it cool before testing.")
        }
        return .init(fit: .estimated, explanation: "Start with Streaming and no AI cleanup. Only the selected speech engine is loaded. Run the local sample to measure throughput here.")
    }
}

public struct DeviceBenchmark: Equatable, Sendable {
    public let engine: SpeechEngine
    public let testedAt: Date
    public let audioSeconds: Double
    public let recognitionSeconds: Double
    public let sampleMatched: Bool
    public var realTimeFactor: Double { recognitionSeconds / audioSeconds }
    public init(engine: SpeechEngine, testedAt: Date = Date(), audioSeconds: Double,
                recognitionSeconds: Double, sampleMatched: Bool) {
        self.engine = engine; self.testedAt = testedAt; self.audioSeconds = audioSeconds
        self.recognitionSeconds = recognitionSeconds; self.sampleMatched = sampleMatched
    }
}
