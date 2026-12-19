import Darwin
import Foundation
import Metal
import HushbatDictationCore

public enum DeviceProbe {
    public static func current() -> DeviceCapability {
        var size = 0
        var chip = "Unknown Mac"
        if sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 {
            var bytes = [CChar](repeating: 0, count: size)
            if sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 {
                chip = String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        var level: Int32 = 0
        size = MemoryLayout<Int32>.size
        let pressure: DeviceCapability.Pressure
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            switch level { case 1: pressure = .normal; case 2: pressure = .warning; case 4: pressure = .critical; default: pressure = .unknown }
        } else { pressure = .unknown }
        let thermal: DeviceCapability.Thermal
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .unknown
        }
        #if arch(arm64)
        let silicon = true
        #else
        let silicon = false
        #endif
        return .init(chip: chip, memoryBytes: ProcessInfo.processInfo.physicalMemory,
                     appleSilicon: silicon, metalAvailable: MTLCreateSystemDefaultDevice() != nil,
                     pressure: pressure, thermal: thermal, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}
