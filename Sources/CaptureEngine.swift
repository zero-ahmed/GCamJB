import Foundation
import AVFoundation
import CoreImage
import Photos
import UIKit

final class CaptureEngine: NSObject {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.tatti.gcamjb.session")
    private let videoOutputQueue = DispatchQueue(label: "com.tatti.gcamjb.videooutput")
    private let audioOutputQueue = DispatchQueue(label: "com.tatti.gcamjb.audiooutput")

    private var videoDevice: AVCaptureDevice?
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?

    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()

    let settings = SettingsStore.shared
    let caps = DeviceCapabilities.current
    var overrides = ManualOverrides()
    var currentMode: CaptureMode = .photo
    var activeLens: LensKind = .wide

    let audioMonitor = AudioMonitor()
    let videoRecorder = VideoRecorder()

    var onPreviewFrame: ((CVPixelBuffer) -> Void)?
    var onCaptureStatus: ((String) -> Void)?
    var onPhotoSaved: ((UIImage?) -> Void)?

    // Fast live-stream burst collector (captures 4 frames in ~130ms with zero ISP stall!)
    private let burstLock = NSLock()
    private var isCollectingStreamBurst = false
    private var streamBurstTarget = 0
    private var streamBurstFrames: [CIImage] = []
    private var streamBurstStartTime: CFAbsoluteTime = 0
    private var burstPrimaryDNG: Data?
    private var awaitingDNG = false
    private var burstTimeoutWorkItem: DispatchWorkItem?

    // Optional ZSL ring buffer (BGRA frames when toggled on)
    private let zslLock = NSLock()
    private var zslRing: [CIImage] = []

    private var hdrPlusProcessor: HDRPlusProcessor?
    private var hdrNetProcessor: HDRNetProcessor?
    private lazy var fallbackCIContext = CIContext(options: [.useSoftwareRenderer: true])

    func attachMetal(renderer: MetalPreviewRenderer) {
        if let dev = renderer.device {
            self.hdrPlusProcessor = HDRPlusProcessor(device: dev, library: renderer.library)
            self.hdrNetProcessor = HDRNetProcessor(device: dev, library: renderer.library)
        }
    }

