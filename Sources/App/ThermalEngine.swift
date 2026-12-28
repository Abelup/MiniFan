import Foundation

public enum EngineAction: Sendable {
    case none
    case restoreAutomatic(reason: String)
    case setRPM(rpm: Double, reason: String)
}

/// Stateful thermal controller implementing:
/// - preset modes (auto / quiet / balanced / curve / turbo / manual)
/// - piecewise-linear temperature curve with asymmetric hysteresis (fast up, slow down)
/// - deadband to avoid spamming SMC writes
/// - request automatic mode on sustained peak heat or serious system thermal pressure
public final class ThermalEngine {
    public private(set) var config: MiniFanConfig
    public private(set) var overheatGuardActive: Bool = false
    public private(set) var lastAppliedRPM: Double? = nil
    public private(set) var lastAppliedMode: FanMode = .auto

    private var coolSinceTimestamp: TimeInterval? = nil
    private var pendingDownTargetRPM: Double? = nil
    private var highTempStreak: Int = 0
    private let downHoldSeconds: TimeInterval = 6.0
    private let deadbandRPM: Double = 100.0

    public init(config: MiniFanConfig) {
        self.config = config
    }

    public func updateMode(_ mode: FanMode, manualRPM: Double? = nil) {
        config.mode = mode
        if let manualRPM, manualRPM.isFinite {
            config.manualRPM = manualRPM
        }
        config.save()
        coolSinceTimestamp = nil
        pendingDownTargetRPM = nil
        lastAppliedRPM = nil
    }

    public func setManualRPM(_ rpm: Double) {
        guard rpm.isFinite else { return }
        config.mode = .manual
        config.manualRPM = rpm
        config.save()
        coolSinceTimestamp = nil
        pendingDownTargetRPM = nil
    }

    public func resetAppliedState() {
        lastAppliedRPM = nil
        lastAppliedMode = .auto
        coolSinceTimestamp = nil
        pendingDownTargetRPM = nil
    }

    public func evaluate(snapshot: TelemetrySnapshot) -> EngineAction {
        guard let primaryFan = snapshot.fans.first else { return .none }
        let minRPM = primaryFan.minRPM
        let maxRPM = primaryFan.maxRPM
        let now = snapshot.timestamp
        let peak = snapshot.peakTemp
        let thermalState = snapshot.thermalState

        // 1. Hard overheat protection: immediate on macOS thermalState >= serious,
        //    or sustained >= 97°C for 2 consecutive samples (avoids transient spikes).
        let severeThermalState = (thermalState >= ProcessInfo.ThermalState.serious.rawValue)
        if peak >= MiniFanConstants.appOverheatCelsius {
            highTempStreak += 1
        } else {
            highTempStreak = 0
        }
        let isCriticalHeat = severeThermalState || (highTempStreak >= 2)
        let isCooledDown = (peak <= MiniFanConstants.appOverheatClearCelsius) && (thermalState <= ProcessInfo.ThermalState.fair.rawValue)

        if isCriticalHeat {
            if !overheatGuardActive {
                overheatGuardActive = true
                lastAppliedRPM = nil
                return .restoreAutomatic(reason: "高温保护触发（\(Int(peak.rounded()))°C），已交还系统自动温控")
            }
            return .none
        }

        if overheatGuardActive {
            if isCooledDown {
                overheatGuardActive = false
                lastAppliedRPM = nil
            } else {
                return .none
            }
        }

        // 2. Determine target for current mode.
        switch config.mode {
        case .auto:
            if primaryFan.manual || lastAppliedMode != .auto {
                lastAppliedMode = .auto
                lastAppliedRPM = nil
                return .restoreAutomatic(reason: "已切换到系统自动")
            }
            return .none

        case .quiet:
            let target = clamped(minRPM + (maxRPM - minRPM) * 0.15, min: minRPM, max: maxRPM)
            return applyIfNeeded(target: target, currentManual: primaryFan.manual, reason: "安静档")

        case .balanced:
            let target = clamped(minRPM + (maxRPM - minRPM) * 0.45, min: minRPM, max: maxRPM)
            return applyIfNeeded(target: target, currentManual: primaryFan.manual, reason: "均衡档")

        case .turbo:
            return applyIfNeeded(target: maxRPM, currentManual: primaryFan.manual, reason: "满速档")

        case .manual:
            let target = clamped(config.manualRPM, min: minRPM, max: maxRPM)
            return applyIfNeeded(target: target, currentManual: primaryFan.manual, reason: "手动设定")

        case .curve:
            let duty = interpolatedDuty(tempC: peak, points: config.curvePoints)
            let desired = clamped(minRPM + (maxRPM - minRPM) * (duty / 100.0), min: minRPM, max: maxRPM)
            return applyCurveWithHysteresis(
                desired: desired,
                peakTemp: peak,
                now: now,
                currentManual: primaryFan.manual
            )
        }
    }

