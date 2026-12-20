import Foundation
import Metal
import CoreImage

/// HDRNet bilateral grid processor running fully on Metal GPU (FP16) so older
/// A10/iPhone 7 devices without a Neural Engine get real-time local tone mapping.
/// Ready to plug in a CoreML low-res grid predictor (from creotiv/hdrnet-pytorch)
/// while keeping the full-resolution `bilateralSliceApply` op in native Metal.
final class HDRNetProcessor {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let slicePipeline: MTLComputePipelineState?
    private let ciContext: CIContext

    private let gridW = 16
    private let gridH = 12
    private let gridL = 8

    init(device: MTLDevice, library: MTLLibrary?) {
        self.device = device
        self.commandQueue = device.makeCommandQueue()!
        self.ciContext = CIContext(mtlDevice: device)
        if let fn = library?.makeFunction(name: "bilateralSliceApply") {
            self.slicePipeline = try? device.makeComputePipelineState(function: fn)
        } else {
            self.slicePipeline = nil
        }
    }

    func enhance(image: CIImage, strength: Float, shadows: Float, highlights: Float) -> CIImage {
        let width = max(1, Int(image.extent.width))
        let height = max(1, Int(image.extent.height))

        guard let slicePSO = slicePipeline,
              let inTex = make2DTexture(width: width, height: height, format: .rgba16Float),
              let outTex = make2DTexture(width: width, height: height, format: .rgba16Float),
              let gridA = makeAdaptiveGainGrid(),
              let gridB = makeAdaptiveBiasGrid(),
              let cmd = commandQueue.makeCommandBuffer() else {
            return image
        }

        ciContext.render(image, to: inTex, commandBuffer: cmd, bounds: image.extent, colorSpace: CGColorSpaceCreateDeviceRGB())

        if let enc = cmd.makeComputeCommandEncoder() {
            var s = strength
            var sh = shadows
            var hi = highlights
            enc.setComputePipelineState(slicePSO)
            enc.setTexture(inTex, index: 0)
            enc.setTexture(gridA, index: 1)
            enc.setTexture(gridB, index: 2)
            enc.setTexture(outTex, index: 3)
            enc.setBytes(&s, length: MemoryLayout<Float>.size, index: 0)
            enc.setBytes(&sh, length: MemoryLayout<Float>.size, index: 1)
            enc.setBytes(&hi, length: MemoryLayout<Float>.size, index: 2)

            let tg = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1)
            enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
            enc.endEncoding()
        }

        cmd.commit()
        cmd.waitUntilCompleted()

        return CIImage(mtlTexture: outTex, options: [.colorSpace: CGColorSpaceCreateDeviceRGB()]) ?? image
    }

    private func make2DTexture(width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        return device.makeTexture(descriptor: desc)
    }

    /// Generates an edge-preserving local tone-mapping affine gain grid (3D: W×H×L).
    /// Lifts shadows cleanly while compressing clipped highlights, mimicking HDRNet's
    /// learned bilateral curve until a trained CoreML coefficient predictor is dropped in.
    private func makeAdaptiveGainGrid() -> MTLTexture? {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = gridW
        desc.height = gridH
        desc.depth = gridL
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }

        var data = [Float16](repeating: 1.0, count: gridW * gridH * gridL * 4)
        for z in 0..<gridL {
            let l = Float(z) / Float(gridL - 1)
            // Lift dark luminance bins slightly, compress bright bins gently
            let gain = 1.0 + 0.35 * pow(1.0 - l, 2.0) - 0.14 * pow(l, 2.0)
            for y in 0..<gridH {
                for x in 0..<gridW {
                    let idx = ((z * gridH + y) * gridW + x) * 4
                    data[idx + 0] = Float16(gain)
                    data[idx + 1] = Float16(gain)
                    data[idx + 2] = Float16(gain)
                    data[idx + 3] = Float16(1.0)
                }
            }
        }
        data.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                tex.replace(
                    region: MTLRegionMake3D(0, 0, 0, gridW, gridH, gridL),
                    mipmapLevel: 0,
                    slice: 0,
                    withBytes: base,
                    bytesPerRow: gridW * 4 * MemoryLayout<Float16>.size,
                    bytesPerImage: gridW * gridH * 4 * MemoryLayout<Float16>.size
                )
            }
        }
        return tex
    }

    private func makeAdaptiveBiasGrid() -> MTLTexture? {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = gridW
        desc.height = gridH
        desc.depth = gridL
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }

        var data = [Float16](repeating: 0.0, count: gridW * gridH * gridL * 4)
        for z in 0..<gridL {
            let l = Float(z) / Float(gridL - 1)
            let bias = 0.025 * (1.0 - l) - 0.015 * l
            for y in 0..<gridH {
                for x in 0..<gridW {
                    let idx = ((z * gridH + y) * gridW + x) * 4
                    data[idx + 0] = Float16(bias)
                    data[idx + 1] = Float16(bias)
                    data[idx + 2] = Float16(bias)
                    data[idx + 3] = Float16(0.0)
                }
            }
        }
        data.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                tex.replace(
                    region: MTLRegionMake3D(0, 0, 0, gridW, gridH, gridL),
                    mipmapLevel: 0,
                    slice: 0,
                    withBytes: base,
                    bytesPerRow: gridW * 4 * MemoryLayout<Float16>.size,
                    bytesPerImage: gridW * gridH * 4 * MemoryLayout<Float16>.size
                )
            }
        }
        return tex
    }
}
