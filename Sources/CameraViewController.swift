import UIKit
import SwiftUI
import MetalKit
import AVFoundation

final class CameraViewController: UIViewController {
    private let captureEngine = CaptureEngine()
    private let previewRenderer = MetalPreviewRenderer()
    private let settings = SettingsStore.shared

    private var mtkView: MTKView?
    private var fallbackPreviewLayer: AVCaptureVideoPreviewLayer?
    private let previewContainer = UIView()
    private let framingGuideView = FramingGuideView()
    private let horizonLevelView = HorizonLevelView()
    private let histogramView = HistogramView()
    private let vuMeterView = AudioVUMeterView()
    private let statusLabel = UILabel()
    private let proButton = UIButton(type: .system)
    private let lensButton = UIButton(type: .system)
    private let settingsButton = UIButton(type: .system)
    private let modeControl = UISegmentedControl(items: CaptureMode.allCases.map { $0.rawValue })
    private let dialsView = ControlDialsView()
    private let shutterButton = UIButton(type: .custom)
    private let thumbnailView = UIImageView()

    private var isRecordingVideo = false

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        setupPreview()
        setupOverlays()
        setupControls()
        wireCallbacks()

        captureEngine.attachMetal(renderer: previewRenderer)
        requestPermissionsAndStart()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if settings.showHorizonLevel {
            horizonLevelView.start()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        horizonLevelView.stop()
    }

    private func setupPreview() {
        previewContainer.frame = view.bounds
        previewContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        previewContainer.backgroundColor = .black
        view.addSubview(previewContainer)

        if let dev = previewRenderer.device {
            let mtk = MTKView(frame: previewContainer.bounds, device: dev)
            mtk.delegate = previewRenderer
            mtk.framebufferOnly = false
            mtk.colorPixelFormat = .bgra8Unorm
            mtk.preferredFramesPerSecond = 60
            mtk.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            previewContainer.addSubview(mtk)
            self.mtkView = mtk
        } else {
            let layer = AVCaptureVideoPreviewLayer(session: captureEngine.session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = previewContainer.bounds
            previewContainer.layer.addSublayer(layer)
            self.fallbackPreviewLayer = layer
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handlePreviewTap(_:)))
        previewContainer.addGestureRecognizer(tap)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        fallbackPreviewLayer?.frame = previewContainer.bounds
    }

    private func setupOverlays() {
        framingGuideView.guide = settings.framingGuide
        framingGuideView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(framingGuideView)

        horizonLevelView.isHidden = !settings.showHorizonLevel
        horizonLevelView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(horizonLevelView)

        histogramView.isHidden = !settings.showHistogram
        histogramView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(histogramView)

        vuMeterView.isHidden = true
        vuMeterView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vuMeterView)

