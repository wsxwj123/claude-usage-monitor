// DeepSeek 数据源白盒单测（INTERFACE 3.7）：凭证文件按行提取的边界、机密不外泄、响应解析边界、
// 30 天范围的夏令时、三请求合并、取数流程。
// 只用夹具、临时目录与注入的假 transport；不读真实 ~/.dsh，不发网络请求。
import Testing
import Foundation
@testable import UsageCore

private let referenceNow = Date(timeIntervalSince1970: 1_797_049_500)   // 2026-12-12T04:25:00Z
private let shanghaiZone = TimeZone(identifier: "Asia/Shanghai")!
private let apiKey = "sk-SENTINEL-DEEPSEEK-KEY"
private let platformToken = "SENTINEL-PLATFORM-TOKEN-0000000000000000000000000000000000000000"

private func fixtureData(_ rel: String) -> Data { try! Data(contentsOf: unitFixtureURL(rel)) }
private func fixtureText(_ rel: String) -> String { String(decoding: fixtureData(rel), as: UTF8.self) }
private func credentials(_ yaml: String) -> DeepSeekCredentials { DeepSeekProvider.parseCredentials(yaml: yaml) }
private func creds(_ key: String?, _ token: String?) -> DeepSeekCredentials { DeepSeekCredentials(apiKey: key, platformToken: token) }
private func usage(_ hit: Int, _ miss: Int, _ output: Int, _ requests: Int) -> TokenUsage {
    TokenUsage(cacheHitTokens: hit, cacheMissTokens: miss, outputTokens: output, requests: requests)
}

/// 一次取数中各子请求的应答（按路径）；默认返回成功夹具。
private enum Reply: Sendable { case ok, status(Int, retryAfter: String? = nil), body(String), error(URLError.Code) }

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    func record(_ request: URLRequest) { lock.withLock { sent.append(request) } }
    var requests: [URLRequest] { lock.withLock { sent } }
    var paths: Set<String> { Set(requests.map { $0.url!.path }) }
}

private func makeTransport(_ log: RequestLog, balance: Reply = .ok, summary: Reply = .ok, amount: Reply = .ok) -> HTTPTransport {
    { request in
        log.record(request)
        let (reply, fixture): (Reply, String)
        switch request.url!.path {
        case "/user/balance": (reply, fixture) = (balance, "deepseek/balance_ok.json")
        case "/api/v0/users/get_user_summary": (reply, fixture) = (summary, "deepseek/summary_ok.json")
        case "/api/v0/usage/by_api_key/amount": (reply, fixture) = (amount, "deepseek/amount_ok.json")
        default: throw URLError(.unsupportedURL)
        }
        switch reply {
        case .ok: return HTTPResponse(status: 200, headers: [:], body: fixtureData(fixture))
        case let .status(code, retryAfter):
            return HTTPResponse(status: code, headers: retryAfter.map { ["retry-after": $0] } ?? [:], body: Data("SENTINEL-ERROR-BODY".utf8))
        case let .body(text): return HTTPResponse(status: 200, headers: [:], body: Data(text.utf8))
        case let .error(code): throw URLError(code)
        }
    }
}

private func fetch(_ credentials: DeepSeekCredentials, balance: Reply = .ok, summary: Reply = .ok, amount: Reply = .ok,
                   previous: AgentReading? = nil, log: RequestLog = RequestLog()) async -> FetchOutcome {
    await DeepSeekProvider.fetch(credentials: credentials, transport: makeTransport(log, balance: balance, summary: summary, amount: amount),
                                 context: FetchContext(now: referenceNow, previous: previous, backoffUntil: nil), timeZone: shanghaiZone)
}

/// 值的全部可达文本：String(describing:)、dump 与（可编码时的）JSON。
private func allText<T>(_ value: T) -> String {
    var text = String(describing: value) + "\n" + String(reflecting: value) + "\n"
    dump(value, to: &text)
    if let encodable = value as? Encodable, let data = try? JSONEncoder().encode(encodable) {
        text += String(decoding: data, as: UTF8.self)
    }
    return text
}

// MARK: 凭证文件

@Test func credentialFixturesYieldOnlyTheTwoExpectedValues() {
    let expected = creds(apiKey, platformToken)
    #expect(credentials(fixtureText("deepseek/credentials.yaml")) == expected)
    #expect(credentials(fixtureText("deepseek/credentials_quoted.yaml")) == expected)
    #expect(credentials(fixtureText("deepseek/credentials_wrong_issuer.yaml")) == creds(apiKey, nil))
    #expect(credentials(fixtureText("deepseek/credentials_key_elsewhere.yaml")) == creds(nil, platformToken))
    // Windows 换行与文件头 BOM 不影响结果
    let crlf = "\u{FEFF}" + fixtureText("deepseek/credentials.yaml").replacingOccurrences(of: "\n", with: "\r\n")
    #expect(credentials(crlf) == expected)
    #expect(credentials("") == creds(nil, nil))
    #expect(credentials("\n\n   \n") == creds(nil, nil))
}

