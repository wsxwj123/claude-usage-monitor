// Claude 凭证与组织（INTERFACE 3.5.3）：组织 UUID 解析与内存缓存、钥匙串条目名、凭证解析与选择、
// `security` 子进程。钥匙串只读不写；token 只存在于一次刷新的局部变量中，不进入状态、持久化与文案。
import Foundation
import CryptoKit

public struct ClaudeOAuthCredential: Equatable, Sendable, CustomStringConvertible {
    public let accessToken: String
    public let expiresAt: Date?

    public init(accessToken: String, expiresAt: Date?) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }

    // 固定脱敏：凭证被插值进字符串或打印时不带出 token
    public var description: String { "ClaudeOAuthCredential(<redacted>)" }
}

public enum KeychainLookup: Equatable, Sendable { case found(Data), notFound, failed }
public typealias KeychainReader = @Sendable (_ service: String) async -> KeychainLookup

public enum ClaudeJSONOrganization: Equatable, Sendable { case found(String), absent, unreadable }

/// 组织 UUID 的内存缓存，按 `~/.claude.json` 的修改时间失效。
/// 并发的 Claude Code 会话频繁改写该文件：读到写了一半的内容时沿用上次的值，不放弃 Desktop 缓存一级。
public final class ClaudeOrganizationCache: @unchecked Sendable {   // 内部加锁，可跨任务共用
    private let fileURL: URL
    private let lock = NSLock()
    private var cachedID: String?
    private var cachedModified: Date?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func current() -> String? {
        lock.lock()
        defer { lock.unlock() }

        // 用 stat(2) 取修改时间：它跟随符号链接，文件是链接时看到的是目标文件的时间，悬空链接按不存在处理
        var info = stat()
        guard stat(fileURL.path, &info) == 0 else {
            guard errno == ENOENT || errno == ENOTDIR else { return cachedID }
            clear()
            return nil
        }
        let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                                   + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        if let cachedID, cachedModified == modified { return cachedID }

        guard let data = try? Data(contentsOf: fileURL) else { return cachedID }
        switch ClaudeCredentials.organizationID(fromClaudeJSON: data) {
        case .found(let id):
            cachedID = id
            cachedModified = modified
            return id
        case .absent:
            clear()
            return nil
        case .unreadable:
            // 不记录这次的修改时间，下个周期会重新读取
            return cachedID
        }
    }

    private func clear() {
        cachedID = nil
        cachedModified = nil
    }
}

public enum ClaudeCredentials {
    public static let baseService = "Claude Code-credentials"

