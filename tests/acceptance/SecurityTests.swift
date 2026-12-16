// 敏感数据不落盘、源码静态约束、旧网络缓存清理、旧用量缓存迁移（BRIEF §7，INTERFACE 3.9、3.13、3.14）。
import Testing
import Foundation
@testable import UsageCore

@Test(.timeLimit(.minutes(1))) @MainActor
func 敏感值_四家完整刷新后持久化与文本描述都不含机密() async {
    let home = makeTempDir(); defer { removeDir(home) }
    put(fixture("claude/claude_json.json"), home.appendingPathComponent(".claude.json"))
    put(fixture("codex/auth_ok.json"), home.appendingPathComponent(".codex/auth.json"))
    put(fixture("deepseek/credentials.yaml"), home.appendingPathComponent(".dsh/.credentials.yaml"))
    put(fixture("antigravity/hub_ok.json"), home.appendingPathComponent(".gemini/antigravity/daemon/hub_main.json"), mtime: T0 - 60)
    let transport = FakeTransport { request, _ in
        let url = request.url!
        switch (url.host ?? "", url.path) {
        case ("api.anthropic.com", _): return (200, [:], fixture("claude/oauth_usage_ok.json"))
        case ("chatgpt.com", _): return (200, [:], fixture("codex/usage_ok.json"))
        case ("api.deepseek.com", _): return (200, [:], fixture("deepseek/balance_ok.json"))
        case ("platform.deepseek.com", "/api/v0/users/get_user_summary"): return (200, [:], fixture("deepseek/summary_ok.json"))
        case ("platform.deepseek.com", _): return (200, [:], fixture("deepseek/amount_ok.json"))
        case ("127.0.0.1", _): return (200, [:], fixture("antigravity/quota_ok.json"))
        default: throw URLError(.unsupportedURL)
        }
    }
    let keychain = FakeKeychain { service, _ in service == ClaudeCredentials.baseService ? .found(fixture("claude/keychain_ok.json")) : .notFound }
    let env = makeEnv(home: home, transport: transport, keychain: keychain, alive: [60105])
    let suite = Suite(); defer { suite.remove() }
    let clock = TestClock()
    let store = UsageStore(defaults: suite.defaults, fetchers: Providers.makeFetchers(env), enabledAgents: Set(AgentID.allCases), now: clock.now)
    await store.refresh(force: true)

    #expect(store.states.mapValues { $0.reading?.source } ==
            [.claude: .claudeOAuth, .codex: .codexAPI, .deepseek: .deepseekAPI, .antigravity: .antigravityLocal])
    #expect(store.states.values.allSatisfy { $0.issue == nil })
    let hosts = Set(transport.requests.get().compactMap { $0.url?.host })
    #expect(hosts.isSubset(of: ["api.anthropic.com", "chatgpt.com", "api.deepseek.com", "platform.deepseek.com", "127.0.0.1"]))
    let persisted = suite.dumpText()
    #expect(persisted.contains(AgentState.storageKey(.codex)))
    #expect(!persisted.contains("SENTINEL"), "token、key、邮箱、user_id 不得写入 UserDefaults")
    #expect(!persisted.contains("example.com"))
    #expect(!persisted.contains("rawOutput"))
    #expect(!String(describing: store.states).contains("SENTINEL"))

    #expect(String(describing: ClaudeOAuthCredential(accessToken: "sk-ant-oat01-SENTINEL-ACCESS", expiresAt: nil)) == "ClaudeOAuthCredential(<redacted>)")
    if case let .success(codex) = CodexProvider.parseAuth(fixture("codex/auth_ok.json")) {
        #expect(String(describing: codex) == "CodexCredential(<redacted>)")
    } else { Issue.record("auth_ok.json 应解析成功") }
    #expect(String(describing: DeepSeekProvider.parseCredentials(yaml: fixtureText("deepseek/credentials.yaml"))) == "DeepSeekCredentials(<redacted>)")
    #expect(AntigravityProvider.parseHubFile(fixture("antigravity/hub_ok.json"), modified: T0).map { String(describing: $0) }
            == "AntigravityEndpoint(pid: 60105, port: 64413)")
}