@Test func credentialsOfOtherServicesNeverReachAnyOutput() async throws {
    let yaml = fixtureText("deepseek/credentials.yaml")
    // 夹具中除本家两项外的全部机密值：其他 6 个服务的 key、浏览器会话密钥、设备 ID
    let foreignSecrets = ["SENTINEL-OTHER-1", "SENTINEL-OTHER-2", "SENTINEL-OTHER-3", "SENTINEL-OTHER-4",
                          "SENTINEL-OTHER-5", "SENTINEL-OTHER-6", "SENTINEL-BROWSER-SECRET", "SENTINEL-DEVICE"]
    for secret in foreignSecrets { #expect(yaml.contains(secret), "夹具应含 \(secret)") }

    let parsed = credentials(yaml)
    #expect("\(parsed)" == "DeepSeekCredentials(<redacted>)")
    #expect(!String(describing: [parsed]).contains("SENTINEL") && !String(describing: Optional(parsed)).contains("SENTINEL"))
    // 凭证结构里只有本家的两项
    var parsedDump = ""
    dump(parsed, to: &parsedDump)
    for secret in foreignSecrets + ["OTHER", "BROWSER", "DEVICE"] { #expect(!parsedDump.contains(secret)) }
    #expect(parsedDump.replacingOccurrences(of: apiKey, with: "").replacingOccurrences(of: platformToken, with: "").contains("SENTINEL") == false)

    // 经 makeFetcher 完整取数：成功、平台失败、全部失败三种结果的任何文本与编码结果都不含 SENTINEL
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore 单测 \(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".dsh"), withIntermediateDirectories: true)
    try Data(yaml.utf8).write(to: home.appendingPathComponent(".dsh/.credentials.yaml"))

    let replies: [(Reply, Reply, Reply)] = [
        (.ok, .ok, .ok),
        (.ok, .status(401), .body(#"{"code":50001,"msg":"SENTINEL-MSG","data":null}"#)),
        (.status(500), .status(429, retryAfter: "60"), .error(.timedOut)),
        (.body("SENTINEL not json"), .body(#"{"code":40003,"msg":"SENTINEL-MSG"}"#), .ok),
    ]
    for (balance, summary, amount) in replies {
        let log = RequestLog()
        let fetcher = DeepSeekProvider.makeFetcher(homeDirectory: home, transport: makeTransport(log, balance: balance, summary: summary, amount: amount),
                                                   timeZone: shanghaiZone)
        let outcome = await fetcher(FetchContext(now: referenceNow, previous: nil, backoffUntil: nil))
        #expect(!allText(outcome).contains("SENTINEL"))
        if let issue = outcome.issue {
            #expect(!issue.message(agent: .deepseek, now: referenceNow).contains("SENTINEL"))
            #expect(!allText(issue).contains("SENTINEL"))
        }
        if let reading = outcome.reading {
            #expect(!allText(reading).contains("SENTINEL"))
            var state = AgentState()
            state.reading = reading
            state.issue = outcome.issue
            #expect(!String(decoding: try JSONEncoder().encode(state), as: UTF8.self).contains("SENTINEL"))
        }

        // 发出的请求：其他服务的机密不出现在 URL 与任何请求头；两项凭证各自只发往对应主机
        #expect(log.requests.count == 3)
        for request in log.requests {
            let wire = request.url!.absoluteString + "\n" + (request.allHTTPHeaderFields ?? [:]).map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            for secret in foreignSecrets { #expect(!wire.contains(secret)) }
            #expect(request.httpBody == nil)
            if request.url!.host == "api.deepseek.com" {
                #expect(wire.contains(apiKey) && !wire.contains(platformToken))
            } else {
                #expect(request.url!.host == "platform.deepseek.com")
                #expect(wire.contains(platformToken) && !wire.contains(apiKey))
            }
        }
    }
}

@Test func apiKeyIsReadOnlyFromTopLevelRefsSection() {
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY: k1\n").apiKey == "k1")
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY:k1\n").apiKey == "k1")
    #expect(credentials("refs:\n\n  # 注释\n  OTHER: x\n    DEEPSEEK_API_KEY:   k1  \n").apiKey == "k1", "空行与注释不结束段")
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY: \"k 1\"\n").apiKey == "k 1")
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY: 'k1'\n").apiKey == "k1")
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY: \"k1'\n").apiKey == "\"k1'", "引号不成对时原样保留")
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY: \"\n").apiKey == "\"", "单个引号字符")
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY: k1\n  DEEPSEEK_API_KEY: k2\n").apiKey == "k1", "重复时取第一个")

    #expect(credentials("refs:\n  DEEPSEEK_API_KEY:\n").apiKey == nil)
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY: \"\"\n").apiKey == nil)
    #expect(credentials("refs:\n  DEEPSEEK_API_KEY_OLD: k1\n  MY_DEEPSEEK_API_KEY: k2\n").apiKey == nil, "键名必须完全一致")
    #expect(credentials("DEEPSEEK_API_KEY: k1\n").apiKey == nil, "顶层键不认")
    #expect(credentials("refs:\nother:\n  DEEPSEEK_API_KEY: k1\n").apiKey == nil, "refs 段已结束")
    #expect(credentials("other:\n  refs:\n    DEEPSEEK_API_KEY: k1\n").apiKey == nil, "缩进的 refs 不是顶层段")
    #expect(credentials("refs: {}\n  DEEPSEEK_API_KEY: k1\n").apiKey == nil, "段首行必须恰为 refs:")
    #expect(credentials("records:\n  refs:\n    DEEPSEEK_API_KEY: k1\n").apiKey == nil)
}

