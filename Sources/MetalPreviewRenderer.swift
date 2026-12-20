import Foundation
import Metal
import MetalKit
import CoreVideo

final class MetalPreviewRenderer: NSObject, MTKViewDelegate {
    struct PreviewParams {
        var colorProfile: Int32
        var showZebras: Int32
        var showFocusPeaking: Int32
        var shadows: Float
        var highlights: Float
        var sharpen: Float
        var zebraThreshold: Float
        var peakingThreshold: Float
        var time: Float
        var pad0: Float
    }

    let device: MTLDevice?
    let library: MTLLibrary?
    private let commandQueue: MTLCommandQueue?
    private var renderPipeline: MTLRenderPipelineState?
    private var histogramPipeline: MTLComputePipelineState?
    private var textureCache: CVMetalTextureCache?
    private var histogramBuffer: MTLBuffer?

    private let lock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private var frameCounter = 0

    var settings = SettingsStore.shared
    var overrides = ManualOverrides()
    var onHistogramUpdate: (([UInt32]) -> Void)?
    var metalErrorMessage: String?

    override init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        if let dev = dev {
            do {
                self.library = try dev.makeLibrary(source: MetalShadersSource.librarySource, options: nil)
            } catch {
                self.library = nil
                self.metalErrorMessage = "Shader compile error: \(error.localizedDescription)"
                NSLog("[GCamJB] Metal shader compile failed: %@", error.localizedDescription)
            }
        } else {
            self.library = nil
            self.metalErrorMessage = "MTLCreateSystemDefaultDevice returned nil"
            NSLog("[GCamJB] MTLCreateSystemDefaultDevice returned nil")
        }
        super.init()

        if let dev = dev {
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &textureCache)
            self.histogramBuffer = dev.makeBuffer(length: 256 * MemoryLayout<UInt32>.size, options: .storageModeShared)

            if let lib = self.library {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = lib.makeFunction(name: "fullscreenVertex")
                desc.fragmentFunction = lib.makeFunction(name: "previewFragment")
                desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                self.renderPipeline = try? dev.makeRenderPipelineState(descriptor: desc)

                if let histFn = lib.makeFunction(name: "computeHistogram") {
                    self.histogramPipeline = try? dev.makeComputePipelineState(function: histFn)
                }
            }
        }
    }

    func updateFrame(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        latestPixelBuffer = pixelBuffer
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        lock.lock()
        let pixelBuffer = latestPixelBuffer
        lock.unlock()

        guard let pb = pixelBuffer,
              let cache = textureCache,
              let queue = commandQueue,
              let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor,
              let rps = renderPipeline,
              let cmd = queue.makeCommandBuffer() else { return }

        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pb,
            nil,
            .bgra8Unorm,
            w,
            h,
            0,
            &cvTex
        )
        guard status == kCVReturnSuccess,
              let metalCVTex = cvTex,
              let inputTex = CVMetalTextureGetTexture(metalCVTex) else { return }

        // Update live luminance histogram every 6th frame to keep GPU cool
        frameCounter += 1
        if settings.showHistogram, frameCounter % 6 == 0,
           let histPSO = histogramPipeline,
           let histBuf = histogramBuffer {
            memset(histBuf.contents(), 0, histBuf.length)
            if let comp = cmd.makeComputeCommandEncoder() {
                comp.setComputePipelineState(histPSO)
                comp.setTexture(inputTex, index: 0)
                comp.setBuffer(histBuf, offset: 0, index: 0)
                let gx = ((w / 4) + 15) / 16
                let gy = ((h / 4) + 15) / 16
                comp.dispatchThreadgroups(MTLSize(width: max(1, gx), height: max(1, gy), depth: 1),
                                          threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                comp.endEncoding()
            }
        }

        var params = PreviewParams(
            colorProfile: settings.colorProfile.shaderIndex,
            showZebras: settings.showZebras ? 1 : 0,
            showFocusPeaking: settings.showFocusPeaking ? 1 : 0,
            shadows: overrides.shadowsAmount,
            highlights: overrides.highlightsAmount,
            sharpen: settings.sharpenStrength,
            zebraThreshold: 0.94,
            peakingThreshold: 0.18,
            time: Float(CFAbsoluteTimeGetCurrent().truncatingRemainder(dividingBy: 1000.0)),
            pad0: 0
        )

        if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
            enc.setRenderPipelineState(rps)
            enc.setFragmentTexture(inputTex, index: 0)
            enc.setFragmentBytes(&params, length: MemoryLayout<PreviewParams>.size, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        }

        if settings.showHistogram, frameCounter % 6 == 0, let histBuf = histogramBuffer {
            cmd.addCompletedHandler { [weak self] _ in
                let ptr = histBuf.contents().bindMemory(to: UInt32.self, capacity: 256)
                let bins = Array(UnsafeBufferPointer(start: ptr, count: 256))
                DispatchQueue.main.async {
                    self?.onHistogramUpdate?(bins)
                }
            }
        }

        cmd.present(drawable)
        cmd.commit()
    }
}
