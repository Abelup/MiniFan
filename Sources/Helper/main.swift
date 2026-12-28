import Foundation
import Darwin

final class HelperDaemon {
    private let smc = SMCClient()
    private let stateLock = NSLock()
    private var leaseDeadline: TimeInterval? = nil
    private var isManualActive = false
    private var serverFD: Int32 = -1
    private var watchdogSource: DispatchSourceTimer?
    private var shouldStop = false
    private var sigTermSource: DispatchSourceSignal?
    private var sigIntSource: DispatchSourceSignal?

    func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        setupSignalHandlers()

        let socketPath = MiniFanConstants.socketPath
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            fputs("minifan-helper: socket() failed: \(errno)\n", stderr)
            return 1
        }
        serverFD = fd

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard socketPath.utf8.count < maxLen else {
            fputs("minifan-helper: socket path too long\n", stderr)
            return 1
        }
        _ = socketPath.withCString { cstr in
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                    strncpy(dst, cstr, maxLen - 1)
                }
            }
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            fputs("minifan-helper: bind(\(socketPath)) failed: \(errno)\n", stderr)
            close(fd)
            return 1
        }

        // Allow local admin group members (gid 80 on macOS) to connect without sudo.
        if geteuid() == 0 {
            _ = chown(socketPath, 0, 80) // root:admin
            _ = chmod(socketPath, 0o660)
        } else {
            _ = chmod(socketPath, 0o600)
        }

        guard listen(fd, 8) == 0 else {
            fputs("minifan-helper: listen() failed: \(errno)\n", stderr)
            close(fd)
            unlink(socketPath)
            return 1
        }

        startWatchdog()
        fputs("minifan-helper \(MiniFanConstants.helperVersion) listening on \(socketPath) (uid=\(geteuid()))\n", stdout)
        fflush(stdout)

        while !shouldStop {
            var clientAddr = sockaddr()
            var clientLen = socklen_t(MemoryLayout<sockaddr>.size)
            let clientFD = accept(fd, &clientAddr, &clientLen)
            if clientFD < 0 {
                if errno == EINTR { continue }
                if shouldStop { break }
                continue
            }
            handleClient(fd: clientFD)
            close(clientFD)
        }

        cleanupAndRestore()
        return 0
    }

    private func setupSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let queue = DispatchQueue(label: "local.minifan.helper.signals")

        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        term.setEventHandler { [weak self] in self?.initiateShutdown() }
        term.resume()
        sigTermSource = term

        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
        intr.setEventHandler { [weak self] in self?.initiateShutdown() }
        intr.resume()
        sigIntSource = intr
    }

    private func initiateShutdown() {
        shouldStop = true
        if serverFD >= 0 {
            shutdown(serverFD, SHUT_RDWR)
            close(serverFD)
            serverFD = -1
        }
    }

    private func cleanupAndRestore() {
        watchdogSource?.cancel()
        watchdogSource = nil
        stateLock.lock()
        let active = isManualActive
        isManualActive = false
        leaseDeadline = nil
        stateLock.unlock()
        if active && geteuid() == 0 {
            _ = smc.restoreAutomatic(fanIndex: -1)
        }
        unlink(MiniFanConstants.socketPath)
    }

    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "local.minifan.helper.watchdog"))
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            self?.checkSafetyAndLease()
        }
        timer.resume()
        watchdogSource = timer
    }

    private func checkSafetyAndLease() {
        stateLock.lock()
        let active = isManualActive
        let deadline = leaseDeadline
        stateLock.unlock()
        guard active else { return }

        let now = Date().timeIntervalSince1970
        var mustRestore = false
        if let deadline, now > deadline {
            fputs("minifan-helper watchdog: lease expired -> restoring automatic control\n", stderr)
            mustRestore = true
        } else if let snap = smc.readSnapshot(), snap.peakTemp >= MiniFanConstants.daemonOverheatCelsius {
            fputs("minifan-helper watchdog: overheat \(snap.peakTemp)C -> restoring automatic control\n", stderr)
            mustRestore = true
        }

        if mustRestore {
            _ = smc.restoreAutomatic(fanIndex: -1)
            stateLock.lock()
            isManualActive = false
            leaseDeadline = nil
            stateLock.unlock()
        }
    }

    private func handleClient(fd: Int32) {
        // Basic peer timeout so a stalled client cannot wedge the accept loop.
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < 16_384 {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if chunk[0..<n].contains(0x0A) { break }
        }

        guard let lineData = buffer.split(separator: 0x0A).first.map({ Data($0) }),
              let req = try? JSONDecoder().decode(HelperRequest.self, from: lineData) else {
            sendResponse(fd: fd, HelperResponse(ok: false, error: "Invalid JSON request"))
            return
        }

        let resp = dispatch(req)
        sendResponse(fd: fd, resp)
    }

    private func sendResponse(fd: Int32, _ resp: HelperResponse) {
        guard var data = try? JSONEncoder().encode(resp) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private func dispatch(_ req: HelperRequest) -> HelperResponse {
        switch req.command {
        case .ping, .check:
            return HelperResponse(ok: true, leaseRemainingSeconds: remainingLease())
        case .read:
            guard let snap = smc.readSnapshot() else {
                return HelperResponse(ok: false, error: "Failed to read AppleSMC")
            }
            return HelperResponse(ok: true, snapshot: snap, leaseRemainingSeconds: remainingLease())
        case .heartbeat:
            let lease = min(60.0, max(5.0, req.leaseSeconds ?? MiniFanConstants.defaultLeaseSeconds))
            stateLock.lock()
            if isManualActive {
                leaseDeadline = Date().timeIntervalSince1970 + lease
            }
            let rem = leaseDeadline.map { max(0, $0 - Date().timeIntervalSince1970) }
            stateLock.unlock()
            return HelperResponse(ok: true, leaseRemainingSeconds: rem)
        case .setRPM:
            guard geteuid() == 0 else {
                return HelperResponse(ok: false, error: "Root privileges required for setRPM")
            }
            guard let rpm = req.rpm, rpm.isFinite else {
                return HelperResponse(ok: false, error: "Missing or invalid rpm")
            }
            // Refuse manual low-speed write during critical overheat.
            if let snap = smc.readSnapshot(), snap.peakTemp >= MiniFanConstants.daemonOverheatCelsius {
                let restored = smc.restoreAutomatic(fanIndex: -1)
                stateLock.lock()
                isManualActive = false
                leaseDeadline = nil
                stateLock.unlock()
                return HelperResponse(ok: false, error: "Overheat guard active (\(Int(snap.peakTemp))°C); restored automatic", writeResults: restored)
            }
            let fanIdx = req.fanIndex ?? -1
            let results = smc.setManualRPM(fanIndex: fanIdx, rpm: rpm)
            let allOK = !results.isEmpty && results.allSatisfy(\.ok)
            if allOK {
                let lease = min(60.0, max(5.0, req.leaseSeconds ?? MiniFanConstants.defaultLeaseSeconds))
                stateLock.lock()
                isManualActive = true
                leaseDeadline = Date().timeIntervalSince1970 + lease
                stateLock.unlock()
            }
            return HelperResponse(
                ok: allOK,
                error: allOK ? nil : results.map(\.message).joined(separator: "; "),
                writeResults: results,
                leaseRemainingSeconds: remainingLease()
            )
        case .restore:
            guard geteuid() == 0 else {
                return HelperResponse(ok: false, error: "Root privileges required for restore")
            }
            let results = smc.restoreAutomatic(fanIndex: req.fanIndex ?? -1)
            let allOK = !results.isEmpty && results.allSatisfy(\.ok)
            stateLock.lock()
            isManualActive = false
            leaseDeadline = nil
            stateLock.unlock()
            return HelperResponse(ok: allOK, error: allOK ? nil : results.map(\.message).joined(separator: "; "), writeResults: results)
        }
    }

    private func remainingLease() -> Double? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return leaseDeadline.map { max(0, $0 - Date().timeIntervalSince1970) }
    }
}

