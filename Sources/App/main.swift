import AppKit
import Darwin
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let smc = SMCClient()
    private let helper = HelperClient()
    private let engine = ThermalEngine(config: MiniFanConfig.load())
    private let dashboard = FanDashboardView(frame: .zero)

    private var statusItem: NSStatusItem!
    private var menu = NSMenu()
    private var pollTimer: Timer?
    private var heartbeatTimer: Timer?
    private var sigTermSource: DispatchSourceSignal?
    private var sigIntSource: DispatchSourceSignal?

    private var tempHistory: [Double] = []
    private var dutyHistory: [Double] = []
    private var helperStatus: HelperStatus = .readOnlyNoHelper
    private var lastActionMessage: String = ""
    private var conflicts: [FanConflict] = []
    private var menuIsOpen = false
    private let maxHistory = 60

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            btn.title = "MiniFan"
        }

        let item = NSMenuItem()
        item.view = dashboard
        menu.addItem(item)
        menu.delegate = self
        statusItem.menu = menu

        wireCallbacks()
        setupLifecycleGuards()
        conflicts = ConflictDetector.detect()
        helper.ping { [weak self] status in
            self?.helperStatus = status
            self?.tick()
        }

        startPolling(interval: 4.0)
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.engine.config.mode != .auto && !self.engine.overheatGuardActive {
                self.helper.sendHeartbeat()
            }
        }
        heartbeatTimer?.tolerance = 1.5
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTimer?.invalidate()
        heartbeatTimer?.invalidate()
        if engine.config.mode != .auto {
            helper.restoreAutomaticSync()
        }
    }

    private func wireCallbacks() {
        dashboard.onSelectMode = { [weak self] mode in
            guard let self else { return }
            self.engine.updateMode(mode)
            self.lastActionMessage = "切换模式：\(mode.displayName)"
            self.tick()
        }

        dashboard.onSliderCommit = { [weak self] rpm in
            guard let self else { return }
            self.engine.setManualRPM(rpm)
            self.applyAction(.setRPM(rpm: rpm, reason: "手动 \(Int(rpm)) RPM"))
        }

        dashboard.onRestore = { [weak self] in
            guard let self else { return }
            self.engine.updateMode(.auto)
            self.applyAction(.restoreAutomatic(reason: "已手动恢复自动"))
        }

        dashboard.onQuit = {
            NSApp.terminate(nil)
        }
    }

    private func setupLifecycleGuards() {
        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.pollTimer?.invalidate()
            if self.engine.config.mode != .auto {
                self.helper.restoreAutomaticSync()
                self.engine.resetAppliedState()
            }
        }
        wsnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.conflicts = ConflictDetector.detect()
            self.engine.resetAppliedState()
            self.startPolling(interval: self.menuIsOpen ? 1.0 : 4.0)
            self.tick()
        }

        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let q = DispatchQueue(label: "local.minifan.app.signals")
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: q)
        term.setEventHandler { [weak self] in
            self?.helper.restoreAutomaticSync()
            exit(0)
        }
        term.resume()
        sigTermSource = term

        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: q)
        intr.setEventHandler { [weak self] in
            self?.helper.restoreAutomaticSync()
            exit(0)
        }
        intr.resume()
        sigIntSource = intr
    }

    // MARK: - Adaptive polling (4s collapsed / 1s expanded)

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        conflicts = ConflictDetector.detect()
        helper.ping { [weak self] status in
            self?.helperStatus = status
        }
        startPolling(interval: 1.0)
        tick()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        startPolling(interval: 4.0)
    }

    private func startPolling(interval: TimeInterval) {
        pollTimer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        t.tolerance = min(1.0, interval * 0.25)
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func tick() {
        guard let snap = smc.readSnapshot() else {
            statusItem.button?.title = "MiniFan !"
            return
        }

        tempHistory.append(snap.peakTemp)
        if tempHistory.count > maxHistory { tempHistory.removeFirst() }
        let duty = snap.fans.first?.dutyPercent ?? 0
        dutyHistory.append(duty)
        if dutyHistory.count > maxHistory { dutyHistory.removeFirst() }

        // Compact monospaced status bar readout
        if let btn = statusItem.button {
            let rpm = snap.fans.first?.actualRPM ?? 0
            let rpmText = rpm >= 1000 ? String(format: "%.1fk", rpm / 1000.0) : String(format: "%.0f", rpm)
            let prefix = engine.overheatGuardActive ? "!" : ""
            btn.title = String(format: "%@%.0f° · %@", prefix, snap.peakTemp, rpmText)
        }

        // Only push control writes when helper daemon is available.
        if case .connectedDaemon = helperStatus {
            let action = engine.evaluate(snapshot: snap)
            applyAction(action)
        }

        let footerText: String
        if lastActionMessage.isEmpty {
            footerText = helperStatus.label
        } else {
            footerText = "\(helperStatus.label)  |  \(lastActionMessage)"
        }

        dashboard.update(
            snapshot: snap,
            mode: engine.config.mode,
            manualRPM: engine.config.manualRPM,
            tempHistory: tempHistory,
            dutyHistory: dutyHistory,
            statusText: footerText,
            conflicts: conflicts,
            overheatGuard: engine.overheatGuardActive
        )
    }

    private func applyAction(_ action: EngineAction) {
        switch action {
        case .none:
            break
        case .restoreAutomatic(let reason):
            lastActionMessage = reason
            helper.restoreAutomatic { [weak self] resp in
                if !resp.ok {
                    self?.lastActionMessage = resp.error ?? "恢复自动失败"
                }
            }
        case .setRPM(let rpm, let reason):
            lastActionMessage = reason
            helper.setRPM(rpm) { [weak self] resp in
                if !resp.ok {
                    self?.lastActionMessage = resp.error ?? "调速失败"
                }
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
