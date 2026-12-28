import Foundation

public enum MiniFanConstants {
    public static let helperVersion = "2.0.0"
    public static let socketPath = "/var/run/local.minifan.sock"
    public static let helperInstallPath = "/Library/PrivilegedHelperTools/local.minifan-helper"
    public static let daemonLabel = "local.minifan.helper"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/local.minifan.helper.plist"
    public static let configPath: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Preferences/local.minifan.v2.json"
    }()
    public static let defaultLeaseSeconds: Double = 30.0
    public static let daemonOverheatCelsius: Double = 98.0
    public static let appOverheatCelsius: Double = 97.0
    public static let appOverheatClearCelsius: Double = 86.0
}

public enum HelperCommand: String, Codable, Sendable {
    case ping
    case read
    case setRPM
    case restore
    case heartbeat
    case check
}

public struct HelperRequest: Codable, Sendable {
    public let command: HelperCommand
    public let fanIndex: Int?
    public let rpm: Double?
    public let leaseSeconds: Double?

    public init(command: HelperCommand, fanIndex: Int? = nil, rpm: Double? = nil, leaseSeconds: Double? = nil) {
        self.command = command
        self.fanIndex = fanIndex
        self.rpm = rpm
        self.leaseSeconds = leaseSeconds
    }
}

public struct HelperResponse: Codable, Sendable {
    public let ok: Bool
    public let error: String?
    public let helperVersion: String
    public let privileged: Bool
    public let snapshot: TelemetrySnapshot?
    public let writeResults: [SMCWriteResult]?
    public let leaseRemainingSeconds: Double?

    public init(
        ok: Bool,
        error: String? = nil,
        helperVersion: String = MiniFanConstants.helperVersion,
        privileged: Bool = (geteuid() == 0),
        snapshot: TelemetrySnapshot? = nil,
        writeResults: [SMCWriteResult]? = nil,
        leaseRemainingSeconds: Double? = nil
    ) {
        self.ok = ok
        self.error = error
        self.helperVersion = helperVersion
        self.privileged = privileged
        self.snapshot = snapshot
        self.writeResults = writeResults
        self.leaseRemainingSeconds = leaseRemainingSeconds
    }
}

public enum FanMode: String, Codable, CaseIterable, Sendable {
    case auto
    case quiet
    case balanced
    case curve
    case turbo
    case manual

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .quiet: return "安静"
        case .balanced: return "均衡"
        case .curve: return "曲线"
        case .turbo: return "满速"
        case .manual: return "手动"
        }
    }
}

public struct CurvePoint: Codable, Sendable {
    public let tempC: Double
    public let dutyPercent: Double

    public init(tempC: Double, dutyPercent: Double) {
        self.tempC = tempC
        self.dutyPercent = dutyPercent
    }
}

public struct MiniFanConfig: Codable, Sendable {
    public var mode: FanMode
    public var manualRPM: Double
    public var curvePoints: [CurvePoint]

    public static let defaultCurve: [CurvePoint] = [
        CurvePoint(tempC: 45, dutyPercent: 0),
        CurvePoint(tempC: 58, dutyPercent: 25),
        CurvePoint(tempC: 70, dutyPercent: 55),
        CurvePoint(tempC: 80, dutyPercent: 80),
        CurvePoint(tempC: 88, dutyPercent: 100)
    ]

    public static func load() -> MiniFanConfig {
        let url = URL(fileURLWithPath: MiniFanConstants.configPath)
        guard let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(MiniFanConfig.self, from: data) else {
            return MiniFanConfig(mode: .auto, manualRPM: 3000, curvePoints: defaultCurve)
        }
        return cfg
    }

    public func save() {
        let url = URL(fileURLWithPath: MiniFanConstants.configPath)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
