// 本机登录检测、设置加载与迁移、设置修改与持久化、持久化容错（INTERFACE 3.1、3.9、3.10）。
import Testing
import Foundation
@testable import UsageCore

struct DetectCase: Sendable, CustomTestStringConvertible {
    let name: String
    var home = "/Users/tester"
    var files: Set<String> = []
    var keychain: [String: Bool?] = [:]
    let expected: Set<AgentID>
    var testDescription: String { name }
}
let base = "Claude Code-credentials"
let detectCases: [DetectCase] = [
    .init(name: "什么都没有", expected: []),
    .init(name: "只有 Codex 凭证文件", files: ["/Users/tester/.codex/auth.json"], expected: [.codex]),
    .init(name: "只有 .codex 目录没有 auth.json", files: ["/Users/tester/.codex"], expected: []),
    .init(name: "只有 DeepSeek 凭证文件", files: ["/Users/tester/.dsh/.credentials.yaml"], expected: [.deepseek]),
    .init(name: "只有 Antigravity 安装目录", files: ["/Users/tester/.gemini/antigravity"], expected: [.antigravity]),
    .init(name: "只有 .gemini 目录", files: ["/Users/tester/.gemini"], expected: []),
    .init(name: "钥匙串基础条目存在", keychain: [base: true], expected: [.claude]),
    .init(name: "只有带路径哈希后缀的条目", keychain: ["\(base)-ee16a9f4": true], expected: [.claude]),
    .init(name: "钥匙串无法判定_不算登录", keychain: [base: nil, "\(base)-ee16a9f4": nil], expected: []),
    .init(name: "中文与空格路径且带尾斜杠_四家都在", home: "/Users/测试 用户/",
          files: ["/Users/测试 用户/.codex/auth.json", "/Users/测试 用户/.dsh/.credentials.yaml", "/Users/测试 用户/.gemini/antigravity"],
          keychain: ["\(base)-31470daf": true], expected: Set(AgentID.allCases)),
]

@Test(arguments: detectCases)
func 本机登录检测_只看凭证是否存在且条目名按home路径哈希(_ c: DetectCase) {
    let probed = Locked<[String]>([])
    let files = c.files, keychain = c.keychain
    let result = Providers.detectLoggedIn(
        homeDirectory: URL(fileURLWithPath: c.home, isDirectory: true),
        fileExists: { path in files.contains(path.hasSuffix("/") ? String(path.dropLast()) : path) },
        keychainItemExists: { service in probed.mutate { $0.append(service) }; return keychain[service] ?? false })
    #expect(result == c.expected)
    let allowed: Set<String> = c.home.hasPrefix("/Users/tester") ? [base, "\(base)-ee16a9f4"] : [base, "\(base)-31470daf"]
    #expect(Set(probed.get()).isSubset(of: allowed), "只应探测本 home 对应的两个钥匙串条目")
}

func settingsWith(_ edit: (inout AppSettings) -> Void) -> AppSettings { var s = AppSettings(); edit(&s); return s }