@Test func platformTokenRequiresDefaultRecordAndOfficialIssuer() {
    func token(_ records: String) -> String? { credentials("records:\n" + records).platformToken }
    let official = "      issuer: https://platform.deepseek.com\n"
    #expect(token("  deepseek-account-platform/default:\n    payload:\n      token: t1\n" + official) == "t1")
    #expect(token("  deepseek-account-platform/default:\n" + official + "    token: t1\n") == "t1", "issuer 在前、缩进不同")
    #expect(token("  deepseek-account-platform/default:\n      token: t1\n      issuer: \"https://platform.deepseek.com//\"\n") == "t1")

    // issuer 缺失、为其他主机、带路径、仅前缀相同、协议不同
    #expect(token("  deepseek-account-platform/default:\n      token: t1\n") == nil)
    for issuer in ["https://evil.example.com", "https://platform.deepseek.com/x", "https://platform.deepseek.com.evil.example",
                   "http://platform.deepseek.com", "platform.deepseek.com", ""] {
        #expect(token("  deepseek-account-platform/default:\n      token: t1\n      issuer: \(issuer)\n") == nil, "issuer \(issuer)")
    }
    // 其他记录里的 token 与 issuer 不参与：令牌与签发方都必须在 default 记录块内
    #expect(token("  other/default:\n      token: t0\n" + official + "  deepseek-account-platform/default:\n      token: t1\n") == nil)
    #expect(token("  deepseek-account-platform/default:\n" + official + "  other/record:\n      token: t0\n") == nil)
    #expect(token("  deepseek-account-platform/device:\n      token: t0\n" + official) == nil)
    #expect(token("  deepseek-account-platform/default-2:\n      token: t0\n" + official) == nil)
    // 记录名的缩进必须为 2；顶层段必须是 records:
    #expect(token("    deepseek-account-platform/default:\n      token: t0\n" + official) == nil)
    #expect(credentials("refs:\n  deepseek-account-platform/default:\n      token: t0\n" + official).platformToken == nil)
    #expect(credentials("records:\n  deepseek-account-platform/default:\nother:\n      token: t0\n" + official).platformToken == nil)
    // 空 token
    #expect(token("  deepseek-account-platform/default:\n      token: ''\n" + official) == nil)
}

// MARK: 响应解析

@Test func balanceParsingEdgeCases() {
    func balance(_ json: String) -> Result<AccountBalance, AgentIssue> { DeepSeekProvider.parseBalance(Data(json.utf8)) }
    // 布尔值不是数值；余额缺失或非数字时整个响应无法识别
    #expect(balance(#"{"balance_infos":[{"currency":"CNY","total_balance":true}]}"#) == .failure(.unparseable))
    #expect(balance(#"{"balance_infos":[{"currency":"CNY"}]}"#) == .failure(.unparseable))
    #expect(balance(#"{"balance_infos":[{"currency":"CNY","total_balance":"abc"}]}"#) == .failure(.unparseable))
    #expect(balance(#"{"balance_infos":[{"currency":"CNY","total_balance":"nan"}]}"#) == .failure(.unparseable))
    #expect(balance(#"{"balance_infos":{"currency":"CNY"}}"#) == .failure(.unparseable))
    #expect(balance(#"{"balance_infos":["x",3]}"#) == .failure(.unparseable))
    for notObject in ["[]", "null", "", "3"] { #expect(balance(notObject) == .failure(.unparseable)) }
    // 非对象的项被忽略；不跨币种比较：CNY 余额更小也取 CNY
    #expect(balance(#"{"balance_infos":["x",{"currency":"USD","total_balance":"99"},{"currency":"CNY","total_balance":" 1.5 ","granted_balance":0.5}]}"#)
            == .success(AccountBalance(currency: "CNY", total: 1.5, toppedUp: nil, granted: 0.5, isAvailable: true)))
    #expect(balance(#"{"is_available":false,"balance_infos":[{"total_balance":7}]}"#)
            == .success(AccountBalance(currency: "", total: 7, toppedUp: nil, granted: nil, isAvailable: false)))
}

