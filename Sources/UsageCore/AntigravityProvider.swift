// Antigravity 取数（INTERFACE 3.8）：只读 ~/.gemini/antigravity/daemon/hub_*.json 发现本机 language server，
// 只向 127.0.0.1 发一个额度 RPC。不读钥匙串与 oauth 文件、不向 Google 发请求、不启动任何进程。
// CSRF token 属于凭证：只放在请求头里，不进入返回值、错误文案与编码结果。
import Foundation

public struct AntigravityEndpoint: Equatable, Sendable, CustomStringConvertible {
    public let pid: Int32
    public let httpPort: Int
    public let csrfToken: String
    public let modified: Date

    // 固定脱敏：被插值进字符串或打印时不带出 token
    public var description: String { "AntigravityEndpoint(pid: \(pid), port: \(httpPort))" }
}

public enum AntigravityProvider {
    public static let rpcPath = "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"

    /// 发现文件远小于此值；超过的不读，避免把异常大的文件整个读进内存。
    static let maxHubFileBytes = 65_536

    public static func parseHubFile(_ data: Data, modified: Date) -> AntigravityEndpoint? {
        guard let file = try? JSONDecoder().decode(HubFile.self, from: data),
              let pid = Int32(exactly: file.pid), pid > 0,
              (1...65_535).contains(file.httpPort), !file.csrfToken.isEmpty else { return nil }
        return AntigravityEndpoint(pid: pid, httpPort: file.httpPort, csrfToken: file.csrfToken, modified: modified)
    }

