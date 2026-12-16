// 设置与旧数据迁移白盒单测（INTERFACE 3.10、3.13）：逐项容错解码、设置写入下限、旧设置与旧额度缓存的边界输入、
// 旧 HTTP 缓存清理的路径安全。只用临时目录与随机名的 UserDefaults 套件，结束时清理；不碰真实 Library 与真实偏好域。
import Testing
import Foundation
import Combine
@testable import UsageCore

private let referenceNow = Date(timeIntervalSince1970: 1_797_049_500)   // 2026-12-12T04:25:00Z
private let bundleID = "app.claude-usage-monitor"

private func data(_ text: String) -> Data { Data(text.utf8) }

private struct TestSuite {
    let name = "test.\(UUID().uuidString)"
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: name)! }
    func remove() { defaults.removePersistentDomain(forName: name) }
}

/// 临时目录下的假 Library 与一个位于它之外的目录（用来确认清理不会删到外面）。
private struct TestLibrary {
    let root: URL
    var library: URL { root.appendingPathComponent("Library") }
    var outside: URL { root.appendingPathComponent("outside") }
    init() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore 单测 \(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: root.appendingPathComponent("outside"), withIntermediateDirectories: true)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
    func put(_ url: URL) {
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data("x").write(to: url)
    }
    /// 不跟随末级符号链接的存在性判断。
    func present(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }
    func purge(_ suite: TestSuite, id: String? = bundleID) -> [URL] {
        LegacyHTTPCachePurge.run(libraryDirectory: library, bundleID: id, defaults: suite.defaults, fileManager: .default)
    }
}

private func decodeSettings(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: data(json)) }