@Test func platformEnvelopeAndSummaryEdgeCases() {
    func summary(_ json: String) -> Result<DeepSeekPlatformSummary, AgentIssue> { DeepSeekProvider.parsePlatformSummary(Data(json.utf8)) }
    func amount(_ json: String) -> Result<TokenUsage, AgentIssue> { DeepSeekProvider.parsePlatformAmount(Data(json.utf8)) }
    let wallets = #""data":{"biz_data":{"normal_wallets":[{"currency":"CNY","balance":"2"}]}}"#

    // 错误码先于数据判断，即使数据齐全
    #expect(summary("{\"code\":40002,\(wallets)}") == .failure(.unauthorized))
    #expect(summary("{\"code\":40003,\(wallets)}") == .failure(.unauthorized))
    #expect(summary("{\"code\":-1,\(wallets)}") == .failure(.serviceError(code: -1)))
    #expect(amount(#"{"code":50001,"data":{"biz_data":{"series":[]}}}"#) == .failure(.serviceError(code: 50001)))
    // code 缺失或不是数字时按数据判断
    let plain = DeepSeekPlatformSummary(currency: "CNY", normalBalance: 2, bonusBalance: 0, totalCost: nil)
    #expect(summary("{\(wallets)}") == .success(plain))
    #expect(summary("{\"code\":\"x\",\(wallets)}") == .success(plain))
    for malformed in ["[]", "null", "", #"{"code":0}"#, #"{"code":0,"data":null}"#, #"{"code":0,"data":{"biz_data":[]}}"#] {
        #expect(summary(malformed) == .failure(.unparseable), "\(malformed)")
        #expect(amount(malformed) == .failure(.unparseable), "\(malformed)")
    }
    // 只有累计花费、没有任何钱包
    #expect(summary(#"{"code":0,"data":{"biz_data":{"total_costs":[{"currency":"CNY","amount":"9"}]}}}"#) == .failure(.unparseable))
    // CNY 只出现在累计花费：币种取 CNY，两个钱包余额按 0
    #expect(summary(#"{"code":0,"data":{"biz_data":{"normal_wallets":[{"currency":"USD","balance":5}],"total_costs":[{"currency":"CNY","amount":9}]}}}"#)
            == .success(DeepSeekPlatformSummary(currency: "CNY", normalBalance: 0, bonusBalance: 0, totalCost: 9)))
    // 没有普通钱包时取赠送钱包第一项的币种
    #expect(summary(#"{"code":0,"data":{"biz_data":{"bonus_wallets":[{"currency":"EUR","balance":"1.25"},{"currency":"USD","balance":"3"}]}}}"#)
            == .success(DeepSeekPlatformSummary(currency: "EUR", normalBalance: 0, bonusBalance: 1.25, totalCost: nil)))
}

@Test func amountSumsAcrossSeriesAndIgnoresMalformedParts() {
    func amount(_ series: String) -> Result<TokenUsage, AgentIssue> {
        DeepSeekProvider.parsePlatformAmount(Data(#"{"code":0,"data":{"biz_data":{"series":\#(series)}}}"#.utf8))
    }
    #expect(amount(#"[{"buckets":[{"usage":{"REQUEST":1,"RESPONSE_TOKEN":"2"}}]},"junk",{"buckets":"x"},{"buckets":[3,{"usage":[]},{"usage":{"REQUEST":" 4 ","PROMPT_CACHE_HIT_TOKEN":5.0,"PROMPT_CACHE_MISS_TOKEN":true,"UNKNOWN":9}}]}]"#)
            == .success(usage(5, 0, 2, 5)))
    // 超大数不溢出
    #expect(amount(#"[{"buckets":[{"usage":{"REQUEST":9223372036854775807}},{"usage":{"REQUEST":"9223372036854775000"}},{"usage":{"RESPONSE_TOKEN":1e300}}]}]"#)
            == .success(usage(0, 0, .max, .max)))
    #expect(amount(#"{"a":1}"#) == .failure(.unparseable), "series 不是数组")
    // series 中的 API key 名称与追踪 ID 不进入结果
    let parsed = DeepSeekProvider.parsePlatformAmount(fixtureData("deepseek/amount_ok.json"))
    #expect(parsed == .success(usage(1100, 550, 275, 5)))
    #expect(!allText(parsed).contains("SENTINEL"))
}

