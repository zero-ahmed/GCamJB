import UIKit
import SwiftUI
import MetalKit
import AVFoundation
import Photos

final class CameraViewController: UIViewController {
    private let captureEngine = CaptureEngine()
    private let previewRenderer = MetalPreviewRenderer()
    private let settings = SettingsStore.shared

    private let previewContainer = UIView()
    private var mtkView: MTKView?
    private var fallbackPreviewLayer: AVCaptureVideoPreviewLayer?

    private let shutterFlashView = UIView()
    private let framingGuideView = FramingGuideView()
    private let horizonLevelView = HorizonLevelView()
    private let histogramView = HistogramView()
    private let vuMeterView = AudioVUMeterView()

    // iOS 18 Top Chrome
    private let topBar = UIView()
    private let rawPill = UIButton(type: .system)
    private let chevronButton = UIButton(type: .system)
    private let hdrPill = UIButton(type: .system)
    private let proButton = UIButton(type: .system)
    private let settingsButton = UIButton(type: .system)

    // Floating status pill (only visible while capturing/merging/recording)
    private let statusPill = UILabel()
    private var statusHideWorkItem: DispatchWorkItem?

    // Collapsible Pro drawer
    private let proDrawer = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let dialsView = ControlDialsView()
    private var proDrawerVisible = false

    // iOS 18 Bottom Chrome
    private let bottomBar = UIView()
    private let lensPillStack = UIStackView()
    private let lens1xBtn = UIButton(type: .system)
    private let lens2xBtn = UIButton(type: .system)
    private let modeButtonsStack = UIStackView()
    private var modeButtons: [CaptureMode: UIButton] = [:]
    private let shutterOuterRing = UIView()
    private let shutterInnerButton = UIButton(type: .custom)
    private let thumbnailView = UIImageView()
    private let proDrawerToggleBtn = UIButton(type: .system)

    private var isRecordingVideo = false
    private let iosYellow = UIColor(red: 1.0, green: 0.84, blue: 0.04, alpha: 1.0) // #FFD60A
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        setupPreview()
        setupOverlays()
        setupTopBar()
        setupProDrawer()
        setupBottomBar()
        wireCallbacks()

