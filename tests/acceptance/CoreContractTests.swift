// 错误分类与文案、HTTP 层、退避、网络会话、界面文字格式化（INTERFACE 3.1–3.4）。
import Testing
import Foundation
@testable import UsageCore

struct IssueCase: Sendable, CustomTestStringConvertible {
    let issue: AgentIssue, agent: AgentID, message: String, degraded: Bool
    var testDescription: String { "\(agent.rawValue) · \(issue)" }
}
let issueCases: [IssueCase] = [
    .init(issue: .notLoggedIn, agent: .claude, message: "未检测到 Claude 登录，请在 Claude Code 中登录", degraded: false),
    .init(issue: .notLoggedIn, agent: .deepseek, message: "未检测到 DeepSeek 登录，请在 DeepSeek Harness 中登录", degraded: false),
    .init(issue: .notLoggedIn, agent: .antigravity, message: "未检测到 Antigravity 登录", degraded: false),
    .init(issue: .credentialUnreadable, agent: .codex, message: "无法读取 Codex 凭证，显示上次数据", degraded: false),
    .init(issue: .credentialExpired, agent: .codex, message: "Codex 登录已过期，显示上次数据；打开 Codex（App 或运行 codex）一次即可续期", degraded: true),
    .init(issue: .credentialExpired, agent: .claude, message: "Claude 登录已过期，显示上次数据；运行一次 Claude Code 即可自动续期", degraded: true),
    .init(issue: .unauthorized, agent: .deepseek, message: "DeepSeek 凭证未通过验证，显示上次数据；请在 DeepSeek Harness 中重新登录", degraded: true),
    // 2026-12-14 修订：DeepSeek API key 失效而余额改用平台数据（橙色）
    .init(issue: .apiKeyRejected, agent: .deepseek, message: "DeepSeek API key 未通过验证，余额改用平台数据；请在 DeepSeek Harness 中更新 API key", degraded: true),
    .init(issue: .rateLimited(retryAfter: 574), agent: .claude, message: "接口限流中，显示上次数据（已自动延长重试）；打开 Claude Desktop 可避免限流", degraded: true),
    .init(issue: .rateLimited(retryAfter: nil), agent: .codex, message: "接口限流中，显示上次数据（已自动延长重试）", degraded: true),
    .init(issue: .backoff(until: T0 + 90.2), agent: .claude, message: "接口限流中，显示上次数据（91s 后自动重试）；打开 Claude Desktop 可避免限流", degraded: true),
    .init(issue: .backoff(until: T0 + 90.2), agent: .codex, message: "接口限流中，显示上次数据（91s 后自动重试）", degraded: true),
    .init(issue: .backoff(until: T0 + 90), agent: .deepseek, message: "接口限流中，显示上次数据（90s 后自动重试）", degraded: true),
    .init(issue: .backoff(until: T0), agent: .antigravity, message: "接口限流中，显示上次数据（1s 后自动重试）", degraded: true),
    .init(issue: .backoff(until: T0 - 50), agent: .codex, message: "接口限流中，显示上次数据（1s 后自动重试）", degraded: true),
    .init(issue: .notRunning, agent: .antigravity, message: "Antigravity 未运行，显示上次数据；打开 Antigravity 后自动更新", degraded: true),
    .init(issue: .network(code: -1009), agent: .codex, message: "网络错误（未连接网络），显示上次数据", degraded: false),
    .init(issue: .network(code: -1001), agent: .codex, message: "网络错误（请求超时），显示上次数据", degraded: false),
    .init(issue: .network(code: -1003), agent: .codex, message: "网络错误（找不到服务器），显示上次数据", degraded: false),
    .init(issue: .network(code: -1004), agent: .codex, message: "网络错误（无法连接服务器），显示上次数据", degraded: false),
    .init(issue: .network(code: -1005), agent: .codex, message: "网络错误（连接中断），显示上次数据", degraded: false),
    .init(issue: .network(code: -1022), agent: .codex, message: "网络错误（被 ATS 拦截），显示上次数据", degraded: false),
    .init(issue: .network(code: -1200), agent: .codex, message: "网络错误（安全连接失败），显示上次数据", degraded: false),
    .init(issue: .network(code: -1206), agent: .codex, message: "网络错误（安全连接失败），显示上次数据", degraded: false),
    .init(issue: .network(code: -1207), agent: .codex, message: "网络错误（代码 -1207），显示上次数据", degraded: false),
    .init(issue: .network(code: 0), agent: .claude, message: "网络错误（代码 0），显示上次数据", degraded: false),
    .init(issue: .httpStatus(502), agent: .codex, message: "Codex 接口返回 HTTP 502，显示上次数据", degraded: false),
    .init(issue: .serviceError(code: 50001), agent: .deepseek, message: "DeepSeek 接口返回错误码 50001，显示上次数据", degraded: false),
    .init(issue: .unparseable, agent: .antigravity, message: "Antigravity 数据格式无法识别，显示上次数据", degraded: false),
]

