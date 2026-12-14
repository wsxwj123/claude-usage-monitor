// DeepSeek 取数（INTERFACE 3.7）：余额走公开接口（Harness 的 API key），累计花费与近 30 天用量借用
// Harness 的平台令牌。凭证文件 ~/.dsh/.credentials.yaml 还存有其他服务的密钥：按行只提取这两项，
// 其余行读过即弃。API key 只发往 api.deepseek.com，平台令牌只发往 platform.deepseek.com；不设 UA。
import Foundation

public struct DeepSeekCredentials: Equatable, Sendable, CustomStringConvertible {
    public let apiKey: String?
    public let platformToken: String?

    // 固定脱敏：凭证被插值进字符串或打印时不带出密钥
    public var description: String { "DeepSeekCredentials(<redacted>)" }
}

public struct DeepSeekPlatformSummary: Equatable, Sendable {
    public let currency: String
    public let normalBalance: Double
    public let bonusBalance: Double
    public var balance: Double { normalBalance + bonusBalance }
    public let totalCost: Double?
}

public enum DeepSeekProvider {
    public static let balanceURL = URL(string: "https://api.deepseek.com/user/balance")!
    public static let platformOrigin = "https://platform.deepseek.com"

    private static let platformRecordName = "deepseek-account-platform/default:"