    /// 基础条目，加上 Claude Code 按配置目录路径派生的带后缀条目。
    public static func keychainServices(homeDirectory: URL) -> [String] {
        var home = homeDirectory.path
        while home.hasSuffix("/") { home.removeLast() }
        let digest = SHA256.hash(data: Data((home + "/.claude").utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return [baseService, baseService + "-" + hex.prefix(8)]
    }

    public static func organizationID(fromClaudeJSON data: Data) -> ClaudeJSONOrganization {
        guard let file = try? JSONDecoder().decode(ClaudeJSONFile.self, from: data) else { return .unreadable }
        guard let id = file.organizationUuid, !id.isEmpty else { return .absent }
        return .found(id)
    }

    public static func parse(keychainPayload data: Data) -> ClaudeOAuthCredential? {
        guard let payload = try? JSONDecoder().decode(KeychainPayload.self, from: data) else { return nil }
        // expiresAt 为毫秒时间戳
        let expiresAt = payload.expiresAtMilliseconds.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        return ClaudeOAuthCredential(accessToken: payload.accessToken, expiresAt: expiresAt)
    }

    public static func select(_ candidates: [ClaudeOAuthCredential], now: Date) -> Result<ClaudeOAuthCredential, AgentIssue> {
        guard !candidates.isEmpty else { return .failure(.notLoggedIn) }
        // 空 token 出现在用户正使用 Claude Code、条目待续期时，按过期处理而不是未登录
        let usable = candidates.filter { !$0.accessToken.isEmpty }
        // 陈旧副本的过期时间必然更早；没有过期时间的排在最后
        guard let newest = usable.max(by: { ($0.expiresAt ?? .distantPast) < ($1.expiresAt ?? .distantPast) }) else {
            return .failure(.credentialExpired)
        }
        if let expiresAt = newest.expiresAt, expiresAt <= now { return .failure(.credentialExpired) }
        return .success(newest)
    }

    public static let liveKeychainReader: KeychainReader = { service in
        await withCheckedContinuation { continuation in
            // 子进程的读取与等待是阻塞调用，放到全局队列，不占用协作线程池
            DispatchQueue.global(qos: .utility).async {
                let result = runSubprocess(executable: URL(fileURLWithPath: "/usr/bin/security"),
                                           arguments: ["find-generic-password", "-s", service, "-w"], timeout: 10)
                continuation.resume(returning: keychainLookup(from: result))
            }
        }
    }

    /// `security find-generic-password -w` 的结果归类：0 → 找到；44 → 条目不存在；其余（含用户拒绝、超时被终止、无法启动）→ 失败。
    static func keychainLookup(from result: SubprocessResult?) -> KeychainLookup {
        guard let result, result.exitedNormally else { return .failed }
        switch result.status {
        case 0:
            var output = result.output
            while let last = output.last, last == UInt8(ascii: "\n") || last == UInt8(ascii: "\r") { output.removeLast() }
            return .found(output)
        case 44:
            return .notFound
        default:
            return .failed
        }
    }

    struct SubprocessResult: Equatable {
        let status: Int32
        let exitedNormally: Bool    // false 表示结果不可用：被信号终止、超时（子进程之后怎样结束都算）或输出没读完
        let output: Data
    }

    // 超时后的三段宽限，合计 2.5 秒：`runSubprocess` 必定在 `timeout` + 3 秒内返回。
    private static let terminateGrace: TimeInterval = 1     // SIGTERM 之后等子进程退出
    private static let killGrace: TimeInterval = 1          // SIGKILL 之后等系统回收
    private static let drainGrace: TimeInterval = 0.5       // 子进程结束后等后台队列读完管道里已有的输出

    /// 运行子进程并收集标准输出。无法启动返回 nil。参数以数组传入，不经过 shell。
    /// 超过 `timeout` 秒未结束：先 SIGTERM，`terminateGrace` 后仍未退出再 SIGKILL，结果一律 `exitedNormally == false`。
    /// 返回时间只取决于子进程本身：不等管道 EOF，孙进程继承了标准输出也不会让函数停住（孙进程不由本函数终止）。
    static func runSubprocess(executable: URL, arguments: [String], timeout: TimeInterval) -> SubprocessResult? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }

        // 输出由读事件在后台队列收集：子进程写满管道缓冲也不会停住，调用线程只按时限等待。
        // 读端设为非阻塞（只影响本进程这一端），管道读空时 read 立即返回，不会卡住后台队列。
        let readEnd = pipe.fileHandleForReading
        let descriptor = readEnd.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        let collected = SubprocessOutput()
        /// 读完管道里现有的数据；返回 true 表示已到 EOF 或读取出错，之后不必再读。
        func readAvailable() -> Bool {
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let count = read(descriptor, &chunk, chunk.count)
                if count > 0 {
                    collected.append(chunk[..<count])
                    continue
                }
                if count == 0 { return true }   // EOF
                let code = errno
                if code == EINTR { continue }
                return code != EAGAIN           // EAGAIN：管道暂时读空；其余为读取错误
            }
        }
        let outputQueue = DispatchQueue(label: "UsageCore.runSubprocess.output", qos: .userInitiated)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: outputQueue)
        let drained = DispatchSemaphore(value: 0)
        source.setEventHandler { if readAvailable() { source.cancel() } }
        source.setCancelHandler {
            // 取消后的最后一次读取：拿走子进程结束前已写进管道的内容，然后关闭读端
            _ = readAvailable()
            try? readEnd.close()
            drained.signal()
        }
        source.resume()

        var timedOut = false
        var reaped = true
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + terminateGrace) == .timedOut {
                // SIGTERM 被忽略或屏蔽：SIGKILL 无法被忽略。仍在运行说明尚未被回收，这个 pid 还属于它
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                reaped = exited.wait(timeout: .now() + killGrace) == .success
            }
        }

        // 子进程自己写出的内容在它结束时已全部进入管道，读完现有数据即可。
        // 不等 EOF：孙进程继承了写端时，EOF 要到它退出才出现。
        source.cancel()
        // 后台队列在时限内没读完（系统极度繁忙）：输出可能不完整，按失败归类，不把半截内容当成结果
        let outputComplete = drained.wait(timeout: .now() + drainGrace) == .success
        let output = collected.snapshot()

        guard reaped else {
            // SIGKILL 后仍未被回收（极少见）：进程还在运行时读取 terminationStatus 会抛出 ObjC 异常
            return SubprocessResult(status: SIGKILL, exitedNormally: false, output: output)
        }
        return SubprocessResult(status: process.terminationStatus,
                                exitedNormally: !timedOut && outputComplete && process.terminationReason == .exit,
                                output: output)
    }
}

/// 子进程输出的收集缓冲：后台队列追加，调用线程取快照。加锁是因为调用线程按时限等待，不保证后台已经停手。
private final class SubprocessOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ bytes: ArraySlice<UInt8>) {
        lock.lock()
        defer { lock.unlock() }
        data.append(contentsOf: bytes)
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// 只声明需要的一个键：文件其余内容（邮箱、项目历史等）不解码、不保存。
private struct ClaudeJSONFile: Decodable {
    let organizationUuid: String?

    private enum RootKeys: String, CodingKey { case oauthAccount }
    private enum AccountKeys: String, CodingKey { case organizationUuid }

    init(from decoder: Decoder) throws {
        // 顶层不是对象时抛错，归为"读不出"；键缺失或类型不符归为"没有组织"
        let root = try decoder.container(keyedBy: RootKeys.self)
        let account = try? root.nestedContainer(keyedBy: AccountKeys.self, forKey: .oauthAccount)
        organizationUuid = account?.lenient(String.self, .organizationUuid)
    }
}

/// 钥匙串条目中只解码 accessToken 与 expiresAt；refreshToken 等其余字段不解码。
private struct KeychainPayload: Decodable {
    let accessToken: String
    let expiresAtMilliseconds: Double?

    private enum RootKeys: String, CodingKey { case claudeAiOauth }
    private enum OAuthKeys: String, CodingKey { case accessToken, expiresAt }

    init(from decoder: Decoder) throws {
        let oauth = try decoder.container(keyedBy: RootKeys.self)
            .nestedContainer(keyedBy: OAuthKeys.self, forKey: .claudeAiOauth)
        accessToken = try oauth.decode(String.self, forKey: .accessToken)
        expiresAtMilliseconds = oauth.lenient(Double.self, .expiresAt)
    }
}