@Test(arguments: issueCases)
func 问题提示行_各问题类型的文案与橙红色按约定(_ c: IssueCase) {
    #expect(c.issue.message(agent: c.agent, now: T0) == c.message)
    #expect(c.issue.isDegraded == c.degraded)
}

struct HTTPCase: Sendable, CustomTestStringConvertible {
    let name: String
    var status: Int? = nil
    var retryAfter: String? = nil
    var error: (@Sendable () -> Error)? = nil
    let expected: AgentIssue?
    var testDescription: String { name }
}
let httpCases: [HTTPCase] = [
    .init(name: "200 健康", status: 200, expected: nil),
    .init(name: "204 健康", status: 204, expected: nil),
    .init(name: "299 健康", status: 299, expected: nil),
    .init(name: "199 非 2xx", status: 199, expected: .httpStatus(199)),
    .init(name: "302 重定向不跟随", status: 302, expected: .httpStatus(302)),
    .init(name: "401", status: 401, expected: .unauthorized),
    .init(name: "403", status: 403, expected: .unauthorized),
    .init(name: "404", status: 404, expected: .httpStatus(404)),
    .init(name: "429 带 574", status: 429, retryAfter: "574", expected: .rateLimited(retryAfter: 574)),
    .init(name: "429 带首尾空白", status: 429, retryAfter: " 574 ", expected: .rateLimited(retryAfter: 574)),
    .init(name: "429 值为 0", status: 429, retryAfter: "0", expected: .rateLimited(retryAfter: 0)),
    .init(name: "429 无头", status: 429, expected: .rateLimited(retryAfter: nil)),
    .init(name: "429 负数", status: 429, retryAfter: "-5", expected: .rateLimited(retryAfter: nil)),
    .init(name: "429 小数", status: 429, retryAfter: "1.5", expected: .rateLimited(retryAfter: nil)),
    .init(name: "429 HTTP 日期", status: 429, retryAfter: "Wed, 21 Oct 2026 07:28:00 GMT", expected: .rateLimited(retryAfter: nil)),
    .init(name: "429 非数字", status: 429, retryAfter: "很快", expected: .rateLimited(retryAfter: nil)),
    .init(name: "500", status: 500, expected: .httpStatus(500)),
    .init(name: "503 带 retry-after 也不算限流", status: 503, retryAfter: "60", expected: .httpStatus(503)),
    .init(name: "URLError 断网", error: { URLError(.notConnectedToInternet) }, expected: .network(code: -1009)),
    .init(name: "URLError 超时", error: { URLError(.timedOut) }, expected: .network(code: -1001)),
    .init(name: "NSURLErrorDomain 的 NSError", error: { NSError(domain: NSURLErrorDomain, code: -1004) }, expected: .network(code: -1004)),
    .init(name: "其他域 NSError", error: { NSError(domain: "Other", code: 5) }, expected: .network(code: 0)),
    .init(name: "任务取消", error: { CancellationError() }, expected: .network(code: 0)),
]

@Test(arguments: httpCases)
func HTTP归类_状态码与RetryAfter及传输错误映射为约定问题(_ c: HTTPCase) {
    if let status = c.status {
        let headers = c.retryAfter.map { ["retry-after": $0] } ?? [:]
        #expect(HTTP.classify(HTTPResponse(status: status, headers: headers, body: Data())) == c.expected)
    } else {
        #expect(HTTP.issue(for: c.error!()) == c.expected)
    }
}

