import Foundation
import AVFoundation
import CoreMedia

enum CaptureMode: String, CaseIterable, Identifiable {
    case photo = "PHOTO"
    case nightSight = "NIGHT"
    case astro = "ASTRO"
    case video = "VIDEO"

    var id: String { rawValue }
}

enum ColorProfile: String, CaseIterable, Identifiable {
    case natural = "Natural"
    case vibrant = "Vibrant"
    case film = "Film"
    case monochrome = "B&W"
    case flat = "Flat"

    var id: String { rawValue }

    var shaderIndex: Int32 {
        switch self {
        case .natural: return 0
        case .vibrant: return 1
        case .film: return 2
        case .monochrome: return 3
        case .flat: return 4
        }
    }
}

enum FramingGuide: String, CaseIterable, Identifiable {
    case off = "Off"
    case thirds = "3×3"
    case golden = "Golden"
    case cinema239 = "2.39:1"
    case wide169 = "16:9"
    case standard43 = "4:3"

    var id: String { rawValue }
}

enum VideoResolution: String, CaseIterable, Identifiable {
    case hd1080 = "1080p"
    case uhd4k = "4K"

    var id: String { rawValue }

    var dimensions: (width: Int32, height: Int32) {
        switch self {
        case .hd1080: return (1920, 1080)
        case .uhd4k: return (3840, 2160)
        }
    }
}

enum VideoFrameRate: Int, CaseIterable, Identifiable {
    case fps24 = 24
    case fps25 = 25
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }
    var label: String { "\(rawValue)fps" }
}

enum ShutterAngle: Int, CaseIterable, Identifiable {
    case manual = 0
    case deg90 = 90
    case deg180 = 180
    case deg270 = 270
    case deg360 = 360

    var id: Int { rawValue }

    var label: String {
        self == .manual ? "MAN" : "\(rawValue)°"
    }

    func shutterDurationSeconds(forFPS fps: Int) -> Double? {
        guard self != .manual, fps > 0 else { return nil }
        return Double(rawValue) / (360.0 * Double(fps))
    }
}

enum VideoCodec: String, CaseIterable, Identifiable {
    case h264 = "H.264"
    case hevc = "HEVC"

    var id: String { rawValue }

    var avCodecType: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .hevc: return .hevc
        }
    }
}

enum LensKind: String, CaseIterable, Identifiable {
    case wide = "1×"
    case tele = "2×"

    var id: String { rawValue }

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .wide: return .builtInWideAngleCamera
        case .tele: return .builtInTelephotoCamera
        }
    }
}

/// Semi-auto override state shared seamlessly between Auto and Pro modes.
/// Leaving any field nil keeps that specific parameter on Auto while locked
/// parameters stay strictly manual.
struct ManualOverrides {
    var proModeEnabled: Bool = false

    var temperatureKelvin: Float? = nil   // 2500...8500
    var tint: Float? = nil                // -150...150
    var shutterSeconds: Double? = nil     // e.g. 1/4000 ... 1/2
    var iso: Float? = nil                 // clamped to device activeFormat.minISO...maxISO
    var lensPosition: Float? = nil        // 0.0 (macro) ... 1.0 (infinity)
    var evBias: Float = 0.0               // -3.0 ... +3.0

    var shadowsAmount: Float = 0.0        // -1.0 ... +1.0
    var highlightsAmount: Float = 0.0     // -1.0 ... +1.0

    var hasAnyManualLock: Bool {
        temperatureKelvin != nil || tint != nil || shutterSeconds != nil || iso != nil || lensPosition != nil
    }

    mutating func resetLocks() {
        temperatureKelvin = nil
        tint = nil
        shutterSeconds = nil
        iso = nil
        lensPosition = nil
        evBias = 0.0
    }
}

struct CapturedRAWFrame {
    let timestamp: CMTime
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let data: Data
    let iso: Float
    let exposureDurationSeconds: Double
    let isBayer16Bit: Bool
}