    public static func discover(daemonDirectory: URL, isAlive: (Int32) -> Bool) -> AntigravityEndpoint? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: daemonDirectory, includingPropertiesForKeys: Array(keys)) else { return nil }

        var newest: AntigravityEndpoint?
        // 按文件名排序：修改时间相同时结果不随目录枚举顺序变化
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = file.lastPathComponent
            guard name.hasPrefix("hub_"), name.hasSuffix(".json"),
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  let size = values.fileSize, size <= maxHubFileBytes,
                  let data = try? Data(contentsOf: file),
                  let endpoint = parseHubFile(data, modified: modified) else { continue }
            // 上一次运行留下的发现文件仍在目录里，只认进程还活着的
            guard isAlive(endpoint.pid) else { continue }
            if newest.map({ endpoint.modified >= $0.modified }) ?? true { newest = endpoint }
        }
        return newest
    }

    public static func parseQuota(_ data: Data) -> Result<[QuotaWindow], AgentIssue> {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.unparseable)
        }
        let groups = ((root["response"] as? [String: Any])?["groups"] as? [Any]) ?? (root["groups"] as? [Any]) ?? []
        var windows: [QuotaWindow] = []
        var usedIDs: Set<String> = []
        var usedPrefixes: Set<String> = []

        for (index, group) in groups.enumerated() {
            guard let group = group as? [String: Any] else { continue }
            let ordinal = index + 1
            let groupName = text(group["displayName"]) ?? "Group\(ordinal)"
            let shortName = groupShortName(groupName)
            let prefix = groupPrefix(shortName: shortName, ordinal: ordinal, taken: usedPrefixes)
            usedPrefixes.insert(prefix)

            var ranked: [(rank: Int, window: QuotaWindow)] = []
            for bucket in group["buckets"] as? [Any] ?? [] {
                guard let bucket = bucket as? [String: Any], !isTrue(bucket["disabled"]),
                      let remaining = number(bucket["remainingFraction"]) else { continue }
                let window = text(bucket["window"])
                // 没有窗口名可显示的 bucket 无法生成行名，跳过
                guard let rawName = window ?? text(bucket["displayName"]) else { continue }
                let windowName = window.flatMap { windowNames[$0] } ?? rawName

                // 同名窗口依次编号为 base、base.2、base.3（id 须在本家内唯一）
                let base = text(bucket["bucketId"]) ?? "\(groupName).\(rawName)"
                var id = base
                var suffix = 2
                while usedIDs.contains(id) {
                    id = "\(base).\(suffix)"
                    suffix += 1
                }
                usedIDs.insert(id)

                let usedFraction = 1 - min(max(remaining, 0), 1)
                let resetText = bucket["resetTime"] as? String
                ranked.append((
                    rank: windowOrder.firstIndex(of: windowName) ?? windowOrder.count,
                    window: QuotaWindow(id: id, label: "\(shortName) \(windowName)", shortLabel: "\(prefix)\(windowName)",
                                        usedPercent: Int((usedFraction * 100).rounded(.toNearestOrAwayFromZero)),
                                        resetsAt: resetText.flatMap(Fmt.parseISO8601),
                                        // 额度全满且没有重置时间：窗口尚未开始计时
                                        notStarted: resetText == nil && remaining >= 1)))
            }
            // 带下标比较，保证同一档内保持响应顺序（稳定排序）
            windows += ranked.enumerated()
                .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
                .map(\.element.window)
        }
        return windows.isEmpty ? .failure(.unparseable) : .success(windows)
    }

    public static func fetchQuota(endpoint: AntigravityEndpoint, transport: HTTPTransport, now: Date) async -> Result<AgentReading, AgentIssue> {
        // 明文 http：https 端口为自签证书；token 只在回环接口上传输
        guard let url = URL(string: "http://127.0.0.1:\(endpoint.httpPort)\(rpcPath)") else { return .failure(.notRunning) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // forceRefresh 让服务端经用户代理访问 Google，超时留出余量
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(endpoint.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
        request.httpBody = Data(#"{"forceRefresh":true}"#.utf8)

        let response: HTTPResponse
        do {
            response = try await transport(request)
        } catch {
            let nsError = error as NSError
            // 只有"端口无人监听"说明服务已退出；超时等其他错误可能只是服务端取数慢，按网络错误处理
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCannotConnectToHost { return .failure(.notRunning) }
            return .failure(HTTP.issue(for: error))
        }
        if let issue = HTTP.classify(response) { return .failure(issue) }
        return parseQuota(response.body).map { windows in
            AgentReading(windows: windows, balance: nil, platform: nil, source: .antigravityLocal, dataTime: now)
        }
    }

    /// 进程存在，且可执行文件名以 language_server 开头：pid 被其他程序复用时不把 token 发给它。
    public static func liveIsAlive(_ pid: Int32) -> Bool {
        // pid ≤ 0 对 kill 表示进程组或全部进程，不是单个进程
        guard pid > 0, kill(pid, 0) == 0 else { return false }
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))   // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0, Int(length) <= buffer.count else { return false }
        return isLanguageServerExecutable(path: String(decoding: buffer[..<Int(length)], as: UTF8.self))
    }

    static func isLanguageServerExecutable(path: String) -> Bool {
        (path.split(separator: "/").last ?? "").hasPrefix("language_server")
    }

    public static func makeFetcher(_ environment: ProviderEnvironment) -> AgentFetcher {
        makeFetcher(homeDirectory: environment.homeDirectory, transport: environment.transport,
                    isProcessAlive: environment.isAntigravityProcessAlive)
    }

    static func makeFetcher(homeDirectory: URL, transport: @escaping HTTPTransport,
                            isProcessAlive: @escaping @Sendable (Int32) -> Bool) -> AgentFetcher {
        let daemonDirectory = homeDirectory.appendingPathComponent(".gemini/antigravity/daemon")
        return { context in
            await Providers.fetchWithCredentialRetry(
                context: context,
                loadCredential: { loadTarget(daemonDirectory: daemonDirectory, isAlive: isProcessAlive) },
                fetch: { FetchOutcome(await fetchQuota(endpoint: $0.endpoint, transport: transport, now: context.now)) })
        }
    }

    /// 每次都重新发现：Antigravity 重启后端口与 token 都会变。没有存活的服务即"未运行"。
    private static func loadTarget(daemonDirectory: URL, isAlive: (Int32) -> Bool) -> Result<RPCTarget, AgentIssue> {
        guard let endpoint = discover(daemonDirectory: daemonDirectory, isAlive: isAlive) else { return .failure(.notRunning) }
        return .success(RPCTarget(endpoint: endpoint))
    }

    private static let windowNames = ["5h": "5h", "weekly": "周", "daily": "日"]
    private static let windowOrder = ["5h", "日", "周"]

    /// 组短名：去掉结尾的 " Models" / " models"；去掉后为空则保留原名。
    private static func groupShortName(_ name: String) -> String {
        for suffix in [" Models", " models"] where name.hasSuffix(suffix) {
            let trimmed = String(name.dropLast(suffix.count))
            return trimmed.isEmpty ? name : trimmed
        }
        return name
    }

    /// 菜单栏前缀：首字符大写；与前面的组相同则取前两个字符；仍相同则用首字符加组序号。
    private static func groupPrefix(shortName: String, ordinal: Int, taken: Set<String>) -> String {
        let first = String(shortName.prefix(1)).uppercased()
        let firstTwo = first + String(shortName.dropFirst().prefix(1))
        return [first, firstTwo].first { !taken.contains($0) } ?? "\(first)\(ordinal)"
    }

    /// 非空字符串；缺失、null、其他类型与空串都视为缺失。
    private static func text(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    /// JSON 数字 → Double；布尔值（JSONSerialization 同样桥接为 NSNumber）、字符串与非有限值视为无效。
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    /// 只认 JSON 布尔 true；数字 1 桥接后也能转成 Bool，需按类型排除。
    private static func isTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }
}

/// 401 后是否重试只看端口与 token：发现文件被原样重写（仅修改时间变化）不算变化。
private struct RPCTarget: Equatable {
    let endpoint: AntigravityEndpoint

    static func == (lhs: RPCTarget, rhs: RPCTarget) -> Bool {
        lhs.endpoint.httpPort == rhs.endpoint.httpPort && lhs.endpoint.csrfToken == rhs.endpoint.csrfToken
    }
}

/// 只声明需要的三个键，发现文件的其他内容不进入内存结构。
private struct HubFile: Decodable {
    let pid: Int
    let httpPort: Int
    let csrfToken: String
}
