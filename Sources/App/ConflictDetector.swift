import AppKit
import Foundation

public struct FanConflict: Sendable {
    public let name: String
    public let detail: String
}

public enum ConflictDetector {
    private static let knownBundleIDs: [(id: String, name: String)] = [
        ("com.better365.iFan", "iFan"),
        ("com.crystalidea.macsfancontrol", "Macs Fan Control"),
        ("com.tunabellysoftware.tgpro", "TG Pro"),
        ("com.bjango.istatmenus", "iStat Menus"),
        ("com.bjango.istatmenus.agent", "iStat Menus")
    ]

    private static let knownDaemons: [(plist: String, name: String)] = [
        ("/Library/LaunchDaemons/com.better365.iFanOffline.SMC.Helper.plist", "iFan SMC Helper"),
        ("/Library/LaunchDaemons/cn.better365.StateTool.plist", "State.app Helper"),
        ("/Library/LaunchDaemons/com.crystalidea.macsfancontrol.smcwrite.plist", "Macs Fan Control Helper"),
        ("/Library/LaunchDaemons/com.tunabellysoftware.TGFanHelper.plist", "TG Pro Helper")
    ]

    public static func detect() -> [FanConflict] {
        var found: [FanConflict] = []
        var seen = Set<String>()

        let running = NSWorkspace.shared.runningApplications
        for app in running {
            guard let bid = app.bundleIdentifier else { continue }
            for known in knownBundleIDs where bid == known.id {
                if seen.insert(known.name).inserted {
                    found.append(FanConflict(name: known.name, detail: "正在运行"))
                }
            }
        }

        let fm = FileManager.default
        for daemon in knownDaemons where fm.fileExists(atPath: daemon.plist) {
            if seen.insert(daemon.name).inserted {
                found.append(FanConflict(name: daemon.name, detail: "后台服务已安装"))
            }
        }

        return found
    }
}
