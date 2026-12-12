// Claude：用量解析、Desktop 缓存扫描、两级回退、组织缓存、取数端到端（INTERFACE 3.5）。
import Testing
import Foundation
@testable import UsageCore

enum ParseExpect: Sendable { case windows([W]), failure(AgentIssue) }
func checkParse(_ result: Result<[QuotaWindow], AgentIssue>, _ expected: ParseExpect) {
    switch (result, expected) {
    case let (.success(ws), .windows(exp)): #expect(specs(ws) == exp)
    case let (.failure(issue), .failure(exp)): #expect(issue == exp)
    default: Issue.record("解析结果 \(result) 与期望 \(expected) 不符")
    }
}

struct ParseCase: Sendable, CustomTestStringConvertible {
    let name: String, data: Data, expected: ParseExpect
    var testDescription: String { name }
}
let claudeParseCases: [ParseCase] = [
    .init(name: "标准响应三窗口", data: fixture("claude/oauth_usage_ok.json"), expected: .windows(claudeNew)),
    .init(name: "five_hour 为空回退 limits", data: fixture("claude/oauth_usage_limits_only.json"), expected: .windows(claudeNew)),
    .init(name: "两个单模型与未知 kind", data: fixture("claude/oauth_usage_two_scoped.json"), expected: .windows(claudeNew + [
        W("weekly_scoped.2", "Opus", "Opus", 3, 1797390000), W("monthly_new", "monthly_new", "monthly…", 1)])),
    .init(name: "小数四舍五入、超 100 原样、重置时间无效为 nil",
          data: json(#"{"five_hour":{"utilization":20.5,"resets_at":"bad"},"seven_day":{"utilization":104.6,"resets_at":null}}"#),
          expected: .windows([W("session", "5h", "5h", 21), W("weekly_all", "周", "周", 105)])),
    .init(name: "缺模型名用单模型、坏百分比跳过",
          data: json(#"{"limits":[{"kind":"weekly_scoped","percent":7},{"kind":"weekly_scoped","percent":"abc"},{"kind":"session"}]}"#),
          expected: .windows([W("weekly_scoped", "单模型", "单模型", 7)])),
    .init(name: "超长与 Unicode 模型名按字符截断",
          data: json(#"{"limits":[{"kind":"weekly_scoped","percent":1,"scope":{"model":{"display_name":"abcdefghijklmnopqrstuvwx"}}},{"kind":"weekly_scoped","percent":2,"scope":{"model":{"display_name":"超长模型名称🚀一二三四五六七八九十甲乙丙丁戊己庚辛"}}},{"kind":"weekly_scoped","percent":3,"scope":{"model":{"display_name":"12345678"}}}]}"#),
          expected: .windows([W("weekly_scoped", "abcdefghijklmnopqrstuvwx", "abcdefg…", 1),
                              W("weekly_scoped.2", "超长模型名称🚀一二三四五六七八九十甲乙丙丁戊己…", "超长模型名称🚀…", 2),
                              W("weekly_scoped.3", "12345678", "12345678", 3)])),
    .init(name: "只有被忽略的键", data: json(#"{"seven_day_sonnet":{"utilization":50},"extra_usage":{"utilization":3}}"#), expected: .failure(.unparseable)),
    .init(name: "一个窗口都没有", data: fixture("claude/oauth_usage_no_windows.json"), expected: .failure(.unparseable)),
    .init(name: "JSON 数组", data: json("[]"), expected: .failure(.unparseable)),
    .init(name: "JSON null", data: json("null"), expected: .failure(.unparseable)),
    .init(name: "JSON 字符串", data: json(#""中文""#), expected: .failure(.unparseable)),
    .init(name: "非 JSON", data: json("<html>502</html>"), expected: .failure(.unparseable)),
    .init(name: "空数据", data: Data(), expected: .failure(.unparseable)),
]

@Test(arguments: claudeParseCases)
func Claude用量解析_标准字段回退字段与异常输入(_ c: ParseCase) {
    checkParse(ClaudeUsageParser.parse(c.data), c.expected)
}

enum ScanExpect: Sendable { case found([W], Double), miss(DesktopCacheMiss) }
struct ScanCase: Sendable, CustomTestStringConvertible {
    let name: String
    var organization = orgA
    var missingDirectory = false
    let setup: @Sendable (URL) -> Void
    let expected: ScanExpect
    var testDescription: String { name }
}
func entry(_ dir: URL, _ fixtureName: String, _ fileName: String, _ mtime: Double, padTo size: Int? = nil) {
    var data = fixture("claude-desktop/\(fixtureName)")
    if let size { data.append(Data(count: size - data.count)) }
    put(data, dir.appendingPathComponent(fileName), mtime: at(mtime))
}
let t0 = 1797049500.0
let scanCases: [ScanCase] = [
    .init(name: "干扰文件齐全时只取本组织可解析条目", setup: { d in
        entry(d, "entry_a_old.bin", "00000000000000a1_0", t0 - 900)
        entry(d, "entry_b.bin", "00000000000000b1_0", t0 - 10)
        entry(d, "entry_not_usage.bin", "00000000000000c1_0", t0 - 20)
        entry(d, "entry_gzip.bin", "00000000000000d1_0", t0 - 30)
        entry(d, "entry_a_new.bin", "00000000000000e1_1", t0 - 5)
        entry(d, "entry_a_new.bin", "index-dir/00000000000000f1_0", t0 - 5)
        entry(d, "entry_a_new.bin", "00000000000000f2_0", t0 - 5, padTo: 524_289)
        put(Data(count: 24), d.appendingPathComponent("00000000000000f3_0"))
        put(Data("index".utf8), d.appendingPathComponent("the-real-index"))
    }, expected: .found(claudeOld, 1797048718)),
    .init(name: "组织 ID 大小写不同也匹配且按数据时间取最新", organization: orgA.uppercased(), setup: { d in
        entry(d, "entry_a_new.bin", "00000000000000a1_0", t0 - 900)
        entry(d, "entry_a_old.bin", "00000000000000a2_0", t0 - 10)
    }, expected: .found(claudeNew, 1797049222)),
    .init(name: "无 date 头时取文件修改时间", setup: { d in entry(d, "entry_no_date.bin", "00000000000000a1_0", t0 - 100) },
          expected: .found(claudeNew, t0 - 100)),
    .init(name: "大写 Date 头同样识别", setup: { d in entry(d, "entry_capital_date.bin", "00000000000000a1_0", t0 - 100) },
          expected: .found(claudeNew, 1797049222)),
    .init(name: "恰好 512KiB 的条目仍读取", setup: { d in entry(d, "entry_a_new.bin", "00000000000000a1_0", t0 - 5, padTo: 524_288) },
          expected: .found(claudeNew, 1797049222)),
    .init(name: "目录不存在", missingDirectory: true, setup: { _ in }, expected: .miss(.directoryUnavailable)),
    .init(name: "空目录", setup: { _ in }, expected: .miss(.noUsageEntry)),
    .init(name: "只有其他组织与非 usage 条目", setup: { d in
        entry(d, "entry_b.bin", "00000000000000b1_0", t0 - 10)
        entry(d, "entry_not_usage.bin", "00000000000000c1_0", t0 - 10)
    }, expected: .miss(.noUsageEntry)),
    .init(name: "魔数错误的条目不算 usage 条目", setup: { d in entry(d, "entry_bad_magic.bin", "00000000000000a1_0", t0 - 10) },
          expected: .miss(.noUsageEntry)),
    .init(name: "本组织条目全部无法解析", setup: { d in
        entry(d, "entry_gzip.bin", "00000000000000a1_0", t0 - 10)
        entry(d, "entry_truncated.bin", "00000000000000a2_0", t0 - 20)
    }, expected: .miss(.unparseable)),
]

@Test(arguments: scanCases)
func Claude桌面缓存扫描_只取本组织最新可解析条目并给出未命中原因(_ c: ScanCase) {
    let root = makeTempDir(); defer { removeDir(root) }
    let dir = root.appendingPathComponent("Cache_Data 缓存", isDirectory: true)
    if !c.missingDirectory {
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        c.setup(dir)
    }
    let result = ClaudeDesktopCache.scan(directory: dir, organizationID: c.organization)
    switch c.expected {
    case let .found(ws, time): #expect(result == .found(reading(ws, .claudeDesktopCache, at(time))))
    case let .miss(reason): #expect(result == .miss(reason))
    }
}

enum Pick: Sendable { case desktop, oauth, none }
struct ResolveCase: Sendable, CustomTestStringConvertible {
    let name: String
    let desktopAge: Double?              // nil = 没有缓存条目
    var desktopExpiredWindow = false
    var previousAge: Double? = nil
    var previousExpiredWindow = false
    var backoff: Double? = nil
    var oauthFailure: AgentIssue? = nil  // nil = OAuth 成功
    let pick: Pick
    let issue: AgentIssue?
    let oauthCalls: Int
    var testDescription: String { name }
}
let resolveCases: [ResolveCase] = [
    .init(name: "缓存 5 分钟前_直接用缓存", desktopAge: 300, pick: .desktop, issue: nil, oauthCalls: 0),
    .init(name: "缓存恰好 15 分钟_仍算新鲜", desktopAge: 900, pick: .desktop, issue: nil, oauthCalls: 0),
    .init(name: "缓存时间比现在晚 5 分钟_容忍时钟偏差", desktopAge: -300, pick: .desktop, issue: nil, oauthCalls: 0),
    .init(name: "退避中但缓存新鲜_不提示限流", desktopAge: 300, backoff: 90.2, pick: .desktop, issue: nil, oauthCalls: 0),
    .init(name: "上次读数比缓存新_保留上次", desktopAge: 300, previousAge: 10, pick: .none, issue: nil, oauthCalls: 0),
    .init(name: "上次读数较新但已过重置时间_改用缓存", desktopAge: 300, previousAge: 10, previousExpiredWindow: true, pick: .desktop, issue: nil, oauthCalls: 0),
    .init(name: "缓存超过 15 分钟_OAuth 成功用接口数据", desktopAge: 901, pick: .oauth, issue: nil, oauthCalls: 1),
    .init(name: "缓存 16 分钟且 OAuth 限流_缓存兜底并提示限流", desktopAge: 1000, oauthFailure: .rateLimited(retryAfter: 574), pick: .desktop, issue: .rateLimited(retryAfter: 574), oauthCalls: 1),
    .init(name: "缓存恰好 30 分钟且 OAuth 失败_仍可兜底", desktopAge: 1800, oauthFailure: .network(code: -1009), pick: .desktop, issue: .network(code: -1009), oauthCalls: 1),
    .init(name: "缓存超过 30 分钟且 OAuth 失败_不兜底", desktopAge: 1801, oauthFailure: .network(code: -1009), pick: .none, issue: .network(code: -1009), oauthCalls: 1),
    .init(name: "缓存比现在晚 5 分钟以上_视为不可用", desktopAge: -301, pick: .oauth, issue: nil, oauthCalls: 1),
    .init(name: "缓存含已到重置时间的窗口_视为不可用", desktopAge: 300, desktopExpiredWindow: true, oauthFailure: .unauthorized, pick: .none, issue: .unauthorized, oauthCalls: 1),
    .init(name: "兜底缓存不比上次读数新_不兜底", desktopAge: 1000, previousAge: 500, oauthFailure: .rateLimited(retryAfter: 574), pick: .none, issue: .rateLimited(retryAfter: 574), oauthCalls: 1),
    .init(name: "无缓存条目且 OAuth 限流", desktopAge: nil, oauthFailure: .rateLimited(retryAfter: 574), pick: .none, issue: .rateLimited(retryAfter: 574), oauthCalls: 1),
    .init(name: "无缓存条目且退避中_不调 OAuth", desktopAge: nil, backoff: 90.2, pick: .none, issue: .backoff(until: T0 + 90.2), oauthCalls: 0),
    .init(name: "缓存 20 分钟且退避中_缓存兜底", desktopAge: 1200, backoff: 90.2, pick: .desktop, issue: .backoff(until: T0 + 90.2), oauthCalls: 0),
]

@Test(arguments: resolveCases)
func Claude两级回退_桌面缓存优先且按新鲜度退避与OAuth结果取值(_ c: ResolveCase) async {
    let desktopWindows = c.desktopExpiredWindow ? [W("session", "5h", "5h", 20, t0)] + claudeNew.dropFirst() : claudeNew
    let d = c.desktopAge.map { reading(desktopWindows, .claudeDesktopCache, T0 - $0) }
    let previousWindows = c.previousExpiredWindow ? [W("session", "5h", "5h", 30, t0 - 1)] : claudeOld
    let previous = c.previousAge.map { reading(previousWindows, .claudeOAuth, T0 - $0) }
    let fromOAuth = reading(claudeNew, .claudeOAuth, T0)
    let calls = Locked(0)
    let failure = c.oauthFailure
    let outcome = await ClaudeProvider.resolve(
        desktop: d.map { .found($0) } ?? .miss(.noUsageEntry),
        context: FetchContext(now: T0, previous: previous, backoffUntil: c.backoff.map { T0 + $0 }),
        oauth: { calls.mutate { $0 += 1 }; return failure.map { .failure($0) } ?? .success(fromOAuth) })
    let expectedReading: AgentReading? = switch c.pick { case .desktop: d; case .oauth: fromOAuth; case .none: nil }
    #expect(outcome == FetchOutcome(reading: expectedReading, issue: c.issue))
    #expect(calls.get() == c.oauthCalls)
}

@Test func Claude组织缓存_半截文件不丢组织且修改时间未变不重读() {
    let dir = makeTempDir(); defer { removeDir(dir) }
    let file = dir.appendingPathComponent(".claude.json")
    let cache = ClaudeOrganizationCache(fileURL: file)
    put(fixture("claude/claude_json.json"), file, mtime: at(t0 - 400))
    #expect(cache.current() == orgA)
    put(fixture("claude/claude_json_truncated.json"), file, mtime: at(t0 - 300))
    #expect(cache.current() == orgA, "写到一半的文件应保留上次组织")
    put(fixture("claude/claude_json_no_org.json"), file, mtime: at(t0 - 200))
    #expect(cache.current() == nil, "键缺失应清空")
    put(fixture("claude/claude_json.json"), file, mtime: at(t0 - 100))
    #expect(cache.current() == orgA)
    put(json(fixtureText("claude/claude_json.json").replacingOccurrences(of: orgA, with: orgB)), file, mtime: at(t0 - 100))
    #expect(cache.current() == orgA, "修改时间未变时不应重读文件")
    try! FileManager.default.removeItem(at: file)
    #expect(cache.current() == nil)
}

enum KC: Sendable { case payload(String), notFound, failed }
struct ClaudeE2ECase: Sendable, CustomTestStringConvertible {
    let name: String
    var orgFile = false
    var desktopEntry = false
    var base: [KC] = [.notFound]
    var suffixed: [KC] = [.notFound]
    var statuses: [Int] = [200]
    var backoff = false
    let source: DataSource?
    let issue: AgentIssue?
    var tokens: [String] = []          // 依次发出的请求所带 token；数量即请求数
    var keychainUntouched = false
    var testDescription: String { name }
}
let okToken = "sk-ant-oat01-SENTINEL-ACCESS"
let newToken = "sk-ant-oat01-SENTINEL-ACCESS-NEW"
func keychainPayload(_ name: String) -> Data {
    if name == "new" { return json(fixtureText("claude/keychain_ok.json").replacingOccurrences(of: okToken, with: newToken)) }
    return fixture("claude/keychain_\(name).json")
}
let claudeE2ECases: [ClaudeE2ECase] = [
    .init(name: "桌面缓存新鲜_不读钥匙串不联网", orgFile: true, desktopEntry: true, base: [.payload("ok")],
          source: .claudeDesktopCache, issue: nil, keychainUntouched: true),
    .init(name: "有缓存但缺组织文件_不扫缓存改走 OAuth", desktopEntry: true, base: [.payload("ok")],
          source: .claudeOAuth, issue: nil, tokens: [okToken]),
    .init(name: "钥匙串正常_OAuth 成功", base: [.payload("ok")], source: .claudeOAuth, issue: nil, tokens: [okToken]),
    .init(name: "两个钥匙串条目都不存在_未登录", source: nil, issue: .notLoggedIn),
    .init(name: "钥匙串读取失败_凭证不可读", base: [.failed], source: nil, issue: .credentialUnreadable),
    .init(name: "token 为空串_按待续期处理", base: [.payload("empty_token")], source: nil, issue: .credentialExpired),
    .init(name: "token 已过期_不发请求", base: [.payload("expired")], source: nil, issue: .credentialExpired),
    .init(name: "带后缀条目更新_取到期最晚者", base: [.payload("expired")], suffixed: [.payload("ok")],
          source: .claudeOAuth, issue: nil, tokens: [okToken]),
    .init(name: "401 且钥匙串未变_不重试", base: [.payload("ok")], statuses: [401], source: nil, issue: .unauthorized, tokens: [okToken]),
    .init(name: "401 后钥匙串已续期_换新 token 重试一次", base: [.payload("ok"), .payload("new")], statuses: [401, 200],
          source: .claudeOAuth, issue: nil, tokens: [okToken, newToken]),
    .init(name: "接口限流_返回限流问题", base: [.payload("ok")], statuses: [429], source: nil,
          issue: .rateLimited(retryAfter: 574), tokens: [okToken]),
    .init(name: "退避中且无缓存_不读钥匙串不联网", base: [.payload("ok")], backoff: true, source: nil,
          issue: .backoff(until: T0 + 300), keychainUntouched: true),
]

@Test(arguments: claudeE2ECases)
func Claude取数端到端_桌面缓存与钥匙串各情形及请求头(_ c: ClaudeE2ECase) async {
    let home = makeTempDir(); defer { removeDir(home) }
    if c.orgFile { put(fixture("claude/claude_json.json"), home.appendingPathComponent(".claude.json")) }
    if c.desktopEntry {
        entry(home.appendingPathComponent("Library/Application Support/Claude/Cache/Cache_Data"), "entry_a_new.bin", "0123456789abcdef_0", t0 - 60)
    }
    let base = c.base, suffixed = c.suffixed, statuses = c.statuses
    let keychain = FakeKeychain { service, n in
        let script = service == ClaudeCredentials.baseService ? base : suffixed
        switch script[min(n, script.count) - 1] {
        case let .payload(name): return .found(keychainPayload(name))
        case .notFound: return .notFound
        case .failed: return .failed
        }
    }
    let transport = FakeTransport { _, n in
        let status = statuses[min(n, statuses.count) - 1]
        return (status, status == 429 ? ["retry-after": "574"] : [:], status == 200 ? fixture("claude/oauth_usage_ok.json") : Data())
    }
    let fetch = ClaudeProvider.makeFetcher(makeEnv(home: home, transport: transport, keychain: keychain))
    let outcome = await fetch(FetchContext(now: T0, previous: nil, backoffUntil: c.backoff ? T0 + 300 : nil))

    #expect(outcome.issue == c.issue)
    switch c.source {
    case .claudeDesktopCache?: #expect(outcome.reading == reading(claudeNew, .claudeDesktopCache, at(1797049222)))
    case .claudeOAuth?: #expect(outcome.reading == reading(claudeNew, .claudeOAuth, T0))
    default: #expect(outcome.reading == nil)
    }
    let sent = transport.requests.get()
    #expect(sent.map { headers($0)["authorization"] } == c.tokens.map { "Bearer \($0)" })
    for request in sent {
        #expect(request.url == ClaudeProvider.usageURL)
        #expect(request.httpMethod == "GET")
        #expect(request.timeoutInterval == 12)
        #expect(headers(request).keys.sorted() == ["anthropic-beta", "anthropic-version", "authorization", "user-agent"])
        #expect(headers(request)["anthropic-beta"] == "oauth-2025-04-20")
        #expect(headers(request)["anthropic-version"] == "2023-06-01")
        #expect(headers(request)["user-agent"] == "claude-code/2.1.179")
    }
    if c.keychainUntouched { #expect(keychain.calls.get().isEmpty, "不应读取钥匙串") }
    #expect(keychain.calls.get().allSatisfy { $0.hasPrefix(ClaudeCredentials.baseService) })
}
