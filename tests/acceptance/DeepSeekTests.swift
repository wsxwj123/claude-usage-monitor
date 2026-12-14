// DeepSeek：响应解析、三请求合并与限流、凭证作用域、请求格式（INTERFACE 3.7）。
import Testing
import Foundation
@testable import UsageCore

enum DSInput: Sendable { case balance(Data), summary(Data), amount(Data) }
enum DSExpect: Sendable {
    case balance(AccountBalance, insufficient: Bool)
    case summary(currency: String, normal: Double, bonus: Double, totalCost: Double?, balance: Double)
    case usage(TokenUsage)
    case failure(AgentIssue)
}
struct DSParseCase: Sendable, CustomTestStringConvertible {
    let name: String, input: DSInput, expected: DSExpect
    var testDescription: String { name }
}
func tokens(_ hit: Int, _ miss: Int, _ out: Int, _ req: Int) -> TokenUsage {
    TokenUsage(cacheHitTokens: hit, cacheMissTokens: miss, outputTokens: out, requests: req)
}
let dsParseCases: [DSParseCase] = [
    .init(name: "余额 CNY", input: .balance(fixture("deepseek/balance_ok.json")),
          expected: .balance(AccountBalance(currency: "CNY", total: 23.45, toppedUp: 23.45, granted: 0, isAvailable: true), insufficient: false)),
    .init(name: "多币种取 CNY", input: .balance(fixture("deepseek/balance_multi.json")),
          expected: .balance(AccountBalance(currency: "CNY", total: 1, toppedUp: 1, granted: 0, isAvailable: true), insufficient: false)),
    .init(name: "只有 USD", input: .balance(fixture("deepseek/balance_usd_only.json")),
          expected: .balance(AccountBalance(currency: "USD", total: 5.5, toppedUp: 5.5, granted: 0, isAvailable: true), insufficient: false)),
    .init(name: "不可用即余额不足", input: .balance(fixture("deepseek/balance_unavailable.json")),
          expected: .balance(AccountBalance(currency: "CNY", total: 0, toppedUp: 0, granted: 0, isAvailable: false), insufficient: true)),
    .init(name: "缺 is_available 按余额判断_数字字段", input: .balance(json(#"{"balance_infos":[{"currency":"CNY","total_balance":3}]}"#)),
          expected: .balance(AccountBalance(currency: "CNY", total: 3, toppedUp: nil, granted: nil, isAvailable: true), insufficient: false)),
    .init(name: "缺 is_available 且余额为 0", input: .balance(json(#"{"balance_infos":[{"currency":"CNY","total_balance":"0"}]}"#)),
          expected: .balance(AccountBalance(currency: "CNY", total: 0, toppedUp: nil, granted: nil, isAvailable: false), insufficient: true)),
    .init(name: "可用但余额为负_算不足", input: .balance(json(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"-1.5"}]}"#)),
          expected: .balance(AccountBalance(currency: "CNY", total: -1.5, toppedUp: nil, granted: nil, isAvailable: true), insufficient: true)),
    .init(name: "余额列表为空", input: .balance(json(#"{"is_available":true,"balance_infos":[]}"#)), expected: .failure(.unparseable)),
    .init(name: "余额响应非 JSON", input: .balance(json("Service Unavailable")), expected: .failure(.unparseable)),
    .init(name: "平台概要", input: .summary(fixture("deepseek/summary_ok.json")),
          expected: .summary(currency: "CNY", normal: 23.45494151, bonus: 0, totalCost: 1234.56, balance: 23.45494151)),
    .init(name: "平台概要只有 USD", input: .summary(json(#"{"code":0,"data":{"biz_data":{"normal_wallets":[{"currency":"USD","balance":2}],"bonus_wallets":[{"currency":"USD","balance":"1"}],"total_costs":[]}}}"#)),
          expected: .summary(currency: "USD", normal: 2, bonus: 1, totalCost: nil, balance: 3)),
    .init(name: "平台概要 CNY 只在赠送钱包", input: .summary(json(#"{"code":0,"data":{"biz_data":{"normal_wallets":[{"currency":"USD","balance":"2"}],"bonus_wallets":[{"currency":"CNY","balance":"1"}],"total_costs":[{"currency":"USD","amount":"9"}]}}}"#)),
          expected: .summary(currency: "CNY", normal: 0, bonus: 1, totalCost: nil, balance: 1)),
    .init(name: "平台概要缺令牌 40002", input: .summary(fixture("deepseek/summary_missing_token.json")), expected: .failure(.unauthorized)),
    .init(name: "平台概要令牌无效 40003", input: .summary(fixture("deepseek/summary_invalid_token.json")), expected: .failure(.unauthorized)),
    .init(name: "平台概要业务错误", input: .summary(fixture("deepseek/summary_biz_error.json")), expected: .failure(.serviceError(code: 50001))),
    .init(name: "平台概要缺 biz_data", input: .summary(json(#"{"code":0,"data":{}}"#)), expected: .failure(.unparseable)),
    .init(name: "平台概要没有钱包", input: .summary(json(#"{"code":0,"data":{"biz_data":{"normal_wallets":[],"bonus_wallets":[],"total_costs":[]}}}"#)), expected: .failure(.unparseable)),
    .init(name: "30 天用量求和", input: .amount(fixture("deepseek/amount_ok.json")), expected: .usage(tokens(1100, 550, 275, 5))),
    .init(name: "30 天用量为空序列", input: .amount(json(#"{"code":0,"data":{"biz_data":{"series":[]}}}"#)), expected: .usage(tokens(0, 0, 0, 0))),
    .init(name: "30 天用量非数字按 0", input: .amount(json(#"{"code":0,"data":{"biz_data":{"series":[{"buckets":[{"usage":{"REQUEST":"abc","RESPONSE_TOKEN":7}}]}]}}}"#)), expected: .usage(tokens(0, 0, 7, 0))),
    .init(name: "30 天用量令牌无效", input: .amount(fixture("deepseek/summary_invalid_token.json")), expected: .failure(.unauthorized)),
    .init(name: "30 天用量缺 series", input: .amount(json(#"{"code":0,"data":{"biz_data":{}}}"#)), expected: .failure(.unparseable)),
]

@Test(arguments: dsParseCases)
func DeepSeek响应解析_余额平台概要与30天用量各样本(_ c: DSParseCase) {
    switch (c.input, c.expected) {
    case let (.balance(data), .balance(exp, insufficient)):
        let result = DeepSeekProvider.parseBalance(data)
        #expect(result == .success(exp))
        if case let .success(b) = result { #expect(b.isInsufficient == insufficient) }
    case let (.balance(data), .failure(issue)): #expect(DeepSeekProvider.parseBalance(data) == .failure(issue))
    case let (.summary(data), .summary(currency, normal, bonus, totalCost, balance)):
        let result = DeepSeekProvider.parsePlatformSummary(data)
        #expect(result == .success(DeepSeekPlatformSummary(currency: currency, normalBalance: normal, bonusBalance: bonus, totalCost: totalCost)))
        if case let .success(s) = result { #expect(s.balance == balance) }
    case let (.summary(data), .failure(issue)): #expect(DeepSeekProvider.parsePlatformSummary(data) == .failure(issue))
    case let (.amount(data), .usage(exp)): #expect(DeepSeekProvider.parsePlatformAmount(data) == .success(exp))
    case let (.amount(data), .failure(issue)): #expect(DeepSeekProvider.parsePlatformAmount(data) == .failure(issue))
    default: Issue.record("用例配置错误")
    }
}

let dsKey = "sk-SENTINEL-DEEPSEEK-KEY"
let dsToken = "SENTINEL-PLATFORM-TOKEN-0000000000000000000000000000000000000000"
let dsB = "https://api.deepseek.com/user/balance"
let dsS = "https://platform.deepseek.com/api/v0/users/get_user_summary"
let dsAShanghai = "https://platform.deepseek.com/api/v0/usage/by_api_key/amount?start=1794499200&end=1797091200&tz=28800"
let dsALosAngeles = "https://platform.deepseek.com/api/v0/usage/by_api_key/amount?start=1794470400&end=1797062400&tz=-28800"
let dsBalanceB = AccountBalance(currency: "CNY", total: 23.45, toppedUp: 23.45, granted: 0, isAvailable: true)
let dsBalanceS = AccountBalance(currency: "CNY", total: 23.45494151, toppedUp: 23.45494151, granted: 0, isAvailable: true)
let dsUsage = tokens(1100, 550, 275, 5)
let dsFullPlatform = DeepSeekPlatformStats(currency: "CNY", totalCost: 1234.56, last30Days: dsUsage, issue: nil)
let dsPreviousPlatform = DeepSeekPlatformStats(currency: "CNY", totalCost: 999, last30Days: tokens(1, 2, 3, 4), issue: nil)

enum Resp: Sendable { case ok, status(Int, retryAfter: String?), body(Data), error(URLError.Code) }
struct DSCase: Sendable, CustomTestStringConvertible {
    let name: String
    var credentials: Data? = fixture("deepseek/credentials.yaml")   // nil = 文件不存在
    var balance: Resp = .ok
    var summary: Resp = .ok
    var amount: Resp = .ok
    var previous = false
    var backoff = false
    var timeZone = shanghai
    let balanceOut: AccountBalance?
    var platformOut: DeepSeekPlatformStats? = nil
    let issue: AgentIssue?
    let urls: Set<String>
    var balanceAuths: [String]? = nil   // 余额请求的 Authorization 依次应为；nil = 每个都是 Bearer dsKey
    var requestCount: Int? = nil        // 请求总数；nil = urls.count
    var rotateKeyTo: String? = nil      // 非 nil：余额接口只认这个新 key，旧 key 被拒（401）的同时把凭证文件里的 key 换成它
    var testDescription: String { name }
}
/// credentials.yaml 只把 API key 换成给定值（平台令牌不变）。
func dsCredentials(apiKey: String) -> Data {
    json(fixtureText("deepseek/credentials.yaml").replacingOccurrences(of: dsKey, with: apiKey))
}
let dsPlatformNoUsage = DeepSeekPlatformStats(currency: "CNY", totalCost: 1234.56, last30Days: nil, issue: nil)
let dsCases: [DSCase] = [
    .init(name: "三项都成功", balanceOut: dsBalanceB, platformOut: dsFullPlatform, issue: nil, urls: [dsB, dsS, dsAShanghai]),
    .init(name: "值带引号且 issuer 带尾斜杠", credentials: fixture("deepseek/credentials_quoted.yaml"),
          balanceOut: dsBalanceB, platformOut: dsFullPlatform, issue: nil, urls: [dsB, dsS, dsAShanghai]),
    .init(name: "issuer 不是官方平台_不发平台请求", credentials: fixture("deepseek/credentials_wrong_issuer.yaml"), balanceOut: dsBalanceB,
          platformOut: DeepSeekPlatformStats(currency: nil, totalCost: nil, last30Days: nil, issue: .notLoggedIn), issue: nil, urls: [dsB]),
    .init(name: "API key 只在其他段_不查公开余额而用平台余额", credentials: fixture("deepseek/credentials_key_elsewhere.yaml"),
          balanceOut: dsBalanceS, platformOut: dsFullPlatform, issue: nil, urls: [dsS, dsAShanghai]),
    .init(name: "公开余额限流而平台正常_整家限流仍显示平台余额", balance: .status(429, retryAfter: "30"),
          balanceOut: dsBalanceS, platformOut: dsFullPlatform, issue: .rateLimited(retryAfter: 30), urls: [dsB, dsS, dsAShanghai]),
    .init(name: "两个主机都限流_取更长的等待且不出新读数", balance: .status(429, retryAfter: "30"), summary: .status(429, retryAfter: "120"),
          balanceOut: nil, issue: .rateLimited(retryAfter: 120), urls: [dsB, dsS, dsAShanghai]),
    .init(name: "平台令牌失效_平台行提示并沿用上次累计花费", summary: .status(401, retryAfter: nil), previous: true, balanceOut: dsBalanceB,
          platformOut: DeepSeekPlatformStats(currency: "CNY", totalCost: 999, last30Days: dsUsage, issue: .unauthorized), issue: nil, urls: [dsB, dsS, dsAShanghai]),
    .init(name: "平台用量限流_整家限流且平台行无其他问题", amount: .status(429, retryAfter: nil), previous: true, balanceOut: dsBalanceB,
          platformOut: DeepSeekPlatformStats(currency: "CNY", totalCost: 1234.56, last30Days: tokens(1, 2, 3, 4), issue: nil),
          issue: .rateLimited(retryAfter: nil), urls: [dsB, dsS, dsAShanghai]),
    .init(name: "平台业务错误码_只在平台行提示", summary: .body(fixture("deepseek/summary_biz_error.json")), balanceOut: dsBalanceB,
          platformOut: DeepSeekPlatformStats(currency: nil, totalCost: nil, last30Days: dsUsage, issue: .serviceError(code: 50001)), issue: nil, urls: [dsB, dsS, dsAShanghai]),
    .init(name: "只有 API key 且断网_保留上次数据", credentials: json("refs:\n  DEEPSEEK_API_KEY: \(dsKey)\n"), balance: .error(.notConnectedToInternet),
          balanceOut: nil, issue: .network(code: -1009), urls: [dsB]),
    .init(name: "余额与平台都失败_报第一个失败", balance: .status(500, retryAfter: nil), summary: .status(401, retryAfter: nil),
          balanceOut: nil, issue: .httpStatus(500), urls: [dsB, dsS, dsAShanghai]),
    .init(name: "凭证文件不存在", credentials: nil, balanceOut: nil, issue: .notLoggedIn, urls: []),
    .init(name: "凭证文件不是 UTF-8", credentials: Data([0xFF, 0xFE, 0x00, 0xC3, 0x28]), balanceOut: nil, issue: .credentialUnreadable, urls: []),
    .init(name: "凭证文件没有所需两项", credentials: json("version: 1\nrefs:\n  OTHER_API_KEY: SENTINEL-OTHER\n"), balanceOut: nil, issue: .notLoggedIn, urls: []),
    .init(name: "退避中_不发任何请求", backoff: true, balanceOut: nil, issue: .backoff(until: T0 + 300), urls: []),
    .init(name: "洛杉矶时区_30 天范围按本地日计算", timeZone: losAngeles, balanceOut: dsBalanceB, platformOut: dsFullPlatform, issue: nil,
          urls: [dsB, dsS, dsALosAngeles]),
    // —— 2026-12-14 修订：余额接口 API key 被拒（INTERFACE 3.7 边界表与验收点 ①–④）——
    .init(name: "API key 被拒后用户已换新 key_重读凭证重试一次并用新余额", credentials: dsCredentials(apiKey: "key-1"), balance: .status(401, retryAfter: nil),
          balanceOut: dsBalanceB, platformOut: dsFullPlatform, issue: nil, urls: [dsB, dsS, dsAShanghai],
          balanceAuths: ["Bearer key-1", "Bearer key-2"], requestCount: 6, rotateKeyTo: "key-2"),
    .init(name: "API key 被拒 401 而平台正常_余额改用平台数据并提示更新 key", credentials: dsCredentials(apiKey: "key-1"), balance: .status(401, retryAfter: nil),
          balanceOut: dsBalanceS, platformOut: dsFullPlatform, issue: .apiKeyRejected, urls: [dsB, dsS, dsAShanghai], balanceAuths: ["Bearer key-1"]),
    .init(name: "API key 被拒 403 而平台正常_与 401 相同", credentials: dsCredentials(apiKey: "key-1"), balance: .status(403, retryAfter: nil),
          balanceOut: dsBalanceS, platformOut: dsFullPlatform, issue: .apiKeyRejected, urls: [dsB, dsS, dsAShanghai], balanceAuths: ["Bearer key-1"]),
    .init(name: "API key 被拒且平台用量限流_限流优先且即使 key 已更新也不重试", credentials: dsCredentials(apiKey: "key-1"),
          balance: .status(401, retryAfter: nil), amount: .status(429, retryAfter: "45"),
          balanceOut: dsBalanceS, platformOut: dsPlatformNoUsage, issue: .rateLimited(retryAfter: 45), urls: [dsB, dsS, dsAShanghai],
          balanceAuths: ["Bearer key-1"], rotateKeyTo: "key-2"),
    // 反向用例：这些情形修订前后都不该出现新提示
    .init(name: "公开余额 5xx 而平台正常_用平台余额且无提示", balance: .status(503, retryAfter: nil),
          balanceOut: dsBalanceS, platformOut: dsFullPlatform, issue: nil, urls: [dsB, dsS, dsAShanghai]),
    .init(name: "公开余额断网而平台正常_用平台余额且无提示", balance: .error(.notConnectedToInternet),
          balanceOut: dsBalanceS, platformOut: dsFullPlatform, issue: nil, urls: [dsB, dsS, dsAShanghai]),
    .init(name: "只有 API key 且被拒_仍为凭证未通过并保留上次数据", credentials: json("refs:\n  DEEPSEEK_API_KEY: \(dsKey)\n"), balance: .status(401, retryAfter: nil),
          balanceOut: nil, issue: .unauthorized, urls: [dsB]),
]

@Test(arguments: dsCases)
func DeepSeek取数端到端_三请求合并限流取最严与凭证作用域(_ c: DSCase) async {
    let home = makeTempDir(); defer { removeDir(home) }
    let credentialsURL = home.appendingPathComponent(".dsh/.credentials.yaml")
    if let data = c.credentials { put(data, credentialsURL) }
    let rotateKeyTo = c.rotateKeyTo
    let routes: [String: (Resp, String)] = ["/user/balance": (c.balance, "deepseek/balance_ok.json"),
                                            "/api/v0/users/get_user_summary": (c.summary, "deepseek/summary_ok.json"),
                                            "/api/v0/usage/by_api_key/amount": (c.amount, "deepseek/amount_ok.json")]
    let transport = FakeTransport { request, _ in
        guard let (resp, okFixture) = routes[request.url!.path] else { throw URLError(.unsupportedURL) }
        if let newKey = rotateKeyTo, request.url!.path == "/user/balance" {
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer \(newKey)" { return (200, [:], fixture(okFixture)) }
            put(dsCredentials(apiKey: newKey), credentialsURL)   // 旧 key 被拒时，用户已在 Harness 中换了新 key
            return (401, [:], Data())
        }
        switch resp {
        case .ok: return (200, [:], fixture(okFixture))
        case let .status(code, retryAfter): return (code, retryAfter.map { ["retry-after": $0] } ?? [:], Data())
        case let .body(data): return (200, [:], data)
        case let .error(code): throw URLError(code)
        }
    }
    let previous = c.previous
        ? AgentReading(windows: [], balance: dsBalanceB, platform: dsPreviousPlatform, source: .deepseekAPI, dataTime: T0 - 600) : nil
    let fetch = DeepSeekProvider.makeFetcher(makeEnv(home: home, transport: transport, timeZone: c.timeZone))
    let outcome = await fetch(FetchContext(now: T0, previous: previous, backoffUntil: c.backoff ? T0 + 300 : nil))

    let expectedReading = c.balanceOut.map {
        AgentReading(windows: [], balance: $0, platform: c.platformOut, source: .deepseekAPI, dataTime: T0)
    }
    #expect(outcome == FetchOutcome(reading: expectedReading, issue: c.issue))
    let sent = transport.requests.get()
    #expect(Set(sent.map { $0.url!.absoluteString }) == c.urls)
    #expect(sent.count == (c.requestCount ?? c.urls.count))
    var expectedAuths = c.balanceAuths ?? []
    for request in sent {
        #expect(request.httpMethod == "GET")
        #expect(request.timeoutInterval == 15)
        if request.url!.host == "api.deepseek.com" {
            let auth = c.balanceAuths == nil ? "Bearer \(dsKey)" : (expectedAuths.isEmpty ? "（多出的余额请求）" : expectedAuths.removeFirst())
            #expect(headers(request) == ["authorization": auth, "accept": "application/json"])
        } else {
            #expect(headers(request) == ["x-dsh-auth-token": dsToken, "x-client-platform": "web", "accept": "application/json"])
        }
    }
    #expect(expectedAuths.isEmpty, "余额请求少于预期：还差 \(expectedAuths)")
}