@Test func appSettingsDecodesEachFieldLeniently() throws {
    let mixed = try decodeSettings(#"{"enabledAgents":["codex",1,null,"cursor","claude","codex"],"menubarWindows":{"codex":"all","claude":5,"x":null}}"#)
    #expect(mixed.enabledAgents == [.codex, .claude], "非字符串项与未知名称只丢弃该项")
    #expect(mixed.menubarWindows == ["codex": "all"], "值不是字符串的项只丢弃该项")

    let wrongTypes = try decodeSettings(#"{"enabledAgents":"codex","menubarWindows":["a"],"menubarAgent":3,"refreshIntervalSeconds":null}"#)
    #expect(wrongTypes == AppSettings())

    // 解码本身不抬高间隔：下限由 SettingsStore 在加载与写入时保证
    #expect(try decodeSettings(#"{"refreshIntervalSeconds":60}"#).refreshIntervalSeconds == 60)
    #expect(throws: (any Error).self) { try decodeSettings("[]") }
}

@Test func appSettingsRoundTripsAndResolvesMenubarWindow() throws {
    var settings = AppSettings()
    settings.refreshIntervalSeconds = 600
    settings.agentOrder = [.antigravity, .deepseek]
    settings.enabledAgents = Set(AgentID.allCases)
    settings.menubarWindows = ["claude": "all", "kimi": "x"]
    let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
    #expect(decoded == settings)
    #expect(decoded.menubarWindow(for: .claude) == "all")
    #expect(AgentID.allCases.map(AppSettings.defaultMenubarWindow(for:)) == ["session", "rate_limit.18000", "balance", "gemini-5h"])
    #expect(AppSettings.refreshIntervalOptions.allSatisfy { $0 >= AppSettings.minimumRefreshInterval })
}

@Test func fromV1HandlesMalformedLegacyValues() {
    for notAnObject in ["", "[]", "\"x\"", "1", "null", "{"] {
        #expect(SettingsMigration.fromV1(data(notAnObject), detected: [.codex]) == nil, "输入 \(notAnObject)")
    }
    func interval(_ value: String) -> Int? {
        SettingsMigration.fromV1(data("{\"refreshIntervalSeconds\":\(value)}"), detected: [])?.refreshIntervalSeconds
    }
    #expect(interval("600") == 600)
    #expect(interval("599.6") == 600)
    #expect(interval("179") == 180)
    #expect(interval("-5") == 180)
    #expect(interval("0") == 180)
    #expect(interval("true") == 180, "布尔值不当作数字")
    #expect(interval("\"600\"") == 180, "字符串不当作数字")
    #expect(interval("1e300") == 180, "放不进 Int 的值按缺失处理")
    #expect(interval("null") == 180)

    let migrated = SettingsMigration.fromV1(data(#"{"menubarMetric":7,"menubarShowPercent":false,"showScopedWeek":false}"#), detected: [.antigravity])
    #expect(migrated?.menubarWindows == ["claude": "session"])
    #expect(migrated?.enabledAgents == [.claude, .antigravity])
    #expect(migrated?.agentOrder == AgentID.allCases)
}

@Test func firstLaunchPicksFirstDetectedAgentInDisplayOrder() {
    #expect(SettingsMigration.firstLaunch(detected: []) == AppSettings())
    #expect(Menubar.effectiveAgent(settings: SettingsMigration.firstLaunch(detected: [.antigravity, .codex])) == .codex)
    #expect(Menubar.effectiveAgent(settings: SettingsMigration.firstLaunch(detected: Set(AgentID.allCases))) == .claude)
    let onlyDeepSeek = SettingsMigration.firstLaunch(detected: [.deepseek])
    #expect(onlyDeepSeek.enabledAgents == [.deepseek])
    #expect(onlyDeepSeek.menubarWindows.isEmpty)
    #expect(onlyDeepSeek.refreshIntervalSeconds == 180)
}

@Test @MainActor func settingsStoreClampsIntervalBeforePersistingAndPublishing() throws {
    let suite = TestSuite(); defer { suite.remove() }
    let store = SettingsStore(defaults: suite.defaults, detectLoggedIn: { [.claude] })
    func stored() throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: #require(suite.defaults.data(forKey: SettingsStore.key)))
    }
    var published: [Int] = []
    let subscription = store.$settings.sink { published.append($0.refreshIntervalSeconds) }
    defer { subscription.cancel() }

    for tooShort in [60, 0, -1, Int.min] {
        store.settings.refreshIntervalSeconds = tooShort
        #expect(store.settings.refreshIntervalSeconds == 180)
        #expect(try stored().refreshIntervalSeconds == 180, "写入值 \(tooShort)")
        #expect(published.last == 180, "订阅方最后收到的是抬高后的值")
    }
    store.settings.refreshIntervalSeconds = 300
    #expect(try stored().refreshIntervalSeconds == 300)

    var replaced = AppSettings()
    replaced.refreshIntervalSeconds = 10
    replaced.enabledAgents = [.deepseek]
    store.settings = replaced
    #expect(try stored().refreshIntervalSeconds == 180)
    #expect(try stored().enabledAgents == [.deepseek])
}

@Test @MainActor func settingsStoreFallsBackWhenStoredValueIsNotData() {
    let suite = TestSuite(); defer { suite.remove() }
    suite.defaults.set("not data", forKey: SettingsStore.key)
    suite.defaults.set(42, forKey: SettingsStore.legacyKey)
    var calls = 0
    let store = SettingsStore(defaults: suite.defaults, detectLoggedIn: { calls += 1; return [.codex] })
    #expect(calls == 1)
    #expect(store.settings == SettingsMigration.firstLaunch(detected: [.codex]))
    #expect(suite.defaults.data(forKey: SettingsStore.key) != nil, "加载后立即写入新版键")
    #expect(suite.defaults.integer(forKey: SettingsStore.legacyKey) == 42, "旧版键不动")
}

@Test @MainActor func settingsStorePrefersV2AndLeavesLegacyKeyUntouched() {
    let suite = TestSuite(); defer { suite.remove() }
    let legacy = data(#"{"refreshIntervalSeconds":600,"menubarMetric":"all"}"#)
    suite.defaults.set(data(#"{"enabledAgents":["deepseek"],"refreshIntervalSeconds":1}"#), forKey: SettingsStore.key)
    suite.defaults.set(legacy, forKey: SettingsStore.legacyKey)
    let store = SettingsStore(defaults: suite.defaults, detectLoggedIn: { Issue.record("已有新版设置时不应检测登录"); return [] })
    #expect(store.settings.enabledAgents == [.deepseek])
    #expect(store.settings.refreshIntervalSeconds == 180)
    #expect(store.settings.menubarWindows.isEmpty)
    #expect(suite.defaults.data(forKey: SettingsStore.legacyKey) == legacy)
}

@Test func claudeStateConvertsOnlyPercentagesLabelAndTime() throws {
    func state(_ json: String, lastUpdated: Date? = nil) -> AgentState? {
        LegacyMigration.claudeState(fromV1Snapshot: data(json), lastUpdated: lastUpdated, now: referenceNow)
    }
    for unusable in ["", "[]", "3", "{}", #"{"sessionPercent":null}"#, #"{"sessionPercent":"20","weekAllPercent":true}"#, #"{"sessionPercent":1e300}"#] {
        #expect(state(unusable) == nil, "输入 \(unusable)")
    }

    let full = try #require(state(#"{"sessionPercent":20.5,"weekScopedPercent":0,"weekScopedLabel":"一个非常非常非常非常非常非常非常非常非常长的模型名称","fetchedAt":786774300,"error":"SENTINEL-ERROR","isRateLimited":true,"isDegraded":true,"sessionResetText":"SENTINEL-RESET"}"#))
    let windows = try #require(full.reading?.windows)
    #expect(windows.map(\.id) == ["session", "weekly_scoped"])
    #expect(windows.map(\.usedPercent) == [21, 0])
    #expect(windows.allSatisfy { $0.resetsAt == nil && !$0.notStarted })
    #expect(windows[1].label.count == 24 && windows[1].label.hasSuffix("…"))
    #expect(windows[1].shortLabel.count == 8)
    #expect(full.reading?.source == .claudeOAuth)
    #expect(full.reading?.dataTime == Date(timeIntervalSince1970: 1_765_081_500))
    #expect(full.issue == nil && full.lastSuccess == nil && full.lastAttempt == nil && full.backoff == BackoffState())
    #expect(!String(decoding: try JSONEncoder().encode(full), as: UTF8.self).contains("SENTINEL"))

    let later = Date(timeIntervalSince1970: 1_765_081_600)
    #expect(state(#"{"weekAllPercent":14,"fetchedAt":786774300}"#, lastUpdated: later)?.reading?.dataTime == later, "上次成功时间优先")
    #expect(state(#"{"weekAllPercent":14,"fetchedAt":"x"}"#)?.reading?.dataTime == referenceNow, "两个时间都没有时取当前时刻")
    #expect(state(#"{"weekScopedPercent":6}"#)?.reading?.windows.map(\.label) == ["单模型"])
}

@Test func migrateUsageCacheWritesDecodableStateAndAlwaysRemovesLegacyKeys() throws {
    let snapshot = try Data(contentsOf: unitFixtureURL("legacy/cached_usage_v1.json"))
    let stateKey = AgentState.storageKey(.claude)
    func legacyKeysRemoved(_ suite: TestSuite) -> Bool {
        suite.defaults.object(forKey: LegacyMigration.snapshotKey) == nil && suite.defaults.object(forKey: LegacyMigration.lastUpdatedKey) == nil
    }

    do {    // 正常迁移：写入的状态可被默认解码器读回，且不含旧快照里的响应体
        let suite = TestSuite(); defer { suite.remove() }
        suite.defaults.set(snapshot, forKey: LegacyMigration.snapshotKey)
        suite.defaults.set("not a date", forKey: LegacyMigration.lastUpdatedKey)
        LegacyMigration.migrateUsageCache(defaults: suite.defaults, now: referenceNow)
        let written = try #require(suite.defaults.data(forKey: stateKey))
        #expect(!String(decoding: written, as: UTF8.self).contains("SENTINEL"))
        let state = try JSONDecoder().decode(AgentState.self, from: written)
        #expect(state == LegacyMigration.claudeState(fromV1Snapshot: snapshot, lastUpdated: nil, now: referenceNow))
        #expect(state.reading?.dataTime == Date(timeIntervalSince1970: 1_765_081_500), "上次成功时间不是日期对象时改用快照时间")
        #expect(state.reading?.windows.map(\.usedPercent) == [20, 14, 6])
        #expect(legacyKeysRemoved(suite))
        // 再次调用：旧键已不存在，已写入的状态不变
        LegacyMigration.migrateUsageCache(defaults: suite.defaults, now: referenceNow.addingTimeInterval(60))
        #expect(suite.defaults.data(forKey: stateKey) == written)
    }
    do {    // 旧键存的不是 Data：不写入，旧键仍删除
        let suite = TestSuite(); defer { suite.remove() }
        suite.defaults.set("SENTINEL-RAW", forKey: LegacyMigration.snapshotKey)
        suite.defaults.set(referenceNow, forKey: LegacyMigration.lastUpdatedKey)
        LegacyMigration.migrateUsageCache(defaults: suite.defaults, now: referenceNow)
        #expect(suite.defaults.object(forKey: stateKey) == nil)
        #expect(legacyKeysRemoved(suite))
    }
    do {    // 新状态键已被占用（即使内容无法解码）：不覆盖
        let suite = TestSuite(); defer { suite.remove() }
        suite.defaults.set("occupied", forKey: stateKey)
        suite.defaults.set(snapshot, forKey: LegacyMigration.snapshotKey)
        LegacyMigration.migrateUsageCache(defaults: suite.defaults, now: referenceNow)
        #expect(suite.defaults.string(forKey: stateKey) == "occupied")
        #expect(legacyKeysRemoved(suite))
    }
    do {    // 没有任何旧数据：什么都不写
        let suite = TestSuite(); defer { suite.remove() }
        LegacyMigration.migrateUsageCache(defaults: suite.defaults, now: referenceNow)
        #expect(suite.defaults.object(forKey: stateKey) == nil)
    }
}

@Test func purgeTargetsAreExactlyTheEightFixedPaths() {
    let library = URL(fileURLWithPath: "/tmp/UsageCore 单测 不存在/Library", isDirectory: true)
    let relative = LegacyHTTPCachePurge.targets(libraryDirectory: library, bundleID: "a.b").map { String($0.path.dropFirst(library.path.count + 1)) }
    #expect(relative == ["Caches/a.b/Cache.db", "Caches/a.b/Cache.db-shm", "Caches/a.b/Cache.db-wal", "Caches/a.b/fsCachedData",
                         "HTTPStorages/a.b/httpstorages.sqlite", "HTTPStorages/a.b/httpstorages.sqlite-shm",
                         "HTTPStorages/a.b/httpstorages.sqlite-wal", "HTTPStorages/a.b.binarycookies"])
}

@Test func purgeMarksDoneWhenNothingExistsAndThenNeverTouchesFiles() {
    let suite = TestSuite(); defer { suite.remove() }
    let lib = TestLibrary(); defer { lib.remove() }
    #expect(lib.purge(suite) == [])
    #expect(suite.defaults.bool(forKey: LegacyHTTPCachePurge.doneKey), "没有旧文件也记为完成，之后不再检查")
    let recreated = lib.library.appendingPathComponent("Caches/\(bundleID)/Cache.db")
    lib.put(recreated)
    #expect(lib.purge(suite) == [])
    #expect(lib.present(recreated))
}

@Test func purgeRejectsBundleIDsThatAreNotASinglePathComponent() {
    let suite = TestSuite(); defer { suite.remove() }
    let lib = TestLibrary(); defer { lib.remove() }
    // 这些 bundle id 若被拼进路径，清单会指到 Caches、HTTPStorages 两个目录之外
    let victims = ["Cache.db", "Caches/Cache.db", "Caches/x/y/Cache.db", "Caches/y/Cache.db", "HTTPStorages/x/y/httpstorages.sqlite"]
        .map { lib.library.appendingPathComponent($0) }
    victims.forEach(lib.put)
    for unsafe in ["..", ".", "x/y", "../Caches/y", "/", "a\0b"] {
        #expect(lib.purge(suite, id: unsafe) == [], "bundle id \(unsafe.debugDescription)")
    }
    #expect(victims.allSatisfy(lib.present))
    #expect(suite.defaults.object(forKey: LegacyHTTPCachePurge.doneKey) == nil)
}

@Test func purgeDoesNotFollowSymbolicLinksOutOfLibrary() throws {
    let suite = TestSuite(); defer { suite.remove() }
    let lib = TestLibrary(); defer { lib.remove() }
    let fm = FileManager.default

    // ① 上级目录 Caches/<bid> 是指向外部目录的符号链接：其中的同名文件不得被删
    let outsideCache = lib.outside.appendingPathComponent("Cache.db")
    lib.put(outsideCache)
    try fm.createDirectory(at: lib.library.appendingPathComponent("Caches"), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: lib.library.appendingPathComponent("Caches/\(bundleID)"), withDestinationURL: lib.outside)
    // ② fsCachedData 这一级无法同时存在于符号链接目录下，改在 HTTPStorages 侧验证：清单内的悬空符号链接只删链接
    let dangling = lib.library.appendingPathComponent("HTTPStorages/\(bundleID)/httpstorages.sqlite-wal")
    try fm.createDirectory(at: dangling.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: dangling, withDestinationURL: lib.outside.appendingPathComponent("missing"))
    let cookies = lib.library.appendingPathComponent("HTTPStorages/\(bundleID).binarycookies")
    lib.put(cookies)

    let removed = lib.purge(suite)
    #expect(removed.map(\.path) == [dangling.path, cookies.path])
    #expect(lib.present(outsideCache), "不得沿上级目录的符号链接删到 Library 之外")
    #expect(lib.present(lib.library.appendingPathComponent("Caches/\(bundleID)")), "符号链接目录本身保留")
    #expect(suite.defaults.object(forKey: LegacyHTTPCachePurge.doneKey) == nil, "仍有清单项未清除，不记为完成")
}

@Test func purgeRemovesDirectoryTargetWithoutTouchingLinkedFilesOutside() throws {
    let suite = TestSuite(); defer { suite.remove() }
    let lib = TestLibrary(); defer { lib.remove() }
    let outsideFile = lib.outside.appendingPathComponent("keep.txt")
    lib.put(outsideFile)
    let blobs = lib.library.appendingPathComponent("Caches/\(bundleID)/fsCachedData")
    lib.put(blobs.appendingPathComponent("nested/blob"))
    try FileManager.default.createSymbolicLink(at: blobs.appendingPathComponent("link-to-dir"), withDestinationURL: lib.outside)
    try FileManager.default.createSymbolicLink(at: blobs.appendingPathComponent("link-to-file"), withDestinationURL: outsideFile)

    #expect(lib.purge(suite).map(\.path) == [blobs.path])
    #expect(!lib.present(blobs))
    #expect(lib.present(outsideFile), "目录内的符号链接只删链接，目标保留")
    #expect(lib.present(blobs.deletingLastPathComponent()), "所在目录保留")
    #expect(suite.defaults.bool(forKey: LegacyHTTPCachePurge.doneKey))
}

@Test func purgeRetriesNextTimeWhenAnItemCannotBeRemoved() throws {
    let suite = TestSuite(); defer { suite.remove() }
    let lib = TestLibrary(); defer { lib.remove() }
    let fm = FileManager.default
    let lockedDirectory = lib.library.appendingPathComponent("Caches/\(bundleID)")
    let stuck = lockedDirectory.appendingPathComponent("Cache.db")
    let removable = lib.library.appendingPathComponent("HTTPStorages/\(bundleID)/httpstorages.sqlite")
    lib.put(stuck)
    lib.put(removable)
    // 所在目录只读时删不掉其中的文件
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDirectory.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDirectory.path) }

    #expect(lib.purge(suite).map(\.path) == [removable.path], "只返回确实删掉的项")
    #expect(lib.present(stuck))
    #expect(suite.defaults.object(forKey: LegacyHTTPCachePurge.doneKey) == nil)

    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDirectory.path)
    #expect(lib.purge(suite).map(\.path) == [stuck.path])
    #expect(suite.defaults.bool(forKey: LegacyHTTPCachePurge.doneKey))
}
