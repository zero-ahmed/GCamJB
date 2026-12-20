import Foundation
import AVFoundation
import CoreMedia
import Photos

final class VideoRecorder {
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var outputURL: URL?
    private(set) var isRecording = false
    private var sessionStarted = false
    private var targetFPS: Int = 24

    private let writerQueue = DispatchQueue(label: "com.tatti.gcamjb.videowriter", qos: .userInitiated)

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

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let averageBitRate = max(8, bitrateMbps) * 1_000_000

        let compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: averageBitRate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps
        ]

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: Int(width),
            AVVideoHeightKey: Int(height),
            AVVideoCompressionPropertiesKey: compressionProps
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        // Lock timebase precisely for 24fps / 25fps cinema clips to avoid audio drift.
        vInput.mediaTimeScale = CMTimeScale(fps * 100)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 2,
            AVSampleRateKey: 48000,
            AVEncoderBitRateKey: 192000
        ]
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        aInput.expectsMediaDataInRealTime = true

        if writer.canAdd(vInput) { writer.add(vInput) }
        if writer.canAdd(aInput) { writer.add(aInput) }

        writer.startWriting()

        writerQueue.sync {
            self.assetWriter = writer
            self.videoInput = vInput
            self.audioInput = aInput
            self.outputURL = url
            self.targetFPS = fps
            self.sessionStarted = false
            self.isRecording = true
        }
    }

    func appendVideoSample(_ sampleBuffer: CMSampleBuffer) {
        writerQueue.async {
            guard self.isRecording, let writer = self.assetWriter, let vInput = self.videoInput else { return }
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if !self.sessionStarted {
                writer.startSession(atSourceTime: timestamp)
                self.sessionStarted = true
            }
            if vInput.isReadyForMoreMediaData {
                vInput.append(sampleBuffer)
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
            guard self.isRecording, let writer = self.assetWriter, let url = self.outputURL else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "GCamJB.VideoRecorder", code: -1, userInfo: [NSLocalizedDescriptionKey: "Not recording"])))
                }
                return
            }
            self.isRecording = false
            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()

            writer.finishWriting {
                if writer.status == .completed {
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                    }) { _, _ in }
                    DispatchQueue.main.async {
                        completion(.success(url))
                    }
                } else {
                    let err = writer.error ?? NSError(domain: "GCamJB.VideoRecorder", code: -2, userInfo: [NSLocalizedDescriptionKey: "Finish writing failed"])
                    DispatchQueue.main.async {
                        completion(.failure(err))
                    }
                }
                self.assetWriter = nil
                self.videoInput = nil
                self.audioInput = nil
            }
        }
    }
}
