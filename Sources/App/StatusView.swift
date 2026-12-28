import AppKit
import Foundation

final class SparklineView: NSView {
    private var temps: [Double] = []
    private var duties: [Double] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(temps: [Double], duties: [Double]) {
        self.temps = temps
        self.duties = duties
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bg = NSColor.labelColor.withAlphaComponent(0.05)
        bg.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()

        guard temps.count >= 2 else { return }
        let padX: CGFloat = 6
        let padY: CGFloat = 6
        let w = bounds.width - padX * 2
        let h = bounds.height - padY * 2

        // Fan duty % (subtle blue)
        if duties.count >= 2 {
            let path = NSBezierPath()
            for (i, d) in duties.enumerated() {
                let x = padX + w * CGFloat(i) / CGFloat(max(1, duties.count - 1))
                let y = padY + h * CGFloat(max(0, min(100, d)) / 100.0)
                if i == 0 { path.move(to: NSPoint(x: x, y: y)) } else { path.line(to: NSPoint(x: x, y: y)) }
            }
            NSColor.systemBlue.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1.4
            path.stroke()
        }

        // Peak temperature mapped 35..100°C (warm orange)
        let tPath = NSBezierPath()
        for (i, t) in temps.enumerated() {
            let x = padX + w * CGFloat(i) / CGFloat(max(1, temps.count - 1))
            let norm = max(0, min(1, (t - 35.0) / 65.0))
            let y = padY + h * CGFloat(norm)
            if i == 0 { tPath.move(to: NSPoint(x: x, y: y)) } else { tPath.line(to: NSPoint(x: x, y: y)) }
        }
        NSColor.systemOrange.setStroke()
        tPath.lineWidth = 1.8
        tPath.stroke()
    }
}

