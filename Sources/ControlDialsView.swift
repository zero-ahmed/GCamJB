import UIKit

enum ManualParamKind: String, CaseIterable {
    case wb = "WB"
    case shutter = "SS"
    case iso = "ISO"
    case focus = "MF"
    case ev = "EV"
    case shadows = "SHD"
    case highlights = "HLT"
}

/// Semi-auto + Pro control bar usable directly in BOTH Auto and Pro modes.
/// Tap any chip (WB, SS, ISO, MF, EV, SHD, HLT) to tune & lock that parameter
/// while keeping every other parameter on Auto.
final class ControlDialsView: UIView {
    var overrides = ManualOverrides()
    var onOverridesChanged: ((ManualOverrides) -> Void)?

    private var activeParam: ManualParamKind?
    private let chipStack = UIStackView()
    private var chipButtons: [ManualParamKind: UIButton] = [:]
    private let sliderRow = UIStackView()
    private let slider = UISlider()
    private let valueLabel = UILabel()
    private let autoButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        refreshChips()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        let root = UIStackView()
        root.axis = .vertical
        root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)

        // Slider row (shown when a chip is selected)
        sliderRow.axis = .horizontal
        sliderRow.spacing = 8
        sliderRow.alignment = .center
        sliderRow.isHidden = true

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        valueLabel.textColor = .systemYellow
        valueLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true

        slider.minimumTrackTintColor = .systemYellow
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.3)
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)

        autoButton.setTitle("AUTO", for: .normal)
        autoButton.titleLabel?.font = .systemFont(ofSize: 11, weight: .bold)
        autoButton.setTitleColor(.white, for: .normal)
        autoButton.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        autoButton.layer.cornerRadius = 6
        autoButton.contentEdgeInsets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        autoButton.addTarget(self, action: #selector(resetActiveToAuto), for: .touchUpInside)

        sliderRow.addArrangedSubview(valueLabel)
        sliderRow.addArrangedSubview(slider)
        sliderRow.addArrangedSubview(autoButton)
        root.addArrangedSubview(sliderRow)

        // Chip scroll row
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        chipStack.axis = .horizontal
        chipStack.spacing = 6
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(chipStack)
        root.addArrangedSubview(scroll)

        for param in ManualParamKind.allCases {
            let btn = UIButton(type: .system)
            btn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            btn.layer.cornerRadius = 10
            btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
            btn.tag = ManualParamKind.allCases.firstIndex(of: param) ?? 0
            btn.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
            chipButtons[param] = btn
            chipStack.addArrangedSubview(btn)
        }

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 30),
            chipStack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 4),
            chipStack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -4),
            chipStack.topAnchor.constraint(equalTo: scroll.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            chipStack.heightAnchor.constraint(equalTo: scroll.heightAnchor)
        ])
    }

    @objc private func chipTapped(_ sender: UIButton) {
        let param = ManualParamKind.allCases[sender.tag]
        if activeParam == param {
            activeParam = nil
            sliderRow.isHidden = true
        } else {
            activeParam = param
            configureSlider(for: param)
            sliderRow.isHidden = false
        }
        refreshChips()
    }

    private func configureSlider(for param: ManualParamKind) {
        switch param {
        case .wb:
            slider.minimumValue = 2500
            slider.maximumValue = 8500
            slider.value = overrides.temperatureKelvin ?? 5200
        case .shutter:
            // Log-ish index: 1/4000s ... 1/2s
            slider.minimumValue = 0
            slider.maximumValue = 1
            let s = overrides.shutterSeconds ?? (1.0 / 120.0)
            slider.value = Float((log2(s) - log2(1.0 / 4000.0)) / (log2(0.5) - log2(1.0 / 4000.0)))
        case .iso:
            slider.minimumValue = 22
            slider.maximumValue = 1600
            slider.value = overrides.iso ?? 100
        case .focus:
            slider.minimumValue = 0
            slider.maximumValue = 1
            slider.value = overrides.lensPosition ?? 0.5
        case .ev:
            slider.minimumValue = -3
            slider.maximumValue = 3
            slider.value = overrides.evBias
        case .shadows:
            slider.minimumValue = -1
            slider.maximumValue = 1
            slider.value = overrides.shadowsAmount
        case .highlights:
            slider.minimumValue = -1
            slider.maximumValue = 1
            slider.value = overrides.highlightsAmount
        }
        updateValueLabel()
    }

    @objc private func sliderChanged() {
        guard let param = activeParam else { return }
        switch param {
        case .wb:
            overrides.temperatureKelvin = slider.value
        case .shutter:
            let minLog = log2(1.0 / 4000.0)
            let maxLog = log2(0.5)
            overrides.shutterSeconds = pow(2.0, Double(slider.value) * (maxLog - minLog) + minLog)
        case .iso:
            overrides.iso = slider.value
        case .focus:
            overrides.lensPosition = slider.value
        case .ev:
            overrides.evBias = slider.value
        case .shadows:
            overrides.shadowsAmount = slider.value
        case .highlights:
            overrides.highlightsAmount = slider.value
        }
        updateValueLabel()
        refreshChips()
        onOverridesChanged?(overrides)
    }

    @objc private func resetActiveToAuto() {
        guard let param = activeParam else { return }
        switch param {
        case .wb: overrides.temperatureKelvin = nil
        case .shutter: overrides.shutterSeconds = nil
        case .iso: overrides.iso = nil
        case .focus: overrides.lensPosition = nil
        case .ev: overrides.evBias = 0
        case .shadows: overrides.shadowsAmount = 0
        case .highlights: overrides.highlightsAmount = 0
        }
        configureSlider(for: param)
        refreshChips()
        onOverridesChanged?(overrides)
    }

    private func updateValueLabel() {
        guard let param = activeParam else { return }
        switch param {
        case .wb:
            valueLabel.text = overrides.temperatureKelvin.map { "\(Int($0))K" } ?? "AUTO"
        case .shutter:
            if let s = overrides.shutterSeconds {
                valueLabel.text = s < 0.5 ? "1/\(max(1, Int(round(1.0 / s))))" : String(format: "%.1fs", s)
            } else {
                valueLabel.text = "AUTO"
            }
        case .iso:
            valueLabel.text = overrides.iso.map { "ISO \(Int($0))" } ?? "AUTO"
        case .focus:
            valueLabel.text = overrides.lensPosition.map { String(format: "%.2f", $0) } ?? "AF"
        case .ev:
            valueLabel.text = String(format: "%+.1f EV", overrides.evBias)
        case .shadows:
            valueLabel.text = String(format: "S %+.0f%%", overrides.shadowsAmount * 100)
        case .highlights:
            valueLabel.text = String(format: "H %+.0f%%", overrides.highlightsAmount * 100)
        }
    }

    func refreshChips() {
        for param in ManualParamKind.allCases {
            guard let btn = chipButtons[param] else { continue }
            let locked: Bool
            let label: String
            switch param {
            case .wb:
                locked = overrides.temperatureKelvin != nil
                label = locked ? "\(Int(overrides.temperatureKelvin!))K" : "WB A"
            case .shutter:
                locked = overrides.shutterSeconds != nil
                if let s = overrides.shutterSeconds {
                    label = s < 0.5 ? "1/\(max(1, Int(round(1.0 / s))))" : String(format: "%.1fs", s)
                } else {
                    label = "SS A"
                }
            case .iso:
                locked = overrides.iso != nil
                label = locked ? "\(Int(overrides.iso!))" : "ISO A"
            case .focus:
                locked = overrides.lensPosition != nil
                label = locked ? "MF" : "AF"
            case .ev:
                locked = abs(overrides.evBias) > 0.05
                label = locked ? String(format: "%+.1f", overrides.evBias) : "EV"
            case .shadows:
                locked = abs(overrides.shadowsAmount) > 0.02
                label = locked ? String(format: "SH%+.0f", overrides.shadowsAmount * 100) : "SHD"
            case .highlights:
                locked = abs(overrides.highlightsAmount) > 0.02
                label = locked ? String(format: "HL%+.0f", overrides.highlightsAmount * 100) : "HLT"
            }

            let isActive = activeParam == param
            btn.setTitle(label, for: .normal)
            btn.setTitleColor(locked || isActive ? .black : .white, for: .normal)
            btn.backgroundColor = isActive
                ? .systemYellow
                : (locked ? UIColor.systemYellow.withAlphaComponent(0.85) : UIColor.black.withAlphaComponent(0.5))
        }
    }
}
