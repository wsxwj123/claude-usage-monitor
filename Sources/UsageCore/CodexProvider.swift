// Codex 取数（INTERFACE 3.6）：只读 ~/.codex/auth.json 的 access_token 与 account_id，只请求 wham/usage。
// 不解码 refresh_token / id_token，不刷新 token；响应中的邮箱、user_id、account_id 不进入任何返回值。
// 只带鉴权所需的请求头，不设 UA。
import Foundation

public struct CodexCredential: Equatable, Sendable, CustomStringConvertible {
    public let accessToken: String
    public let accountID: String
    public let expiresAt: Date?

    // 固定脱敏：凭证被插值进字符串或打印时不带出 token 与账号 ID
    public var description: String { "CodexCredential(<redacted>)" }
}

public enum CodexProvider {
    public static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    public static func parseAuth(_ data: Data) -> Result<CodexCredential, AgentIssue> {
        guard let file = try? JSONDecoder().decode(AuthFile.self, from: data) else { return .failure(.credentialUnreadable) }
        // API key 登录没有订阅额度可查，按未登录处理
        guard file.isChatGPTMode, let accessToken = file.accessToken, !accessToken.isEmpty,
              let accountID = file.accountID, !accountID.isEmpty else { return .failure(.notLoggedIn) }
        return .success(CodexCredential(accessToken: accessToken, accountID: accountID, expiresAt: jwtExpiry(accessToken)))
    }

    /// 只在本地读取过期时间，不校验签名。
    public static func jwtExpiry(_ jwt: String) -> Date? {
        let segments = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return nil }
        var base64 = segments[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let payload = Data(base64Encoded: base64),
              let claims = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let seconds = number(claims["exp"]) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    public static func parseUsage(_ data: Data, now: Date) -> Result<[QuotaWindow], AgentIssue> {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.unparseable)
        }
        var windows: [QuotaWindow] = []
        var usedIDs: Set<String> = []

        func append(base: String, label: String, shortLabel: String, percent: Int, resetsAt: Date?, notStarted: Bool) {
            // 同名窗口依次编号为 base、base.2、base.3
            var id = base
            var suffix = 2
            while usedIDs.contains(id) {
                id = "\(base).\(suffix)"
                suffix += 1
            }
            usedIDs.insert(id)
            windows.append(QuotaWindow(id: id, label: label, shortLabel: shortLabel, usedPercent: percent,
                                       resetsAt: resetsAt, notStarted: notStarted))
        }

        // 一组限额含主、次两个窗口；名称由窗口时长生成，服务端调整时长时无需改代码
        func appendWindows(of group: Any?, id: (Int) -> String, label: (String) -> String, shortLabel: (String) -> String) {
            guard let group = group as? [String: Any] else { return }
            for key in ["primary_window", "secondary_window"] {
                guard let window = group[key] as? [String: Any],
                      let usedPercent = number(window["used_percent"]),
                      let percent = Int(exactly: usedPercent.rounded(.toNearestOrAwayFromZero)),
                      let windowSeconds = number(window["limit_window_seconds"]).flatMap({ Int(exactly: $0) }) else { continue }
                let remainingSeconds = number(window["reset_after_seconds"])
                // 剩余时间等于整个窗口且用量为 0：窗口尚未开始计时，重置时间没有意义
                let notStarted = usedPercent == 0 && remainingSeconds == Double(windowSeconds)
                let resetsAt = number(window["reset_at"]).map { Date(timeIntervalSince1970: $0) }
                    ?? remainingSeconds.map { now.addingTimeInterval($0) }
                let duration = Fmt.durationLabel(seconds: windowSeconds)
                append(base: id(windowSeconds), label: label(duration), shortLabel: shortLabel(duration),
                       percent: percent, resetsAt: resetsAt, notStarted: notStarted)
            }
        }

        appendWindows(of: root["rate_limit"], id: { "rate_limit.\($0)" }, label: { $0 }, shortLabel: { $0 })
        appendWindows(of: root["code_review_rate_limit"], id: { "code_review.\($0)" },
                      label: { "代码审查 \($0)" }, shortLabel: { "审\($0)" })
        for (index, item) in (root["additional_rate_limits"] as? [Any] ?? []).enumerated() {
            guard let item = item as? [String: Any] else { continue }
            let limitName = item["limit_name"] as? String ?? ""
            let name = limitName.isEmpty ? "additional\(index)" : limitName
            appendWindows(of: item["rate_limit"], id: { "\(name).\($0)" }, label: { "\(name) \($0)" }, shortLabel: { "\(name) \($0)" })
        }

        // 没有任何限额窗口的账号（按花费计费）只有一个花费上限
        if windows.isEmpty, let spendControl = root["spend_control"] as? [String: Any],
           let limit = spendControl["individual_limit"] as? [String: Any],
           let percent = number(limit["used_percent"]).flatMap({ Int(exactly: $0.rounded(.toNearestOrAwayFromZero)) }) {
            append(base: "spend_control", label: "额度", shortLabel: "额度", percent: percent,
                   resetsAt: number(limit["reset_at"]).map { Date(timeIntervalSince1970: $0) }, notStarted: false)
        }

