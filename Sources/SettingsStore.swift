import Foundation
import Combine

final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard
    private let caps = DeviceCapabilities.current

    // Jailbreak memory & ZSL
    @Published var raiseJetsamLimit: Bool {
        didSet { defaults.set(raiseJetsamLimit, forKey: "raiseJetsamLimit") }
    }
    @Published var enableZSLBuffer: Bool {
        didSet { defaults.set(enableZSLBuffer, forKey: "enableZSLBuffer") }
    }

    // Photo processing
    @Published var enableHDRNet: Bool {
        didSet { defaults.set(enableHDRNet, forKey: "enableHDRNet") }
    }
    @Published var saveDualDNGAndHEIC: Bool {
        didSet { defaults.set(saveDualDNGAndHEIC, forKey: "saveDualDNGAndHEIC") }
    }
    @Published var enableSuperResZoom: Bool {
        didSet { defaults.set(enableSuperResZoom, forKey: "enableSuperResZoom") }
    }
    @Published var burstFrameOverride: Int {
        didSet { defaults.set(burstFrameOverride, forKey: "burstFrameOverride") }
    }
    @Published var sharpenStrength: Float {
        didSet { defaults.set(sharpenStrength, forKey: "sharpenStrength") }
    }
    @Published var denoiseStrength: Float {
        didSet { defaults.set(denoiseStrength, forKey: "denoiseStrength") }
    }
    @Published var hdrNetStrength: Float {
        didSet { defaults.set(hdrNetStrength, forKey: "hdrNetStrength") }
    }

    // Look & Monitoring
    @Published var colorProfile: ColorProfile {
        didSet { defaults.set(colorProfile.rawValue, forKey: "colorProfile") }
    }
    @Published var framingGuide: FramingGuide {
        didSet { defaults.set(framingGuide.rawValue, forKey: "framingGuide") }
    }
    @Published var showHistogram: Bool {
        didSet { defaults.set(showHistogram, forKey: "showHistogram") }
    }
    @Published var showZebras: Bool {
        didSet { defaults.set(showZebras, forKey: "showZebras") }
    }
    @Published var showFocusPeaking: Bool {
        didSet { defaults.set(showFocusPeaking, forKey: "showFocusPeaking") }
    }
    @Published var showHorizonLevel: Bool {
        didSet { defaults.set(showHorizonLevel, forKey: "showHorizonLevel") }
    }

    // Video settings
    @Published var videoResolution: VideoResolution {
        didSet { defaults.set(videoResolution.rawValue, forKey: "videoResolution") }
    }
    @Published var videoFPS: VideoFrameRate {
        didSet { defaults.set(videoFPS.rawValue, forKey: "videoFPS") }
    }
    @Published var shutterAngle: ShutterAngle {
        didSet { defaults.set(shutterAngle.rawValue, forKey: "shutterAngle") }
    }
    @Published var videoCodec: VideoCodec {
        didSet { defaults.set(videoCodec.rawValue, forKey: "videoCodec") }
    }
    @Published var videoBitrateMbps: Int {
        didSet { defaults.set(videoBitrateMbps, forKey: "videoBitrateMbps") }
    }
    @Published var selectedMicUID: String? {
        didSet { defaults.set(selectedMicUID, forKey: "selectedMicUID") }
    }

    private init() {
        self.raiseJetsamLimit = defaults.object(forKey: "raiseJetsamLimit") as? Bool ?? true
        self.enableZSLBuffer = defaults.object(forKey: "enableZSLBuffer") as? Bool ?? false
        self.enableHDRNet = defaults.object(forKey: "enableHDRNet") as? Bool ?? true
        self.saveDualDNGAndHEIC = defaults.object(forKey: "saveDualDNGAndHEIC") as? Bool ?? true
        self.enableSuperResZoom = defaults.object(forKey: "enableSuperResZoom") as? Bool ?? true
        let storedFrames = defaults.integer(forKey: "burstFrameOverride")
        self.burstFrameOverride = storedFrames > 0 ? storedFrames : caps.standardBurstFrames
        self.sharpenStrength = defaults.object(forKey: "sharpenStrength") as? Float ?? 0.35
        self.denoiseStrength = defaults.object(forKey: "denoiseStrength") as? Float ?? 0.45
        self.hdrNetStrength = defaults.object(forKey: "hdrNetStrength") as? Float ?? 0.75

        let profileRaw = defaults.string(forKey: "colorProfile") ?? ColorProfile.natural.rawValue
        self.colorProfile = ColorProfile(rawValue: profileRaw) ?? .natural

        let guideRaw = defaults.string(forKey: "framingGuide") ?? FramingGuide.thirds.rawValue
        self.framingGuide = FramingGuide(rawValue: guideRaw) ?? .thirds

        self.showHistogram = defaults.object(forKey: "showHistogram") as? Bool ?? true
        self.showZebras = defaults.object(forKey: "showZebras") as? Bool ?? false
        self.showFocusPeaking = defaults.object(forKey: "showFocusPeaking") as? Bool ?? false
        self.showHorizonLevel = defaults.object(forKey: "showHorizonLevel") as? Bool ?? true

        let resRaw = defaults.string(forKey: "videoResolution") ?? VideoResolution.hd1080.rawValue
        self.videoResolution = VideoResolution(rawValue: resRaw) ?? .hd1080

        let fpsRaw = defaults.integer(forKey: "videoFPS")
        self.videoFPS = VideoFrameRate(rawValue: fpsRaw) ?? .fps24

        let angleRaw = defaults.object(forKey: "shutterAngle") as? Int ?? ShutterAngle.deg180.rawValue
        self.shutterAngle = ShutterAngle(rawValue: angleRaw) ?? .deg180

        let codecRaw = defaults.string(forKey: "videoCodec") ?? VideoCodec.hevc.rawValue
        self.videoCodec = VideoCodec(rawValue: codecRaw) ?? .hevc

        let bitrate = defaults.integer(forKey: "videoBitrateMbps")
        self.videoBitrateMbps = bitrate > 0 ? bitrate : min(60, caps.maxRecommendedVideoBitrateMbps)
        self.selectedMicUID = defaults.string(forKey: "selectedMicUID")
    }
}