// MARK: - Entry point

let args = Array(CommandLine.arguments.dropFirst())
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

func printJSON<T: Encodable>(_ value: T) {
    if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

if args.contains("--daemon") {
    let daemon = HelperDaemon()
    exit(daemon.run())
} else if args.contains("--check") {
    let smc = SMCClient()
    let resp = HelperResponse(ok: smc.open(), snapshot: smc.readSnapshot())
    printJSON(resp)
    exit(resp.ok ? 0 : 1)
} else if args.contains("--read") || args.isEmpty {
    let smc = SMCClient()
    if let snap = smc.readSnapshot() {
        printJSON(HelperResponse(ok: true, snapshot: snap))
        exit(0)
    } else {
        printJSON(HelperResponse(ok: false, error: "Failed to read AppleSMC"))
        exit(1)
    }
} else if args.contains("--restore") {
    let smc = SMCClient()
    let results = smc.restoreAutomatic(fanIndex: -1)
    let ok = !results.isEmpty && results.allSatisfy(\.ok)
    printJSON(HelperResponse(ok: ok, error: ok ? nil : results.map(\.message).joined(separator: "; "), writeResults: results))
    exit(ok ? 0 : 1)
} else if let idx = args.firstIndex(of: "--set-rpm"), idx + 1 < args.count, let rpm = Double(args[idx + 1]), rpm.isFinite {
    var fanIndex = -1
    if let fIdx = args.firstIndex(of: "--fan"), fIdx + 1 < args.count, let parsed = Int(args[fIdx + 1]) {
        fanIndex = parsed
    }
    let smc = SMCClient()
    let results = smc.setManualRPM(fanIndex: fanIndex, rpm: rpm)
    let ok = !results.isEmpty && results.allSatisfy(\.ok)
    printJSON(HelperResponse(ok: ok, error: ok ? nil : results.map(\.message).joined(separator: "; "), writeResults: results))
    exit(ok ? 0 : 1)
} else {
    fputs("""
    minifan-helper \(MiniFanConstants.helperVersion)
    Usage:
      minifan-helper --daemon
      minifan-helper --read
      minifan-helper --check
      minifan-helper --set-rpm <rpm> [--fan <index>]
      minifan-helper --restore

    """, stderr)
    exit(2)
}