    var hasTelephotoLens: Bool {
        AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back) != nil
    }

    func start() {
        sessionQueue.async {
            self.configureSession(lens: self.activeLens)
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func switchLens(_ lens: LensKind) {
        guard lens != activeLens else { return }
        sessionQueue.async {
            self.activeLens = lens
            self.configureSession(lens: lens)
        }
    }

    func setMode(_ mode: CaptureMode) {
        sessionQueue.async {
            self.currentMode = mode
            self.applyFormatAndOverrides()
        }
    }

    func applyManualOverrides(_ newOverrides: ManualOverrides) {
        sessionQueue.async {
            self.overrides = newOverrides
            self.applyFormatAndOverrides()
        }
    }

    private func configureSession(lens: LensKind) {
        session.beginConfiguration()
        session.sessionPreset = .photo

        if let existing = videoInput {
            session.removeInput(existing)
            videoInput = nil
        }

        // Pin strictly to physical lens so manual exposure/focus never get blocked.
        let device = AVCaptureDevice.default(lens.deviceType, for: .video, position: .back)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)

        guard let cam = device else {
            session.commitConfiguration()
            return
        }
        self.videoDevice = cam

        if let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) {
            session.addInput(input)
            self.videoInput = input
        }

        if audioInput == nil {
            audioMonitor.selectInputPort(uid: settings.selectedMicUID)
            if let mic = AVCaptureDevice.default(for: .audio),
               let aIn = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(aIn) {
                session.addInput(aIn)
                self.audioInput = aIn
            }
        }

        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            photoOutput.isHighResolutionCaptureEnabled = true
            photoOutput.maxPhotoQualityPrioritization = .balanced
            session.addOutput(photoOutput)
        }

        if !session.outputs.contains(videoDataOutput), session.canAddOutput(videoDataOutput) {
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            videoDataOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            videoDataOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
            session.addOutput(videoDataOutput)
        }

        if !session.outputs.contains(audioDataOutput), session.canAddOutput(audioDataOutput) {
            audioDataOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)
            session.addOutput(audioDataOutput)
        }

        session.commitConfiguration()
        applyFormatAndOverrides()
    }

    func applyFormatAndOverrides() {
        guard let device = videoDevice else { return }

        if currentMode == .video {
            let dims = settings.videoResolution.dimensions
            let targetFPS = Double(settings.videoFPS.rawValue)
            selectBestVideoFormat(for: device, width: dims.width, height: dims.height, fps: targetFPS)
        }

        do {
            try device.lockForConfiguration()

            // Frame rate lock for cinema video (e.g. exact 24fps)
            if currentMode == .video {
                let fps = settings.videoFPS.rawValue
                let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
                let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
                    $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate
                }
                if supported {
                    device.activeVideoMinFrameDuration = duration
                    device.activeVideoMaxFrameDuration = duration
                }
            }

            // Exposure: Shutter-angle lock in video OR manual shutter/ISO in semi-auto/pro
            let lockedAngleDuration: Double? = (currentMode == .video)
                ? settings.shutterAngle.shutterDurationSeconds(forFPS: settings.videoFPS.rawValue)
                : nil
            let desiredShutter = overrides.shutterSeconds ?? lockedAngleDuration

            if desiredShutter != nil || overrides.iso != nil {
                let minD = device.activeFormat.minExposureDuration.seconds
                let maxD = min(device.activeFormat.maxExposureDuration.seconds, currentMode == .video ? 0.5 : 1.0)
                let durSec = min(max(desiredShutter ?? device.exposureDuration.seconds, minD), maxD)
                let dur = CMTime(seconds: durSec, preferredTimescale: 1_000_000)

                let minISO = device.activeFormat.minISO
                let maxISO = device.activeFormat.maxISO
                let isoVal = min(max(overrides.iso ?? device.iso, minISO), maxISO)

                device.setExposureModeCustom(duration: dur, iso: isoVal, completionHandler: nil)
            } else {
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                let clampedEV = min(max(overrides.evBias, device.minExposureTargetBias), device.maxExposureTargetBias)
                device.setExposureTargetBias(clampedEV, completionHandler: nil)
            }

            // White balance (Kelvin + tint override works in BOTH Auto and Pro modes)
            if overrides.temperatureKelvin != nil || overrides.tint != nil {
                let temp = overrides.temperatureKelvin ?? 5200
                let tint = overrides.tint ?? 0
                let tempAndTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: temp, tint: tint)
                var gains = device.deviceWhiteBalanceGains(for: tempAndTint)
                let maxG = device.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1.0), maxG)
                gains.greenGain = min(max(gains.greenGain, 1.0), maxG)
                gains.blueGain = min(max(gains.blueGain, 1.0), maxG)
                device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }

            // Focus (lens position override works in BOTH Auto and Pro modes)
            if let lp = overrides.lensPosition {
                device.setFocusModeLocked(lensPosition: min(max(lp, 0.0), 1.0), completionHandler: nil)
            } else if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }

            device.unlockForConfiguration()
        } catch {
            NSLog("[GCamJB] Device configuration error: %@", error.localizedDescription)
        }
    }

    private func selectBestVideoFormat(for device: AVCaptureDevice, width: Int32, height: Int32, fps: Double) {
        var best: AVCaptureDevice.Format?
        for format in device.formats {
            let desc = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard desc.width == width && desc.height == height else { continue }
            let supportsFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= fps && fps <= $0.maxFrameRate
            }
            if supportsFPS {
                best = format
                break
            }
        }
        if let chosen = best {
            do {
                try device.lockForConfiguration()
                device.activeFormat = chosen
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func focusAt(devicePoint: CGPoint) {
        guard let device = videoDevice else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported && self.overrides.shutterSeconds == nil && self.overrides.iso == nil {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: - Capture Photo (HDR+ / Night Sight / Astro / ZSL)

    func triggerPhotoCapture() {
        let frameCount: Int
        switch currentMode {
        case .photo:
            frameCount = max(1, settings.burstFrameOverride)
        case .nightSight:
            frameCount = caps.nightSightBurstFrames
        case .astro:
            frameCount = caps.astroBurstFrames
        case .video:
            return
        }

        // Instant ZSL path if enabled and ring buffer already has frames
        if currentMode == .photo && settings.enableZSLBuffer {
            zslLock.lock()
            let buffered = zslRing
            zslLock.unlock()
            if buffered.count >= min(2, frameCount) {
                let take = Array(buffered.suffix(frameCount))
                DispatchQueue.main.async {
                    self.onCaptureStatus?("ZSL merging \(take.count)f…")
                }
                finishBurstMerge(frames: take, rawDNG: nil, captureMs: 0)
                return
            }
        }

        // Fast stream burst: grabs frames directly from AVCaptureVideoDataOutput at 30-60fps
        // (4 frames = ~130ms instead of 8-10s waiting on serialized AVCapturePhotoOutput).
        burstLock.lock()
        guard !isCollectingStreamBurst else {
            burstLock.unlock()
            return
        }
        isCollectingStreamBurst = true
        streamBurstTarget = frameCount
        streamBurstFrames.removeAll(keepingCapacity: true)
        streamBurstStartTime = CFAbsoluteTimeGetCurrent()
        burstPrimaryDNG = nil
        awaitingDNG = settings.saveDualDNGAndHEIC && !photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
        let shouldFireDNG = awaitingDNG
        burstLock.unlock()

        DispatchQueue.main.async {
            self.onCaptureStatus?("Burst \(frameCount)f…")
        }

        // Safety watchdog so UI can NEVER hang even if a DNG callback drops
        burstTimeoutWorkItem?.cancel()
        let watchdog = DispatchWorkItem { [weak self] in
            self?.finalizeStreamBurstIfReady(force: true)
        }
        burstTimeoutWorkItem = watchdog
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2.5, execute: watchdog)

        if shouldFireDNG, let rawType = photoOutput.availableRawPhotoPixelFormatTypes.first {
            sessionQueue.async {
                let dngSettings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
                dngSettings.isHighResolutionPhotoEnabled = true
                dngSettings.photoQualityPrioritization = .speed
                self.photoOutput.capturePhoto(with: dngSettings, delegate: self)
            }
        }
    }

    private func finalizeStreamBurstIfReady(force: Bool) {
        burstLock.lock()
        guard isCollectingStreamBurst else {
            burstLock.unlock()
            return
        }
        let framesDone = streamBurstFrames.count >= streamBurstTarget
        let dngDone = !awaitingDNG
        if !force && !(framesDone && dngDone) {
            burstLock.unlock()
            return
        }
        isCollectingStreamBurst = false
        awaitingDNG = false
        let captured = streamBurstFrames
        let dng = burstPrimaryDNG
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - streamBurstStartTime) * 1000.0)
        streamBurstFrames.removeAll()
        burstPrimaryDNG = nil
        burstLock.unlock()

        burstTimeoutWorkItem?.cancel()
        burstTimeoutWorkItem = nil

        guard !captured.isEmpty else {
            DispatchQueue.main.async {
                self.onCaptureStatus?("No frames captured")
            }
            return
        }
        DispatchQueue.main.async {
            self.onCaptureStatus?("Merging \(captured.count)f (\(elapsedMs)ms)…")
        }
        finishBurstMerge(frames: captured, rawDNG: dng, captureMs: elapsedMs)
    }

    func toggleVideoRecording(completion: @escaping (Bool, String) -> Void) {
        if videoRecorder.isRecording {
            videoRecorder.stopRecording { result in
                switch result {
                case .success:
                    completion(false, "Saved \(self.settings.videoResolution.rawValue) \(self.settings.videoFPS.label) clip")
                case .failure(let err):
                    completion(false, "Video error: \(err.localizedDescription)")
                }
            }
        } else {
            let dims = settings.videoResolution.dimensions
            do {
                try videoRecorder.startRecording(
                    width: dims.width,
                    height: dims.height,
                    fps: settings.videoFPS.rawValue,
                    codec: settings.videoCodec,
                    bitrateMbps: settings.videoBitrateMbps
                )
                completion(true, "REC \(settings.videoResolution.rawValue) \(settings.videoFPS.label) \(settings.shutterAngle.label)")
            } catch {
                completion(false, "Start failed: \(error.localizedDescription)")
            }
        }
    }

    private func finishBurstMerge(frames: [CIImage], rawDNG: Data?, captureMs: Int) {
        let mergeStart = CFAbsoluteTimeGetCurrent()
        let useSuperRes = settings.enableSuperResZoom && activeLens == .tele

        let handleFinal: (UIImage?) -> Void = { [weak self] finalImage in
            guard let self = self else { return }
            let mergeMs = Int((CFAbsoluteTimeGetCurrent() - mergeStart) * 1000.0)
            self.saveMediaToPhotos(image: finalImage, rawDNGData: self.settings.saveDualDNGAndHEIC ? rawDNG : nil) { ok, errMsg in
                self.onPhotoSaved?(finalImage)
                if ok {
                    let dngTag = (rawDNG != nil && self.settings.saveDualDNGAndHEIC) ? "+DNG" : ""
                    self.onCaptureStatus?("HDR+ \(frames.count)f\(dngTag) · \(captureMs + mergeMs)ms")
                } else {
                    self.onCaptureStatus?("Save err: \(errMsg ?? "Photos denied")")
                }
            }
        }

        if let processor = hdrPlusProcessor {
            processor.mergeAndDevelop(
                frames: frames,
                superRes2x: useSuperRes,
                hdrNet: hdrNetProcessor,
                settings: settings,
                shadows: overrides.shadowsAmount,
                highlights: overrides.highlightsAmount,
                completion: handleFinal
            )
        } else {
            // Guaranteed CPU CoreImage fallback when Metal device is nil
            DispatchQueue.global(qos: .userInitiated).async {
                guard let first = frames.first else {
                    DispatchQueue.main.async { handleFinal(nil) }
                    return
                }
                let cg = self.fallbackCIContext.createCGImage(first, from: first.extent)
                let ui = cg.map { UIImage(cgImage: $0, scale: 1.0, orientation: .right) }
                DispatchQueue.main.async { handleFinal(ui) }
            }
        }
    }

    /// Copies a 32BGRA CVPixelBuffer into an immutable CGImage using pure CPU memory
    /// (zero Metal/OpenGL dependency, safe even when GPU contexts are unavailable).
    private func copyCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let totalBytes = bytesPerRow * height
        guard width > 0, height > 0, totalBytes > 0 else { return nil }

        let data = Data(bytes: baseAddress, count: totalBytes) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)

        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private func saveMediaToPhotos(image: UIImage?, rawDNGData: Data?, completion: @escaping (Bool, String?) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { completion(false, "Photos access denied") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                if let img = image {
                    PHAssetChangeRequest.creationRequestForAsset(from: img)
                }
                if let dng = rawDNGData {
                    let req = PHAssetCreationRequest.forAsset()
                    let opts = PHAssetResourceCreationOptions()
                    opts.uniformTypeIdentifier = "com.adobe.raw-image"
                    req.addResource(with: .photo, data: dng, options: opts)
                }
            }) { ok, err in
                DispatchQueue.main.async {
                    completion(ok, err?.localizedDescription)
                }
            }
        }
    }
}

