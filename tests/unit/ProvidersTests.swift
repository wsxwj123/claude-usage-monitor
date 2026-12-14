// 装配与本机检测白盒单测（INTERFACE 3.9）：登录检测的路径与条目名、钥匙串探测结果归类、四家 fetcher 装配。
// 只用注入的闭包与临时目录；不运行 security，不读真实 home，不发网络请求。
import Testing
import Foundation
@testable import UsageCore

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.withLock { items.append(item) } }
    var all: [String] { lock.withLock { items } }
}

@Test func detectLoggedInAsksOnlyForExistenceOfFixedPaths() {
    for home in ["/Users/tester", "/Users/tester/", "/Users/tester//"] {
        let asked = Recorder(), probed = Recorder()
        let result = Providers.detectLoggedIn(
            homeDirectory: URL(fileURLWithPath: home, isDirectory: true),
            fileExists: { asked.add($0); return false },
            keychainItemExists: { probed.add($0); return false })
        #expect(result.isEmpty)
        #expect(Set(asked.all) == ["/Users/tester/.codex/auth.json", "/Users/tester/.dsh/.credentials.yaml", "/Users/tester/.gemini/antigravity"],
                "home 写法 \(home)")
        #expect(probed.all == ["Claude Code-credentials", "Claude Code-credentials-ee16a9f4"])
    }
}

@Test func detectLoggedInTreatsUndeterminedKeychainAsNotLoggedIn() {
    func detect(files: Set<String> = [], keychain: [String: Bool?] = [:]) -> Set<AgentID> {
        Providers.detectLoggedIn(homeDirectory: URL(fileURLWithPath: "/Users/tester"),
                                 fileExists: { files.contains($0) },
                                 keychainItemExists: { keychain[$0] ?? false })
    }
    #expect(detect() == [])
    #expect(detect(keychain: ["Claude Code-credentials": true]) == [.claude])
    #expect(detect(keychain: ["Claude Code-credentials": nil, "Claude Code-credentials-ee16a9f4": true]) == [.claude])
    #expect(detect(keychain: ["Claude Code-credentials": nil, "Claude Code-credentials-ee16a9f4": nil]) == [])
    #expect(detect(keychain: ["Claude Code-credentials-00000000": true]) == [], "其他 home 的条目不算")
    #expect(detect(files: ["/Users/tester/.codex", "/Users/tester/.dsh", "/Users/tester/.gemini"]) == [], "只有上级目录不算")
    #expect(detect(files: ["/Users/tester/.codex/auth.json", "/Users/tester/.dsh/.credentials.yaml", "/Users/tester/.gemini/antigravity"],
                   keychain: ["Claude Code-credentials": true]) == Set(AgentID.allCases))
}

@Test func keychainProbeMapsExitStatusToExistence() {
    func exists(_ status: Int32, normally: Bool = true) -> Bool? {
        Providers.keychainItemExists(from: .init(status: status, exitedNormally: normally, output: Data("attributes".utf8)))
    }
    #expect(exists(0) == true)
    #expect(exists(44) == false)
    #expect(exists(1) == nil)
    #expect(exists(51) == nil, "用户拒绝等其他退出码无法判定")
    #expect(exists(0, normally: false) == nil, "超时被终止")
    #expect(exists(15, normally: false) == nil)
    #expect(Providers.keychainItemExists(from: nil) == nil, "无法启动")
}

/// 四家都经同一个 ProviderEnvironment 取注入点：空 home 下各自报告"无凭证"，且都不发请求、Claude 只读本 home 的两个条目。
@Test func makeFetchersWiresAllFourAgentsThroughEnvironment() async {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore 单测 \(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let requests = Recorder(), services = Recorder(), pids = Recorder()
    let environment = ProviderEnvironment(
        homeDirectory: home,
        transport: { request in
            requests.add(request.url?.absoluteString ?? "")
            throw URLError(.notConnectedToInternet)
        },
        keychain: { service in services.add(service); return .notFound },
        isAntigravityProcessAlive: { pid in pids.add(String(pid)); return false },
        timeZone: TimeZone(identifier: "Asia/Shanghai")!)
    #expect(environment.homeDirectory == home)
    #expect(environment.timeZone.identifier == "Asia/Shanghai")

    let fetchers = Providers.makeFetchers(environment)
    #expect(Set(fetchers.keys) == Set(AgentID.allCases))
    let context = FetchContext(now: Date(timeIntervalSince1970: 1_797_049_500), previous: nil, backoffUntil: nil)
    var issues: [AgentID: AgentIssue?] = [:]
    for (agent, fetcher) in fetchers {
        let outcome = await fetcher(context)
        #expect(outcome.reading == nil)
        issues[agent] = outcome.issue
    }
    #expect(issues == [.claude: .notLoggedIn, .codex: .notLoggedIn, .deepseek: .notLoggedIn, .antigravity: .notRunning])
    #expect(requests.all.isEmpty)
    #expect(services.all == ClaudeCredentials.keychainServices(homeDirectory: home))
    #expect(pids.all.isEmpty)

    // 注入的存活判定确实被 Antigravity 使用
    let hub = home.appendingPathComponent(".gemini/antigravity/daemon/hub_1.json")
    try! FileManager.default.createDirectory(at: hub.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(#"{"pid":4242,"httpPort":5001,"csrfToken":"t"}"#.utf8).write(to: hub)
    #expect(await fetchers[.antigravity]?(context) == FetchOutcome(reading: nil, issue: .notRunning))
    #expect(pids.all == ["4242"])
}

@Test func credentialRetryTriggersOnlyOnUnauthorizedOrRejectedAPIKey() async {
    final class Counter: @unchecked Sendable { var loads = 0; var fetched: [Int] = [] }
    func run(_ firstIssue: AgentIssue?) async -> (outcome: FetchOutcome, counter: Counter) {
        let counter = Counter()
        let outcome = await Providers.fetchWithCredentialRetry(
            context: FetchContext(now: Date(timeIntervalSince1970: 1_797_049_500), previous: nil, backoffUntil: nil),
            loadCredential: { counter.loads += 1; return .success(counter.loads) },   // 每次读到的凭证都不同
            fetch: { credential in
                counter.fetched.append(credential)
                return FetchOutcome(reading: nil, issue: credential == 1 ? firstIssue : nil)
            })
        return (outcome, counter)
    }
    for issue in [AgentIssue.unauthorized, .apiKeyRejected] {
        let retried = await run(issue)
        #expect(retried.counter.fetched == [1, 2])
        #expect(retried.outcome.issue == nil)
    }
    for issue in [nil, AgentIssue.rateLimited(retryAfter: nil), .httpStatus(500), .credentialExpired, .notRunning, .unparseable] {
        let single = await run(issue)
        #expect(single.counter.fetched == [1])
        #expect(single.counter.loads == 1)
        #expect(single.outcome.issue == issue)
    }
}
