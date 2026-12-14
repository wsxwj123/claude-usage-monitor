// Codex：凭证文件、用量解析、请求格式与错误处理，经 makeFetcher 端到端验证（INTERFACE 3.6）。
import Testing
import Foundation
@testable import UsageCore

let codexOKJWT = "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3OTc4MTEyMDAsImh0dHBzOi8vYXBpLm9wZW5haS5jb20vYXV0aCI6eyJjaGF0Z3B0X2FjY291bnRfaWQiOiIwMDAwMDAwMC0wMDAwLTQwMDAtODAwMC0wMDAwMDAwMDAwYzEifX0.c2lnbmF0dXJl"
let codexNoExpJWT = "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJpYXQiOjE3MDAwMDAwMDB9.c2lnbmF0dXJl"
let codexNewJWT = "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3OTc4MTEyMDAsInJvdCI6Mn0.c2lnbmF0dXJl"
let codexAccount = "00000000-0000-4000-8000-0000000000c1"
let codexOK = [W("rate_limit.18000", "5h", "5h", 37, 1797067333), W("rate_limit.604800", "周", "周", 12, 1797654133)]

enum AuthFile: Sendable { case fixture(String), raw(String), missing, directory }
struct CodexCase: Sendable, CustomTestStringConvertible {
    let name: String
    var auth: AuthFile = .fixture("auth_ok")
    var usage: Data = fixture("codex/usage_ok.json")
    var statuses: [Int] = [200]
    var transportError: URLError.Code? = nil
    var renewOnFirstRequest = false
    var backoff = false
    let expected: ParseExpect
    var tokens: [String] = []
    var testDescription: String { name }
}
let codexCases: [CodexCase] = [
    .init(name: "正常登录_两个窗口与请求头", expected: .windows(codexOK), tokens: [codexOKJWT]),
    .init(name: "5h 窗口未开始", usage: fixture("codex/usage_not_started.json"),
          expected: .windows([W("rate_limit.18000", "5h", "5h", 0, nil, notStarted: true), W("rate_limit.604800", "周", "周", 12, 1797654133)]), tokens: [codexOKJWT]),
    .init(name: "代码审查与附加额度_坏窗口跳过", usage: fixture("codex/usage_extra.json"), expected: .windows(codexOK + [
        W("code_review.604800", "代码审查 周", "审周", 5, 1797050500),
        W("GPT-5-Codex-Spark.18000", "GPT-5-Codex-Spark 5h", "GPT-5-C…", 50, 1797049600)]), tokens: [codexOKJWT]),
    .init(name: "只有花费上限", usage: fixture("codex/usage_spend_control.json"),
          expected: .windows([W("spend_control", "额度", "额度", 42, 1797654133)]), tokens: [codexOKJWT]),
    .init(name: "小数四舍五入、缺 reset_at 用剩余秒数、超 100 原样",
          usage: json(#"{"rate_limit":{"primary_window":{"used_percent":36.5,"limit_window_seconds":18000,"reset_after_seconds":600},"secondary_window":{"used_percent":120,"limit_window_seconds":604800}}}"#),
          expected: .windows([W("rate_limit.18000", "5h", "5h", 37, 1797049500 + 600), W("rate_limit.604800", "周", "周", 120)]), tokens: [codexOKJWT]),
    .init(name: "同名窗口编号去重",
          usage: json(#"{"code_review_rate_limit":{"primary_window":{"used_percent":1,"limit_window_seconds":604800},"secondary_window":{"used_percent":2,"limit_window_seconds":604800}}}"#),
          expected: .windows([W("code_review.604800", "代码审查 周", "审周", 1), W("code_review.604800.2", "代码审查 周", "审周", 2)]), tokens: [codexOKJWT]),
    .init(name: "一个窗口都没有", usage: fixture("codex/usage_no_windows.json"), expected: .failure(.unparseable), tokens: [codexOKJWT]),
    .init(name: "响应不是 JSON", usage: json("<html>Cloudflare</html>"), expected: .failure(.unparseable), tokens: [codexOKJWT]),
    .init(name: "token 无 exp_照常请求", auth: .fixture("auth_no_exp"), expected: .windows(codexOK), tokens: [codexNoExpJWT]),
    .init(name: "token 已过期_不发请求", auth: .fixture("auth_expired"), expected: .failure(.credentialExpired)),
    .init(name: "API key 登录方式_视为未登录", auth: .fixture("auth_apikey_mode"), expected: .failure(.notLoggedIn)),
    .init(name: "auth.json 不存在", auth: .missing, expected: .failure(.notLoggedIn)),
    .init(name: "auth.json 不是 JSON", auth: .raw("{\"auth_mode\":\"chatgpt\",中文乱码"), expected: .failure(.credentialUnreadable)),
    .init(name: "auth.json 缺 account_id", auth: .raw(#"{"auth_mode":"chatgpt","tokens":{"access_token":"\#(codexOKJWT)"}}"#), expected: .failure(.notLoggedIn)),
    .init(name: "auth.json 存在但读不出", auth: .directory, expected: .failure(.credentialUnreadable)),
    .init(name: "退避中_不发请求", backoff: true, expected: .failure(.backoff(until: T0 + 300))),
    .init(name: "401 且凭证未变_不重试", statuses: [401], expected: .failure(.unauthorized), tokens: [codexOKJWT]),
    .init(name: "401 后 Codex 已续期_重读后重试一次", statuses: [401, 200], renewOnFirstRequest: true,
          expected: .windows(codexOK), tokens: [codexOKJWT, codexNewJWT]),
    .init(name: "HTTP 500", statuses: [500], expected: .failure(.httpStatus(500)), tokens: [codexOKJWT]),
    .init(name: "断网", transportError: .notConnectedToInternet, expected: .failure(.network(code: -1009)), tokens: [codexOKJWT]),
]

@Test(arguments: codexCases)
func Codex取数端到端_凭证文件各情形用量解析与请求格式(_ c: CodexCase) async {
    let home = makeTempDir(); defer { removeDir(home) }
    let authURL = home.appendingPathComponent(".codex/auth.json")
    switch c.auth {
    case let .fixture(name): put(fixture("codex/\(name).json"), authURL)
    case let .raw(text): put(json(text), authURL)
    case .missing: break
    case .directory: try! FileManager.default.createDirectory(at: authURL, withIntermediateDirectories: true)
    }
    let statuses = c.statuses, usage = c.usage, error = c.transportError, renew = c.renewOnFirstRequest
    let transport = FakeTransport { _, n in
        if let error { throw URLError(error) }
        if renew && n == 1 {
            put(json(fixtureText("codex/auth_ok.json").replacingOccurrences(of: codexOKJWT, with: codexNewJWT)), authURL)
        }
        let status = statuses[min(n, statuses.count) - 1]
        return (status, [:], status == 200 ? usage : Data())
    }
    let fetch = CodexProvider.makeFetcher(makeEnv(home: home, transport: transport))
    let outcome = await fetch(FetchContext(now: T0, previous: nil, backoffUntil: c.backoff ? T0 + 300 : nil))

    switch c.expected {
    case let .windows(ws): #expect(outcome == FetchOutcome(reading: reading(ws, .codexAPI, T0), issue: nil))
    case let .failure(issue): #expect(outcome == FetchOutcome(reading: nil, issue: issue))
    }
    let sent = transport.requests.get()
    #expect(sent.map { headers($0)["authorization"] } == c.tokens.map { "Bearer \($0)" })
    for request in sent {
        #expect(request.url == CodexProvider.usageURL)
        #expect(request.httpMethod == "GET")
        #expect(request.timeoutInterval == 15)
        #expect(headers(request).keys.sorted() == ["accept", "authorization", "chatgpt-account-id"])
        #expect(headers(request)["chatgpt-account-id"] == codexAccount)
        #expect(headers(request)["accept"] == "application/json")
    }
}