extension CaptureEngine: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        burstLock.lock()
        if let err = error {
            NSLog("[GCamJB] DNG capture error: %@", err.localizedDescription)
        } else if photo.isRawPhoto, let data = photo.fileDataRepresentation() {
            burstPrimaryDNG = data
        }
        awaitingDNG = false
        burstLock.unlock()
        finalizeStreamBurstIfReady(force: false)
    }
}

extension CaptureEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === audioDataOutput {
            audioMonitor.processAudioSampleBuffer(sampleBuffer)
            if videoRecorder.isRecording {
                videoRecorder.appendAudioSample(sampleBuffer)
            }
            return
        }

        if let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
            onPreviewFrame?(pb)

            // Collect live burst frames at full stream fps (~30fps => 4f in ~130ms!)
            var readyToFinalize = false
            var shouldCopyFrame = false
            burstLock.lock()
            if isCollectingStreamBurst && streamBurstFrames.count < streamBurstTarget {
                shouldCopyFrame = true
            }
            burstLock.unlock()

            if shouldCopyFrame {
                // Zero-GPU BGRA snapshot directly from CVPixelBuffer (never touches GL/Metal)
                if let cg = self.copyCGImage(from: pb) {
                    let safeCI = CIImage(cgImage: cg)
                    burstLock.lock()
                    if isCollectingStreamBurst && streamBurstFrames.count < streamBurstTarget {
                        streamBurstFrames.append(safeCI)
                        if streamBurstFrames.count >= streamBurstTarget {
                            readyToFinalize = true
                        }
                    }
                    burstLock.unlock()
                }
            }
            if readyToFinalize {
                finalizeStreamBurstIfReady(force: false)
            }

            if settings.enableZSLBuffer && currentMode == .photo {
                let ci = CIImage(cvPixelBuffer: pb)
                zslLock.lock()
                zslRing.append(ci)
                if zslRing.count > caps.zslRingCapacity {
                    zslRing.removeFirst(zslRing.count - caps.zslRingCapacity)
                }
                zslLock.unlock()
            }
        }

        if videoRecorder.isRecording {
            videoRecorder.appendVideoSample(sampleBuffer)
        }
    }
}
