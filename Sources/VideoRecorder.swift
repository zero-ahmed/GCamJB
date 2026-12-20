import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import Photos
import UIKit

final class VideoRecorder {
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var outputURL: URL?
    private(set) var isRecording = false
    private var sessionStarted = false
    private var configured = false

    private var requestedFPS: Int = 24
    private var requestedCodec: VideoCodec = .h264
    private var requestedBitrateMbps: Int = 40

    private let writerQueue = DispatchQueue(label: "com.tatti.gcamjb.videowriter", qos: .userInitiated)
    var onError: ((String) -> Void)?

    func startRecording(
        width: Int32,
        height: Int32,
        fps: Int,
        codec: VideoCodec,
        bitrateMbps: Int
    ) throws {
        let filename = "GCamJB_\(Int(Date().timeIntervalSince1970)).mov"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: url)

        writerQueue.sync {
            self.outputURL = url
            self.requestedFPS = max(15, fps)
            self.requestedCodec = codec
            self.requestedBitrateMbps = max(8, bitrateMbps)
            self.assetWriter = nil
            self.videoInput = nil
            self.audioInput = nil
            self.configured = false
            self.sessionStarted = false
            self.isRecording = true
        }
    }

    /// Lazily configure AVAssetWriter from the FIRST real CVPixelBuffer so
    /// width/height ALWAYS match the actual camera stream (no silent writer failure).
    private func configureWriterIfNeeded(for pixelBuffer: CVPixelBuffer, firstTime: CMTime) -> Bool {
        if configured { return assetWriter != nil }
        configured = true

        guard let url = outputURL else { return false }
        let actualW = CVPixelBufferGetWidth(pixelBuffer)
        let actualH = CVPixelBufferGetHeight(pixelBuffer)
        guard actualW > 0, actualH > 0 else { return false }

        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            let averageBitRate = requestedBitrateMbps * 1_000_000

            let compressionProps: [String: Any] = [
                AVVideoAverageBitRateKey: averageBitRate,
                AVVideoExpectedSourceFrameRateKey: requestedFPS,
                AVVideoMaxKeyFrameIntervalKey: requestedFPS
            ]

            // Use H.264 if HEVC is unavailable for the current preset
            let codecType = requestedCodec.avCodecType
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: codecType,
                AVVideoWidthKey: actualW,
                AVVideoHeightKey: actualH,
                AVVideoCompressionPropertiesKey: compressionProps
            ]

            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true
            vInput.transform = CGAffineTransform(rotationAngle: .pi / 2)

            let aSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 44100,
                AVEncoderBitRateKey: 128000
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
            aInput.expectsMediaDataInRealTime = true

            if writer.canAdd(vInput) { writer.add(vInput) }
            if writer.canAdd(aInput) { writer.add(aInput) }

            guard writer.startWriting() else {
                let msg = writer.error?.localizedDescription ?? "startWriting failed"
                NSLog("[GCamJB] VideoRecorder %@", msg)
                DispatchQueue.main.async { self.onError?(msg) }
                self.isRecording = false
                return false
            }

            writer.startSession(atSourceTime: firstTime)
            self.assetWriter = writer
            self.videoInput = vInput
            self.audioInput = aInput
            self.sessionStarted = true
            return true
        } catch {
            NSLog("[GCamJB] VideoRecorder config error: %@", error.localizedDescription)
            DispatchQueue.main.async { self.onError?(error.localizedDescription) }
            self.isRecording = false
            return false
        }
    }

    func appendVideoSample(_ sampleBuffer: CMSampleBuffer) {
        writerQueue.async {
            guard self.isRecording, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard self.configureWriterIfNeeded(for: pb, firstTime: pts),
                  let writer = self.assetWriter,
                  let vInput = self.videoInput else { return }

            if writer.status == .failed {
                let msg = writer.error?.localizedDescription ?? "writer failed"
                NSLog("[GCamJB] VideoRecorder status failed: %@", msg)
                DispatchQueue.main.async { self.onError?(msg) }
                self.isRecording = false
                return
            }

            if vInput.isReadyForMoreMediaData {
                if !vInput.append(sampleBuffer), let err = writer.error {
                    NSLog("[GCamJB] Video append error: %@", err.localizedDescription)
                }
            }
        }
    }

    func appendAudioSample(_ sampleBuffer: CMSampleBuffer) {
        writerQueue.async {
            guard self.isRecording, self.sessionStarted, let aInput = self.audioInput else { return }
            if aInput.isReadyForMoreMediaData {
                aInput.append(sampleBuffer)
            }
        }
    }

    func stopRecording(completion: @escaping (Result<URL, Error>) -> Void) {
        writerQueue.async {
            guard self.isRecording else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "GCamJB.VideoRecorder", code: -1, userInfo: [NSLocalizedDescriptionKey: "Not recording"])))
                }
                return
            }
            self.isRecording = false

            guard let writer = self.assetWriter, let url = self.outputURL else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "GCamJB.VideoRecorder", code: -2, userInfo: [NSLocalizedDescriptionKey: "No video frames received"])))
                }
                return
            }

            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()

            writer.finishWriting {
                if writer.status == .completed {
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                    }) { ok, err in
                        DispatchQueue.main.async {
                            if ok {
                                completion(.success(url))
                            } else {
                                let e = err ?? NSError(domain: "GCamJB.Photos", code: -3, userInfo: [NSLocalizedDescriptionKey: "Photos save denied"])
                                completion(.failure(e))
                            }
                        }
                    }
                } else {
                    let err = writer.error ?? NSError(domain: "GCamJB.VideoRecorder", code: -4, userInfo: [NSLocalizedDescriptionKey: "Finish writing failed"])
                    DispatchQueue.main.async {
                        completion(.failure(err))
                    }
                }
                self.assetWriter = nil
                self.videoInput = nil
                self.audioInput = nil
                self.configured = false
                self.sessionStarted = false
            }
        }
    }
}