struct LoadCase: Sendable, CustomTestStringConvertible {
    let name: String
    var v2: String? = nil
    var v1: String? = nil
    var detected: Set<AgentID> = []
    let expected: @Sendable () -> AppSettings
    let menubar: AgentID?   // 2026-12-16 改写：加载后菜单栏显示的家（3.12 effectiveAgent），取代原 menubarAgent 属性的比较
    let detectCalls: Int
    var testDescription: String { name }
}
let v1Fixture = fixtureText("legacy/appsettings_v1.json")
let loadCases: [LoadCase] = [
    // 2026-12-16 改写：该 JSON 即 0.3.0 格式（无 agentOrder），按解码规则 2 由 menubarAgent 推出顺序，菜单栏仍为 Codex
    .init(name: "已有0点3点0格式设置_直接使用且不检测_原菜单栏家排第一",
          v2: #"{"refreshIntervalSeconds":300,"menubarAgent":"codex","enabledAgents":["codex","deepseek"],"menubarWindows":{"codex":"all"}}"#,
          expected: { settingsWith { $0.refreshIntervalSeconds = 300; $0.agentOrder = [.codex, .claude, .deepseek, .antigravity]; $0.enabledAgents = [.codex, .deepseek]; $0.menubarWindows = ["codex": "all"] } },
          menubar: .codex, detectCalls: 0),
    // 2026-12-16 新增：新版格式（含 agentOrder）直接使用
    .init(name: "已有新版设置含顺序_直接使用且不检测",
          v2: #"{"refreshIntervalSeconds":300,"agentOrder":["antigravity","deepseek","codex","claude"],"menubarAgent":"codex","enabledAgents":["codex","claude"],"menubarWindows":{"codex":"all"}}"#,
          expected: { settingsWith { $0.refreshIntervalSeconds = 300; $0.agentOrder = [.antigravity, .deepseek, .codex, .claude]; $0.enabledAgents = [.codex, .claude]; $0.menubarWindows = ["codex": "all"] } },
          menubar: .codex, detectCalls: 0),
    .init(name: "新版间隔 60_抬到 180", v2: #"{"refreshIntervalSeconds":60,"enabledAgents":["claude"]}"#,
          expected: { settingsWith { $0.enabledAgents = [.claude] } }, menubar: .claude, detectCalls: 0),
    .init(name: "新版为空对象_取默认值且不检测", v2: "{}", expected: { AppSettings() }, menubar: nil, detectCalls: 0),
    .init(name: "0.2.8 升级_保留单模型选择且 Claude 默认开启", v1: v1Fixture, detected: [.codex],
          expected: { settingsWith { $0.enabledAgents = [.claude, .codex]; $0.menubarWindows = ["claude": "weekly_scoped"] } }, menubar: .claude, detectCalls: 1),
    .init(name: "旧版选全部且间隔 600", v1: #"{"refreshIntervalSeconds":600,"menubarMetric":"all"}"#,
          expected: { settingsWith { $0.refreshIntervalSeconds = 600; $0.enabledAgents = [.claude]; $0.menubarWindows = ["claude": "all"] } }, menubar: .claude, detectCalls: 1),
    .init(name: "旧版选周", v1: #"{"menubarMetric":"weekAll"}"#,
          expected: { settingsWith { $0.enabledAgents = [.claude]; $0.menubarWindows = ["claude": "weekly_all"] } }, menubar: .claude, detectCalls: 1),
    .init(name: "旧版选 5h", v1: #"{"menubarMetric":"session"}"#,
          expected: { settingsWith { $0.enabledAgents = [.claude]; $0.menubarWindows = ["claude": "session"] } }, menubar: .claude, detectCalls: 1),
    .init(name: "旧版选项未知_回到 5h", v1: #"{"menubarMetric":"fiveHourPlus"}"#,
          expected: { settingsWith { $0.enabledAgents = [.claude]; $0.menubarWindows = ["claude": "session"] } }, menubar: .claude, detectCalls: 1),
    .init(name: "旧版为空对象_回到 5h", v1: "{}",
          expected: { settingsWith { $0.enabledAgents = [.claude]; $0.menubarWindows = ["claude": "session"] } }, menubar: .claude, detectCalls: 1),
    .init(name: "新版损坏而旧版可用_用旧版迁移", v2: "not json", v1: v1Fixture,
          expected: { settingsWith { $0.enabledAgents = [.claude]; $0.menubarWindows = ["claude": "weekly_scoped"] } }, menubar: .claude, detectCalls: 1),
    // 2026-12-16 改写：原断言 menubarAgent == .deepseek，改为断言默认顺序下菜单栏显示 DeepSeek
    .init(name: "旧版损坏_按首次启动", v1: "garbage", detected: [.deepseek, .antigravity],
          expected: { settingsWith { $0.enabledAgents = [.deepseek, .antigravity] } }, menubar: .deepseek, detectCalls: 1),
    .init(name: "全新安装且本机无登录", expected: { AppSettings() }, menubar: nil, detectCalls: 1),
]