        NSLayoutConstraint.activate([
            framingGuideView.topAnchor.constraint(equalTo: view.topAnchor),
            framingGuideView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            framingGuideView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            framingGuideView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            horizonLevelView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            horizonLevelView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            horizonLevelView.widthAnchor.constraint(equalToConstant: 140),
            horizonLevelView.heightAnchor.constraint(equalToConstant: 24),

            histogramView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 52),
            histogramView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            histogramView.widthAnchor.constraint(equalToConstant: 112),
            histogramView.heightAnchor.constraint(equalToConstant: 44),

            vuMeterView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
            vuMeterView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            vuMeterView.widthAnchor.constraint(equalToConstant: 110),
            vuMeterView.heightAnchor.constraint(equalToConstant: 8)
        ])
    }

    private func setupControls() {
        // Top HUD bar
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        statusLabel.textColor = .white
        statusLabel.text = "\(DeviceCapabilities.current.machineIdentifier) · HDR+ Ready"
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        proButton.setTitle("AUTO", for: .normal)
        proButton.titleLabel?.font = .systemFont(ofSize: 11, weight: .bold)
        proButton.setTitleColor(.white, for: .normal)
        proButton.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        proButton.layer.cornerRadius = 10
        proButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        proButton.addTarget(self, action: #selector(toggleProMode), for: .touchUpInside)
        proButton.translatesAutoresizingMaskIntoConstraints = false

        lensButton.setTitle("1×", for: .normal)
        lensButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        lensButton.setTitleColor(.systemYellow, for: .normal)
        lensButton.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        lensButton.layer.cornerRadius = 14
        lensButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
        lensButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        lensButton.isHidden = !captureEngine.hasTelephotoLens
        lensButton.addTarget(self, action: #selector(toggleLens), for: .touchUpInside)
        lensButton.translatesAutoresizingMaskIntoConstraints = false

        settingsButton.setTitle("⚙︎", for: .normal)
        settingsButton.titleLabel?.font = .systemFont(ofSize: 20, weight: .medium)
        settingsButton.setTitleColor(.white, for: .normal)
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        settingsButton.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(statusLabel)
        view.addSubview(proButton)
        view.addSubview(lensButton)
        view.addSubview(settingsButton)

        // Semi-auto + Pro dials
        dialsView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dialsView)

        // Mode switcher
        modeControl.selectedSegmentIndex = 0
        modeControl.selectedSegmentTintColor = .systemYellow
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.black, .font: UIFont.systemFont(ofSize: 11, weight: .bold)], for: .selected)
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 11, weight: .semibold)], for: .normal)
        modeControl.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(modeControl)

        // Shutter button
        shutterButton.backgroundColor = .white
        shutterButton.layer.cornerRadius = 34
        shutterButton.layer.borderWidth = 4
        shutterButton.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        shutterButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(shutterButton)

        // Thumbnail preview
        thumbnailView.backgroundColor = UIColor.white.withAlphaComponent(0.15)
        thumbnailView.layer.cornerRadius = 8
        thumbnailView.clipsToBounds = true
        thumbnailView.contentMode = .scaleAspectFill
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(thumbnailView)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),

            settingsButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            settingsButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

            proButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            proButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -10),

            lensButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            lensButton.trailingAnchor.constraint(equalTo: proButton.leadingAnchor, constant: -8),

            dialsView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            dialsView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            dialsView.bottomAnchor.constraint(equalTo: modeControl.topAnchor, constant: -12),

            modeControl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            modeControl.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -16),
            modeControl.widthAnchor.constraint(equalToConstant: 280),

            shutterButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            shutterButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -18),
            shutterButton.widthAnchor.constraint(equalToConstant: 68),
            shutterButton.heightAnchor.constraint(equalToConstant: 68),

            thumbnailView.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            thumbnailView.widthAnchor.constraint(equalToConstant: 48),
            thumbnailView.heightAnchor.constraint(equalToConstant: 48)
        ])
    }

    private func wireCallbacks() {
        captureEngine.onPreviewFrame = { [weak self] pb in
            self?.previewRenderer.updateFrame(pb)
        }

        captureEngine.onCaptureStatus = { [weak self] msg in
            DispatchQueue.main.async {
                self?.statusLabel.text = msg
            }
        }

        captureEngine.onPhotoSaved = { [weak self] image in
            DispatchQueue.main.async {
                self?.thumbnailView.image = image
            }
        }

        previewRenderer.onHistogramUpdate = { [weak self] bins in
            self?.histogramView.update(bins: bins)
        }

        captureEngine.audioMonitor.onLevelUpdate = { [weak self] rms, peak in
            self?.vuMeterView.update(rmsDB: rms, peakDB: peak)
        }

        dialsView.onOverridesChanged = { [weak self] ov in
            guard let self = self else { return }
            self.previewRenderer.overrides = ov
            self.captureEngine.applyManualOverrides(ov)
            self.updateProBadge(ov)
        }
    }

    private func requestPermissionsAndStart() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else { return }
            self.captureEngine.start()
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
    }

    @objc private func handlePreviewTap(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in: previewContainer)
        let norm = CGPoint(x: pt.x / max(1, previewContainer.bounds.width), y: pt.y / max(1, previewContainer.bounds.height))
        captureEngine.focusAt(devicePoint: norm)
    }

    @objc private func toggleProMode() {
        var ov = dialsView.overrides
        ov.proModeEnabled.toggle()
        if !ov.proModeEnabled {
            ov.resetLocks()
        }
        dialsView.overrides = ov
        dialsView.refreshChips()
        previewRenderer.overrides = ov
        captureEngine.applyManualOverrides(ov)
        updateProBadge(ov)
    }

    private func updateProBadge(_ ov: ManualOverrides) {
        let manual = ov.proModeEnabled || ov.hasAnyManualLock
        proButton.setTitle(manual ? "PRO" : "AUTO", for: .normal)
        proButton.setTitleColor(manual ? .black : .white, for: .normal)
        proButton.backgroundColor = manual ? .systemYellow : UIColor.black.withAlphaComponent(0.55)
    }

    @objc private func toggleLens() {
        let next: LensKind = (captureEngine.activeLens == .wide) ? .tele : .wide
        captureEngine.switchLens(next)
        lensButton.setTitle(next.rawValue, for: .normal)
    }

    @objc private func modeChanged() {
        let mode = CaptureMode.allCases[modeControl.selectedSegmentIndex]
        captureEngine.setMode(mode)
        let isVideo = (mode == .video)
        vuMeterView.isHidden = !isVideo
        shutterButton.backgroundColor = isVideo ? .systemRed : .white
        if isVideo {
            statusLabel.text = "\(settings.videoResolution.rawValue) · \(settings.videoFPS.label) · \(settings.shutterAngle.label)"
        } else {
            statusLabel.text = "\(mode.rawValue) · HDR+ \(settings.enableHDRNet ? "+ HDRNet" : "")"
        }
    }

    @objc private func shutterTapped() {
        if captureEngine.currentMode == .video {
            captureEngine.toggleVideoRecording { [weak self] recording, msg in
                self?.isRecordingVideo = recording
                self?.statusLabel.text = msg
                UIView.animate(withDuration: 0.18) {
                    self?.shutterButton.layer.cornerRadius = recording ? 12 : 34
                }
            }
        } else {
            captureEngine.triggerPhotoCapture()
        }
    }

    @objc private func openSettings() {
        let sheet = SettingsView(store: settings) { [weak self] in
            guard let self = self else { return }
            self.framingGuideView.guide = self.settings.framingGuide
            self.histogramView.isHidden = !self.settings.showHistogram
            self.horizonLevelView.isHidden = !self.settings.showHorizonLevel
            if self.settings.showHorizonLevel {
                self.horizonLevelView.start()
            } else {
                self.horizonLevelView.stop()
            }
            self.captureEngine.audioMonitor.selectInputPort(uid: self.settings.selectedMicUID)
            self.captureEngine.applyFormatAndOverrides()
            if self.settings.raiseJetsamLimit {
                _ = gcam_set_jetsam_limit_mb(Int32(DeviceCapabilities.current.targetJetsamLimitMB))
            }
        }
        present(UIHostingController(rootView: sheet), animated: true)
    }
}
