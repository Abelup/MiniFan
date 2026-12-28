import Foundation
import IOKit

// Exact 80-byte ABI layout for AppleSMC kernel struct on macOS arm64 / x86_64.
struct SMCKeyDataVers {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

struct SMCKeyDataPLimitData {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

struct SMCKeyDataKeyInfo {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

typealias SMCBytes = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

struct SMCKeyData {
    var key: UInt32 = 0
    var vers = SMCKeyDataVers()
    var pLimitData = SMCKeyDataPLimitData()
    var keyInfo = SMCKeyDataKeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes = (
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )
}

public enum SMCCommand: UInt8 {
    case readBytes = 5
    case writeBytes = 6
    case getKeyFromIndex = 8
    case getKeyInfo = 9
}

public struct SMCFanStatus: Codable, Sendable {
    public let index: Int
    public let actualRPM: Double
    public let minRPM: Double
    public let maxRPM: Double
    public let targetRPM: Double
    public let manual: Bool
    public let modeKey: String

    public var dutyPercent: Double {
        let span = maxRPM - minRPM
        guard span > 1 else { return 0 }
        return max(0, min(100, (actualRPM - minRPM) / span * 100.0))
    }
}

public struct SMCSensorReading: Codable, Sendable {
    public let key: String
    public let group: String
    public let celsius: Double
}

public struct TelemetrySnapshot: Codable, Sendable {
    public let timestamp: TimeInterval
    public let fans: [SMCFanStatus]
    public let cpuMaxTemp: Double?
    public let cpuAvgTemp: Double?
    public let gpuMaxTemp: Double?
    public let socMaxTemp: Double?
    public let batteryMaxTemp: Double?
    public let storageMaxTemp: Double?
    public let peakTemp: Double
    public let thermalState: Int // ProcessInfo.ThermalState rawValue (0..3)
    public let topSensors: [SMCSensorReading]
}

public struct SMCWriteResult: Codable, Sendable {
    public let fanIndex: Int
    public let requestedRPM: Double
    public let clampedRPM: Double
    public let modeKey: String
    public let manual: Bool
    public let ok: Bool
    public let readbackRPM: Double?
    public let readbackMode: Int?
    public let iokitStatus: Int32
    public let smcResult: UInt8
    public let message: String
}

public final class SMCClient {
    private var connection: io_connect_t = 0
    private let lock = NSLock()
    private var discoveredSensors: [(key: String, group: String)]?
    private var cachedModeKeys: [Int: String] = [:]

    public init() {
        precondition(MemoryLayout<SMCKeyData>.stride == 80, "SMCKeyData stride must be 80 bytes")
    }

    deinit {
        close()
    }

    public var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connection != 0
    }

    @discardableResult
    public func open() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if connection != 0 { return true }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == kIOReturnSuccess else { return false }
        connection = conn
        return true
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    // MARK: - Low-level helpers

    private func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for b in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(b)
        }
        return result
    }

