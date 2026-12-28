import Darwin
import Foundation

public enum HelperStatus: Sendable {
    case connectedDaemon
    case readOnlyNoHelper
    case error(String)

    public var label: String {
        switch self {
        case .connectedDaemon: return "Helper 已连接"
        case .readOnlyNoHelper: return "只读模式（未安装后台 Helper）"
        case .error(let msg): return "Helper 异常：\(msg)"
        }
    }
}

/// Thread-safe background IPC client talking to `minifan-helper` over its Unix domain socket.
/// Telemetry reads go directly through local `SMCClient` (no root required, zero fork overhead).
public final class HelperClient {
    private let ipcQueue = DispatchQueue(label: "local.minifan.ipc", qos: .userInitiated)
    private let socketPath = MiniFanConstants.socketPath

    public func isDaemonAvailable() -> Bool {
        FileManager.default.fileExists(atPath: socketPath)
    }

    public func ping(completion: @escaping (HelperStatus) -> Void) {
        ipcQueue.async { [weak self] in
            guard let self else { return }
            let resp = self.sendSocketRequest(HelperRequest(command: .ping))
            let status: HelperStatus
            if let resp, resp.ok {
                status = .connectedDaemon
            } else if !self.isDaemonAvailable() {
                status = .readOnlyNoHelper
            } else {
                status = .error(resp?.error ?? "无法连接 socket")
            }
            DispatchQueue.main.async { completion(status) }
        }
    }

    public func setRPM(_ rpm: Double, fanIndex: Int = -1, completion: @escaping (HelperResponse) -> Void) {
        ipcQueue.async { [weak self] in
            guard let self else { return }
            let req = HelperRequest(
                command: .setRPM,
                fanIndex: fanIndex,
                rpm: rpm,
                leaseSeconds: MiniFanConstants.defaultLeaseSeconds
            )
            let resp = self.sendSocketRequest(req) ?? HelperResponse(
                ok: false,
                error: self.isDaemonAvailable() ? "Helper 通信失败（请检查权限）" : "未安装 Helper，请先运行 install.sh",
                privileged: false
            )
            DispatchQueue.main.async { completion(resp) }
        }
    }

    public func restoreAutomatic(completion: @escaping (HelperResponse) -> Void) {
        ipcQueue.async { [weak self] in
            guard let self else { return }
            let resp = self.sendSocketRequest(HelperRequest(command: .restore, fanIndex: -1)) ?? HelperResponse(
                ok: false,
                error: self.isDaemonAvailable() ? "Helper 通信失败" : "未安装 Helper",
                privileged: false
            )
            DispatchQueue.main.async { completion(resp) }
        }
    }

    /// Best-effort synchronous restore used during app termination / sleep.
    public func restoreAutomaticSync() {
        _ = sendSocketRequest(HelperRequest(command: .restore, fanIndex: -1))
    }

    public func sendHeartbeat() {
        ipcQueue.async { [weak self] in
            guard let self, self.isDaemonAvailable() else { return }
            _ = self.sendSocketRequest(HelperRequest(
                command: .heartbeat,
                leaseSeconds: MiniFanConstants.defaultLeaseSeconds
            ))
        }
    }

    private func sendSocketRequest(_ req: HelperRequest) -> HelperResponse? {
        guard let payload = try? JSONEncoder().encode(req) else { return nil }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard socketPath.utf8.count < maxLen else { return nil }
        _ = socketPath.withCString { cstr in
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                    strncpy(dst, cstr, maxLen - 1)
                }
            }
        }

        let connRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connRes == 0 else { return nil }

        var framed = payload
        framed.append(0x0A)
        var sentOK = true
        framed.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { sentOK = false; return }
            var sent = 0
            while sent < framed.count {
                let n = send(fd, base.advanced(by: sent), framed.count - sent, 0)
                if n <= 0 { sentOK = false; break }
                sent += n
            }
        }
        guard sentOK else { return nil }

        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while data.count < 65_536 {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            data.append(contentsOf: chunk[0..<n])
            if chunk[0..<n].contains(0x0A) { break }
        }
        guard let line = data.split(separator: 0x0A).first.map({ Data($0) }) else { return nil }
        return try? JSONDecoder().decode(HelperResponse.self, from: line)
    }
}