struct SourceFile: Sendable { let path: String; let text: String }
func sourceFiles() -> [SourceFile] {
    let root = testsRoot().deletingLastPathComponent()
    let sources = root.appendingPathComponent("Sources")
    guard let walker = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else { return [] }
    return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map {
        SourceFile(path: String($0.path.dropFirst(root.path.count + 1)), text: (try? String(contentsOf: $0, encoding: .utf8)) ?? "")
    }
}
func matches(_ pattern: String, in text: String) -> [String] {
    let regex = try! NSRegularExpression(pattern: pattern)
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
        let r = m.numberOfRanges > 1 ? m.range(at: 1) : m.range
        return String(text[Range(r, in: text)!])
    }
}
struct SourceRule: Sendable, CustomTestStringConvertible {
    let name: String
    let violations: @Sendable ([SourceFile]) -> [String]
    var testDescription: String { name }
}
func forbid(_ tokens: [String], in files: [SourceFile], onlyIn allowed: String? = nil) -> [String] {
    files.filter { $0.path != allowed }.flatMap { file in tokens.filter { file.text.contains($0) }.map { "\(file.path): \($0)" } }
}
let sourceRules: [SourceRule] = [
    .init(name: "不用共享会话、共享缓存、默认配置，不出现 rawOutput") {
        forbid(["URLSession.shared", "URLCache.shared", "HTTPCookieStorage.shared", "URLSessionConfiguration.default", "rawOutput"], in: $0)
    },
    .init(name: "不写钥匙串、不用 WebKit") {
        forbid(["add-generic-password", "delete-generic-password", "SecItemAdd", "SecItemUpdate", "SecItemDelete", "import WebKit", "WKWebView"], in: $0)
    },
    .init(name: "网址字面量只指向四个官方域名与本机") { files in
        let allowed: Set<String> = ["api.anthropic.com", "chatgpt.com", "api.deepseek.com", "platform.deepseek.com", "127.0.0.1"]
        return files.flatMap { f in matches(#""https?://([^/"\\:?#]+)"#, in: f.text).filter { !allowed.contains($0) }.map { "\(f.path): \($0)" } }
    },
    .init(name: "可执行路径字面量只有 /usr/bin/security") { files in
        files.flatMap { f in matches(#""((?:/bin/|/usr/bin/|/usr/local/bin/|/opt/homebrew/bin/)[^"]*)""#, in: f.text)
            .filter { $0 != "/usr/bin/security" }.map { "\(f.path): \($0)" } }
    },
    .init(name: "UsageCore 不打日志") { files in
        files.filter { $0.path.hasPrefix("Sources/UsageCore/") }.flatMap { f in
            matches(#"(?<![A-Za-z0-9_])((?:print|NSLog|os_log|Logger)\()"#, in: f.text).map { "\(f.path): \($0)" } }
    },
    .init(name: "只有 Claude 请求设 User-Agent") { forbid(["claude-code/", "\"User-Agent\""], in: $0, onlyIn: "Sources/UsageCore/ClaudeProvider.swift") },
    .init(name: "重定向委托只在 HTTP.swift") { forbid(["willPerformHTTPRedirection"], in: $0, onlyIn: "Sources/UsageCore/HTTP.swift") },
]

@Test(arguments: sourceRules)
func 源码静态约束_不落盘不外发不写钥匙串不打日志(_ rule: SourceRule) {
    let files = sourceFiles()
    #expect(files.contains { $0.path.hasPrefix("Sources/UsageCore/") }, "应能读到 UsageCore 源码")
    #expect(rule.violations(files) == [])
}

// 2026-12-16 pin-order：3.14 第 8、9 条，范围限于界面目标 Sources/ClaudeUsageMonitor/（P3、P5、P6、P9）。
let uiTarget = "Sources/ClaudeUsageMonitor/"
let uiSourceRules: [SourceRule] = [
    .init(name: "界面目标不出现 menubarAgent、AgentID.allCases 与\"菜单栏显示\"字面量") { files in
        forbid(["menubarAgent", "AgentID.allCases", "\"菜单栏显示\""], in: files.filter { $0.path.hasPrefix(uiTarget) })
    },
    .init(name: "面板分节取 visibleAgents、设置页取 agentOrder") { files in
        [("Sources/ClaudeUsageMonitor/PopoverView.swift", "visibleAgents"), ("Sources/ClaudeUsageMonitor/SettingsView.swift", "agentOrder")]
            .compactMap { path, token in files.first { $0.path == path }?.text.contains(token) == true ? nil : "\(path): 缺少 \(token)" }
    },
    .init(name: "界面目标不直接修改 enabledAgents") { files in
        files.filter { $0.path.hasPrefix(uiTarget) }.flatMap { f in
            (matches(#"\.enabledAgents\s*=[^=]"#, in: f.text)
             + matches(#"\.enabledAgents\.(?:insert|remove|removeAll|update|formUnion|formIntersection|formSymmetricDifference|subtract)\("#, in: f.text))
                .map { "\(f.path): \($0)" }
        }
    },
]

@Test(arguments: uiSourceRules)
func 源码静态约束_界面只经顺序接口取家且只经开关入口改启用集合(_ rule: SourceRule) {
    let files = sourceFiles()
    #expect(files.contains { $0.path.hasPrefix(uiTarget) }, "应能读到 ClaudeUsageMonitor 源码")
    #expect(rule.violations(files) == [])
}

@Test
func 旧网络缓存清理_只删白名单且只执行一次且无bundleID时不执行() throws {
    let suite = Suite(); defer { suite.remove() }
    let root = makeTempDir(); defer { removeDir(root) }
    let fm = FileManager.default
    let lib = root.appendingPathComponent("Library")
    let bid = "app.claude-usage-monitor"
    let rel = ["Caches/\(bid)/Cache.db", "Caches/\(bid)/Cache.db-shm", "Caches/\(bid)/Cache.db-wal", "Caches/\(bid)/fsCachedData",
               "HTTPStorages/\(bid)/httpstorages.sqlite", "HTTPStorages/\(bid)/httpstorages.sqlite-shm",
               "HTTPStorages/\(bid)/httpstorages.sqlite-wal", "HTTPStorages/\(bid).binarycookies"]
    let targets = rel.map { lib.appendingPathComponent($0).path }
    #expect(LegacyHTTPCachePurge.targets(libraryDirectory: lib, bundleID: bid).map(\.path) == targets)

    let outside = root.appendingPathComponent("outside.txt")
    put(json("keep"), outside)
    for (i, r) in rel.enumerated() where i != 2 && i != 3 && i != 5 { put(json("SENTINEL-TOKEN-\(i)"), lib.appendingPathComponent(r)) }
    try fm.createSymbolicLink(at: lib.appendingPathComponent(rel[2]), withDestinationURL: outside)
    put(json("SENTINEL"), lib.appendingPathComponent(rel[3]).appendingPathComponent("blob"))
    let keep = ["Caches/\(bid)/other.plist", "HTTPStorages/\(bid)/keep.db", "Caches/com.other.app/Cache.db"].map { lib.appendingPathComponent($0) }
    keep.forEach { put(json("keep"), $0) }
    func present(_ path: String) -> Bool { (try? fm.attributesOfItem(atPath: path)) != nil }

    #expect(LegacyHTTPCachePurge.run(libraryDirectory: lib, bundleID: nil, defaults: suite.defaults, fileManager: fm) == [])
    #expect(LegacyHTTPCachePurge.run(libraryDirectory: lib, bundleID: "", defaults: suite.defaults, fileManager: fm) == [])
    #expect(suite.defaults.object(forKey: LegacyHTTPCachePurge.doneKey) == nil)
    #expect(targets.enumerated().allSatisfy { $0.offset == 5 || present($0.element) }, "bundle id 为空时不得删除任何文件")

    let removed = LegacyHTTPCachePurge.run(libraryDirectory: lib, bundleID: bid, defaults: suite.defaults, fileManager: fm)
    #expect(removed.map(\.path) == targets.enumerated().filter { $0.offset != 5 }.map(\.element))
    #expect(targets.allSatisfy { !present($0) })
    #expect(keep.allSatisfy { present($0.path) }, "清单外文件必须保留")
    #expect(present(outside.path), "符号链接只删链接本身")
    #expect(present(lib.appendingPathComponent("Caches/\(bid)").path) && present(lib.appendingPathComponent("HTTPStorages/\(bid)").path))
    #expect(suite.defaults.bool(forKey: LegacyHTTPCachePurge.doneKey))

    put(json("new"), lib.appendingPathComponent(rel[0]))
    #expect(LegacyHTTPCachePurge.run(libraryDirectory: lib, bundleID: bid, defaults: suite.defaults, fileManager: fm) == [])
    #expect(present(targets[0]), "只执行一次")
}

struct LegacyCase: Sendable, CustomTestStringConvertible {
    let name: String
    var existingState = false
    let snapshot: Data
    let migrated: [W]?
    var testDescription: String { name }
}
let legacyLastUpdated = Date(timeIntervalSince1970: 1765081600)
let legacyCases: [LegacyCase] = [
    .init(name: "有旧快照且无新状态_迁移并删除旧键", snapshot: fixture("legacy/cached_usage_v1.json"),
          migrated: [W("session", "5h", "5h", 20), W("weekly_all", "周", "周", 14), W("weekly_scoped", "Fable", "Fable", 6)]),
    .init(name: "只有周百分比", snapshot: json(#"{"weekAllPercent":14,"fetchedAt":786774300}"#), migrated: [W("weekly_all", "周", "周", 14)]),
    .init(name: "已有新状态_不覆盖但仍删除旧键", existingState: true, snapshot: fixture("legacy/cached_usage_v1.json"), migrated: nil),
    .init(name: "三个百分比都缺_不写入", snapshot: json(#"{"rawOutput":"SENTINEL-RAW","error":"x"}"#), migrated: nil),
    .init(name: "旧快照损坏_不写入", snapshot: json("garbage"), migrated: nil),
]

@Test(arguments: legacyCases) @MainActor
func 旧用量缓存迁移_转为Claude状态丢弃原始输出并删除旧键(_ c: LegacyCase) {
    let suite = Suite(); defer { suite.remove() }
    let key = AgentState.storageKey(.claude)
    let marker = json(#"{"marker":true}"#)
    if c.existingState { suite.defaults.set(marker, forKey: key) }
    suite.defaults.set(c.snapshot, forKey: LegacyMigration.snapshotKey)
    suite.defaults.set(legacyLastUpdated, forKey: LegacyMigration.lastUpdatedKey)
    LegacyMigration.migrateUsageCache(defaults: suite.defaults, now: T0)

    #expect(suite.defaults.object(forKey: LegacyMigration.snapshotKey) == nil)
    #expect(suite.defaults.object(forKey: LegacyMigration.lastUpdatedKey) == nil)
    if c.existingState {
        #expect(suite.defaults.data(forKey: key) == marker)
    } else if let windows = c.migrated {
        #expect(!suite.dumpText().contains("SENTINEL"))
        let store = UsageStore(defaults: suite.defaults, fetchers: [:], enabledAgents: [.claude])
        let expected = reading(windows, .claudeOAuth, legacyLastUpdated)
        #expect(store.states[.claude]?.reading == expected)
        #expect(store.states[.claude]?.issue == nil)
        #expect(LegacyMigration.claudeState(fromV1Snapshot: c.snapshot, lastUpdated: nil, now: T0)?.reading?.dataTime == at(1765081500))
    } else {
        #expect(suite.defaults.object(forKey: key) == nil)
    }
}
