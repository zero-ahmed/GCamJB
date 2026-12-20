import SwiftUI
import AVFoundation

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    let onApply: () -> Void
    @Environment(\.presentationMode) private var presentationMode

    private let caps = DeviceCapabilities.current
    @State private var currentRSSMB: Int = Int(gcam_current_rss_mb())

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Jailbreak & Memory")) {
                    HStack {
                        Text("Device Profile")
                        Spacer()
                        Text(caps.tierName)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Physical / Target Jetsam")
                        Spacer()
                        Text("\(caps.physicalRAMMB)MB / \(caps.targetJetsamLimitMB)MB")
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Text("Current App RSS")
                        Spacer()
                        Text("\(currentRSSMB) MB")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.green)
                    }
                    Toggle("Raise Jetsam RAM Limit", isOn: $store.raiseJetsamLimit)
                    Toggle("ZSL Ring Buffer (\(caps.zslRingCapacity) frames)", isOn: $store.enableZSLBuffer)
                }

                Section(header: Text("Computational Photo (HDR+ / HDRNet)")) {
                    Stepper("Standard Burst: \(store.burstFrameOverride) frames",
                            value: $store.burstFrameOverride,
                            in: 1...12)
                    Toggle("HDRNet Local Tone Mapping", isOn: $store.enableHDRNet)
                    if store.enableHDRNet {
                        VStack(alignment: .leading) {
                            Text("HDRNet Strength: \(Int(store.hdrNetStrength * 100))%")
                            Slider(value: $store.hdrNetStrength, in: 0...1)
                        }
                    }
                    Toggle("Dual Save (RAW DNG + HEIC/JPEG)", isOn: $store.saveDualDNGAndHEIC)
                    Toggle("Super-Res Zoom (2× Tele)", isOn: $store.enableSuperResZoom)
                    VStack(alignment: .leading) {
                        Text("Sharpen: \(Int(store.sharpenStrength * 100))%")
                        Slider(value: $store.sharpenStrength, in: 0...1)
                    }
                    VStack(alignment: .leading) {
                        Text("Denoise: \(Int(store.denoiseStrength * 100))%")
                        Slider(value: $store.denoiseStrength, in: 0...1)
                    }
                }

                Section(header: Text("Look & Monitoring Overlays")) {
                    Picker("Color Profile / LUT", selection: $store.colorProfile) {
                        ForEach(ColorProfile.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    Picker("Framing Guide", selection: $store.framingGuide) {
                        ForEach(FramingGuide.allCases) { g in
                            Text(g.rawValue).tag(g)
                        }
                    }
                    Toggle("Live Histogram", isOn: $store.showHistogram)
                    Toggle("Zebra Overexposure Stripes", isOn: $store.showZebras)
                    Toggle("Focus Peaking", isOn: $store.showFocusPeaking)
                    Toggle("Horizon Level", isOn: $store.showHorizonLevel)
                }

                Section(header: Text("Cinema Video")) {
                    Picker("Resolution", selection: $store.videoResolution) {
                        ForEach(VideoResolution.allCases) { r in
                            Text(r.rawValue).tag(r)
                        }
                    }
                    Picker("Frame Rate", selection: $store.videoFPS) {
                        ForEach(VideoFrameRate.allCases) { f in
                            Text(f.label).tag(f)
                        }
                    }
                    Picker("Shutter Angle", selection: $store.shutterAngle) {
                        ForEach(ShutterAngle.allCases) { a in
                            Text(a.label).tag(a)
                        }
                    }
                    Picker("Codec", selection: $store.videoCodec) {
                        ForEach(VideoCodec.allCases) { c in
                            Text(c.rawValue).tag(c)
                        }
                    }
                    Stepper("Bitrate: \(store.videoBitrateMbps) Mbps",
                            value: $store.videoBitrateMbps,
                            in: 12...caps.maxRecommendedVideoBitrateMbps,
                            step: 4)
                    Picker("Microphone", selection: $store.selectedMicUID) {
                        Text("Default").tag(String?.none)
                        ForEach(AVAudioSession.sharedInstance().availableInputs ?? [], id: \.uid) { port in
                            Text(port.portName).tag(Optional(port.uid))
                        }
                    }
                }
            }
            .navigationBarTitle("GCamJB Settings", displayMode: .inline)
            .navigationBarItems(trailing: Button("Done") {
                onApply()
                presentationMode.wrappedValue.dismiss()
            })
            .onAppear {
                currentRSSMB = Int(gcam_current_rss_mb())
            }
        }
    }
}