    private func fromFourCC(_ v: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    private func callLocked(_ input: inout SMCKeyData) -> (kernReturn: kern_return_t, output: SMCKeyData) {
        var output = SMCKeyData()
        var outSize = MemoryLayout<SMCKeyData>.stride
        let kr = IOConnectCallStructMethod(
            connection,
            2, // kSMCHandleYPCEvent
            &input,
            MemoryLayout<SMCKeyData>.stride,
            &output,
            &outSize
        )
        return (kr, output)
    }

    private func keyInfoLocked(_ keyName: String) -> (info: SMCKeyDataKeyInfo, kr: kern_return_t, smcResult: UInt8) {
        var inp = SMCKeyData()
        inp.key = fourCC(keyName)
        inp.data8 = SMCCommand.getKeyInfo.rawValue
        let (kr, out) = callLocked(&inp)
        return (out.keyInfo, kr, out.result)
    }

    private func decodeValue(typeStr: String, size: UInt32, rawBytes: SMCBytes) -> Double? {
        let arr = withUnsafeBytes(of: rawBytes) { Array($0) }
        guard arr.count >= Int(size), size > 0 else { return nil }
        switch typeStr {
        case "flt ":
            guard size == 4 else { return nil }
            let val = arr.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
            guard val.isFinite else { return nil }
            return Double(val)
        case "fpe2":
            guard size == 2 else { return nil }
            return Double((UInt16(arr[0]) << 8) | UInt16(arr[1])) / 4.0
        case "sp78":
            guard size == 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(arr[0]) << 8) | UInt16(arr[1]))
            return Double(raw) / 256.0
        case "ui8 ":
            guard size == 1 else { return nil }
            return Double(arr[0])
        case "ui16":
            guard size == 2 else { return nil }
            return Double((UInt16(arr[0]) << 8) | UInt16(arr[1]))
        case "ui32":
            guard size == 4 else { return nil }
            let v = (UInt32(arr[0]) << 24) | (UInt32(arr[1]) << 16) | (UInt32(arr[2]) << 8) | UInt32(arr[3])
            return Double(v)
        default:
            return nil
        }
    }

    private func encodeValue(_ value: Double, typeStr: String, size: UInt32) -> SMCBytes? {
        var arr = [UInt8](repeating: 0, count: 32)
        switch typeStr {
        case "flt ":
            guard size == 4, value.isFinite else { return nil }
            var f = Float(value)
            withUnsafeBytes(of: &f) { raw in
                for i in 0..<4 { arr[i] = raw[i] }
            }
        case "fpe2":
            guard size == 2, value.isFinite, value >= 0 else { return nil }
            let fixed = UInt16(min(65535.0, max(0.0, (value * 4.0).rounded())))
            arr[0] = UInt8((fixed >> 8) & 0xFF)
            arr[1] = UInt8(fixed & 0xFF)
        case "ui8 ":
            guard size == 1, value.isFinite else { return nil }
            arr[0] = UInt8(min(255.0, max(0.0, value.rounded())))
        case "ui16":
            guard size == 2, value.isFinite else { return nil }
            let u = UInt16(min(65535.0, max(0.0, value.rounded())))
            arr[0] = UInt8((u >> 8) & 0xFF)
            arr[1] = UInt8(u & 0xFF)
        default:
            return nil
        }

        return arr.withUnsafeBytes { $0.load(as: SMCBytes.self) }
    }

    private func readValueLocked(_ keyName: String) -> (typeStr: String, value: Double)? {
        let (info, kr1, res1) = keyInfoLocked(keyName)
        guard kr1 == kIOReturnSuccess, res1 == 0 else { return nil }
        var inp = SMCKeyData()
        inp.key = fourCC(keyName)
        inp.keyInfo.dataSize = info.dataSize
        inp.data8 = SMCCommand.readBytes.rawValue
        let (kr2, out) = callLocked(&inp)
        guard kr2 == kIOReturnSuccess, out.result == 0 else { return nil }
        let typeStr = fromFourCC(info.dataType)
        guard let val = decodeValue(typeStr: typeStr, size: info.dataSize, rawBytes: out.bytes) else { return nil }
        return (typeStr, val)
    }

    private func writeValueLocked(_ keyName: String, value: Double) -> (ok: Bool, kr: kern_return_t, smcResult: UInt8, msg: String) {
        let (info, kr1, res1) = keyInfoLocked(keyName)
        guard kr1 == kIOReturnSuccess, res1 == 0 else {
            return (false, kr1, res1, "getKeyInfo(\(keyName)) failed: kr=0x\(String(kr1, radix: 16)) smc=0x\(String(res1, radix: 16))")
        }
        let typeStr = fromFourCC(info.dataType)
        guard let payload = encodeValue(value, typeStr: typeStr, size: info.dataSize) else {
            return (false, kIOReturnBadArgument, 0, "unsupported type [\(typeStr)] size=\(info.dataSize) for \(keyName)")
        }
        var inp = SMCKeyData()
        inp.key = fourCC(keyName)
        inp.keyInfo.dataSize = info.dataSize
        inp.data8 = SMCCommand.writeBytes.rawValue
        inp.bytes = payload
        let (kr2, out) = callLocked(&inp)
        let ok = (kr2 == kIOReturnSuccess && out.result == 0)
        return (ok, kr2, out.result, ok ? "ok" : "write(\(keyName)) failed: kr=0x\(String(kr2, radix: 16)) smc=0x\(String(out.result, radix: 16))")
    }

    // MARK: - Dynamic discovery

    private func fanModeKeyLocked(for index: Int) -> String {
        if let cached = cachedModeKeys[index] { return cached }
        // Apple Silicon newer firmware uses lowercase `F0md`; others use `F0Md`.
        for candidate in ["F\(index)md", "F\(index)Md"] {
            let (_, kr, res) = keyInfoLocked(candidate)
            if kr == kIOReturnSuccess && res == 0 {
                cachedModeKeys[index] = candidate
                return candidate
            }
        }
        let fallback = "F\(index)md"
        cachedModeKeys[index] = fallback
        return fallback
    }

    private func sensorGroup(for key: String) -> String? {
        if key.hasPrefix("Tp") { return "cpu" }
        if key.hasPrefix("Tg") { return "gpu" }
        if key.hasPrefix("Ts") { return "soc" }
        if key.hasPrefix("TB") { return "battery" }
        if key.hasPrefix("TH") { return "storage" }
        if key == "TC0P" || key == "TC0D" || key == "TC0E" || key == "TC0F" { return "cpu" }
        return nil
    }

    private func ensureSensorsDiscoveredLocked() -> [(key: String, group: String)] {
        if let existing = discoveredSensors { return existing }

        var found: [(key: String, group: String)] = []
        if let keyCountVal = readValueLocked("#KEY")?.value, keyCountVal > 0, keyCountVal < 20000 {
            let total = Int(keyCountVal)
            for i in 0..<total {
                var inp = SMCKeyData()
                inp.data8 = SMCCommand.getKeyFromIndex.rawValue
                inp.data32 = UInt32(i)
                let (kr, out) = callLocked(&inp)
                guard kr == kIOReturnSuccess, out.result == 0 else { continue }
                let name = fromFourCC(out.key)
                guard let group = sensorGroup(for: name) else { continue }
                if let reading = readValueLocked(name)?.value, reading > 15.0 && reading < 120.0 {
                    found.append((key: name, group: group))
                }
            }
        }

        // Fallback list if #KEY enumeration is unavailable on a given OS/model.
        if found.isEmpty {
            let fallbackKeys = [
                "Tp0X", "Tp0C", "Tp00", "Tp0O", "Tp0a", "Tp04", "Tp01", "Tp05", "Tp09",
                "Tg0U", "Tg0g", "Tg0j", "Tg05", "Tg0D",
                "Ts0O", "Ts0K", "Ts0P", "Ts1P",
                "TB0T", "TB1T", "TB2T",
                "TC0P", "TC0D"
            ]
            for name in fallbackKeys {
                guard let group = sensorGroup(for: name) else { continue }
                if let reading = readValueLocked(name)?.value, reading > 15.0 && reading < 120.0 {
                    found.append((key: name, group: group))
                }
            }
        }

        discoveredSensors = found
        return found
    }

    // MARK: - Public read API

    public func fanCount() -> Int {
        guard open() else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        return max(0, Int(readValueLocked("FNum")?.value.rounded() ?? 0))
    }

    public func readSnapshot() -> TelemetrySnapshot? {
        guard open() else { return nil }
        lock.lock()
        defer { lock.unlock() }

        let count = max(0, min(8, Int(readValueLocked("FNum")?.value.rounded() ?? 0)))
        var fans: [SMCFanStatus] = []
        for idx in 0..<count {
            let actual = readValueLocked("F\(idx)Ac")?.value ?? 0
            let minRPM = readValueLocked("F\(idx)Mn")?.value ?? 1000
            let maxRPM = readValueLocked("F\(idx)Mx")?.value ?? 6000
            let target = readValueLocked("F\(idx)Tg")?.value ?? actual
            let modeKey = fanModeKeyLocked(for: idx)
            let modeVal = Int((readValueLocked(modeKey)?.value ?? 0).rounded())
            fans.append(SMCFanStatus(
                index: idx,
                actualRPM: actual,
                minRPM: minRPM,
                maxRPM: maxRPM,
                targetRPM: target,
                manual: modeVal != 0,
                modeKey: modeKey
            ))
        }

        let sensorDefs = ensureSensorsDiscoveredLocked()
        var readings: [SMCSensorReading] = []
        var cpuVals: [Double] = []
        var gpuVals: [Double] = []
        var socVals: [Double] = []
        var batVals: [Double] = []
        var storVals: [Double] = []

        for def in sensorDefs {
            guard let v = readValueLocked(def.key)?.value, v > 15.0 && v < 125.0 else { continue }
            readings.append(SMCSensorReading(key: def.key, group: def.group, celsius: v))
            switch def.group {
            case "cpu": cpuVals.append(v)
            case "gpu": gpuVals.append(v)
            case "soc": socVals.append(v)
            case "battery": batVals.append(v)
            case "storage": storVals.append(v)
            default: break
            }
        }

        let cpuMax = cpuVals.max()
        let cpuAvg = cpuVals.isEmpty ? nil : (cpuVals.reduce(0, +) / Double(cpuVals.count))
        let gpuMax = gpuVals.max()
        let socMax = socVals.max()
        let batMax = batVals.max()
        let storMax = storVals.max()
        let peak = [cpuMax, gpuMax, socMax, storMax].compactMap { $0 }.max() ?? (batMax ?? 0)
        let top = readings.sorted { $0.celsius > $1.celsius }.prefix(6)

        return TelemetrySnapshot(
            timestamp: Date().timeIntervalSince1970,
            fans: fans,
            cpuMaxTemp: cpuMax,
            cpuAvgTemp: cpuAvg,
            gpuMaxTemp: gpuMax,
            socMaxTemp: socMax,
            batteryMaxTemp: batMax,
            storageMaxTemp: storMax,
            peakTemp: peak,
            thermalState: ProcessInfo.processInfo.thermalState.rawValue,
            topSensors: Array(top)
        )
    }

    // MARK: - Public validated write API (requires root)

    public func setManualRPM(fanIndex: Int, rpm: Double) -> [SMCWriteResult] {
        guard open() else {
            return [SMCWriteResult(
                fanIndex: fanIndex, requestedRPM: rpm, clampedRPM: 0, modeKey: "?",
                manual: false, ok: false, readbackRPM: nil, readbackMode: nil,
                iokitStatus: kIOReturnNotOpen, smcResult: 0, message: "AppleSMC open failed"
            )]
        }
        guard rpm.isFinite else {
            return [SMCWriteResult(
                fanIndex: fanIndex, requestedRPM: 0, clampedRPM: 0, modeKey: "?",
                manual: false, ok: false, readbackRPM: nil, readbackMode: nil,
                iokitStatus: kIOReturnBadArgument, smcResult: 0, message: "RPM must be finite"
            )]
        }

        lock.lock()
        defer { lock.unlock() }

        let count = max(0, min(8, Int(readValueLocked("FNum")?.value.rounded() ?? 0)))
        guard count > 0 else {
            return [SMCWriteResult(
                fanIndex: fanIndex, requestedRPM: rpm, clampedRPM: 0, modeKey: "?",
                manual: false, ok: false, readbackRPM: nil, readbackMode: nil,
                iokitStatus: kIOReturnNotFound, smcResult: 0, message: "No fans reported by FNum"
            )]
        }

        let indices: [Int]
        if fanIndex < 0 {
            indices = Array(0..<count)
        } else if fanIndex < count {
            indices = [fanIndex]
        } else {
            return [SMCWriteResult(
                fanIndex: fanIndex, requestedRPM: rpm, clampedRPM: 0, modeKey: "?",
                manual: false, ok: false, readbackRPM: nil, readbackMode: nil,
                iokitStatus: kIOReturnBadArgument, smcResult: 0, message: "fanIndex \(fanIndex) out of range 0..<\(count)"
            )]
        }

        var results: [SMCWriteResult] = []
        for idx in indices {
            let minRPM = readValueLocked("F\(idx)Mn")?.value ?? 1000
            let maxRPM = readValueLocked("F\(idx)Mx")?.value ?? 6000
            let clamped = min(maxRPM, max(minRPM, rpm.rounded()))
            let modeKey = fanModeKeyLocked(for: idx)

            // Enable manual mode first.
            let modeRes = writeValueLocked(modeKey, value: 1)
            let tgRes = writeValueLocked("F\(idx)Tg", value: clamped)

            let readMode: Int? = readValueLocked(modeKey).map { Int($0.value.rounded()) }
            let readRPM = readValueLocked("F\(idx)Tg")?.value

            let ok = modeRes.ok && tgRes.ok
            let msg = ok ? "ok" : "\(modeRes.msg); \(tgRes.msg)"
            results.append(SMCWriteResult(
                fanIndex: idx,
                requestedRPM: rpm,
                clampedRPM: clamped,
                modeKey: modeKey,
                manual: (readMode ?? 0) != 0,
                ok: ok,
                readbackRPM: readRPM,
                readbackMode: readMode,
                iokitStatus: tgRes.ok ? modeRes.kr : tgRes.kr,
                smcResult: tgRes.ok ? modeRes.smcResult : tgRes.smcResult,
                message: msg
            ))
        }
        return results
    }

    public func restoreAutomatic(fanIndex: Int = -1) -> [SMCWriteResult] {
        guard open() else {
            return [SMCWriteResult(
                fanIndex: fanIndex, requestedRPM: 0, clampedRPM: 0, modeKey: "?",
                manual: false, ok: false, readbackRPM: nil, readbackMode: nil,
                iokitStatus: kIOReturnNotOpen, smcResult: 0, message: "AppleSMC open failed"
            )]
        }
        lock.lock()
        defer { lock.unlock() }

        let count = max(0, min(8, Int(readValueLocked("FNum")?.value.rounded() ?? 0)))
        let indices: [Int]
        if fanIndex < 0 {
            indices = Array(0..<count)
        } else if fanIndex < count {
            indices = [fanIndex]
        } else {
            return []
        }

        var results: [SMCWriteResult] = []
        for idx in indices {
            let modeKey = fanModeKeyLocked(for: idx)
            let res = writeValueLocked(modeKey, value: 0)
            let readMode: Int? = readValueLocked(modeKey).map { Int($0.value.rounded()) }
            let readRPM = readValueLocked("F\(idx)Ac")?.value
            results.append(SMCWriteResult(
                fanIndex: idx,
                requestedRPM: 0,
                clampedRPM: 0,
                modeKey: modeKey,
                manual: (readMode ?? 0) != 0,
                ok: res.ok,
                readbackRPM: readRPM,
                readbackMode: readMode,
                iokitStatus: res.kr,
                smcResult: res.smcResult,
                message: res.msg
            ))
        }
        return results
    }
}
