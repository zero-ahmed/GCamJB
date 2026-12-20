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
    private let seedPipeline: MTLComputePipelineState?
    private let mergePipeline: MTLComputePipelineState?
    private let normalizePipeline: MTLComputePipelineState?
    private let sharpenPipeline: MTLComputePipelineState?
    private let ciContext: CIContext

    init(device: MTLDevice, library: MTLLibrary?) {
        self.device = device
        self.commandQueue = device.makeCommandQueue()!
        self.ciContext = CIContext(mtlDevice: device)

        if let fn = library?.makeFunction(name: "hdrPlusSeed") {
            self.seedPipeline = try? device.makeComputePipelineState(function: fn)
        } else {
            self.seedPipeline = nil
        }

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
    /// L1/Gaussian rejection on the GPU in a SINGLE command buffer (no intermediate stalls).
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

            // Single-frame fast path
            guard frames.count > 1,
                  let seedPSO = self.seedPipeline,
                  let mergePSO = self.mergePipeline,
                  let normPSO = self.normalizePipeline,
                  let cmd = self.commandQueue.makeCommandBuffer(),
                  let refTex = self.makePrivateTexture(width: width, height: height, pixelFormat: .rgba16Float),
                  let accumTex = self.makePrivateTexture(width: width, height: height, pixelFormat: .rgba16Float),
                  let weightTex = self.makePrivateTexture(width: width, height: height, pixelFormat: .r16Float),
                  let normTex = self.makePrivateTexture(width: width, height: height, pixelFormat: .rgba16Float) else {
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

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let tg = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1)

            // Encode reference render + GPU seed (zero CPU buffer upload!)
            self.ciContext.render(refImage, to: refTex, commandBuffer: cmd, bounds: targetExtent, colorSpace: colorSpace)
            if let enc = cmd.makeComputeCommandEncoder() {
                enc.setComputePipelineState(seedPSO)
                enc.setTexture(refTex, index: 0)
                enc.setTexture(accumTex, index: 1)
                enc.setTexture(weightTex, index: 2)
                enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
                enc.endEncoding()
            }

            // Encode every alternate frame merge in the same command buffer
            var noiseSigma: Float = 0.045
            var shift = SIMD2<Float>(0, 0)
            for idx in 1..<frames.count {
                guard let altTex = self.makePrivateTexture(width: width, height: height, pixelFormat: .rgba16Float) else { continue }
                self.ciContext.render(frames[idx], to: altTex, commandBuffer: cmd, bounds: frames[idx].extent, colorSpace: colorSpace)
                if let enc = cmd.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(mergePSO)
                    enc.setTexture(refTex, index: 0)
                    enc.setTexture(altTex, index: 1)
                    enc.setTexture(accumTex, index: 2)
                    enc.setTexture(weightTex, index: 3)
                    enc.setBytes(&noiseSigma, length: MemoryLayout<Float>.size, index: 0)
                    enc.setBytes(&shift, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
                    enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
                    enc.endEncoding()
                }
            }

            // Normalize on GPU inside the same command buffer
            if let enc = cmd.makeComputeCommandEncoder() {
                enc.setComputePipelineState(normPSO)
                enc.setTexture(accumTex, index: 0)
                enc.setTexture(weightTex, index: 1)
                enc.setTexture(normTex, index: 2)
                enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
                enc.endEncoding()
            }

            // Single commit & wait for the ENTIRE HDR+ burst stack
            cmd.commit()
            cmd.waitUntilCompleted()

            guard var mergedCI = CIImage(mtlTexture: normTex, options: [.colorSpace: colorSpace])?
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: height)) else {
                DispatchQueue.main.async { completion(self.renderUIImage(from: refImage)) }
                return
            }

            if superRes2x {
                mergedCI = mergedCI.transformed(by: CGAffineTransform(scaleX: 1.5, y: 1.5))
            }

            if let hdrNet = hdrNet, settings.enableHDRNet {
                mergedCI = hdrNet.enhance(
                    image: mergedCI,
                    strength: settings.hdrNetStrength,
                    shadows: shadows,
                    highlights: highlights
                )
            }

            // Skip expensive 3×3 sharpen/denoise loop if both sliders are near zero
            if (settings.sharpenStrength > 0.05 || settings.denoiseStrength > 0.05),
               let sharpenPSO = self.sharpenPipeline,
               let inTex = self.makePrivateTexture(width: Int(mergedCI.extent.width), height: Int(mergedCI.extent.height), pixelFormat: .rgba16Float),
               let outTex = self.makePrivateTexture(width: inTex.width, height: inTex.height, pixelFormat: .rgba16Float),
               let sCmd = self.commandQueue.makeCommandBuffer() {
                self.ciContext.render(mergedCI, to: inTex, commandBuffer: sCmd, bounds: mergedCI.extent, colorSpace: colorSpace)
                if let enc = sCmd.makeComputeCommandEncoder() {
                    var sh = settings.sharpenStrength
                    var dn = settings.denoiseStrength
                    enc.setComputePipelineState(sharpenPSO)
                    enc.setTexture(inTex, index: 0)
                    enc.setTexture(outTex, index: 1)
                    enc.setBytes(&sh, length: MemoryLayout<Float>.size, index: 0)
                    enc.setBytes(&dn, length: MemoryLayout<Float>.size, index: 1)
                    let sGrid = MTLSize(width: (inTex.width + 15) / 16, height: (inTex.height + 15) / 16, depth: 1)
                    enc.dispatchThreadgroups(sGrid, threadsPerThreadgroup: tg)
                    enc.endEncoding()
                }
                sCmd.commit()
                sCmd.waitUntilCompleted()
                if let ci = CIImage(mtlTexture: outTex, options: [.colorSpace: colorSpace]) {
                    mergedCI = ci
                }
            }

            let finalImage = self.renderUIImage(from: mergedCI)
            DispatchQueue.main.async { completion(finalImage) }
        }
    }

    private func makePrivateTexture(width: Int, height: Int, pixelFormat: MTLPixelFormat) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        return device.makeTexture(descriptor: desc)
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
