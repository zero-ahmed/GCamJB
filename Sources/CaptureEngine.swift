import Foundation
import AVFoundation
import CoreImage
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

    // Burst collection
    private var burstFrames: [CIImage] = []
    private var burstPrimaryDNG: Data?
    private var pendingBurstCount = 0
    private var expectedBurstCount = 1

    // Optional ZSL ring buffer (BGRA frames when toggled on)
    private let zslLock = NSLock()
    private var zslRing: [CIImage] = []

    private var hdrPlusProcessor: HDRPlusProcessor?
    private var hdrNetProcessor: HDRNetProcessor?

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

        // Fast ZSL path if enabled and ring buffer already has frames
        if currentMode == .photo && settings.enableZSLBuffer {
            zslLock.lock()
            let buffered = zslRing
            zslLock.unlock()
            if buffered.count >= min(3, frameCount) {
                DispatchQueue.main.async {
                    self.onCaptureStatus?("HDR+ ZSL merging \(buffered.count) frames…")
                }
                finishBurstMerge(frames: Array(buffered.suffix(frameCount)), rawDNG: nil)
                return
            }
        }

        sessionQueue.async {
            self.burstFrames.removeAll(keepingCapacity: true)
            self.burstPrimaryDNG = nil
            self.expectedBurstCount = frameCount
            self.pendingBurstCount = frameCount

            DispatchQueue.main.async {
                self.onCaptureStatus?("Capturing \(frameCount) frame burst…")
            }

            let rawTypes = self.photoOutput.availableRawPhotoPixelFormatTypes
            for i in 0..<frameCount {
                let photoSettings: AVCapturePhotoSettings
                if i == 0, self.settings.saveDualDNGAndHEIC, let rawType = rawTypes.first {
                    photoSettings = AVCapturePhotoSettings(
                        rawPixelFormatType: rawType,
                        processedFormat: [AVVideoCodecKey: AVVideoCodecType.jpeg]
                    )
                } else {
                    photoSettings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                }
                photoSettings.isHighResolutionPhotoEnabled = true
                // Prioritize capture speed on secondary burst frames so Apple's ISP doesn't add 1.5s/frame lag
                photoSettings.photoQualityPrioritization = (i == 0) ? .balanced : .speed
                self.photoOutput.capturePhoto(with: photoSettings, delegate: self)
            }
        }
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

    private func finishBurstMerge(frames: [CIImage], rawDNG: Data?) {
        guard let processor = hdrPlusProcessor else { return }
        let useSuperRes = settings.enableSuperResZoom && activeLens == .tele
        processor.mergeAndDevelop(
            frames: frames,
            superRes2x: useSuperRes,
            hdrNet: hdrNetProcessor,
            settings: settings,
            shadows: overrides.shadowsAmount,
            highlights: overrides.highlightsAmount
        ) { [weak self] finalImage in
            guard let self = self else { return }
            processor.saveToPhotos(
                image: finalImage,
                rawDNGData: self.settings.saveDualDNGAndHEIC ? rawDNG : nil
            )
            self.onPhotoSaved?(finalImage)
            let dngTag = (rawDNG != nil && self.settings.saveDualDNGAndHEIC) ? " + DNG" : ""
            self.onCaptureStatus?("Saved HDR+ (\(frames.count)f)\(dngTag)")
        }
    }
}

extension CaptureEngine: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let err = error {
            NSLog("[GCamJB] Photo capture error: %@", err.localizedDescription)
        } else if let data = photo.fileDataRepresentation() {
            if photo.isRawPhoto {
                burstPrimaryDNG = data
                return // DNG paired with the processed frame from shot 0
            }
            if let ci = CIImage(data: data) {
                burstFrames.append(ci)
            }
        }

        pendingBurstCount -= 1
        if pendingBurstCount <= 0 {
            let captured = burstFrames
            let dng = burstPrimaryDNG
            burstFrames.removeAll()
            burstPrimaryDNG = nil
            DispatchQueue.main.async {
                self.onCaptureStatus?("Merging \(captured.count) frames…")
            }
            finishBurstMerge(frames: captured, rawDNG: dng)
        }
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