@Test(arguments: loadCases) @MainActor
func 设置加载_新版旧版与首次启动的优先顺序与回写(_ c: LoadCase) throws {
    let suite = Suite(); defer { suite.remove() }
    if let v2 = c.v2 { suite.defaults.set(json(v2), forKey: SettingsStore.key) }
    if let v1 = c.v1 { suite.defaults.set(json(v1), forKey: SettingsStore.legacyKey) }
    var calls = 0
    let detected = c.detected
    let store = SettingsStore(defaults: suite.defaults, detectLoggedIn: { calls += 1; return detected })
    let expected = c.expected()
    #expect(store.settings == expected)
    #expect(store.settings.agentOrder == expected.agentOrder)
    #expect(Menubar.effectiveAgent(settings: store.settings) == c.menubar)
    #expect(calls == c.detectCalls)
    let written = try #require(suite.defaults.data(forKey: SettingsStore.key))
    let decoded = try JSONDecoder().decode(AppSettings.self, from: written)
    #expect(decoded == expected)
    // 2026-12-16：写回的数据已含顺序，menubarAgent 键为菜单栏那家（都未开启时为顺序第一家）
    let writtenObject = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
    #expect(writtenObject["agentOrder"] as? [String] == expected.agentOrder.map(\.rawValue))
    #expect(writtenObject["menubarAgent"] as? String == (c.menubar ?? expected.agentOrder[0]).rawValue)
    if let v1 = c.v1 { #expect(suite.defaults.data(forKey: SettingsStore.legacyKey) == json(v1), "旧版数据必须保持不动") }
}

@Test @MainActor
func 设置修改_立即写入重开后保持且刷新间隔不低于180() {
    let suite = Suite(); defer { suite.remove() }
    let store = SettingsStore(defaults: suite.defaults, detectLoggedIn: { [.claude] })
    store.settings.refreshIntervalSeconds = 60
    #expect(store.settings.refreshIntervalSeconds == 180)
    // 2026-12-16 改写：原为 menubarAgent = .codex；菜单栏那家改由顺序决定，顺序首位放一家关闭的 DeepSeek，一并验证关闭的家的位置也保存
    store.settings.agentOrder = [.deepseek, .codex, .claude, .antigravity]
    store.settings.enabledAgents = [.claude, .codex]
    store.settings.menubarWindows["codex"] = "rate_limit.604800"
    let reopened = SettingsStore(defaults: suite.defaults, detectLoggedIn: { Issue.record("重开时不应再检测登录"); return [] })
    let expected = settingsWith { $0.agentOrder = [.deepseek, .codex, .claude, .antigravity]; $0.enabledAgents = [.claude, .codex]; $0.menubarWindows = ["codex": "rate_limit.604800"] }
    #expect(reopened.settings == expected)
    #expect(reopened.settings.agentOrder == [.deepseek, .codex, .claude, .antigravity])
    #expect(Menubar.effectiveAgent(settings: reopened.settings) == .codex)
    #expect(reopened.settings.menubarWindow(for: .codex) == "rate_limit.604800")
    #expect(reopened.settings.menubarWindow(for: .claude) == "session")
    #expect(reopened.settings.menubarWindow(for: .deepseek) == "balance")
    #expect(reopened.settings.menubarWindow(for: .antigravity) == "gemini-5h")
}

struct DecodeCase: Sendable, CustomTestStringConvertible {
    let name: String
    let check: @Sendable () throws -> Void
    var testDescription: String { name }
}
func jsonKeys(_ data: Data) -> Set<String> {
    Set(((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?.keys.map { $0 } ?? [])
}
let decodeCases: [DecodeCase] = [
    .init(name: "AgentState 空对象等于初始状态") {
        let s = try JSONDecoder().decode(AgentState.self, from: json("{}"))
        #expect(s == AgentState())
    },
    .init(name: "AgentState 未知问题类型_问题为空") {
        let s = try JSONDecoder().decode(AgentState.self, from: json(#"{"issue":{"futureCase":{}}}"#))
        #expect(s.issue == nil)
    },
    .init(name: "AgentState 读数非法_读数为空其余保留") {
        let s = try JSONDecoder().decode(AgentState.self, from: json(
            #"{"reading":{"windows":[]},"issue":{"notRunning":{}},"lastAttempt":786000000,"backoff":{"consecutive429":2,"until":786000300}}"#))
        #expect(s.reading == nil)
        #expect(s.issue == .notRunning)
        #expect(s.lastAttempt == Date(timeIntervalSinceReferenceDate: 786000000))
        #expect(s.backoff == BackoffState(consecutive429: 2, until: Date(timeIntervalSinceReferenceDate: 786000300)))
    },
    .init(name: "AgentState 字段类型不符_取默认值") {
        let s = try JSONDecoder().decode(AgentState.self, from: json(#"{"lastSuccess":"昨天","backoff":"x","issue":42}"#))
        #expect(s == AgentState())
    },
    // 2026-12-14 修订：带新问题类型的状态能存能取，重开 app 后提示不丢
    .init(name: "AgentState 问题为 API key 未通过_编码再解码相等") {
        var s = AgentState()
        s.reading = AgentReading(windows: [], balance: dsBalanceS, platform: dsFullPlatform, source: .deepseekAPI, dataTime: T0)
        s.issue = .apiKeyRejected
        s.lastAttempt = T0
        let decoded = try JSONDecoder().decode(AgentState.self, from: JSONEncoder().encode(s))
        #expect(decoded == s)
        #expect(decoded.issue == .apiKeyRejected)
    },
    .init(name: "AgentReading 缺数据时间_解码失败") {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(AgentReading.self, from: json(#"{"windows":[],"source":"codexAPI"}"#)) }
    },
    .init(name: "AppSettings 空对象等于默认值") {
        let s = try JSONDecoder().decode(AppSettings.self, from: json("{}"))
        #expect(s == AppSettings())
    },
    .init(name: "AppSettings 未知 agent、未知菜单栏、类型不符与多余键") {
        let s = try JSONDecoder().decode(AppSettings.self, from: json(
            #"{"enabledAgents":["codex","cursor"],"menubarAgent":"kimi","refreshIntervalSeconds":"fast","extra":1}"#))
        #expect(s == settingsWith { $0.enabledAgents = [.codex] })
    },
    // 2026-12-16 改写：原为"键集合是 4 个声明键的子集"，改为恰好 5 个键并逐键核对类型与取值
    .init(name: "AppSettings 编码_恰好五个键且启用列表与顺序为字符串数组") {
        let data = try JSONEncoder().encode(settingsWith { $0.enabledAgents = [.codex] })
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["enabledAgents"] as? [String] == ["codex"])
        #expect(jsonKeys(data) == ["refreshIntervalSeconds", "menubarAgent", "enabledAgents", "menubarWindows", "agentOrder"])
        #expect(object["refreshIntervalSeconds"] as? Int == 180)
        #expect(object["menubarAgent"] as? String == "codex")
        #expect(object["menubarWindows"] as? [String: String] == [:])
        #expect(object["agentOrder"] as? [String] == ["claude", "codex", "deepseek", "antigravity"])
    },
    .init(name: "AgentState 编码_键名只含声明属性") {
        var s = AgentState()
        s.reading = reading(claudeNew, .claudeOAuth, T0)
        s.issue = .rateLimited(retryAfter: 5)
        let data = try JSONEncoder().encode(s)
        #expect(jsonKeys(data).isSubset(of: ["reading", "issue", "lastSuccess", "lastAttempt", "backoff"]))
        #expect(!String(decoding: data, as: UTF8.self).contains("rawOutput"))
        let readingData = try JSONEncoder().encode(s.reading!)
        #expect(jsonKeys(readingData).isSubset(of: ["windows", "balance", "platform", "source", "dataTime"]))
        let windowData = try JSONEncoder().encode(s.reading!.windows[0])
        #expect(jsonKeys(windowData).isSubset(of: ["id", "label", "shortLabel", "usedPercent", "resetsAt", "notStarted"]))
    },
]

@Test(arguments: decodeCases)
func 持久化容错_缺字段未知值与类型不符不崩溃取默认(_ c: DecodeCase) throws {
    try c.check()
}
