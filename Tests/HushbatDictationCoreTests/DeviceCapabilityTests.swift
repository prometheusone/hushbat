import Foundation
import Testing
import HushbatDictationCore

private func device(_ gib: Double, pressure: DeviceCapability.Pressure = .normal,
                    thermal: DeviceCapability.Thermal = .nominal, silicon: Bool = true) -> DeviceCapability {
    .init(chip: "Fixture", memoryBytes: UInt64(gib * 1_073_741_824), appleSilicon: silicon,
          metalAvailable: true, pressure: pressure, thermal: thermal, lowPower: false)
}

@Test func deviceEstimatesRespectMemoryBoundaries() {
    #expect(device(7.99).speech.fit == .notRecommended)
    #expect(device(8).speech.fit == .estimated)
    #expect(device(96, silicon: false).speech.fit == .unsupported)
}

@Test func pressureAndHeatDeferTheBenchmark() {
    for pressure in [DeviceCapability.Pressure.warning, .critical] {
        #expect(device(96, pressure: pressure).shouldDeferBenchmark)
        #expect(device(96, pressure: pressure).speech.fit == .constrained)
    }
    #expect(device(96, thermal: .serious).shouldDeferBenchmark)
    #expect(!device(8, pressure: .unknown).shouldDeferBenchmark)
    #expect(device(8, pressure: .unknown).speech.fit == .estimated)
}