@Test func usageRangeFollowsLocalCalendarDaysAcrossDaylightSaving() throws {
    #expect(DeepSeekProvider.usageRange(now: referenceNow, timeZone: shanghaiZone) == (1_794_499_200, 1_797_091_200, 28_800))
    let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
    #expect(DeepSeekProvider.usageRange(now: referenceNow, timeZone: losAngeles) == (1_794_470_400, 1_797_062_400, -28_800))
    #expect(DeepSeekProvider.usageRange(now: referenceNow, timeZone: TimeZone(secondsFromGMT: 0)!) == (1_794_528_000, 1_797_120_000, 0))

    // 2026-11-10 12:00 PST：范围跨过 11 月 1 日的夏令时结束，起点仍是当地 10 月 12 日零点（PDT），总长多 1 小时
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = losAngeles
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 12)))
    let range = DeepSeekProvider.usageRange(now: now, timeZone: losAngeles)
    #expect(range.end - range.start == 30 * 86_400 + 3_600)
    #expect(range.tz == -28_800)
    let start = calendar.dateComponents([.month, .day, .hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(range.start)))
    #expect([start.month, start.day, start.hour, start.minute] == [10, 12, 0, 0])
    let end = calendar.dateComponents([.month, .day, .hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(range.end)))
    #expect([end.month, end.day, end.hour, end.minute] == [11, 11, 0, 0])
    // 恰在当地零点：当天算今天
    let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 10)))
    #expect(DeepSeekProvider.usageRange(now: midnight, timeZone: losAngeles).end == range.end)
}

// MARK: 三请求合并

private let balanceFromAPI = AccountBalance(currency: "CNY", total: 23.45, toppedUp: 23.45, granted: 0, isAvailable: true)
private let balanceFromPlatform = AccountBalance(currency: "CNY", total: 23.45494151, toppedUp: 23.45494151, granted: 0, isAvailable: true)
private let fullPlatform = DeepSeekPlatformStats(currency: "CNY", totalCost: 1234.56, last30Days: usage(1100, 550, 275, 5), issue: nil)
private let previousReading = AgentReading(
    windows: [], balance: balanceFromAPI,
    platform: DeepSeekPlatformStats(currency: "CNY", totalCost: 999, last30Days: usage(1, 2, 3, 4), issue: .unauthorized),
    source: .deepseekAPI, dataTime: referenceNow - 600)

private func reading(_ balance: AccountBalance, _ platform: DeepSeekPlatformStats) -> AgentReading {
    AgentReading(windows: [], balance: balance, platform: platform, source: .deepseekAPI, dataTime: referenceNow)
}

@Test func fetchSendsOnlyRequestsCoveredByAvailableCredentials() async throws {
    let both = RequestLog()
    #expect(await fetch(creds(apiKey, platformToken), log: both) == FetchOutcome(reading: reading(balanceFromAPI, fullPlatform), issue: nil))
    #expect(both.requests.count == 3)
    let amountRequest = try #require(both.requests.first { $0.url!.path.hasSuffix("/amount") })
    #expect(amountRequest.url?.absoluteString
            == "https://platform.deepseek.com/api/v0/usage/by_api_key/amount?start=1794499200&end=1797091200&tz=28800")
    for request in both.requests {
        #expect(request.httpMethod == "GET" && request.timeoutInterval == 15 && request.httpBody == nil)
        let sent = Dictionary(uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) })
        if request.url!.host == "api.deepseek.com" {
            #expect(sent == ["authorization": "Bearer \(apiKey)", "accept": "application/json"])
        } else {
            #expect(sent == ["x-dsh-auth-token": platformToken, "x-client-platform": "web", "accept": "application/json"])
        }
    }

    let keyOnly = RequestLog()
    let noPlatform = DeepSeekPlatformStats(currency: nil, totalCost: nil, last30Days: nil, issue: .notLoggedIn)
    // 没有平台令牌时不沿用上次的平台数据
    #expect(await fetch(creds(apiKey, nil), previous: previousReading, log: keyOnly) == FetchOutcome(reading: reading(balanceFromAPI, noPlatform), issue: nil))
    #expect(keyOnly.paths == ["/user/balance"])

    let tokenOnly = RequestLog()
    #expect(await fetch(creds(nil, platformToken), log: tokenOnly) == FetchOutcome(reading: reading(balanceFromPlatform, fullPlatform), issue: nil))
    #expect(tokenOnly.paths == ["/api/v0/users/get_user_summary", "/api/v0/usage/by_api_key/amount"])

    // 两项都没有（调用方本不应调用）：不发请求，按未登录
    let none = RequestLog()
    #expect(await fetch(creds(nil, nil), log: none) == FetchOutcome(reading: nil, issue: .notLoggedIn))
    #expect(none.requests.isEmpty)
}

