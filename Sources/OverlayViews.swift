import UIKit
import CoreMotion

// MARK: - Live Luminance Histogram

final class HistogramView: UIView {
    private var bins: [UInt32] = Array(repeating: 0, count: 256)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.45)
        layer.cornerRadius = 6
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(bins: [UInt32]) {
        guard bins.count == 256 else { return }
        self.bins = bins
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let maxVal = max(1, bins.max() ?? 1)
        let w = rect.width
        let h = rect.height
        let stepX = w / 256.0

        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: h))
        for i in 0..<256 {
            let norm = CGFloat(bins[i]) / CGFloat(maxVal)
            let y = h - min(1.0, norm) * (h - 4)
            path.addLine(to: CGPoint(x: CGFloat(i) * stepX, y: y))
        }
        path.addLine(to: CGPoint(x: w, y: h))
        path.close()

        ctx.setFillColor(UIColor.white.withAlphaComponent(0.75).cgColor)
        ctx.addPath(path.cgPath)
        ctx.fillPath()
    }
}

// MARK: - Framing Guides (3×3, Golden, 2.39:1, 16:9, 4:3)

final class FramingGuideView: UIView {
    var guide: FramingGuide = .thirds {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard guide != .off, let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.75)

        switch guide {
        case .off:
            return
        case .thirds:
            drawGrid(ctx: ctx, rect: rect, ratios: [1.0/3.0, 2.0/3.0])
        case .golden:
            drawGrid(ctx: ctx, rect: rect, ratios: [0.382, 0.618])
        case .cinema239:
            drawAspectMask(ctx: ctx, rect: rect, aspect: 2.39)
        case .wide169:
            drawAspectMask(ctx: ctx, rect: rect, aspect: 16.0 / 9.0)
        case .standard43:
            drawAspectMask(ctx: ctx, rect: rect, aspect: 4.0 / 3.0)
        }
    }

    private func drawGrid(ctx: CGContext, rect: CGRect, ratios: [CGFloat]) {
        for r in ratios {
            let x = rect.width * r
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: rect.height))
            let y = rect.height * r
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: rect.width, y: y))
        }
        ctx.strokePath()
    }

    private func drawAspectMask(ctx: CGContext, rect: CGRect, aspect: CGFloat) {
        let currentAspect = rect.width / max(1, rect.height)
        var target = rect
        if aspect > currentAspect {
            let h = rect.width / aspect
            target = CGRect(x: 0, y: (rect.height - h) / 2, width: rect.width, height: h)
        } else {
            let w = rect.height * aspect
            target = CGRect(x: (rect.width - w) / 2, y: 0, width: w, height: rect.height)
        }
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.45).cgColor)
        if target.minY > 0 {
            ctx.fill(CGRect(x: 0, y: 0, width: rect.width, height: target.minY))
            ctx.fill(CGRect(x: 0, y: target.maxY, width: rect.width, height: rect.height - target.maxY))
        }
        if target.minX > 0 {
            ctx.fill(CGRect(x: 0, y: 0, width: target.minX, height: rect.height))
            ctx.fill(CGRect(x: target.maxX, y: 0, width: rect.width - target.maxX, height: rect.height))
        }
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.75).cgColor)
        ctx.stroke(target)
    }
}

// MARK: - Horizon Level (CoreMotion)

final class HorizonLevelView: UIView {
    private let motionManager = CMMotionManager()
    private let lineLayer = CAShapeLayer()
    private var isLevel = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        lineLayer.lineWidth = 1.5
        lineLayer.strokeColor = UIColor.white.withAlphaComponent(0.7).cgColor
        layer.addSublayer(lineLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    func start() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self = self, let g = data?.gravity else { return }
            let angle = atan2(g.x, -g.y)
            self.isLevel = abs(angle) < 0.025
            self.lineLayer.strokeColor = (self.isLevel ? UIColor.systemYellow : UIColor.white.withAlphaComponent(0.65)).cgColor
            self.transform = CGAffineTransform(rotationAngle: CGFloat(angle))
        }
    }

    func stop() {
        motionManager.stopDeviceMotionUpdates()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath()
        let midY = bounds.midY
        path.move(to: CGPoint(x: 0, y: midY))
        path.addLine(to: CGPoint(x: bounds.width * 0.35, y: midY))
        path.move(to: CGPoint(x: bounds.width * 0.65, y: midY))
        path.addLine(to: CGPoint(x: bounds.width, y: midY))
        lineLayer.path = path.cgPath
    }
}

// MARK: - Audio VU Meter

final class AudioVUMeterView: UIView {
    private let rmsBar = UIView()
    private let peakLine = UIView()
    private var rmsWidthConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.5)
        layer.cornerRadius = 3
        clipsToBounds = true

        rmsBar.backgroundColor = .systemGreen
        rmsBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rmsBar)

        peakLine.backgroundColor = .white
        peakLine.frame = CGRect(x: 0, y: 0, width: 2, height: 6)
        addSubview(peakLine)

        let wc = rmsBar.widthAnchor.constraint(equalToConstant: 0)
        rmsWidthConstraint = wc
        NSLayoutConstraint.activate([
            rmsBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            rmsBar.topAnchor.constraint(equalTo: topAnchor),
            rmsBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            wc
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(rmsDB: Float, peakDB: Float) {
        let normRMS = CGFloat(max(0, min(1, (rmsDB + 60.0) / 60.0)))
        let normPeak = CGFloat(max(0, min(1, (peakDB + 60.0) / 60.0)))

        rmsWidthConstraint?.constant = bounds.width * normRMS
        if peakDB > -3 {
            rmsBar.backgroundColor = .systemRed
        } else if peakDB > -12 {
            rmsBar.backgroundColor = .systemYellow
        } else {
            rmsBar.backgroundColor = .systemGreen
        }
        peakLine.frame = CGRect(x: max(0, bounds.width * normPeak - 2), y: 0, width: 2, height: bounds.height)
    }
}
