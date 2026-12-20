import Foundation

struct DeviceCapabilities {
    let machineIdentifier: String
    let physicalRAMMB: Int
    let tierName: String
    let standardBurstFrames: Int
    let nightSightBurstFrames: Int
    let astroBurstFrames: Int
    let zslRingCapacity: Int
    let preferHDRNetGPUFP16: Bool
    let targetJetsamLimitMB: Int
    let maxRecommendedVideoBitrateMbps: Int

    static let current: DeviceCapabilities = {
        let model = Self.sysctlModelIdentifier()
        let ramMB = Int(gcam_device_physical_ram_mb())

        // iPhone 7 (iPhone9,1 / iPhone9,3) — A10, 2GB RAM:
        // Stack fewer frames to stay snappy & cool, rely more on HDRNet (GPU FP16).
        if model == "iPhone9,1" || model == "iPhone9,3" {
            return DeviceCapabilities(
                machineIdentifier: model,
                physicalRAMMB: ramMB,
                tierName: "iPhone 7 (A10 · Lean Burst + HDRNet)",
                standardBurstFrames: 3,
                nightSightBurstFrames: 6,
                astroBurstFrames: 12,
                zslRingCapacity: 4,
                preferHDRNetGPUFP16: true,
                targetJetsamLimitMB: min(max(ramMB - 650, 900), 1350),
                maxRecommendedVideoBitrateMbps: 80
            )
        }

        // iPhone 7 Plus (iPhone9,2 / iPhone9,4) — A10, 3GB RAM
        if model == "iPhone9,2" || model == "iPhone9,4" {
            return DeviceCapabilities(
                machineIdentifier: model,
                physicalRAMMB: ramMB,
                tierName: "iPhone 7 Plus (A10 · 3GB Balanced)",
                standardBurstFrames: 4,
                nightSightBurstFrames: 8,
                astroBurstFrames: 16,
                zslRingCapacity: 5,
                preferHDRNetGPUFP16: true,
                targetJetsamLimitMB: min(max(ramMB - 900, 1200), 1900),
                maxRecommendedVideoBitrateMbps: 95
            )
        }

        // iPhone 8 (iPhone10,1 / iPhone10,4) — A11, 2GB RAM
        if model == "iPhone10,1" || model == "iPhone10,4" {
            return DeviceCapabilities(
                machineIdentifier: model,
                physicalRAMMB: ramMB,
                tierName: "iPhone 8 (A11 · 2GB Fast Burst)",
                standardBurstFrames: 4,
                nightSightBurstFrames: 8,
                astroBurstFrames: 16,
                zslRingCapacity: 4,
                preferHDRNetGPUFP16: false,
                targetJetsamLimitMB: min(max(ramMB - 650, 950), 1350),
                maxRecommendedVideoBitrateMbps: 100
            )
        }

        // iPhone 8 Plus / iPhone X (iPhone10,2/10,3/10,5/10,6) — A11, 3GB RAM
        if model.hasPrefix("iPhone10,") {
            return DeviceCapabilities(
                machineIdentifier: model,
                physicalRAMMB: ramMB,
                tierName: "iPhone 8+/X (A11 · 3GB Full HDR+)",
                standardBurstFrames: 6,
                nightSightBurstFrames: 12,
                astroBurstFrames: 24,
                zslRingCapacity: 6,
                preferHDRNetGPUFP16: false,
                targetJetsamLimitMB: min(max(ramMB - 900, 1400), 2048),
                maxRecommendedVideoBitrateMbps: 120
            )
        }

        // Newer or unknown iOS device
        let isHighRAM = ramMB >= 3500
        return DeviceCapabilities(
            machineIdentifier: model,
            physicalRAMMB: ramMB,
            tierName: isHighRAM ? "High-RAM iPhone (Full HDR+)" : "Standard iPhone",
            standardBurstFrames: isHighRAM ? 8 : 4,
            nightSightBurstFrames: isHighRAM ? 16 : 8,
            astroBurstFrames: isHighRAM ? 30 : 16,
            zslRingCapacity: isHighRAM ? 6 : 4,
            preferHDRNetGPUFP16: ramMB < 2600,
            targetJetsamLimitMB: min(max(ramMB - 900, 1200), 2600),
            maxRecommendedVideoBitrateMbps: isHighRAM ? 150 : 100
        )
    }()

    private static func sysctlModelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "iPhone" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }
}
