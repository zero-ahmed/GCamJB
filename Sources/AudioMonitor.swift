import Foundation
import AVFoundation
import Accelerate

final class AudioMonitor {
    var onLevelUpdate: ((Float, Float) -> Void)? // (rmsDB, peakDB)

    private var lastRMS: Float = -60
    private var lastPeak: Float = -60

    func availableInputPorts() -> [AVAudioSessionPortDescription] {
        let session = AVAudioSession.sharedInstance()
        return session.availableInputs ?? []
    }

    func selectInputPort(uid: String?) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            if let uid = uid, let match = session.availableInputs?.first(where: { $0.uid == uid }) {
                try session.setPreferredInput(match)
            } else {
                try session.setPreferredInput(nil)
            }
        } catch {
            NSLog("[GCamJB] Audio input select error: %@", error.localizedDescription)
        }
    }

    func processAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var lengthAtOffset = 0
        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == noErr, let ptr = dataPointer else { return }

        let sampleCount = totalLength / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }

        ptr.withMemoryRebound(to: Int16.self, capacity: sampleCount) { samples in
            var floatSamples = [Float](repeating: 0, count: sampleCount)
            vDSP_vflt16(samples, 1, &floatSamples, 1, vDSP_Length(sampleCount))
            var scale: Float = 1.0 / 32768.0
            vDSP_vsmul(floatSamples, 1, &scale, &floatSamples, 1, vDSP_Length(sampleCount))

            var rms: Float = 0
            vDSP_rmsqv(floatSamples, 1, &rms, vDSP_Length(sampleCount))
            var peak: Float = 0
            vDSP_maxmgv(floatSamples, 1, &peak, vDSP_Length(sampleCount))

            let rmsDB = max(-60, 20.0 * log10(max(rms, 0.0001)))
            let peakDB = max(-60, 20.0 * log10(max(peak, 0.0001)))

            self.lastRMS = rmsDB
            self.lastPeak = peakDB

            DispatchQueue.main.async {
                self.onLevelUpdate?(rmsDB, peakDB)
            }
        }
    }

    var currentRMSDB: Float { lastRMS }
    var currentPeakDB: Float { lastPeak }
}