@Test func rateLimitOnAnySubrequestBacksOffWholeAgentWithLongestWait() async {
    let all = creds(apiKey, platformToken)
    // 余额接口限流、平台正常：仍出读数（余额取平台），整家限流
    #expect(await fetch(all, balance: .status(429, retryAfter: "30"))
            == FetchOutcome(reading: reading(balanceFromPlatform, fullPlatform), issue: .rateLimited(retryAfter: 30)))
    // 只有用量接口限流：平台行不另报问题，用量沿用上次
    var expected = fullPlatform
    expected.last30Days = usage(1, 2, 3, 4)
    #expect(await fetch(all, amount: .status(429), previous: previousReading)
            == FetchOutcome(reading: reading(balanceFromAPI, expected), issue: .rateLimited(retryAfter: nil)))
    // 多个限流取最长等待；没有 Retry-After 的视为最短
    #expect(await fetch(all, balance: .status(429, retryAfter: "30"), summary: .status(429, retryAfter: "120"), amount: .status(429))
            == FetchOutcome(reading: nil, issue: .rateLimited(retryAfter: 120)))
    #expect(await fetch(all, balance: .status(429), summary: .status(429, retryAfter: "0")) == FetchOutcome(reading: nil, issue: .rateLimited(retryAfter: 0)))
    #expect(await fetch(all, balance: .status(429), summary: .status(429)) == FetchOutcome(reading: nil, issue: .rateLimited(retryAfter: nil)))
    // 限流优先于同时出现的其他失败
    #expect(await fetch(all, balance: .status(500), summary: .error(.timedOut), amount: .status(429, retryAfter: "45"))
            == FetchOutcome(reading: nil, issue: .rateLimited(retryAfter: 45)))
    // 限流与平台其他失败并存：整家报限流，平台行报另一项失败
    var withIssue = DeepSeekPlatformStats(currency: nil, totalCost: nil, last30Days: nil, issue: .unauthorized)
    #expect(await fetch(all, summary: .status(401), amount: .status(429, retryAfter: "45"))
            == FetchOutcome(reading: reading(balanceFromAPI, withIssue), issue: .rateLimited(retryAfter: 45)))
    withIssue = DeepSeekPlatformStats(currency: "CNY", totalCost: 1234.56, last30Days: nil, issue: .network(code: -1001))
    #expect(await fetch(all, balance: .status(429, retryAfter: "5"), amount: .error(.timedOut))
            == FetchOutcome(reading: reading(balanceFromPlatform, withIssue), issue: .rateLimited(retryAfter: 5)))
}

@Test func platformFailuresStayOnPlatformRowAndKeepPreviousValues() async {
    let all = creds(apiKey, platformToken)
    // 概要失败：币种与累计花费沿用上次，用量用新值；上次的平台问题不沿用
    #expect(await fetch(all, summary: .status(401), previous: previousReading)
            == FetchOutcome(reading: reading(balanceFromAPI, DeepSeekPlatformStats(currency: "CNY", totalCost: 999, last30Days: usage(1100, 550, 275, 5), issue: .unauthorized)), issue: nil))
    // 概要与用量都失败：平台行报第一个（概要的）失败
    #expect(await fetch(all, summary: .body(#"{"code":50001}"#), amount: .status(503), previous: previousReading)
            == FetchOutcome(reading: reading(balanceFromAPI, DeepSeekPlatformStats(currency: "CNY", totalCost: 999, last30Days: usage(1, 2, 3, 4), issue: .serviceError(code: 50001))), issue: nil))
    // 概要成功但没有累计花费：不回退到上次的花费
    #expect(await fetch(all, summary: .body(#"{"code":0,"data":{"biz_data":{"normal_wallets":[{"currency":"USD","balance":"2"}]}}}"#), previous: previousReading)
            == FetchOutcome(reading: reading(balanceFromAPI, DeepSeekPlatformStats(currency: "USD", totalCost: nil, last30Days: usage(1100, 550, 275, 5), issue: nil)), issue: nil))
    // 没有上次数据时失败的部分为空
    #expect(await fetch(all, amount: .body("oops"))
            == FetchOutcome(reading: reading(balanceFromAPI, DeepSeekPlatformStats(currency: "CNY", totalCost: 1234.56, last30Days: nil, issue: .unparseable)), issue: nil))
}

