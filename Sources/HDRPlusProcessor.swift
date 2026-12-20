import Foundation
import Metal
import CoreImage
import UIKit
import Photos

/// Implements the HDR+ burst alignment & motion-robust temporal merge core
/// inspired by martin-marek/hdr-plus-swift, tuned for jailbroken iPhone 7/8/X.
final class HDRPlusProcessor {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let mergePipeline: MTLComputePipelineState?
    private let normalizePipeline: MTLComputePipelineState?
    private let sharpenPipeline: MTLComputePipelineState?
    private let ciContext: CIContext

    init(device: MTLDevice, library: MTLLibrary?) {
        self.device = device
        self.commandQueue = device.makeCommandQueue()!
        self.ciContext = CIContext(mtlDevice: device)

        if let fn = library?.makeFunction(name: "hdrPlusRobustMerge") {
            self.mergePipeline = try? device.makeComputePipelineState(function: fn)
        } else {
            self.mergePipeline = nil
        }

        if let fn = library?.makeFunction(name: "hdrPlusNormalize") {
            self.normalizePipeline = try? device.makeComputePipelineState(function: fn)
        } else {
            self.normalizePipeline = nil
        }

        if let fn = library?.makeFunction(name: "sharpenDenoise") {
            self.sharpenPipeline = try? device.makeComputePipelineState(function: fn)
        } else {
            self.sharpenPipeline = nil
        }
    }