final class FanDashboardView: NSView {
    var onSelectMode: ((FanMode) -> Void)?
    var onSliderPreview: ((Double) -> Void)?
    var onSliderCommit: ((Double) -> Void)?
    var onRestore: (() -> Void)?
    var onQuit: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "MiniFan 2.0")
    private let thermalBadge = NSTextField(labelWithString: "正常")
    private let cpuValue = NSTextField(labelWithString: "--°C")
    private let gpuValue = NSTextField(labelWithString: "--°C")
    private let socValue = NSTextField(labelWithString: "--°C")
    private let batValue = NSTextField(labelWithString: "--°C")
    private let sparkline = SparklineView(frame: .zero)
    private let fanStack = NSStackView()
    private let modeControl: NSSegmentedControl
    private let sliderLabel = NSTextField(labelWithString: "手动目标: 3000 RPM")
    private let slider: NSSlider
    private let statusLabel = NSTextField(labelWithString: "正在初始化…")
    private let conflictLabel = NSTextField(labelWithString: "")
    private let presetModes: [FanMode] = [.auto, .quiet, .balanced, .curve, .turbo]
    private var isDraggingSlider = false
    private var debounceTimer: Timer?

    override init(frame frameRect: NSRect) {
        modeControl = NSSegmentedControl(
            labels: presetModes.map(\.displayName),
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        slider = NSSlider(value: 3000, minValue: 2000, maxValue: 6500, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 368))
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        wantsLayer = true

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        // Header
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        thermalBadge.font = .systemFont(ofSize: 11, weight: .medium)
        thermalBadge.alignment = .center
        thermalBadge.wantsLayer = true
        thermalBadge.layer?.cornerRadius = 5
        thermalBadge.textColor = .white
        thermalBadge.layer?.backgroundColor = NSColor.systemGreen.cgColor
        thermalBadge.setContentHuggingPriority(.required, for: .horizontal)

        let header = NSStackView(views: [titleLabel, NSView(), thermalBadge])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.widthAnchor.constraint(equalToConstant: 292).isActive = true
        thermalBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        root.addArrangedSubview(header)

        // Temperature 4-column grid
        let tempRow = NSStackView(views: [
            makeMetricBox(title: "CPU", valueField: cpuValue),
            makeMetricBox(title: "GPU", valueField: gpuValue),
            makeMetricBox(title: "SoC", valueField: socValue),
            makeMetricBox(title: "电池", valueField: batValue)
        ])
        tempRow.orientation = .horizontal
        tempRow.distribution = .fillEqually
        tempRow.spacing = 6
        tempRow.widthAnchor.constraint(equalToConstant: 292).isActive = true
        root.addArrangedSubview(tempRow)

        // Sparkline
        sparkline.translatesAutoresizingMaskIntoConstraints = false
        sparkline.widthAnchor.constraint(equalToConstant: 292).isActive = true
        sparkline.heightAnchor.constraint(equalToConstant: 48).isActive = true
        root.addArrangedSubview(sparkline)

        let legend = NSTextField(labelWithString: "橙线: 峰值温度 (35–100°C)   蓝线: 风扇占比 (%)")
        legend.font = .systemFont(ofSize: 10)
        legend.textColor = .secondaryLabelColor
        root.addArrangedSubview(legend)

        // Fan rows container
        fanStack.orientation = .vertical
        fanStack.alignment = .leading
        fanStack.spacing = 6
        fanStack.widthAnchor.constraint(equalToConstant: 292).isActive = true
        root.addArrangedSubview(fanStack)

        // Preset segmented control
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.selectedSegment = 0
        modeControl.widthAnchor.constraint(equalToConstant: 292).isActive = true
        root.addArrangedSubview(modeControl)

        // Manual slider with debounce
        sliderLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        sliderLabel.textColor = .secondaryLabelColor
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 292).isActive = true
        root.addArrangedSubview(sliderLabel)
        root.addArrangedSubview(slider)

        // Conflict warning banner (hidden when empty)
        conflictLabel.font = .systemFont(ofSize: 10.5)
        conflictLabel.textColor = .systemOrange
        conflictLabel.maximumNumberOfLines = 2
        conflictLabel.preferredMaxLayoutWidth = 292
        conflictLabel.isHidden = true
        root.addArrangedSubview(conflictLabel)

        // Status label
        statusLabel.font = .systemFont(ofSize: 10.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        statusLabel.preferredMaxLayoutWidth = 292
        root.addArrangedSubview(statusLabel)

        // Footer buttons
        let restoreBtn = NSButton(title: "恢复自动", target: self, action: #selector(restoreClicked))
        restoreBtn.bezelStyle = .rounded
        restoreBtn.controlSize = .small

        let quitBtn = NSButton(title: "退出", target: self, action: #selector(quitClicked))
        quitBtn.bezelStyle = .rounded
        quitBtn.controlSize = .small

        let footer = NSStackView(views: [restoreBtn, NSView(), quitBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.widthAnchor.constraint(equalToConstant: 292).isActive = true
        root.addArrangedSubview(footer)
    }

    private func makeMetricBox(title: String, valueField: NSTextField) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 6
        box.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor

        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 10, weight: .medium)
        titleField.textColor = .secondaryLabelColor
        titleField.alignment = .center

        valueField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        valueField.alignment = .center

        let stack = NSStackView(views: [titleField, valueField])
        stack.orientation = .vertical
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 4, bottom: 5, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor)
        ])
        return box
    }

    func update(
        snapshot: TelemetrySnapshot,
        mode: FanMode,
        manualRPM: Double,
        tempHistory: [Double],
        dutyHistory: [Double],
        statusText: String,
        conflicts: [FanConflict],
        overheatGuard: Bool
    ) {
        cpuValue.stringValue = formatTemp(snapshot.cpuMaxTemp)
        gpuValue.stringValue = formatTemp(snapshot.gpuMaxTemp)
        socValue.stringValue = formatTemp(snapshot.socMaxTemp)
        batValue.stringValue = formatTemp(snapshot.batteryMaxTemp)

        // Thermal state badge
        if overheatGuard || snapshot.thermalState >= 3 {
            thermalBadge.stringValue = "过热保护"
            thermalBadge.layer?.backgroundColor = NSColor.systemRed.cgColor
        } else if snapshot.thermalState == 2 {
            thermalBadge.stringValue = "偏高"
            thermalBadge.layer?.backgroundColor = NSColor.systemOrange.cgColor
        } else if snapshot.thermalState == 1 {
            thermalBadge.stringValue = "温热"
            thermalBadge.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.85).cgColor
        } else {
            thermalBadge.stringValue = "正常"
            thermalBadge.layer?.backgroundColor = NSColor.systemGreen.cgColor
        }

        sparkline.update(temps: tempHistory, duties: dutyHistory)

        // Rebuild fan rows cleanly
        fanStack.arrangedSubviews.forEach { view in
            fanStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if snapshot.fans.isEmpty {
            let empty = NSTextField(labelWithString: "未检测到风扇（可能为无风扇机型）")
            empty.font = .systemFont(ofSize: 11)
            empty.textColor = .secondaryLabelColor
            fanStack.addArrangedSubview(empty)
        } else {
            for fan in snapshot.fans {
                fanStack.addArrangedSubview(makeFanRow(fan))
            }
            let first = snapshot.fans[0]
            if slider.minValue != first.minRPM || slider.maxValue != first.maxRPM {
                slider.minValue = first.minRPM
                slider.maxValue = first.maxRPM
            }
            if !isDraggingSlider {
                let target = (mode == .manual) ? manualRPM : first.targetRPM
                slider.doubleValue = min(first.maxRPM, max(first.minRPM, target))
                sliderLabel.stringValue = String(
                    format: mode == .manual ? "手动目标: %.0f RPM" : "当前目标: %.0f RPM（范围 %.0f–%.0f）",
                    slider.doubleValue, first.minRPM, first.maxRPM
                )
            }
        }

        if let idx = presetModes.firstIndex(of: mode) {
            modeControl.selectedSegment = idx
        } else {
            modeControl.selectedSegment = -1
        }

        if conflicts.isEmpty {
            conflictLabel.isHidden = true
        } else {
            let names = conflicts.map { "\($0.name)(\($0.detail))" }.joined(separator: "、")
            conflictLabel.stringValue = "⚠ 检测到可能抢占 SMC 的工具：\(names)"
            conflictLabel.isHidden = false
        }
        statusLabel.stringValue = statusText
    }

    private func makeFanRow(_ fan: SMCFanStatus) -> NSView {
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 3
        container.widthAnchor.constraint(equalToConstant: 292).isActive = true

        let modeTag = fan.manual ? "手动" : "自动"
        let info = NSTextField(labelWithString: String(
            format: "风扇 #%d  ·  %.0f RPM  (%.0f%%)  [%@]",
            fan.index, fan.actualRPM, fan.dutyPercent, modeTag
        ))
        info.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)

        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 100
        bar.doubleValue = fan.dutyPercent
        bar.style = .bar
        bar.controlSize = .small
        bar.widthAnchor.constraint(equalToConstant: 292).isActive = true

        container.addArrangedSubview(info)
        container.addArrangedSubview(bar)
        return container
    }

    private func formatTemp(_ val: Double?) -> String {
        guard let v = val else { return "--" }
        return String(format: "%.1f°", v)
    }

    @objc private func modeChanged() {
        let idx = modeControl.selectedSegment
        guard idx >= 0 && idx < presetModes.count else { return }
        onSelectMode?(presetModes[idx])
    }

    @objc private func sliderChanged() {
        let val = slider.doubleValue.rounded()
        isDraggingSlider = true
        sliderLabel.stringValue = String(format: "手动目标: %.0f RPM（松手生效）", val)
        onSliderPreview?(val)

        // Debounce 150ms so continuous dragging never spams IPC/SMC.
        debounceTimer?.invalidate()
        debounceTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.isDraggingSlider = false
            self.onSliderCommit?(val)
        }
    }

    @objc private func restoreClicked() {
        onRestore?()
    }

    @objc private func quitClicked() {
        onQuit?()
    }
}