        return windows.isEmpty ? .failure(.unparseable) : .success(windows)
    }

    public static func fetchUsage(credential: CodexCredential, transport: HTTPTransport, now: Date) async -> Result<AgentReading, AgentIssue> {
        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(credential.accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let response: HTTPResponse
        do {
            response = try await transport(request)
        } catch {
            return .failure(HTTP.issue(for: error))
        }
        if let issue = HTTP.classify(response) { return .failure(issue) }
        return parseUsage(response.body, now: now).map { windows in
            AgentReading(windows: windows, balance: nil, platform: nil, source: .codexAPI, dataTime: now)
        }
    }

    public static func makeFetcher(_ environment: ProviderEnvironment) -> AgentFetcher {
        makeFetcher(homeDirectory: environment.homeDirectory, transport: environment.transport)
    }

    static func makeFetcher(homeDirectory: URL, transport: @escaping HTTPTransport) -> AgentFetcher {
        let authURL = homeDirectory.appendingPathComponent(".codex/auth.json")
        return { context in
            await fetchWithCredentialRetry(
                context: context,
                loadCredential: { loadCredential(from: authURL, now: context.now) },
                fetch: { await fetchUsage(credential: $0, transport: transport, now: context.now) })
        }
    }

    /// 每次都重新读文件：Codex 续期后下一个周期即可用上新 token。本地判定已过期时不发请求。
    static func loadCredential(from authURL: URL, now: Date) -> Result<CodexCredential, AgentIssue> {
        let data: Data
        do {
            data = try Data(contentsOf: authURL)
        } catch {
            let nsError = error as NSError
            let missing = nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError
            return .failure(missing ? .notLoggedIn : .credentialUnreadable)
        }
        return parseAuth(data).flatMap { credential in
            if let expiresAt = credential.expiresAt, expiresAt <= now { return .failure(.credentialExpired) }
            return .success(credential)
        }
    }

    /// 凭证问题优先于退避；退避期内不发请求；得到 `.unauthorized` 时重读凭证，变化了才重试一次，不自行刷新。
    /// 失败一律不带读数。写成与具体凭证类型无关的形式，T8b 装配时移到三家共用处。
    static func fetchWithCredentialRetry<Credential: Equatable>(
        context: FetchContext,
        loadCredential: () -> Result<Credential, AgentIssue>,
        fetch: (Credential) async -> Result<AgentReading, AgentIssue>
    ) async -> FetchOutcome {
        func outcome(_ result: Result<AgentReading, AgentIssue>) -> FetchOutcome {
            switch result {
            case .success(let reading): return FetchOutcome(reading: reading, issue: nil)
            case .failure(let issue): return FetchOutcome(reading: nil, issue: issue)
            }
        }
        let credential: Credential
        switch loadCredential() {
        case .success(let loaded): credential = loaded
        case .failure(let issue): return FetchOutcome(reading: nil, issue: issue)
        }
        if let until = context.backoffUntil { return FetchOutcome(reading: nil, issue: .backoff(until: until)) }

        let first = await fetch(credential)
        guard first == .failure(.unauthorized), case .success(let renewed) = loadCredential(), renewed != credential else {
            return outcome(first)
        }
        return outcome(await fetch(renewed))
    }

    /// JSON 数字 → Double；布尔值（JSONSerialization 同样桥接为 NSNumber）、字符串与非有限值视为无效。
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }
}

/// 只声明需要的三个键；`refresh_token`、`id_token`、`OPENAI_API_KEY` 不解码，不进入内存结构。
private struct AuthFile: Decodable {
    let isChatGPTMode: Bool
    let accessToken: String?
    let accountID: String?

    private enum RootKeys: String, CodingKey { case authMode = "auth_mode", tokens }
    private enum TokenKeys: String, CodingKey { case accessToken = "access_token", accountID = "account_id" }

    init(from decoder: Decoder) throws {
        // 顶层不是对象时抛错，归为"读不出"
        let root = try decoder.container(keyedBy: RootKeys.self)
        // auth_mode 缺失或为 null 时不作限制（旧版文件没有该键）；存在则必须是 "chatgpt"
        let hasAuthMode = root.contains(.authMode) && (try? root.decodeNil(forKey: .authMode)) == false
        isChatGPTMode = !hasAuthMode || root.lenient(String.self, .authMode) == "chatgpt"
        let tokens = try? root.nestedContainer(keyedBy: TokenKeys.self, forKey: .tokens)
        accessToken = tokens?.lenient(String.self, .accessToken)
        accountID = tokens?.lenient(String.self, .accountID)
    }
}