@Test func noReadingWhenBothBalanceSourcesFail() async {
    let all = creds(apiKey, platformToken)
    // 报 B、S、A 中第一个失败；用量成功也不产出读数
    #expect(await fetch(all, balance: .status(500), summary: .status(401), previous: previousReading) == FetchOutcome(reading: nil, issue: .httpStatus(500)))
    #expect(await fetch(all, balance: .body("{}"), summary: .error(.notConnectedToInternet)) == FetchOutcome(reading: nil, issue: .unparseable))
    #expect(await fetch(creds(nil, platformToken), summary: .status(403)) == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(await fetch(creds(apiKey, nil), balance: .error(.notConnectedToInternet)) == FetchOutcome(reading: nil, issue: .network(code: -1009)))
}

// MARK: 取数流程（临时 home）

private final class DeepSeekHome: @unchecked Sendable {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore 单测 \(UUID().uuidString)", isDirectory: true)
    var credentialsURL: URL { home.appendingPathComponent(".dsh/.credentials.yaml") }
    deinit { try? FileManager.default.removeItem(at: home) }

    func write(_ data: Data) {
        try! FileManager.default.createDirectory(at: credentialsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: credentialsURL)
    }
    func run(_ transport: @escaping HTTPTransport, backoffUntil: Date? = nil) async -> FetchOutcome {
        let fetcher = DeepSeekProvider.makeFetcher(homeDirectory: home, transport: transport, timeZone: shanghaiZone)
        return await fetcher(FetchContext(now: referenceNow, previous: nil, backoffUntil: backoffUntil))
    }
}

@Test func fetcherMapsCredentialFileStatesBeforeBackoffWithoutRequests() async throws {
    let log = RequestLog()
    let home = DeepSeekHome()
    #expect(await home.run(makeTransport(log)) == FetchOutcome(reading: nil, issue: .notLoggedIn), "文件与 .dsh 目录都不存在")
    home.write(Data([0xFF, 0xFE, 0x00, 0xC3, 0x28]))
    #expect(await home.run(makeTransport(log), backoffUntil: referenceNow + 300) == FetchOutcome(reading: nil, issue: .credentialUnreadable))
    home.write(Data("version: 1\nrefs:\n  OTHER_API_KEY: SENTINEL-OTHER\n".utf8))
    #expect(await home.run(makeTransport(log), backoffUntil: referenceNow + 300) == FetchOutcome(reading: nil, issue: .notLoggedIn))
    home.write(Data())
    #expect(await home.run(makeTransport(log)) == FetchOutcome(reading: nil, issue: .notLoggedIn), "空文件")
    home.write(fixtureData("deepseek/credentials.yaml"))
    #expect(await home.run(makeTransport(log), backoffUntil: referenceNow + 300) == FetchOutcome(reading: nil, issue: .backoff(until: referenceNow + 300)))
    #expect(log.requests.isEmpty)

    // 路径是目录：存在但读不出
    let directory = DeepSeekHome()
    try FileManager.default.createDirectory(at: directory.credentialsURL, withIntermediateDirectories: true)
    #expect(await directory.run(makeTransport(log)) == FetchOutcome(reading: nil, issue: .credentialUnreadable))
    #expect(log.requests.isEmpty)

    #expect(await home.run(makeTransport(log)) == FetchOutcome(reading: reading(balanceFromAPI, fullPlatform), issue: nil))
    #expect(log.requests.count == 3)
}

@Test func fetcherRetriesOnceWhenWholeAgentUnauthorizedAndCredentialsChanged() async {
    @Sendable func yaml(key: String) -> Data { Data("refs:\n  DEEPSEEK_API_KEY: \(key)\n".utf8) }
    // 整家 401 且 Harness 已换 key：重读后重试一次
    let rotated = DeepSeekHome()
    rotated.write(yaml(key: "key-1"))
    let rotatedLog = RequestLog()
    let rotatedOutcome = await rotated.run { [unowned rotated] request in
        rotatedLog.record(request)
        if request.value(forHTTPHeaderField: "Authorization") == "Bearer key-1" {
            rotated.write(yaml(key: "key-2"))
            return HTTPResponse(status: 401, headers: [:], body: Data())
        }
        return HTTPResponse(status: 200, headers: [:], body: fixtureData("deepseek/balance_ok.json"))
    }
    #expect(rotatedOutcome.issue == nil)
    #expect(rotatedOutcome.reading?.balance == balanceFromAPI)
    #expect(rotatedLog.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer key-1", "Bearer key-2"])

    // 文件未变：不重试
    let unchanged = DeepSeekHome()
    unchanged.write(yaml(key: "key-1"))
    let unchangedLog = RequestLog()
    #expect(await unchanged.run(makeTransport(unchangedLog, balance: .status(401))) == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(unchangedLog.requests.count == 1)

    // 只有平台部分 401（余额正常）：整家没有问题，不触发重读重试
    let partial = DeepSeekHome()
    partial.write(fixtureData("deepseek/credentials.yaml"))
    let partialLog = RequestLog()
    let partialOutcome = await partial.run { [unowned partial] request in
        partialLog.record(request)
        partial.write(Data(fixtureText("deepseek/credentials.yaml").replacingOccurrences(of: apiKey, with: "key-2").utf8))
        return try await makeTransport(RequestLog(), summary: .status(401))(request)
    }
    #expect(partialOutcome.issue == nil)
    #expect(partialOutcome.reading?.platform?.issue == .unauthorized)
    #expect(partialLog.requests.count == 3)
}

