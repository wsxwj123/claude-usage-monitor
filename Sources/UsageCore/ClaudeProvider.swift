// Claude 取数（INTERFACE 3.5.4）：Desktop 缓存优先、钥匙串 OAuth 兜底的两级回退，OAuth 请求与 fetcher 装配。
// 全程不读 ~/.claude/settings.json，不启动 claude 可执行文件，不刷新 token。
import Foundation

public enum ClaudeProvider {
    public static let desktopFreshness: TimeInterval = 900          // 15 分钟
    public static let desktopFallbackFreshness: TimeInterval = 1800 // 30 分钟
    public static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    /// 允许 Desktop 读数的时间比本机时钟晚这么多秒（响应头 Date 来自服务器时钟）。
    private static let clockSkewTolerance: TimeInterval = 300

    public static func resolve(desktop: DesktopCacheScan, context: FetchContext,
                               oauth: @Sendable () async -> Result<AgentReading, AgentIssue>) async -> FetchOutcome {
        let now = context.now
        var desktopReading: AgentReading?
        if case .found(let reading) = desktop { desktopReading = reading }

        func hasExpiredWindow(_ reading: AgentReading) -> Bool {
            reading.windows.contains { window in window.resetsAt.map { $0 <= now } ?? false }
        }
        // 已过重置时间的窗口说明读数描述的是上一个周期，不能再当作当前用量
        func isUsable(_ reading: AgentReading, within limit: TimeInterval) -> Bool {
            let age = now.timeIntervalSince(reading.dataTime)
            return age >= -clockSkewTolerance && age <= limit && !hasExpiredWindow(reading)
        }

        // R1：缓存新鲜，不发请求。上次读数更新且仍有效时保持上次，避免数值回退
        if let reading = desktopReading, isUsable(reading, within: desktopFreshness) {
            if let previous = context.previous, previous.dataTime > reading.dataTime, !hasExpiredWindow(previous) {
                return FetchOutcome(reading: nil, issue: nil)
            }
            return FetchOutcome(reading: reading, issue: nil)
        }

        // 稍旧的缓存只在拿不到接口数据时兜底，且必须比已显示的读数新
        var fallback: AgentReading?
        if let reading = desktopReading, isUsable(reading, within: desktopFallbackFreshness),
           context.previous.map({ reading.dataTime > $0.dataTime }) ?? true {
            fallback = reading
        }

        // R2：退避期内不发请求
        if let until = context.backoffUntil {
            return FetchOutcome(reading: fallback, issue: .backoff(until: until))
        }

        // R3
        switch await oauth() {
        case .success(let reading): return FetchOutcome(reading: reading, issue: nil)
        case .failure(let issue): return FetchOutcome(reading: fallback, issue: issue)
        }
    }

    public static func fetchOAuth(credential: ClaudeOAuthCredential, transport: HTTPTransport, now: Date) async -> Result<AgentReading, AgentIssue> {
        // 请求头与 0.2.8 相同：缺 claude-code/ 前缀的 UA 会落入更严的限流桶
        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("claude-code/2.1.179", forHTTPHeaderField: "User-Agent")

        let response: HTTPResponse
        do {
            response = try await transport(request)
        } catch {
            return .failure(HTTP.issue(for: error))
        }
        if let issue = HTTP.classify(response) { return .failure(issue) }
        return ClaudeUsageParser.parse(response.body).map { windows in
            AgentReading(windows: windows, balance: nil, platform: nil, source: .claudeOAuth, dataTime: now)
        }
    }

    public static func makeFetcher(_ environment: ProviderEnvironment) -> AgentFetcher {
        makeFetcher(homeDirectory: environment.homeDirectory, transport: environment.transport, keychain: environment.keychain)
    }

    static func makeFetcher(homeDirectory: URL, transport: @escaping HTTPTransport,
                            keychain: @escaping KeychainReader) -> AgentFetcher {
        // 组织缓存在各刷新周期间共用
        let organizations = ClaudeOrganizationCache(fileURL: homeDirectory.appendingPathComponent(".claude.json"))
        let cacheDirectory = homeDirectory
            .appendingPathComponent("Library/Application Support/Claude/Cache/Cache_Data", isDirectory: true)
        let services = ClaudeCredentials.keychainServices(homeDirectory: homeDirectory)

        @Sendable func loadCredential(now: Date) async -> Result<ClaudeOAuthCredential, AgentIssue> {
            var candidates: [ClaudeOAuthCredential] = []
            var anyFailed = false
            for service in services {
                switch await keychain(service) {
                case .found(let payload):
                    if let credential = ClaudeCredentials.parse(keychainPayload: payload) { candidates.append(credential) }
                case .failed:
                    anyFailed = true
                case .notFound:
                    break
                }
            }
            if candidates.isEmpty && anyFailed { return .failure(.credentialUnreadable) }
            return ClaudeCredentials.select(candidates, now: now)
        }

        return { context in
            let desktop: DesktopCacheScan
            if let organizationID = organizations.current() {
                desktop = ClaudeDesktopCache.scan(directory: cacheDirectory, organizationID: organizationID)
            } else {
                desktop = .miss(.noOrganization)
            }
            return await resolve(desktop: desktop, context: context) {
                let credential: ClaudeOAuthCredential
                switch await loadCredential(now: context.now) {
                case .success(let loaded): credential = loaded
                case .failure(let issue): return .failure(issue)
                }
                let first = await fetchOAuth(credential: credential, transport: transport, now: context.now)
                guard first == .failure(.unauthorized) else { return first }
                // 401 可能只是 Claude Code 刚好轮换了 token：重读一次，token 变了才重试，不自行刷新
                guard case .success(let renewed) = await loadCredential(now: context.now),
                      renewed.accessToken != credential.accessToken else { return .failure(.unauthorized) }
                return await fetchOAuth(credential: renewed, transport: transport, now: context.now)
            }
        }
    }
}
