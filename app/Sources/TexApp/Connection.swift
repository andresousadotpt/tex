import Foundation
import Darwin

/// Socket path per PROTOCOL.md: `$TEX_SOCKET`, else `~/Library/Application Support/tex/tex.sock`.
func texSocketPath() -> String {
    if let p = ProcessInfo.processInfo.environment["TEX_SOCKET"], !p.isEmpty { return p }
    return NSHomeDirectory() + "/Library/Application Support/tex/tex.sock"
}

enum ConnectError: LocalizedError {
    case path, socket(Int32), connect(Int32)
    var errorDescription: String? {
        switch self {
        case .path: return "Socket path is too long (max 103 bytes): \(texSocketPath())"
        case .socket(let e): return "socket(): \(String(cString: strerror(e)))"
        case .connect(let e): return "Can’t connect to \(texSocketPath()): \(String(cString: strerror(e)))"
        }
    }
}

/// Blocking connect to a Unix stream socket. Returns the fd.
func unixConnect(_ path: String) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ConnectError.socket(errno) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let cap = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count < cap else { close(fd); throw ConnectError.path }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (i, b) in bytes.enumerated() { buf[i] = b }
        buf[bytes.count] = 0
    }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if rc != 0 { let e = errno; close(fd); throw ConnectError.connect(e) }
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    return fd
}

/// One live connection to texd: length-prefixed JSON frames, a reader thread and a serial writer.
final class FrameConnection: @unchecked Sendable {
    private let fd: Int32
    private let writeQueue = DispatchQueue(label: "tex.socket.write")
    private let lock = NSLock()
    private var closed = false
    /// Called on the main queue for every frame.
    var onFrame: ((Data) -> Void)?
    /// Called once on the main queue when the connection dies.
    var onClose: (() -> Void)?

    static let maxFrame = 16 * 1024 * 1024

    init(fd: Int32) { self.fd = fd }

    func start() {
        let t = Thread { [self] in readLoop() }
        t.name = "tex.socket.read"
        t.qualityOfService = .userInteractive
        t.start()
    }

    func send(_ obj: [String: Any]) {
        guard let json = try? JSONSerialization.data(withJSONObject: obj) else { return }
        var frame = Data(capacity: json.count + 4)
        var len = UInt32(json.count).bigEndian
        withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        frame.append(json)
        writeQueue.async { [self] in
            if isClosed { return }
            let ok = frame.withUnsafeBytes { raw -> Bool in
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                    if n < 0 { if errno == EINTR { continue }; return false }
                    off += n
                }
                return true
            }
            if !ok { shutdownConnection() }
        }
    }

    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    func shutdownConnection() {
        lock.lock()
        let was = closed
        closed = true
        lock.unlock()
        if !was { Darwin.shutdown(fd, SHUT_RDWR) }
    }

    private func readExactly(_ n: Int) -> Data? {
        var data = Data(count: n)
        var off = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            while off < n {
                let r = Darwin.read(fd, raw.baseAddress! + off, n - off)
                if r == 0 { return false }
                if r < 0 { if errno == EINTR { continue }; return false }
                off += r
            }
            return true
        }
        return ok ? data : nil
    }

    private func readLoop() {
        while true {
            guard let hdr = readExactly(4) else { break }
            let len = hdr.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard len <= FrameConnection.maxFrame, let body = readExactly(len) else { break }
            DispatchQueue.main.async { [weak self] in self?.onFrame?(body) }
        }
        lock.lock(); closed = true; lock.unlock()
        close(fd)
        DispatchQueue.main.async { [weak self] in self?.onClose?() }
    }
}

/// Starts the daemon per PROTOCOL.md "Starting the daemon", subject to SpawnGuard + SpawnBudget.
enum DaemonLauncher {
    static func spawn() -> SpawnOutcome {
        let env = ProcessInfo.processInfo.environment
        let (outcome, path) = decideSpawn(env: env, bundleURL: Bundle.main.bundleURL,
                                          selfExecutable: Bundle.main.executableURL?.path,
                                          budget: .shared)
        guard outcome == .started, let path else {
            NSLog("tex: not spawning daemon: \(outcome)")
            return outcome
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["daemon"]
        p.environment = SpawnGuard.childEnvironment(env)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            NSLog("tex: started \(path) daemon (attempt \(SpawnBudget.shared.attemptsUsed))")
            DispatchQueue.global().async { p.waitUntilExit() }
            return .started
        } catch {
            return .failed("\(error.localizedDescription)")
        }
    }
}