// MARK: API key 失效提示（INTERFACE 3.7 边界表）

@Test func rejectedAPIKeyIsReportedOnlyWhenPlatformSuppliesBalance() async {
    let all = creds(apiKey, platformToken)
    // 余额接口 401/403 而平台概要成功：余额用平台数据，整家提示 API key 失效，平台行不受影响
    for status in [401, 403] {
        #expect(await fetch(all, balance: .status(status))
                == FetchOutcome(reading: reading(balanceFromPlatform, fullPlatform), issue: .apiKeyRejected))
    }
    // 用量的非限流失败仍只进平台行
    #expect(await fetch(all, balance: .status(401), amount: .status(503))
            == FetchOutcome(reading: reading(balanceFromPlatform, DeepSeekPlatformStats(currency: "CNY", totalCost: 1234.56, last30Days: nil, issue: .httpStatus(503))),
                            issue: .apiKeyRejected))
    // 限流优先：本周期不出现 apiKeyRejected
    #expect(await fetch(all, balance: .status(401), amount: .status(429, retryAfter: "45"))
            == FetchOutcome(reading: reading(balanceFromPlatform, DeepSeekPlatformStats(currency: "CNY", totalCost: 1234.56, last30Days: nil, issue: nil)),
                            issue: .rateLimited(retryAfter: 45)))
    // 平台概要也失败：没有读数，仍是整家 unauthorized（或限流）
    #expect(await fetch(all, balance: .status(401), summary: .body(#"{"code":40003}"#)) == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(await fetch(all, balance: .status(403), summary: .status(429, retryAfter: "7")) == FetchOutcome(reading: nil, issue: .rateLimited(retryAfter: 7)))
    #expect(await fetch(creds(apiKey, nil), balance: .status(401)) == FetchOutcome(reading: nil, issue: .unauthorized))
    // 余额接口的其他失败由平台补上时不提示
    for reply in [Reply.status(500), .error(.timedOut), .body("oops")] {
        #expect(await fetch(all, balance: reply) == FetchOutcome(reading: reading(balanceFromPlatform, fullPlatform), issue: nil))
    }
}

@Test func rejectedAPIKeyTriggersCredentialRereadAndSingleRetry() async {
    @Sendable func yaml(key: String) -> Data {
        Data(fixtureText("deepseek/credentials.yaml").replacingOccurrences(of: apiKey, with: key).utf8)
    }
    @Sendable func balanceAuthorizations(_ log: RequestLog) -> [String?] {
        log.requests.filter { $0.url?.host == "api.deepseek.com" }.map { $0.value(forHTTPHeaderField: "Authorization") }
    }
    // 重试后仍被拒绝：原样返回第二次结果，不再重试
    let stillRejected = DeepSeekHome()
    stillRejected.write(yaml(key: "key-1"))
    let stillLog = RequestLog()
    let stillOutcome = await stillRejected.run { [unowned stillRejected] request in
        stillRejected.write(yaml(key: "key-2"))
        return try await makeTransport(stillLog, balance: .status(401))(request)
    }
    #expect(stillOutcome == FetchOutcome(reading: reading(balanceFromPlatform, fullPlatform), issue: .apiKeyRejected))
    #expect(balanceAuthorizations(stillLog) == ["Bearer key-1", "Bearer key-2"])
    #expect(stillLog.requests.count == 6)

    // 重读时文件已不可用（被删）：保留第一次结果及其读数
    let removed = DeepSeekHome()
    removed.write(yaml(key: "key-1"))
    let removedLog = RequestLog()
    let removedOutcome = await removed.run { [unowned removed] request in
        try? FileManager.default.removeItem(at: removed.credentialsURL)
        return try await makeTransport(removedLog, balance: .status(401))(request)
    }
    #expect(removedOutcome == FetchOutcome(reading: reading(balanceFromPlatform, fullPlatform), issue: .apiKeyRejected))
    #expect(removedLog.requests.count == 3)
}