        captureEngine.attachMetal(renderer: previewRenderer)
        updateModeHighlights(for: .photo)
        updateTopPills()
        updateLensPills()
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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        fallbackPreviewLayer?.frame = previewContainer.bounds
    }

    // MARK: - Viewfinder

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

        shutterFlashView.frame = view.bounds
        shutterFlashView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shutterFlashView.backgroundColor = .black
        shutterFlashView.alpha = 0
        shutterFlashView.isUserInteractionEnabled = false
        view.addSubview(shutterFlashView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handlePreviewTap(_:)))
        previewContainer.addGestureRecognizer(tap)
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

        statusPill.font = .systemFont(ofSize: 11, weight: .semibold)
        statusPill.textColor = .white
        statusPill.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        statusPill.textAlignment = .center
        statusPill.layer.cornerRadius = 11
        statusPill.clipsToBounds = true
        statusPill.alpha = 0
        statusPill.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusPill)

        NSLayoutConstraint.activate([
            framingGuideView.topAnchor.constraint(equalTo: view.topAnchor),
            framingGuideView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            framingGuideView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            framingGuideView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            horizonLevelView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            horizonLevelView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            horizonLevelView.widthAnchor.constraint(equalToConstant: 140),
            horizonLevelView.heightAnchor.constraint(equalToConstant: 24),

            histogramView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 60),
            histogramView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            histogramView.widthAnchor.constraint(equalToConstant: 104),
            histogramView.heightAnchor.constraint(equalToConstant: 38),

            vuMeterView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 64),
            vuMeterView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            vuMeterView.widthAnchor.constraint(equalToConstant: 106),
            vuMeterView.heightAnchor.constraint(equalToConstant: 7),

            statusPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 60),
            statusPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusPill.heightAnchor.constraint(equalToConstant: 22),
            statusPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 110)
        ])
    }

    // MARK: - iOS 18 Top Chrome

    private func setupTopBar() {
        topBar.backgroundColor = UIColor.black.withAlphaComponent(0.38)
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        styleMiniPill(rawPill, title: "RAW")
        rawPill.addTarget(self, action: #selector(toggleRawSave), for: .touchUpInside)

        styleMiniPill(hdrPill, title: "HDR+")
        hdrPill.addTarget(self, action: #selector(toggleHDRNet), for: .touchUpInside)

        chevronButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        chevronButton.tintColor = .white
        chevronButton.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        chevronButton.layer.cornerRadius = 14
        chevronButton.addTarget(self, action: #selector(toggleProDrawer), for: .touchUpInside)
        chevronButton.translatesAutoresizingMaskIntoConstraints = false

        styleMiniPill(proButton, title: "PRO")
        proButton.addTarget(self, action: #selector(toggleProMode), for: .touchUpInside)

        settingsButton.setImage(UIImage(systemName: "gearshape.fill"), for: .normal)
        settingsButton.tintColor = .white
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        settingsButton.translatesAutoresizingMaskIntoConstraints = false

        [rawPill, hdrPill, chevronButton, proButton, settingsButton].forEach { topBar.addSubview($0) }

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),

            rawPill.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 14),
            rawPill.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -10),
            rawPill.heightAnchor.constraint(equalToConstant: 24),

            hdrPill.leadingAnchor.constraint(equalTo: rawPill.trailingAnchor, constant: 8),
            hdrPill.centerYAnchor.constraint(equalTo: rawPill.centerYAnchor),
            hdrPill.heightAnchor.constraint(equalToConstant: 24),

            chevronButton.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            chevronButton.centerYAnchor.constraint(equalTo: rawPill.centerYAnchor),
            chevronButton.widthAnchor.constraint(equalToConstant: 28),
            chevronButton.heightAnchor.constraint(equalToConstant: 28),

            settingsButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -14),
            settingsButton.centerYAnchor.constraint(equalTo: rawPill.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 28),
            settingsButton.heightAnchor.constraint(equalToConstant: 28),

            proButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -10),
            proButton.centerYAnchor.constraint(equalTo: rawPill.centerYAnchor),
            proButton.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    private func styleMiniPill(_ btn: UIButton, title: String) {
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 10, weight: .bold)
        btn.layer.cornerRadius = 12
        btn.layer.borderWidth = 0.75
        btn.contentEdgeInsets = UIEdgeInsets(top: 3, left: 9, bottom: 3, right: 9)
        btn.translatesAutoresizingMaskIntoConstraints = false
    }

    // MARK: - Collapsible iOS 18 Pro Drawer

    private func setupProDrawer() {
        proDrawer.layer.cornerRadius = 16
        proDrawer.clipsToBounds = true
        proDrawer.alpha = 0
        proDrawer.isHidden = true
        proDrawer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(proDrawer)

        dialsView.translatesAutoresizingMaskIntoConstraints = false
        proDrawer.contentView.addSubview(dialsView)

        NSLayoutConstraint.activate([
            dialsView.leadingAnchor.constraint(equalTo: proDrawer.contentView.leadingAnchor, constant: 10),
            dialsView.trailingAnchor.constraint(equalTo: proDrawer.contentView.trailingAnchor, constant: -10),
            dialsView.topAnchor.constraint(equalTo: proDrawer.contentView.topAnchor, constant: 8),
            dialsView.bottomAnchor.constraint(equalTo: proDrawer.contentView.bottomAnchor, constant: -8)
        ])
    }

    // MARK: - iOS 18 Bottom Chrome

    private func setupBottomBar() {
        bottomBar.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)

        // Floating circular 1× / 2× lens pills
        lensPillStack.axis = .horizontal
        lensPillStack.spacing = 10
        lensPillStack.alignment = .center
        lensPillStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(lensPillStack)

        for (btn, title, action) in [
            (lens1xBtn, "1×", #selector(selectWideLens)),
            (lens2xBtn, "2×", #selector(selectTeleLens))
        ] {
            btn.setTitle(title, for: .normal)
            btn.layer.cornerRadius = 17
            btn.addTarget(self, action: action, for: .touchUpInside)
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.widthAnchor.constraint(equalToConstant: 34).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
            lensPillStack.addArrangedSubview(btn)
        }
        lens2xBtn.isHidden = !captureEngine.hasTelephotoLens

        // iOS 18 Mode Carousel
        modeButtonsStack.axis = .horizontal
        modeButtonsStack.spacing = 22
        modeButtonsStack.alignment = .center
        modeButtonsStack.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(modeButtonsStack)

        for (idx, mode) in CaptureMode.allCases.enumerated() {
            let btn = UIButton(type: .system)
            btn.setTitle(mode.rawValue, for: .normal)
            btn.tag = idx
            btn.addTarget(self, action: #selector(modeButtonTapped(_:)), for: .touchUpInside)
            modeButtons[mode] = btn
            modeButtonsStack.addArrangedSubview(btn)
        }

        // Iconic Double-Ring iOS 18 Shutter Button
        shutterOuterRing.backgroundColor = .clear
        shutterOuterRing.layer.cornerRadius = 36
        shutterOuterRing.layer.borderWidth = 3.5
        shutterOuterRing.layer.borderColor = UIColor.white.cgColor
        shutterOuterRing.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(shutterOuterRing)

        shutterInnerButton.backgroundColor = .white
        shutterInnerButton.layer.cornerRadius = 29
        shutterInnerButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        shutterInnerButton.translatesAutoresizingMaskIntoConstraints = false
        shutterOuterRing.addSubview(shutterInnerButton)

        // Rounded-square Photo Library Thumbnail
        thumbnailView.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        thumbnailView.layer.cornerRadius = 10
        thumbnailView.layer.borderWidth = 1
        thumbnailView.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        thumbnailView.clipsToBounds = true
        thumbnailView.contentMode = .scaleAspectFill
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(thumbnailView)

        // Pro Controls Circular Toggle Button (bottom right)
        proDrawerToggleBtn.setImage(UIImage(systemName: "slider.horizontal.3"), for: .normal)
        proDrawerToggleBtn.tintColor = .white
        proDrawerToggleBtn.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        proDrawerToggleBtn.layer.cornerRadius = 22
        proDrawerToggleBtn.addTarget(self, action: #selector(toggleProDrawer), for: .touchUpInside)
        proDrawerToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(proDrawerToggleBtn)

        NSLayoutConstraint.activate([
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -146),

            lensPillStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lensPillStack.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -10),

            proDrawer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            proDrawer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            proDrawer.bottomAnchor.constraint(equalTo: lensPillStack.topAnchor, constant: -10),

            modeButtonsStack.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            modeButtonsStack.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 14),

            shutterOuterRing.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            shutterOuterRing.topAnchor.constraint(equalTo: modeButtonsStack.bottomAnchor, constant: 18),
            shutterOuterRing.widthAnchor.constraint(equalToConstant: 72),
            shutterOuterRing.heightAnchor.constraint(equalToConstant: 72),

            shutterInnerButton.centerXAnchor.constraint(equalTo: shutterOuterRing.centerXAnchor),
            shutterInnerButton.centerYAnchor.constraint(equalTo: shutterOuterRing.centerYAnchor),
            shutterInnerButton.widthAnchor.constraint(equalToConstant: 58),
            shutterInnerButton.heightAnchor.constraint(equalToConstant: 58),

            thumbnailView.centerYAnchor.constraint(equalTo: shutterOuterRing.centerYAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 26),
            thumbnailView.widthAnchor.constraint(equalToConstant: 48),
            thumbnailView.heightAnchor.constraint(equalToConstant: 48),

            proDrawerToggleBtn.centerYAnchor.constraint(equalTo: shutterOuterRing.centerYAnchor),
            proDrawerToggleBtn.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -26),
            proDrawerToggleBtn.widthAnchor.constraint(equalToConstant: 44),
            proDrawerToggleBtn.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    // MARK: - Wiring & Actions

    private func wireCallbacks() {
        captureEngine.onPreviewFrame = { [weak self] pb in
            self?.previewRenderer.updateFrame(pb)
        }

        captureEngine.onCaptureStatus = { [weak self] msg in
            DispatchQueue.main.async {
                self?.showStatusPill(msg, autoHide: !msg.contains("REC") && !msg.contains("Merging") && !msg.contains("Capturing"))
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

        captureEngine.videoRecorder.onError = { [weak self] msg in
            self?.isRecordingVideo = false
            self?.showStatusPill("Video err: \(msg)", autoHide: true)
            UIView.animate(withDuration: 0.18) {
                self?.shutterInnerButton.layer.cornerRadius = 29
                self?.shutterInnerButton.transform = .identity
            }
        }

        dialsView.onOverridesChanged = { [weak self] ov in
            guard let self = self else { return }
            self.previewRenderer.overrides = ov
            self.captureEngine.applyManualOverrides(ov)
            self.updateTopPills()
        }
    }

    private func showStatusPill(_ text: String, autoHide: Bool) {
        statusHideWorkItem?.cancel()
        statusPill.text = "  \(text)  "
        UIView.animate(withDuration: 0.16) {
            self.statusPill.alpha = 1
        }
        if autoHide {
            let item = DispatchWorkItem { [weak self] in
                UIView.animate(withDuration: 0.28) {
                    self?.statusPill.alpha = 0
                }
            }
            statusHideWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
        }
    }

    private func requestPermissionsAndStart() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else { return }
            self.captureEngine.start()
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in }
    }

    @objc private func handlePreviewTap(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in: previewContainer)
        let norm = CGPoint(x: pt.x / max(1, previewContainer.bounds.width), y: pt.y / max(1, previewContainer.bounds.height))
        captureEngine.focusAt(devicePoint: norm)
    }

    @objc private func toggleRawSave() {
        settings.saveDualDNGAndHEIC.toggle()
        updateTopPills()
        showStatusPill(settings.saveDualDNGAndHEIC ? "RAW + JPEG ON" : "RAW OFF", autoHide: true)
    }

    @objc private func toggleHDRNet() {
        settings.enableHDRNet.toggle()
        updateTopPills()
        showStatusPill(settings.enableHDRNet ? "HDR+ / HDRNet ON" : "HDR+ Fast Mode", autoHide: true)
    }

    @objc private func toggleProDrawer() {
        proDrawerVisible.toggle()
        if proDrawerVisible {
            proDrawer.isHidden = false
        }
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
            self.proDrawer.alpha = self.proDrawerVisible ? 1 : 0
            self.chevronButton.transform = self.proDrawerVisible ? CGAffineTransform(rotationAngle: .pi) : .identity
            self.proDrawerToggleBtn.backgroundColor = self.proDrawerVisible ? self.iosYellow : UIColor.white.withAlphaComponent(0.16)
            self.proDrawerToggleBtn.tintColor = self.proDrawerVisible ? .black : .white
        } completion: { _ in
            if !self.proDrawerVisible {
                self.proDrawer.isHidden = true
            }
        }
    }

    @objc private func toggleProMode() {
        var ov = dialsView.overrides
        ov.proModeEnabled.toggle()
        if !ov.proModeEnabled {
            ov.resetLocks()
        } else if !proDrawerVisible {
            toggleProDrawer()
        }
        dialsView.overrides = ov
        dialsView.refreshChips()
        previewRenderer.overrides = ov
        captureEngine.applyManualOverrides(ov)
        updateTopPills()
    }

    private func updateTopPills() {
        let ov = dialsView.overrides
        let isPro = ov.proModeEnabled || ov.hasAnyManualLock

        rawPill.setTitleColor(settings.saveDualDNGAndHEIC ? .black : .white, for: .normal)
        rawPill.backgroundColor = settings.saveDualDNGAndHEIC ? iosYellow : UIColor.white.withAlphaComponent(0.12)
        rawPill.layer.borderColor = (settings.saveDualDNGAndHEIC ? iosYellow : UIColor.white.withAlphaComponent(0.35)).cgColor

        hdrPill.setTitleColor(settings.enableHDRNet ? .black : .white, for: .normal)
        hdrPill.backgroundColor = settings.enableHDRNet ? iosYellow : UIColor.white.withAlphaComponent(0.12)
        hdrPill.layer.borderColor = (settings.enableHDRNet ? iosYellow : UIColor.white.withAlphaComponent(0.35)).cgColor

        proButton.setTitle(isPro ? "PRO" : "AUTO", for: .normal)
        proButton.setTitleColor(isPro ? .black : .white, for: .normal)
        proButton.backgroundColor = isPro ? iosYellow : UIColor.white.withAlphaComponent(0.14)
        proButton.layer.borderColor = (isPro ? iosYellow : UIColor.white.withAlphaComponent(0.35)).cgColor
    }

    @objc private func selectWideLens() {
        captureEngine.switchLens(.wide)
        updateLensPills()
    }

    @objc private func selectTeleLens() {
        captureEngine.switchLens(.tele)
        updateLensPills()
    }

    private func updateLensPills() {
        let isWide = captureEngine.activeLens == .wide
        for (btn, active) in [(lens1xBtn, isWide), (lens2xBtn, !isWide)] {
            btn.backgroundColor = UIColor.black.withAlphaComponent(active ? 0.65 : 0.38)
            btn.setTitleColor(active ? iosYellow : .white, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: active ? 12 : 11, weight: .bold)
            btn.transform = active ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity
        }
    }

    @objc private func modeButtonTapped(_ sender: UIButton) {
        let mode = CaptureMode.allCases[sender.tag]
        captureEngine.setMode(mode)
        updateModeHighlights(for: mode)

        let isVideo = (mode == .video)
        vuMeterView.isHidden = !isVideo
        UIView.animate(withDuration: 0.18) {
            self.shutterInnerButton.backgroundColor = isVideo ? .systemRed : .white
            self.shutterInnerButton.layer.cornerRadius = 29
        }
        if isVideo {
            showStatusPill("\(settings.videoResolution.rawValue) · \(settings.videoFPS.label) · \(settings.shutterAngle.label)", autoHide: true)
        }
    }

    private func updateModeHighlights(for active: CaptureMode) {
        for (mode, btn) in modeButtons {
            let isSelected = mode == active
            btn.setTitleColor(isSelected ? iosYellow : UIColor.white.withAlphaComponent(0.72), for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12, weight: isSelected ? .bold : .semibold)
        }
    }

    @objc private func shutterTapped() {
        haptic.impactOccurred()
        UIView.animate(withDuration: 0.08, animations: {
            self.shutterInnerButton.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        }) { _ in
            UIView.animate(withDuration: 0.14) {
                self.shutterInnerButton.transform = .identity
            }
        }

        if captureEngine.currentMode == .video {
            captureEngine.toggleVideoRecording { [weak self] recording, msg in
                self?.isRecordingVideo = recording
                self?.showStatusPill(msg, autoHide: !recording)
                UIView.animate(withDuration: 0.18) {
                    self?.shutterInnerButton.layer.cornerRadius = recording ? 8 : 29
                    self?.shutterInnerButton.transform = recording ? CGAffineTransform(scaleX: 0.62, y: 0.62) : .identity
                }
            }
        } else {
            // Instant iOS-style viewfinder flash feedback
            UIView.animate(withDuration: 0.06, animations: {
                self.shutterFlashView.alpha = 0.72
            }) { _ in
                UIView.animate(withDuration: 0.18) {
                    self.shutterFlashView.alpha = 0
                }
            }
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
            self.updateTopPills()
            if self.settings.raiseJetsamLimit {
                _ = gcam_set_jetsam_limit_mb(Int32(DeviceCapabilities.current.targetJetsamLimitMB))
            }
        }
        present(UIHostingController(rootView: sheet), animated: true)
    }
}