    /// Merges a burst of RAW/DNG or processed CGImage frames using motion-robust
    /// L1/Gaussian rejection on the GPU, then optionally applies HDRNet + sharpen/denoise.
    func mergeAndDevelop(
        frames: [CIImage],
        superRes2x: Bool,
        hdrNet: HDRNetProcessor?,
        settings: SettingsStore,
        shadows: Float,
        highlights: Float,
        completion: @escaping (UIImage?) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let refImage = frames.first else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            let targetExtent = refImage.extent.integral
            let width = max(1, Int(targetExtent.width))
            let height = max(1, Int(targetExtent.height))

            // Single-frame fallback or missing pipeline
            guard frames.count > 1,
                  let mergePSO = self.mergePipeline,
                  let refTex = self.makeTexture(from: refImage, width: width, height: height),
                  let accumTex = self.makeEmptyTexture(width: width, height: height, pixelFormat: .rgba16Float),
                  let weightTex = self.makeEmptyTexture(width: width, height: height, pixelFormat: .r16Float),
                  let cmd = self.commandQueue.makeCommandBuffer() else {
                var single = refImage
                if let hdrNet = hdrNet, settings.enableHDRNet {
                    single = hdrNet.enhance(
                        image: single,
                        strength: settings.hdrNetStrength,
                        shadows: shadows,
                        highlights: highlights
                    )
                }
                let ui = self.renderUIImage(from: single)
                DispatchQueue.main.async { completion(ui) }
                return
            }

            // Initialize accum with reference frame weight = 1.0
            self.seedAccumulator(refTex: refTex, accumTex: accumTex, weightTex: weightTex, cmd: cmd)

            var noiseSigma: Float = 0.04
            var shift = SIMD2<Float>(0, 0)

            for idx in 1..<frames.count {
                guard let altTex = self.makeTexture(from: frames[idx], width: width, height: height) else { continue }
                if let enc = cmd.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(mergePSO)
                    enc.setTexture(refTex, index: 0)
                    enc.setTexture(altTex, index: 1)
                    enc.setTexture(accumTex, index: 2)
                    enc.setTexture(weightTex, index: 3)
                    enc.setBytes(&noiseSigma, length: MemoryLayout<Float>.size, index: 0)
                    enc.setBytes(&shift, length: MemoryLayout<SIMD2<Float>>.size, index: 1)

                    let tg = MTLSize(width: 16, height: 16, depth: 1)
                    let grid = MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1)
                    enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
                    enc.endEncoding()
                }
            }

            cmd.commit()
            cmd.waitUntilCompleted()

            guard var mergedCI = self.normalizeAccumulator(accumTex: accumTex, weightTex: weightTex, extent: targetExtent) else {
                DispatchQueue.main.async { completion(self.renderUIImage(from: refImage)) }
                return
            }

            if superRes2x {
                let scale = CGAffineTransform(scaleX: 1.5, y: 1.5)
                mergedCI = mergedCI.transformed(by: scale)
            }

            if let hdrNet = hdrNet, settings.enableHDRNet {
                mergedCI = hdrNet.enhance(
                    image: mergedCI,
                    strength: settings.hdrNetStrength,
                    shadows: shadows,
                    highlights: highlights
                )
            }

            if let sharpenPSO = self.sharpenPipeline,
               let inTex = self.makeTexture(from: mergedCI, width: Int(mergedCI.extent.width), height: Int(mergedCI.extent.height)),
               let outTex = self.makeEmptyTexture(width: inTex.width, height: inTex.height, pixelFormat: .rgba16Float),
               let sCmd = self.commandQueue.makeCommandBuffer(),
               let enc = sCmd.makeComputeCommandEncoder() {
                var sh = settings.sharpenStrength
                var dn = settings.denoiseStrength
                enc.setComputePipelineState(sharpenPSO)
                enc.setTexture(inTex, index: 0)
                enc.setTexture(outTex, index: 1)
                enc.setBytes(&sh, length: MemoryLayout<Float>.size, index: 0)
                enc.setBytes(&dn, length: MemoryLayout<Float>.size, index: 1)
                let tg = MTLSize(width: 16, height: 16, depth: 1)
                let grid = MTLSize(width: (inTex.width + 15) / 16, height: (inTex.height + 15) / 16, depth: 1)
                enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
                enc.endEncoding()
                sCmd.commit()
                sCmd.waitUntilCompleted()
                if let ci = CIImage(mtlTexture: outTex, options: [.colorSpace: CGColorSpaceCreateDeviceRGB()]) {
                    mergedCI = ci
                }
            }

            let finalImage = self.renderUIImage(from: mergedCI)
            DispatchQueue.main.async { completion(finalImage) }
        }
    }

    private func seedAccumulator(refTex: MTLTexture, accumTex: MTLTexture, weightTex: MTLTexture, cmd: MTLCommandBuffer) {
        if let blit = cmd.makeBlitCommandEncoder() {
            blit.copy(from: refTex,
                      sourceSlice: 0,
                      sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: refTex.width, height: refTex.height, depth: 1),
                      to: accumTex,
                      destinationSlice: 0,
                      destinationLevel: 0,
                      destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.endEncoding()
        }
        // Weight texture seeded at 1.0 by normalize fallback when prevW == 0
        let ones = [Float16](repeating: 1.0, count: weightTex.width * weightTex.height)
        ones.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                weightTex.replace(
                    region: MTLRegionMake2D(0, 0, weightTex.width, weightTex.height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: weightTex.width * MemoryLayout<Float16>.size
                )
            }
        }
    }

    private func normalizeAccumulator(accumTex: MTLTexture, weightTex: MTLTexture, extent: CGRect) -> CIImage? {
        if let normPSO = normalizePipeline,
           let normTex = makeEmptyTexture(width: accumTex.width, height: accumTex.height, pixelFormat: .rgba16Float),
           let cmd = commandQueue.makeCommandBuffer(),
           let enc = cmd.makeComputeCommandEncoder() {
            enc.setComputePipelineState(normPSO)
            enc.setTexture(accumTex, index: 0)
            enc.setTexture(weightTex, index: 1)
            enc.setTexture(normTex, index: 2)
            let tg = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: (accumTex.width + 15) / 16, height: (accumTex.height + 15) / 16, depth: 1)
            enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            if let normCI = CIImage(mtlTexture: normTex, options: [.colorSpace: CGColorSpaceCreateDeviceRGB()]) {
                return normCI.cropped(to: CGRect(x: 0, y: 0, width: extent.width, height: extent.height))
            }
        }
        guard let accCI = CIImage(mtlTexture: accumTex, options: [.colorSpace: CGColorSpaceCreateDeviceRGB()]) else {
            return nil
        }
        return accCI.cropped(to: CGRect(x: 0, y: 0, width: extent.width, height: extent.height))
    }

    private func makeEmptyTexture(width: Int, height: Int, pixelFormat: MTLPixelFormat) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        return device.makeTexture(descriptor: desc)
    }

    private func makeTexture(from image: CIImage, width: Int, height: Int) -> MTLTexture? {
        guard let tex = makeEmptyTexture(width: width, height: height, pixelFormat: .rgba16Float),
              let cmd = commandQueue.makeCommandBuffer() else { return nil }
        ciContext.render(
            image,
            to: tex,
            commandBuffer: cmd,
            bounds: image.extent,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        cmd.commit()
        cmd.waitUntilCompleted()
        return tex
    }

    private func renderUIImage(from image: CIImage) -> UIImage? {
        guard let cg = ciContext.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg, scale: 1.0, orientation: .right)
    }

    func saveToPhotos(image: UIImage?, rawDNGData: Data?) {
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
            if !ok, let err = err {
                NSLog("[GCamJB] Photos save error: %@", err.localizedDescription)
            }
        }
    }
}
