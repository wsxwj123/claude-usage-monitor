// 验收测试公共辅助：夹具定位、临时目录、独立 UserDefaults、可记录的假 transport / 钥匙串 / fetcher。
// 只经 INTERFACE.md 列出的公开类型调用 UsageCore；不读真实用户目录、不发真实网络请求。
import Testing
import Foundation
@testable import UsageCore

let T0 = Date(timeIntervalSince1970: 1797049500)          // 2026-12-12T04:25:00Z
let shanghai = TimeZone(identifier: "Asia/Shanghai")!
let utc = TimeZone(identifier: "UTC")!
let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
let orgA = "11111111-2222-4333-8444-555555555555"
let orgB = "99999999-8888-4777-8666-555555555555"

func at(_ unix: Double) -> Date { Date(timeIntervalSince1970: unix) }
func json(_ text: String) -> Data { Data(text.utf8) }

/// tests/ 目录（由 #filePath 回溯）。
func testsRoot(file: String = #filePath) -> URL {
    var url = URL(fileURLWithPath: file)
    while url.lastPathComponent != "tests" && url.path != "/" { url.deleteLastPathComponent() }
    return url
}
func fixtureURL(_ rel: String) -> URL { testsRoot().appendingPathComponent("fixtures").appendingPathComponent(rel) }
func fixture(_ rel: String) -> Data { try! Data(contentsOf: fixtureURL(rel)) }
func fixtureText(_ rel: String) -> String { String(decoding: fixture(rel), as: UTF8.self) }

/// 每个测试独立的临时目录；名字带空格与中文，顺带验证路径兼容性。
func makeTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("UsageCore 验收 \(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
func removeDir(_ url: URL) { try? FileManager.default.removeItem(at: url) }
func put(_ data: Data, _ url: URL, mtime: Date? = nil) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
    if let mtime { setMTime(url, mtime) }
}
func setMTime(_ url: URL, _ date: Date) {
    try! FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
}

/// 独立的 UserDefaults 套件，用完 remove()。
struct Suite {
    let name = "test.\(UUID().uuidString)"
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: name)! }
    func remove() { defaults.removePersistentDomain(forName: name) }
    /// 本套件持久域中所有值的文本化（用于"不含机密"断言）。
    func dumpText() -> String {
        let domain = defaults.persistentDomain(forName: name) ?? [:]
        return domain.map { key, value -> String in
            if let data = value as? Data { return key + "=" + String(decoding: data, as: UTF8.self) }
            return key + "=" + String(describing: value)
        }.joined(separator: "\n")
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    @discardableResult func mutate<R>(_ body: (inout Value) -> R) -> R {
        lock.lock(); defer { lock.unlock() }; return body(&value)
    }
}

/// 可记录请求的假 transport；handler 收到请求与本 transport 的第几次调用（从 1 起）。
final class FakeTransport: @unchecked Sendable {
    let requests = Locked<[URLRequest]>([])
    private let handler: @Sendable (URLRequest, Int) throws -> (Int, [String: String], Data)
    init(_ handler: @escaping @Sendable (URLRequest, Int) throws -> (Int, [String: String], Data)) { self.handler = handler }
    var transport: HTTPTransport {
        { [self] request in
            let n = requests.mutate { list -> Int in list.append(request); return list.count }
            let (status, headers, body) = try handler(request, n)
            return HTTPResponse(status: status, headers: headers, body: body)
        }
    }
    var count: Int { requests.get().count }
    static func failing() -> FakeTransport { FakeTransport { _, _ in throw URLError(.cannotConnectToHost) } }
}

/// 假钥匙串：handler 收到条目名与该条目第几次被读（从 1 起）。
final class FakeKeychain: @unchecked Sendable {
    let calls = Locked<[String]>([])
    private let handler: @Sendable (String, Int) -> KeychainLookup
    init(_ handler: @escaping @Sendable (String, Int) -> KeychainLookup) { self.handler = handler }
    var reader: KeychainReader {
        { [self] service in
            let n = calls.mutate { list -> Int in list.append(service); return list.filter { $0 == service }.count }
            return handler(service, n)
        }
    }
    static func empty() -> FakeKeychain { FakeKeychain { _, _ in .notFound } }
}

