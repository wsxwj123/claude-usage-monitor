// 装配与本机检测（INTERFACE 3.9）：注入点 ProviderEnvironment、四家 fetcher、首次启动的登录检测，
// 以及各家取数共用的内部流程（INTERFACE 3.6–3.8 的 makeFetcher 步骤）。
import Foundation

/// 取数的全部外部边界：home 目录、网络、钥匙串、进程存活判定与时区。测试替换这些注入点，其余逻辑不变。
public struct ProviderEnvironment: Sendable {
    public var homeDirectory: URL
    public var transport: HTTPTransport
    public var keychain: KeychainReader
    public var isAntigravityProcessAlive: @Sendable (Int32) -> Bool
    public var timeZone: TimeZone

    public init(homeDirectory: URL, transport: @escaping HTTPTransport, keychain: @escaping KeychainReader,
                isAntigravityProcessAlive: @escaping @Sendable (Int32) -> Bool, timeZone: TimeZone) {
        self.homeDirectory = homeDirectory
        self.transport = transport
        self.keychain = keychain
        self.isAntigravityProcessAlive = isAntigravityProcessAlive
        self.timeZone = timeZone
    }

    public static func live() -> ProviderEnvironment {
        ProviderEnvironment(homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
                            transport: HTTP.liveTransport,
                            keychain: ClaudeCredentials.liveKeychainReader,
                            isAntigravityProcessAlive: { AntigravityProvider.liveIsAlive($0) },
                            timeZone: .current)
    }
}

public typealias KeychainItemProbe = @Sendable (_ service: String) -> Bool?   // true 存在，false 不存在，nil 无法判定

public enum Providers {
    public static func makeFetchers(_ environment: ProviderEnvironment) -> [AgentID: AgentFetcher] {
        [.claude: ClaudeProvider.makeFetcher(environment),
         .codex: CodexProvider.makeFetcher(environment),
         .deepseek: DeepSeekProvider.makeFetcher(environment),
         .antigravity: AntigravityProvider.makeFetcher(environment)]
    }

    /// 只判断凭证是否存在，不读取内容。Antigravity 的数据来自运行中的本机服务，以安装目录代替。
    public static func detectLoggedIn(homeDirectory: URL, fileExists: (String) -> Bool,
                                      keychainItemExists: KeychainItemProbe) -> Set<AgentID> {
        var home = homeDirectory.path
        while home.hasSuffix("/") { home.removeLast() }

        var detected: Set<AgentID> = []
        // 无法判定（nil）不算登录：用户可在设置中手动开启
        if ClaudeCredentials.keychainServices(homeDirectory: homeDirectory).contains(where: { keychainItemExists($0) == true }) {
            detected.insert(.claude)
        }
        if fileExists(home + "/.codex/auth.json") { detected.insert(.codex) }
        if fileExists(home + "/.dsh/.credentials.yaml") { detected.insert(.deepseek) }
        if fileExists(home + "/.gemini/antigravity") { detected.insert(.antigravity) }
        return detected
    }

    /// 不带 -w / -g：只输出条目属性，不取密码，也就不触发钥匙串授权弹框；输出不使用，只看退出码。
    public static let liveKeychainItemProbe: KeychainItemProbe = { service in
        keychainItemExists(from: ClaudeCredentials.runSubprocess(
            executable: URL(fileURLWithPath: "/usr/bin/security"),
            arguments: ["find-generic-password", "-s", service], timeout: 5))
    }

    /// 0 → 存在；44 → 条目不存在；其余（含超时被终止、无法启动）→ 无法判定。
    static func keychainItemExists(from result: ClaudeCredentials.SubprocessResult?) -> Bool? {
        guard let result, result.exitedNormally else { return nil }
        switch result.status {
        case 0: return true
        case 44: return false
        default: return nil
        }
    }
}

extension Providers {
    /// 凭证问题优先于退避；退避期内不发请求；整家结果为 `.unauthorized` 或 `.apiKeyRejected` 时重读凭证，
    /// 变化了才重试一次，不自行刷新。`.apiKeyRejected` 只由 DeepSeek 产生，其余各家的行为与只看 `.unauthorized` 时相同。
    /// 凭证读取失败一律不带读数。
    static func fetchWithCredentialRetry<Credential: Equatable>(
        context: FetchContext,
        loadCredential: () -> Result<Credential, AgentIssue>,
        fetch: (Credential) async -> FetchOutcome
    ) async -> FetchOutcome {
        let credential: Credential
        switch loadCredential() {
        case .success(let loaded): credential = loaded
        case .failure(let issue): return FetchOutcome(reading: nil, issue: issue)
        }
        if let until = context.backoffUntil { return FetchOutcome(reading: nil, issue: .backoff(until: until)) }

        let first = await fetch(credential)
        guard first.issue == .unauthorized || first.issue == .apiKeyRejected,
              case .success(let renewed) = loadCredential(), renewed != credential else {
            return first
        }
        return await fetch(renewed)
    }
}

extension FetchOutcome {
    /// 单请求的结果：成功即读数，失败不带读数（上次数据由调度器保留）。
    init(_ result: Result<AgentReading, AgentIssue>) {
        switch result {
        case .success(let reading): self.init(reading: reading, issue: nil)
        case .failure(let issue): self.init(reading: nil, issue: issue)
        }
    }
}

/// JSON 数字 → Double，供四家解析共用；布尔值（JSONSerialization 同样桥接为 NSNumber）、字符串与非有限值视为无效。
func jsonNumber(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.isFinite else { return nil }
    return number.doubleValue
}