    /// 按行提取，不做通用 YAML 解析：只认约定位置上的两项，其他段里的同名键不认。
    public static func parseCredentials(yaml: String) -> DeepSeekCredentials {
        var apiKey: String?
        var token: String?
        var issuer: String?
        var section = ""            // 当前顶层段的首行内容，如 "refs:"
        var inPlatformRecord = false

        for rawLine in yaml.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            // 文件开头可能带 BOM，它不属于空白字符，需单独去掉
            let content = rawLine.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}")))
            // 空行与注释行不改变所在的段与记录块
            if content.isEmpty || content.hasPrefix("#") { continue }
            let indent = rawLine.prefix { $0 == " " }.count
            if indent == 0 {
                section = content
                inPlatformRecord = false
                continue
            }
            if section == "refs:" {
                if apiKey == nil, let value = value(of: "DEEPSEEK_API_KEY:", in: content) { apiKey = value }
            } else if section == "records:" {
                if indent <= 2 {
                    inPlatformRecord = indent == 2 && content == platformRecordName
                } else if inPlatformRecord {
                    if token == nil, let value = value(of: "token:", in: content) { token = value }
                    if issuer == nil, let value = value(of: "issuer:", in: content) { issuer = value }
                }
            }
        }

        // 令牌必须由平台本身签发；其他签发方的令牌不拿去请求平台接口
        var normalizedIssuer = issuer ?? ""
        while normalizedIssuer.hasSuffix("/") { normalizedIssuer.removeLast() }
        return DeepSeekCredentials(apiKey: apiKey, platformToken: normalizedIssuer == platformOrigin ? token : nil)
    }

    public static func parseBalance(_ data: Data) -> Result<AccountBalance, AgentIssue> {
        guard let root = jsonObject(data) else { return .failure(.unparseable) }
        let infos = (root["balance_infos"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        // 多币种时取人民币，否则取第一项；不跨币种比较数值
        guard let info = infos.first(where: { $0["currency"] as? String == "CNY" }) ?? infos.first,
              let total = number(info["total_balance"]) else { return .failure(.unparseable) }
        return .success(AccountBalance(currency: info["currency"] as? String ?? "",
                                       total: total,
                                       toppedUp: number(info["topped_up_balance"]),
                                       granted: number(info["granted_balance"]),
                                       isAvailable: root["is_available"] as? Bool ?? (total > 0)))
    }

    public static func parsePlatformSummary(_ data: Data) -> Result<DeepSeekPlatformSummary, AgentIssue> {
        let bizData: [String: Any]
        switch platformBizData(data) {
        case .success(let value): bizData = value
        case .failure(let issue): return .failure(issue)
        }
        func entries(_ key: String) -> [[String: Any]] { (bizData[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] } }
        let normalWallets = entries("normal_wallets"), bonusWallets = entries("bonus_wallets"), totalCosts = entries("total_costs")
        guard let firstWallet = normalWallets.first ?? bonusWallets.first else { return .failure(.unparseable) }

        let hasCNY = (normalWallets + bonusWallets + totalCosts).contains { $0["currency"] as? String == "CNY" }
        let currency = hasCNY ? "CNY" : (firstWallet["currency"] as? String ?? "")
        func amount(in list: [[String: Any]], field: String) -> Double? {
            list.first { $0["currency"] as? String == currency }.flatMap { number($0[field]) }
        }
        return .success(DeepSeekPlatformSummary(currency: currency,
                                                normalBalance: amount(in: normalWallets, field: "balance") ?? 0,
                                                bonusBalance: amount(in: bonusWallets, field: "balance") ?? 0,
                                                totalCost: amount(in: totalCosts, field: "amount")))
    }

    public static func parsePlatformAmount(_ data: Data) -> Result<TokenUsage, AgentIssue> {
        let bizData: [String: Any]
        switch platformBizData(data) {
        case .success(let value): bizData = value
        case .failure(let issue): return .failure(issue)
        }
        guard let series = bizData["series"] as? [Any] else { return .failure(.unparseable) }
        var usage = TokenUsage(cacheHitTokens: 0, cacheMissTokens: 0, outputTokens: 0, requests: 0)
        // 只累加四个计数；series 里的 API key 名称与追踪 ID 不读取
        for item in series {
            for bucket in (item as? [String: Any])?["buckets"] as? [Any] ?? [] {
                guard let counts = (bucket as? [String: Any])?["usage"] as? [String: Any] else { continue }
                usage.cacheHitTokens = saturatingSum(usage.cacheHitTokens, counts["PROMPT_CACHE_HIT_TOKEN"])
                usage.cacheMissTokens = saturatingSum(usage.cacheMissTokens, counts["PROMPT_CACHE_MISS_TOKEN"])
                usage.outputTokens = saturatingSum(usage.outputTokens, counts["RESPONSE_TOKEN"])
                usage.requests = saturatingSum(usage.requests, counts["REQUEST"])
            }
        }
        return .success(usage)
    }

    /// 近 30 个本地日历日（含今天）：按日历加减天数，夏令时切换日不按 86400 秒折算。
    public static func usageRange(now: Date, timeZone: TimeZone) -> (start: Int, end: Int, tz: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today.addingTimeInterval(-29 * 86400)
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86400)
        return (Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970), timeZone.secondsFromGMT(for: now))
    }

    public static func fetch(credentials: DeepSeekCredentials, transport: HTTPTransport, context: FetchContext, timeZone: TimeZone) async -> FetchOutcome {
        let balanceRequest = credentials.apiKey.map { apiKey -> URLRequest in
            var request = baseRequest(balanceURL)
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            return request
        }
        func platformRequest(_ pathAndQuery: String) -> URLRequest? {
            guard let token = credentials.platformToken, let url = URL(string: platformOrigin + pathAndQuery) else { return nil }
            var request = baseRequest(url)
            request.setValue(token, forHTTPHeaderField: "x-dsh-auth-token")
            // 沿用实测成功时的请求头；是否必需未单独验证
            request.setValue("web", forHTTPHeaderField: "x-client-platform")
            return request
        }
        let range = usageRange(now: context.now, timeZone: timeZone)
        let summaryRequest = platformRequest("/api/v0/users/get_user_summary")
        let amountRequest = platformRequest("/api/v0/usage/by_api_key/amount?start=\(range.start)&end=\(range.end)&tz=\(range.tz)")

        async let balanceTask = send(balanceRequest, transport: transport, parse: parseBalance)
        async let summaryTask = send(summaryRequest, transport: transport, parse: parsePlatformSummary)
        async let amountTask = send(amountRequest, transport: transport, parse: parsePlatformAmount)
        let (balanceResult, summaryResult, amountResult) = await (balanceTask, summaryTask, amountTask)

        let balanceFailure = failure(balanceResult), summaryFailure = failure(summaryResult), amountFailure = failure(amountResult)
        let failures = [balanceFailure, summaryFailure, amountFailure].compactMap { $0 }

        // DeepSeek 只有一个退避状态：任一子请求限流即整家退避，两个主机分别限流时按等待更长的一方
        var rateLimit: AgentIssue?
        let retryAfters = failures.compactMap { issue -> Int?? in
            if case .rateLimited(let retryAfter) = issue { return .some(retryAfter) }
            return nil
        }
        if !retryAfters.isEmpty { rateLimit = .rateLimited(retryAfter: retryAfters.compactMap { $0 }.max()) }

        let directBalance = success(balanceResult)
        let summary = success(summaryResult)
        // 余额的两个来源都没拿到：不产出读数，上次读数与其数据时间原样保留，不把旧余额标成新数据
        guard let balance = directBalance ?? summary.map({ summary in
            AccountBalance(currency: summary.currency, total: summary.balance, toppedUp: summary.normalBalance,
                           granted: summary.bonusBalance, isAvailable: summary.balance > 0)
        }) else {
            return FetchOutcome(reading: nil, issue: rateLimit ?? failures.first ?? .notLoggedIn)
        }

        let platform: DeepSeekPlatformStats
        if credentials.platformToken == nil {
            platform = DeepSeekPlatformStats(currency: nil, totalCost: nil, last30Days: nil, issue: .notLoggedIn)
        } else {
            let previous = context.previous?.platform
            // 平台部分的非限流失败只在平台行提示，不影响余额；失败的部分沿用上次的值
            let platformIssue = [summaryFailure, amountFailure].compactMap { $0 }.first { issue in
                if case .rateLimited = issue { return false }
                return true
            }
            platform = DeepSeekPlatformStats(currency: summary.map(\.currency) ?? previous?.currency,
                                             totalCost: summary.map(\.totalCost) ?? previous?.totalCost,
                                             last30Days: success(amountResult) ?? previous?.last30Days,
                                             issue: platformIssue)
        }
        // 走到这里而余额接口为 401/403，说明余额来自平台概要：API key 已失效，要让用户看到。
        // 限流优先；余额接口的其他失败（断网、5xx 等）不提示，下个周期自然恢复
        let apiKeyIssue: AgentIssue? = balanceFailure == .unauthorized ? .apiKeyRejected : nil
        return FetchOutcome(reading: AgentReading(windows: [], balance: balance, platform: platform,
                                                  source: .deepseekAPI, dataTime: context.now),
                            issue: rateLimit ?? apiKeyIssue)
    }

    public static func makeFetcher(_ environment: ProviderEnvironment) -> AgentFetcher {
        makeFetcher(homeDirectory: environment.homeDirectory, transport: environment.transport, timeZone: environment.timeZone)
    }

    static func makeFetcher(homeDirectory: URL, transport: @escaping HTTPTransport, timeZone: TimeZone) -> AgentFetcher {
        let credentialsURL = homeDirectory.appendingPathComponent(".dsh/.credentials.yaml")
        return { context in
            await Providers.fetchWithCredentialRetry(
                context: context,
                loadCredential: { loadCredentials(from: credentialsURL) },
                fetch: { await fetch(credentials: $0, transport: transport, context: context, timeZone: timeZone) })
        }
    }

    /// 每个周期重新读文件：Harness 轮换令牌后下一个周期即可用上。
    static func loadCredentials(from url: URL) -> Result<DeepSeekCredentials, AgentIssue> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let nsError = error as NSError
            let missing = nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError
            return .failure(missing ? .notLoggedIn : .credentialUnreadable)
        }
        guard let yaml = String(data: data, encoding: .utf8) else { return .failure(.credentialUnreadable) }
        let credentials = parseCredentials(yaml: yaml)
        guard credentials.apiKey != nil || credentials.platformToken != nil else { return .failure(.notLoggedIn) }
        return .success(credentials)
    }

    // MARK: 内部

    /// `content` 以 `key` 开头时返回其后的值：去首尾空白与成对的引号；空值返回 nil。
    private static func value(of key: String, in content: String) -> String? {
        guard content.hasPrefix(key) else { return nil }
        var value = content.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
            value = String(value.dropFirst().dropLast())
        }
        return value.isEmpty ? nil : value
    }

    private static func baseRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// 发一个子请求并解析；`request` 为 nil（缺对应凭证）时不发，返回 nil。
    private static func send<Value>(_ request: URLRequest?, transport: HTTPTransport,
                                    parse: (Data) -> Result<Value, AgentIssue>) async -> Result<Value, AgentIssue>? {
        guard let request else { return nil }
        let response: HTTPResponse
        do {
            response = try await transport(request)
        } catch {
            return .failure(HTTP.issue(for: error))
        }
        if let issue = HTTP.classify(response) { return .failure(issue) }
        return parse(response.body)
    }

    private static func success<Value>(_ result: Result<Value, AgentIssue>?) -> Value? {
        if case .success(let value)? = result { return value }
        return nil
    }

    private static func failure<Value>(_ result: Result<Value, AgentIssue>?) -> AgentIssue? {
        if case .failure(let issue)? = result { return issue }
        return nil
    }

    /// 平台接口的外层封装：业务错误码先于数据判断；令牌缺失或无效（40002/40003）归为未通过验证。
    private static func platformBizData(_ data: Data) -> Result<[String: Any], AgentIssue> {
        guard let root = jsonObject(data) else { return .failure(.unparseable) }
        if let code = number(root["code"]).flatMap({ Int(exactly: $0) }), code != 0 {
            return .failure(code == 40002 || code == 40003 ? .unauthorized : .serviceError(code: code))
        }
        guard let bizData = (root["data"] as? [String: Any])?["biz_data"] as? [String: Any] else { return .failure(.unparseable) }
        return .success(bizData)
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// 数值字段可为 JSON 数字或数字字符串；布尔值与非有限值视为无效。
    private static func number(_ value: Any?) -> Double? {
        if let text = value as? String {
            return Double(text.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
        }
        return jsonNumber(value)
    }

    /// 计数累加：非数字按 0；单个值或累加结果超出 Int 范围时停在上下限，不溢出。
    private static func saturatingSum(_ total: Int, _ value: Any?) -> Int {
        guard let rounded = number(value)?.rounded() else { return total }
        // Double 无法精确表示 Int.max，先按范围钳制再转换
        let count = Int(exactly: rounded) ?? (rounded > 0 ? Int.max : Int.min)
        let (sum, overflow) = total.addingReportingOverflow(count)
        return overflow ? (count > 0 ? .max : .min) : sum
    }
}
