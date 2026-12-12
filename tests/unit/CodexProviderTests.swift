// Codex 数据源白盒单测（INTERFACE 3.6）：JWT 过期时间、auth.json 解析边界、用量窗口边界、取数流程。
// 只用夹具、临时目录与注入的假 transport；不读真实 ~/.codex，不发网络请求。
import Testing
import Foundation
@testable import UsageCore

private let referenceNow = Date(timeIntervalSince1970: 1_797_049_500)   // 2026-12-12T04:25:00Z

private func fixtureData(_ rel: String) -> Data { try! Data(contentsOf: unitFixtureURL(rel)) }

private func base64URL(_ text: String) -> String {
    Data(text.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
/// 载荷为给定 JSON 的假 JWT（签名段为占位文本）。
private func jwt(_ payloadJSON: String) -> String { "\(base64URL(#"{"alg":"none"}"#)).\(base64URL(payloadJSON)).sig" }

private func authJSON(token: String, account: String = "acct-1") -> Data {
    Data(#"{"auth_mode":"chatgpt","tokens":{"id_token":"SENTINEL-ID","access_token":"\#(token)","refresh_token":"SENTINEL-REFRESH","account_id":"\#(account)"}}"#.utf8)
}

private func windows(_ json: String, now: Date = referenceNow) -> [String]? {
    guard case .success(let parsed) = CodexProvider.parseUsage(Data(json.utf8), now: now) else { return nil }
    return parsed.map { window in
        let reset = window.resetsAt.map { String(Int($0.timeIntervalSince1970)) } ?? "nil"
        return "\(window.id)|\(window.label)|\(window.shortLabel)|\(window.usedPercent)|\(reset)|\(window.notStarted)"
    }
}

// MARK: JWT 与 auth.json

@Test func jwtExpiryReadsExpFromSecondSegment() {
    #expect(CodexProvider.jwtExpiry(jwt(#"{"exp":1797811200}"#)) == Date(timeIntervalSince1970: 1_797_811_200))
    #expect(CodexProvider.jwtExpiry(jwt(#"{"exp":1797811200.5}"#)) == Date(timeIntervalSince1970: 1_797_811_200.5))
    // 载荷长度使 base64 需要补 0、1、2 个 "="，且含 "-"、"_" 字符
    for padding in ["", "a", "ab", "??>>~~"] {
        #expect(CodexProvider.jwtExpiry(jwt(#"{"p":"\#(padding)","exp":42}"#)) == Date(timeIntervalSince1970: 42), "填充 \(padding)")
    }
    // 只有两段也能读出
    #expect(CodexProvider.jwtExpiry("x.\(base64URL(#"{"exp":7}"#))") == Date(timeIntervalSince1970: 7))

    #expect(CodexProvider.jwtExpiry(jwt(#"{"iat":1}"#)) == nil)
    #expect(CodexProvider.jwtExpiry(jwt(#"{"exp":"1797811200"}"#)) == nil)
    #expect(CodexProvider.jwtExpiry(jwt(#"{"exp":true}"#)) == nil)
    #expect(CodexProvider.jwtExpiry(jwt(#"{"exp":null}"#)) == nil)
    #expect(CodexProvider.jwtExpiry(jwt("[1797811200]")) == nil)
    #expect(CodexProvider.jwtExpiry(jwt("not json")) == nil)
    #expect(CodexProvider.jwtExpiry("a.!!!!.c") == nil, "不是 base64")
    #expect(CodexProvider.jwtExpiry("a..c") == nil)
    #expect(CodexProvider.jwtExpiry("no-dots") == nil)
    #expect(CodexProvider.jwtExpiry("") == nil)
}

@Test func parseAuthDistinguishesUnreadableFromNotLoggedIn() {
    func parse(_ json: String) -> Result<CodexCredential, AgentIssue> { CodexProvider.parseAuth(Data(json.utf8)) }
    let token = jwt(#"{"exp":1797811200}"#)
    let expected = CodexCredential(accessToken: token, accountID: "acct-1", expiresAt: Date(timeIntervalSince1970: 1_797_811_200))

    #expect(CodexProvider.parseAuth(authJSON(token: token)) == .success(expected))
    // auth_mode 缺失或为 null 不作限制
    #expect(parse(#"{"tokens":{"access_token":"\#(token)","account_id":"acct-1"}}"#) == .success(expected))
    #expect(parse(#"{"auth_mode":null,"tokens":{"access_token":"\#(token)","account_id":"acct-1"}}"#) == .success(expected))
    // 不是 JWT 的 token 也接受，只是没有过期时间
    #expect(parse(#"{"tokens":{"access_token":"opaque","account_id":"a"}}"#)
            == .success(CodexCredential(accessToken: "opaque", accountID: "a", expiresAt: nil)))

    for notLoggedIn in [
        #"{"auth_mode":"apikey","tokens":{"access_token":"t","account_id":"a"}}"#,
        #"{"auth_mode":"ChatGPT","tokens":{"access_token":"t","account_id":"a"}}"#,
        #"{"auth_mode":1,"tokens":{"access_token":"t","account_id":"a"}}"#,
        #"{"auth_mode":"chatgpt","tokens":{"access_token":"","account_id":"a"}}"#,
        #"{"auth_mode":"chatgpt","tokens":{"access_token":"t","account_id":""}}"#,
        #"{"auth_mode":"chatgpt","tokens":{"access_token":"t","account_id":7}}"#,
        #"{"auth_mode":"chatgpt","tokens":{"access_token":null,"account_id":"a"}}"#,
        #"{"auth_mode":"chatgpt","tokens":null}"#,
        #"{"auth_mode":"chatgpt","tokens":"text"}"#,
        "{}",
    ] {
        #expect(parse(notLoggedIn) == .failure(.notLoggedIn), "\(notLoggedIn)")
    }
    for unreadable in ["[]", "null", #""text""#, "", "{\"auth_mode\":\"chatgpt\"", "\u{FEFF}garbage"] {
        #expect(parse(unreadable) == .failure(.credentialUnreadable), "\(unreadable)")
    }
}

@Test func credentialDescriptionAndParsedAuthNeverExposeSecrets() throws {
    let credential = try CodexProvider.parseAuth(fixtureData("codex/auth_ok.json")).get()
    #expect("\(credential)" == "CodexCredential(<redacted>)")
    #expect(!String(describing: [credential]).contains("eyJ"))
    // refresh_token 与 id_token 不进入凭证的任何字段
    var dump = ""
    Swift.dump(credential, to: &dump)
    #expect(!dump.contains("SENTINEL"))
}

// MARK: 用量解析

@Test func usageWindowsRequirePercentAndIntegralWindowSeconds() {
    // 布尔、字符串、缺失的 used_percent 与非整数、缺失的 limit_window_seconds 都跳过
    #expect(windows(#"{"rate_limit":{"primary_window":{"used_percent":true,"limit_window_seconds":18000},"secondary_window":{"used_percent":5,"limit_window_seconds":18000.5}}}"#) == nil)
    #expect(windows(#"{"rate_limit":{"primary_window":{"limit_window_seconds":18000},"secondary_window":{"used_percent":5}}}"#) == nil)
    #expect(windows(#"{"rate_limit":{"primary_window":{"used_percent":1e300,"limit_window_seconds":18000}}}"#) == nil)
    // 18000.0 是整数值；非标准时长按秒、分、小时、天生成标签
    #expect(windows(#"{"rate_limit":{"primary_window":{"used_percent":1,"limit_window_seconds":18000.0},"secondary_window":{"used_percent":2,"limit_window_seconds":172800}}}"#)
            == ["rate_limit.18000|5h|5h|1|nil|false", "rate_limit.172800|2天|2天|2|nil|false"])
    // rate_limit 不是对象、窗口不是对象
    #expect(windows(#"{"rate_limit":[1],"code_review_rate_limit":{"primary_window":"x"}}"#) == nil)
}

@Test func usageWindowResetTimeAndNotStartedRules() {
    func primary(_ fields: String) -> [String]? {
        windows(#"{"rate_limit":{"primary_window":{"limit_window_seconds":18000,\#(fields)}}}"#)
    }
    // reset_at 优先于 reset_after_seconds
    #expect(primary(#""used_percent":3,"reset_at":1797060000,"reset_after_seconds":5"#) == ["rate_limit.18000|5h|5h|3|1797060000|false"])
    #expect(primary(#""used_percent":3,"reset_at":"bad","reset_after_seconds":60"#) == ["rate_limit.18000|5h|5h|3|1797049560|false"])
    #expect(primary(#""used_percent":3"#) == ["rate_limit.18000|5h|5h|3|nil|false"])
    // 未开始：剩余时间等于整个窗口且用量恰为 0，重置时间清空
    #expect(primary(#""used_percent":0,"reset_after_seconds":18000,"reset_at":1797067500"#) == ["rate_limit.18000|5h|5h|0|nil|true"])
    #expect(primary(#""used_percent":0.0,"reset_after_seconds":18000.0"#) == ["rate_limit.18000|5h|5h|0|nil|true"])
    // 用量不为 0（即使四舍五入后是 0）或剩余时间不等于窗口：已开始
    #expect(primary(#""used_percent":0.4,"reset_after_seconds":18000"#) == ["rate_limit.18000|5h|5h|0|1797067500|false"])
    #expect(primary(#""used_percent":0,"reset_after_seconds":17999"#) == ["rate_limit.18000|5h|5h|0|1797067499|false"])
    #expect(primary(#""used_percent":0"#) == ["rate_limit.18000|5h|5h|0|nil|false"])
}

@Test func additionalLimitsUseNameOrArrayIndexAndDeduplicateIDs() {
    let json = #"""
    {"additional_rate_limits":[
      {"limit_name":"Spark","rate_limit":{"primary_window":{"used_percent":1,"limit_window_seconds":18000}}},
      "junk",
      {"rate_limit":{"primary_window":{"used_percent":2,"limit_window_seconds":18000}}},
      {"limit_name":"","rate_limit":{"primary_window":{"used_percent":3,"limit_window_seconds":604800}}},
      {"limit_name":7,"rate_limit":{"secondary_window":{"used_percent":4,"limit_window_seconds":86400}}},
      {"limit_name":"Spark","rate_limit":{"primary_window":{"used_percent":5,"limit_window_seconds":18000}}},
      {"limit_name":"NoWindows","rate_limit":null}
    ]}
    """#
    #expect(windows(json) == [
        "Spark.18000|Spark 5h|Spark 5h|1|nil|false",
        "additional2.18000|additional2 5h|additio…|2|nil|false",
        "additional3.604800|additional3 周|additio…|3|nil|false",
        "additional4.86400|additional4 日|additio…|4|nil|false",
        "Spark.18000.2|Spark 5h|Spark 5h|5|nil|false",
    ])
}

@Test func spendControlIsUsedOnlyWhenNoOtherWindowExists() {
    let limit = #""spend_control":{"individual_limit":{"used_percent":41.5,"reset_at":1797654133}}"#
    #expect(windows("{\(limit)}") == ["spend_control|额度|额度|42|1797654133|false"])
    #expect(windows(#"{"rate_limit":{"primary_window":null},\#(limit)}"#) == ["spend_control|额度|额度|42|1797654133|false"])
    #expect(windows(#"{"rate_limit":{"primary_window":{"used_percent":1,"limit_window_seconds":18000}},\#(limit)}"#)
            == ["rate_limit.18000|5h|5h|1|nil|false"])
    #expect(windows(#"{"spend_control":{"individual_limit":{"used_percent":9}}}"#) == ["spend_control|额度|额度|9|nil|false"])
    #expect(windows(#"{"spend_control":{"individual_limit":{"limit":100,"used":42}}}"#) == nil, "没有 used_percent")
    #expect(windows(#"{"spend_control":{"individual_limit":null}}"#) == nil)
    for notObject in ["[]", "null", "3", "", "<html>"] { #expect(windows(notObject) == nil) }
}

@Test func usageParsingKeepsAccountIdentifiersOutOfWindows() throws {
    for name in ["usage_ok", "usage_extra", "usage_spend_control", "usage_not_started"] {
        let parsed = try CodexProvider.parseUsage(fixtureData("codex/\(name).json"), now: referenceNow).get()
        let encoded = String(decoding: try JSONEncoder().encode(parsed), as: UTF8.self)
        #expect(!encoded.contains("SENTINEL") && !String(describing: parsed).contains("SENTINEL"), "\(name)")
    }
}

// MARK: 取数流程（临时 home + 假 transport）

private final class CodexHarness: @unchecked Sendable {
    let home: URL
    let authURL: URL
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    /// 第 n 次请求（从 1 起）到达时执行，用于模拟 Codex 在请求期间改写 auth.json。
    var onRequest: (@Sendable (Int) -> Void)?
    var statuses: [Int] = [200]

    init() {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore 单测 \(UUID().uuidString)", isDirectory: true)
        authURL = home.appendingPathComponent(".codex/auth.json")
        try! FileManager.default.createDirectory(at: authURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: home) }

    var requests: [URLRequest] { lock.withLock { sent } }
    var bearerTokens: [String?] { requests.map { $0.value(forHTTPHeaderField: "Authorization") } }
    func writeAuth(_ data: Data) { try! data.write(to: authURL) }

    func fetch(backoffUntil: Date? = nil) async -> FetchOutcome {
        let statuses = self.statuses, onRequest = self.onRequest
        let transport: HTTPTransport = { [self] request in
            let count = lock.withLock { sent.append(request); return sent.count }
            onRequest?(count)
            let status = statuses[min(count, statuses.count) - 1]
            return HTTPResponse(status: status, headers: status == 429 ? ["retry-after": "120"] : [:],
                                body: status == 200 ? fixtureData("codex/usage_ok.json") : Data("SENTINEL-BODY".utf8))
        }
        let fetcher = CodexProvider.makeFetcher(homeDirectory: home, transport: transport)
        return await fetcher(FetchContext(now: referenceNow, previous: nil, backoffUntil: backoffUntil))
    }
}

private let validToken = jwt(#"{"exp":1797811200}"#)
private let renewedToken = jwt(#"{"exp":1797811200,"rot":2}"#)
private let expiredToken = jwt(#"{"exp":1797049500}"#)   // 恰好等于 now，算过期

@Test func fetcherSendsExactlyThreeHeadersAndMapsSuccess() async throws {
    let harness = CodexHarness()
    harness.writeAuth(authJSON(token: validToken, account: "acct-9"))
    let outcome = await harness.fetch()
    #expect(outcome.issue == nil)
    #expect(outcome.reading?.source == .codexAPI)
    #expect(outcome.reading?.dataTime == referenceNow)
    #expect(outcome.reading?.windows.map(\.id) == ["rate_limit.18000", "rate_limit.604800"])

    #expect(harness.requests.count == 1)
    let request = try #require(harness.requests.first)
    #expect(request.url == CodexProvider.usageURL)
    #expect(request.httpMethod == "GET")
    #expect(request.timeoutInterval == 15)
    #expect(request.httpBody == nil)
    let sentHeaders = Dictionary(uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) })
    #expect(sentHeaders == ["authorization": "Bearer \(validToken)", "chatgpt-account-id": "acct-9", "accept": "application/json"])
}

@Test func fetcherChecksCredentialBeforeBackoffAndSendsNothingForEither() async {
    let harness = CodexHarness()
    // 文件不存在（.codex 目录在）
    #expect(await harness.fetch() == FetchOutcome(reading: nil, issue: .notLoggedIn))
    // 凭证问题优先于退避提示
    harness.writeAuth(authJSON(token: expiredToken))
    #expect(await harness.fetch() == FetchOutcome(reading: nil, issue: .credentialExpired))
    #expect(await harness.fetch(backoffUntil: referenceNow + 300) == FetchOutcome(reading: nil, issue: .credentialExpired))
    harness.writeAuth(Data("{".utf8))
    #expect(await harness.fetch(backoffUntil: referenceNow + 300) == FetchOutcome(reading: nil, issue: .credentialUnreadable))
    // 凭证正常且处于退避期
    harness.writeAuth(authJSON(token: validToken))
    #expect(await harness.fetch(backoffUntil: referenceNow + 300) == FetchOutcome(reading: nil, issue: .backoff(until: referenceNow + 300)))
    #expect(harness.requests.isEmpty)

    // 整个 .codex 目录不存在
    let missingHome = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore 单测 不存在 \(UUID().uuidString)")
    let fetcher = CodexProvider.makeFetcher(homeDirectory: missingHome, transport: { _ in throw URLError(.badURL) })
    #expect(await fetcher(FetchContext(now: referenceNow, previous: nil, backoffUntil: nil)) == FetchOutcome(reading: nil, issue: .notLoggedIn))
}

@Test func fetcherRetriesOnceAfter401OnlyWhenAuthFileChanged() async {
    // 请求期间 Codex 续期：重读后换新 token 重试一次
    let rotated = CodexHarness()
    rotated.writeAuth(authJSON(token: validToken))
    rotated.statuses = [401, 200]
    rotated.onRequest = { [unowned rotated] count in if count == 1 { rotated.writeAuth(authJSON(token: renewedToken)) } }
    #expect(await rotated.fetch().issue == nil)
    #expect(rotated.bearerTokens == ["Bearer \(validToken)", "Bearer \(renewedToken)"])

    // 文件未变：不重试
    let unchanged = CodexHarness()
    unchanged.writeAuth(authJSON(token: validToken))
    unchanged.statuses = [401, 200]
    #expect(await unchanged.fetch() == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(unchanged.requests.count == 1)

    // 新 token 仍被拒：只重试一次，即使文件又变了
    let stillRejected = CodexHarness()
    stillRejected.writeAuth(authJSON(token: validToken))
    stillRejected.statuses = [401]
    stillRejected.onRequest = { [unowned stillRejected] count in
        stillRejected.writeAuth(authJSON(token: jwt(#"{"exp":1797811200,"rot":\#(count + 1)}"#)))
    }
    #expect(await stillRejected.fetch() == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(stillRejected.requests.count == 2)

    // 重读时文件已过期、已损坏或已删除：保持 401 的结论，不再请求
    for replacement in [authJSON(token: expiredToken), Data("{".utf8), nil] as [Data?] {
        let harness = CodexHarness()
        harness.writeAuth(authJSON(token: validToken))
        harness.statuses = [401, 200]
        harness.onRequest = { [unowned harness] _ in
            if let replacement { harness.writeAuth(replacement) } else { try? FileManager.default.removeItem(at: harness.authURL) }
        }
        #expect(await harness.fetch() == FetchOutcome(reading: nil, issue: .unauthorized))
        #expect(harness.requests.count == 1)
    }
}

@Test func fetcherMapsHTTPFailuresWithoutLeakingResponseBody() async {
    for (status, issue) in [(429, AgentIssue.rateLimited(retryAfter: 120)), (500, .httpStatus(500)), (302, .httpStatus(302)), (403, .unauthorized)] {
        let harness = CodexHarness()
        harness.writeAuth(authJSON(token: validToken))
        harness.statuses = [status]
        let outcome = await harness.fetch()
        #expect(outcome == FetchOutcome(reading: nil, issue: issue))
        #expect(!String(describing: outcome).contains("SENTINEL"))
    }
}

// ProviderEnvironment 装配（T8b）完成前，验收的端到端用例无法运行；这里按同样的期望值核对夹具解析与凭证文件各情形。
@Test func fixturesParseToContractWindows() {
    func fixtureWindows(_ name: String) -> [String]? { windows(String(decoding: fixtureData("codex/\(name).json"), as: UTF8.self)) }
    let standard = ["rate_limit.18000|5h|5h|37|1797067333|false", "rate_limit.604800|周|周|12|1797654133|false"]
    #expect(fixtureWindows("usage_ok") == standard)
    #expect(fixtureWindows("usage_not_started") == ["rate_limit.18000|5h|5h|0|nil|true", standard[1]])
    #expect(fixtureWindows("usage_extra") == standard + [
        "code_review.604800|代码审查 周|审周|5|1797050500|false",
        "GPT-5-Codex-Spark.18000|GPT-5-Codex-Spark 5h|GPT-5-C…|50|1797049600|false"])
    #expect(fixtureWindows("usage_spend_control") == ["spend_control|额度|额度|42|1797654133|false"])
    #expect(fixtureWindows("usage_no_windows") == nil)
    #expect(windows(#"{"rate_limit":{"primary_window":{"used_percent":36.5,"limit_window_seconds":18000,"reset_after_seconds":600},"secondary_window":{"used_percent":120,"limit_window_seconds":604800}}}"#)
            == ["rate_limit.18000|5h|5h|37|1797050100|false", "rate_limit.604800|周|周|120|nil|false"])
    #expect(windows(#"{"code_review_rate_limit":{"primary_window":{"used_percent":1,"limit_window_seconds":604800},"secondary_window":{"used_percent":2,"limit_window_seconds":604800}}}"#)
            == ["code_review.604800|代码审查 周|审周|1|nil|false", "code_review.604800.2|代码审查 周|审周|2|nil|false"])
}

@Test func fixtureAuthFilesMapToContractIssues() async throws {
    func load(_ data: Data?, asDirectory: Bool = false) -> Result<CodexCredential, AgentIssue> {
        let harness = CodexHarness()
        if asDirectory { try! FileManager.default.createDirectory(at: harness.authURL, withIntermediateDirectories: true) }
        if let data { harness.writeAuth(data) }
        return CodexProvider.loadCredential(from: harness.authURL, now: referenceNow)
    }
    let ok = try load(fixtureData("codex/auth_ok.json")).get()
    #expect(ok.accountID == "00000000-0000-4000-8000-0000000000c1")
    #expect(ok.expiresAt == Date(timeIntervalSince1970: 1_797_811_200))
    #expect(try load(fixtureData("codex/auth_no_exp.json")).get().expiresAt == nil)
    #expect(load(fixtureData("codex/auth_expired.json")) == .failure(.credentialExpired))
    #expect(load(fixtureData("codex/auth_apikey_mode.json")) == .failure(.notLoggedIn))
    #expect(load(nil) == .failure(.notLoggedIn))
    #expect(load(nil, asDirectory: true) == .failure(.credentialUnreadable), "路径是目录")
    #expect(load(Data("{\"auth_mode\":\"chatgpt\",中文乱码".utf8)) == .failure(.credentialUnreadable))
}