func makeEnv(home: URL, transport: FakeTransport, keychain: FakeKeychain = .empty(),
             alive: Set<Int32> = [], timeZone: TimeZone = shanghai) -> ProviderEnvironment {
    ProviderEnvironment(homeDirectory: home, transport: transport.transport, keychain: keychain.reader,
                        isAntigravityProcessAlive: { alive.contains($0) }, timeZone: timeZone)
}

/// 请求头（键名小写，便于与约定逐项比对）。
func headers(_ request: URLRequest) -> [String: String] {
    var out: [String: String] = [:]
    for (k, v) in request.allHTTPHeaderFields ?? [:] { out[k.lowercased()] = v }
    return out
}

/// 窗口的纯数据描述，用于断言（避免在期望值里调用被测初始化器）。
struct W: Equatable, Sendable, CustomStringConvertible {
    let id: String, label: String, short: String, pct: Int, reset: Double?, notStarted: Bool
    init(_ id: String, _ label: String, _ short: String, _ pct: Int, _ reset: Double? = nil, notStarted: Bool = false) {
        self.id = id; self.label = label; self.short = short; self.pct = pct; self.reset = reset; self.notStarted = notStarted
    }
    init(_ w: QuotaWindow) {
        self.init(w.id, w.label, w.shortLabel, w.usedPercent, w.resetsAt?.timeIntervalSince1970, notStarted: w.notStarted)
    }
    func make() -> QuotaWindow {
        QuotaWindow(id: id, label: label, shortLabel: short, usedPercent: pct, resetsAt: reset.map(at), notStarted: notStarted)
    }
    var description: String { "\(id)|\(label)|\(short)|\(pct)|\(reset.map { String($0) } ?? "nil")|\(notStarted)" }
}
func specs(_ windows: [QuotaWindow]) -> [W] { windows.map(W.init) }
func reading(_ ws: [W], _ source: DataSource, _ time: Date) -> AgentReading {
    AgentReading(windows: ws.map { $0.make() }, balance: nil, platform: nil, source: source, dataTime: time)
}

let claudeNew = [W("session", "5h", "5h", 20, 1797063600), W("weekly_all", "周", "周", 14, 1797390000),
                 W("weekly_scoped", "Fable", "Fable", 6, 1797390000)]
let claudeOld = [W("session", "5h", "5h", 18, 1797063600), W("weekly_all", "周", "周", 13, 1797390000),
                 W("weekly_scoped", "Fable", "Fable", 5, 1797390000)]

/// 可控 fetcher：记录收到的 FetchContext；gate 关闭时挂起，直到 open() 或任务被取消。
final class ProbeFetcher: @unchecked Sendable {
    let contexts = Locked<[FetchContext]>([])
    let sawCancel = Locked(false)
    private let gate = Locked<(closed: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, nil))
    private let outcome: @Sendable (Int) -> FetchOutcome
    init(_ outcome: @escaping @Sendable (Int) -> FetchOutcome) { self.outcome = outcome }
    var fetcher: AgentFetcher { { [self] context in await run(context) } }
    var callCount: Int { contexts.get().count }
    func close() { gate.mutate { $0.closed = true } }
    func open() {
        let waiter = gate.mutate { g -> CheckedContinuation<Void, Never>? in
            g.closed = false; let w = g.waiter; g.waiter = nil; return w
        }
        waiter?.resume()
    }
    private func run(_ context: FetchContext) async -> FetchOutcome {
        let n = contexts.mutate { list -> Int in list.append(context); return list.count }
        if gate.get().closed {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let resumeNow = gate.mutate { g -> Bool in
                        if g.closed { g.waiter = c; return false }
                        return true
                    }
                    if resumeNow { c.resume() }
                }
            } onCancel: {
                sawCancel.mutate { $0 = true }
                open()
            }
        }
        if Task.isCancelled { sawCancel.mutate { $0 = true } }
        return outcome(n)
    }
}

final class TestClock: @unchecked Sendable {
    private let time = Locked(T0)
    var now: @Sendable () -> Date { { [time] in time.get() } }
    func set(_ date: Date) { time.mutate { $0 = date } }
}

/// 轮询等待条件成立（最多约 5 秒），超时记一条失败。
@MainActor func waitUntil(_ what: String, _ condition: @MainActor () -> Bool) async {
    for _ in 0..<500 {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    Issue.record("等待超时：\(what)")
}