@Test(arguments: [
    (0, nil, 0.0), (-1, 600, 0.0), (1, nil, 180.0), (2, nil, 360.0), (3, nil, 720.0), (4, nil, 900.0), (9, nil, 900.0),
    (1, 600, 600.0), (1, 5000, 3600.0), (4, 30, 900.0), (1, -50, 180.0), (1, 0, 180.0),
    (64, nil, 900.0), (Int.max, nil, 900.0), (1, Int.max, 3600.0),
] as [(Int, Int?, Double)])
func 退避时长_按连续限流次数与RetryAfter计算且大数不溢出(_ n: Int, _ retryAfter: Int?, _ expected: Double) {
    #expect(BackoffState.delay(afterConsecutive: n, retryAfter: retryAfter) == expected)
}

/// 测试桩协议：对任何非 redirect.invalid 的请求回 302 → redirect.invalid；若真被跟随，会以 200 应答并留下记录。
final class RedirectStubProtocol: URLProtocol {
    static let seen = Locked<[URL]>([])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.seen.mutate { $0.append(url) }
        if url.host == "redirect.invalid" {
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("followed".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let target = URL(string: "https://redirect.invalid/x")!
        let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": target.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
        client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test(.timeLimit(.minutes(1)))
func 网络会话_不缓存不存Cookie不设代理且拒绝跟随重定向() async {
    let config = HTTP.makeSessionConfiguration()
    #expect(config.urlCache == nil)
    #expect(config.httpCookieStorage == nil)
    #expect(config.httpShouldSetCookies == false)
    #expect(config.httpCookieAcceptPolicy == .never)
    #expect(config.urlCredentialStorage == nil)
    #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
    #expect(config.connectionProxyDictionary == nil)
    #expect(config.httpAdditionalHeaders == nil)

    config.protocolClasses = [RedirectStubProtocol.self]
    let transport = HTTP.makeTransport(configuration: config)
    var request = URLRequest(url: URL(string: "https://api.deepseek.com/user/balance")!)
    request.timeoutInterval = 10
    let result: HTTPResponse? = try? await transport(request)
    #expect(!RedirectStubProtocol.seen.get().contains { $0.host == "redirect.invalid" }, "不得向重定向目标发请求")
    if let result { #expect(!(200...299).contains(result.status)) }
}

struct TextCase: Sendable, CustomTestStringConvertible {
    let name: String
    let actual: @Sendable () -> String?
    let expected: String?
    var testDescription: String { name }
}
func unixText(_ d: Date?) -> String? { d.map { String(Int($0.timeIntervalSince1970)) } }
let textCases: [TextCase] = [
    .init(name: "ISO8601 Z", actual: { unixText(Fmt.parseISO8601("2026-12-12T08:20:00Z")) }, expected: "1797063600"),
    .init(name: "ISO8601 3 位小数", actual: { unixText(Fmt.parseISO8601("2026-12-12T08:20:00.123Z")) }, expected: "1797063600"),
    .init(name: "ISO8601 6 位小数 +00:00", actual: { unixText(Fmt.parseISO8601("2026-12-12T08:20:00.123456+00:00")) }, expected: "1797063600"),
    .init(name: "ISO8601 9 位小数", actual: { unixText(Fmt.parseISO8601("2026-12-12T08:20:00.123456789Z")) }, expected: "1797063600"),
    .init(name: "ISO8601 +08:00", actual: { unixText(Fmt.parseISO8601("2026-12-12T16:20:00+08:00")) }, expected: "1797063600"),
    .init(name: "ISO8601 空串", actual: { unixText(Fmt.parseISO8601("")) }, expected: nil),
    .init(name: "ISO8601 13 月", actual: { unixText(Fmt.parseISO8601("2026-13-01T00:00:00Z")) }, expected: nil),
    .init(name: "ISO8601 乱写", actual: { unixText(Fmt.parseISO8601("not a date")) }, expected: nil),
    .init(name: "重置时间 上海", actual: { Fmt.resetText(at(1797063600), timeZone: shanghai) }, expected: "12月12日 16:20"),
    .init(name: "重置时间 UTC", actual: { Fmt.resetText(at(1797063600), timeZone: utc) }, expected: "12月12日 08:20"),
    .init(name: "重置时间 月日不补零", actual: { Fmt.resetText(at(1804208520), timeZone: shanghai) }, expected: "3月5日 09:02"),
    .init(name: "数据时间 同日", actual: { Fmt.dataTimeText(at(1797063600), now: T0, timeZone: shanghai) }, expected: "16:20"),
    .init(name: "数据时间 跨日", actual: { Fmt.dataTimeText(T0 - 86400, now: T0, timeZone: shanghai) }, expected: "12月11日 12:25"),
    .init(name: "数据时间 上海同日但 UTC 跨日(上海)", actual: { Fmt.dataTimeText(at(1797006600), now: T0, timeZone: shanghai) }, expected: "00:30"),
    .init(name: "数据时间 上海同日但 UTC 跨日(UTC)", actual: { Fmt.dataTimeText(at(1797006600), now: T0, timeZone: utc) }, expected: "12月11日 16:30"),
    .init(name: "金额 CNY 两位", actual: { Fmt.money(currency: "CNY", amount: 23.4549415) }, expected: "¥23.45"),
    .init(name: "金额 CNY 0", actual: { Fmt.money(currency: "CNY", amount: 0) }, expected: "¥0.00"),
    .init(name: "金额 CNY 千位不分组", actual: { Fmt.money(currency: "CNY", amount: 1234.56) }, expected: "¥1234.56"),
    .init(name: "金额 USD", actual: { Fmt.money(currency: "USD", amount: 1.5) }, expected: "$1.50"),
    .init(name: "金额 其他币种", actual: { Fmt.money(currency: "EUR", amount: 12.3) }, expected: "12.30 EUR"),
    .init(name: "时长 5h", actual: { Fmt.durationLabel(seconds: 18000) }, expected: "5h"),
    .init(name: "时长 周", actual: { Fmt.durationLabel(seconds: 604800) }, expected: "周"),
    .init(name: "时长 月", actual: { Fmt.durationLabel(seconds: 2592000) }, expected: "月"),
    .init(name: "时长 日", actual: { Fmt.durationLabel(seconds: 86400) }, expected: "日"),
    .init(name: "时长 2天", actual: { Fmt.durationLabel(seconds: 172800) }, expected: "2天"),
    .init(name: "时长 90m", actual: { Fmt.durationLabel(seconds: 5400) }, expected: "90m"),
    .init(name: "时长 59s", actual: { Fmt.durationLabel(seconds: 59) }, expected: "59s"),
    .init(name: "时长 0", actual: { Fmt.durationLabel(seconds: 0) }, expected: "0s"),
    .init(name: "时长 负数", actual: { Fmt.durationLabel(seconds: -5) }, expected: "0s"),
    .init(name: "token 9999", actual: { Fmt.tokenCount(9999) }, expected: "9999"),
    .init(name: "token 1 万", actual: { Fmt.tokenCount(10000) }, expected: "1.0万"),
    .init(name: "token 123.5 万", actual: { Fmt.tokenCount(1234567) }, expected: "123.5万"),
    .init(name: "token 1 亿", actual: { Fmt.tokenCount(100_000_000) }, expected: "1.0亿"),
    .init(name: "百分比 nil", actual: { Fmt.percentText(nil) }, expected: "--%"),
    .init(name: "百分比 超 100 原样", actual: { Fmt.percentText(150) }, expected: "150%"),
    .init(name: "百分比 负数原样", actual: { Fmt.percentText(-5) }, expected: "-5%"),
    .init(name: "来源名 桌面缓存", actual: { DataSource.claudeDesktopCache.displayName }, expected: "Claude 桌面版缓存"),
    .init(name: "来源名 OAuth", actual: { DataSource.claudeOAuth.displayName }, expected: "OAuth 接口"),
    .init(name: "来源名 Codex", actual: { DataSource.codexAPI.displayName }, expected: "Codex 接口"),
    .init(name: "来源名 DeepSeek", actual: { DataSource.deepseekAPI.displayName }, expected: "DeepSeek 接口"),
    .init(name: "来源名 Antigravity", actual: { DataSource.antigravityLocal.displayName }, expected: "Antigravity 本机服务"),
]

@Test(arguments: textCases)
func 界面文字_时间金额时长用量与来源名按约定格式化(_ c: TextCase) {
    #expect(c.actual() == c.expected)
}