    private func applyIfNeeded(target: Double, currentManual: Bool, reason: String) -> EngineAction {
        let rounded = target.rounded()
        if currentManual, lastAppliedMode == config.mode, let prev = lastAppliedRPM, abs(prev - rounded) < deadbandRPM {
            return .none
        }
        lastAppliedMode = config.mode
        lastAppliedRPM = rounded
        return .setRPM(rpm: rounded, reason: reason)
    }

    private func applyCurveWithHysteresis(
        desired: Double,
        peakTemp: Double,
        now: TimeInterval,
        currentManual: Bool
    ) -> EngineAction {
        let rounded = desired.rounded()
        guard let prev = lastAppliedRPM, currentManual, lastAppliedMode == .curve else {
            lastAppliedMode = .curve
            lastAppliedRPM = rounded
            coolSinceTimestamp = nil
            pendingDownTargetRPM = nil
            return .setRPM(rpm: rounded, reason: "温控曲线 (\(Int(peakTemp.rounded()))°C)")
        }

        let delta = rounded - prev
        if abs(delta) < deadbandRPM {
            coolSinceTimestamp = nil
            pendingDownTargetRPM = nil
            return .none
        }

        // Fast ramp-up to prevent heat spikes.
        if delta > 0 {
            coolSinceTimestamp = nil
            pendingDownTargetRPM = nil
            lastAppliedRPM = rounded
            return .setRPM(rpm: rounded, reason: "曲线升速 (\(Int(peakTemp.rounded()))°C)")
        }

        // Slow ramp-down (hold 6s) unless the drop is significant (>= 4°C worth of curve drop / >= 600 RPM).
        if delta <= -600 {
            coolSinceTimestamp = nil
            pendingDownTargetRPM = nil
            lastAppliedRPM = rounded
            return .setRPM(rpm: rounded, reason: "曲线快速降速 (\(Int(peakTemp.rounded()))°C)")
        }

        if pendingDownTargetRPM == nil {
            coolSinceTimestamp = now
            pendingDownTargetRPM = rounded
            return .none
        }
        if let start = coolSinceTimestamp, now - start >= downHoldSeconds {
            coolSinceTimestamp = nil
            pendingDownTargetRPM = nil
            lastAppliedRPM = rounded
            return .setRPM(rpm: rounded, reason: "曲线降速 (\(Int(peakTemp.rounded()))°C)")
        }
        return .none
    }

    public func interpolatedDuty(tempC: Double, points: [CurvePoint]) -> Double {
        let sorted = points.sorted { $0.tempC < $1.tempC }
        guard let first = sorted.first, let last = sorted.last else { return 0 }
        if tempC <= first.tempC { return max(0, min(100, first.dutyPercent)) }
        if tempC >= last.tempC { return max(0, min(100, last.dutyPercent)) }

        for i in 0..<(sorted.count - 1) {
            let a = sorted[i]
            let b = sorted[i + 1]
            if tempC >= a.tempC && tempC <= b.tempC {
                let span = b.tempC - a.tempC
                guard span > 0 else { return b.dutyPercent }
                let t = (tempC - a.tempC) / span
                return max(0, min(100, a.dutyPercent + (b.dutyPercent - a.dutyPercent) * t))
            }
        }
        return 0
    }

    private func clamped(_ v: Double, min lo: Double, max hi: Double) -> Double {
        Swift.min(hi, Swift.max(lo, v))
    }
}
