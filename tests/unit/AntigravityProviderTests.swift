// Antigravity 数据源白盒单测（INTERFACE 3.8）：发现文件解析与筛选、额度解析边界、请求格式、取数流程、进程存活判定。
// 只用夹具、临时目录与注入的假 transport；不读真实 ~/.gemini，不连接本机 language server，不探测其他进程。
import Testing
import Foundation
@testable import UsageCore

private let referenceNow = Date(timeIntervalSince1970: 1_797_049_500)   // 2026-12-12T04:25:00Z
private let sentinelToken = "SENTINEL-CSRF-0000-0000-000000000000"

private func fixtureData(_ rel: String) -> Data { try! Data(contentsOf: unitFixtureURL(rel)) }

private func hubJSON(pid: Any = 60105, port: Any = 64413, token: Any? = sentinelToken) -> Data {
    var object: [String: Any] = ["pid": pid, "httpPort": port, "httpsPort": 64412, "lsVersion": "2.39.0"]
    if let token { object["csrfToken"] = token }
    return try! JSONSerialization.data(withJSONObject: object)
}

private func windows(_ json: String) -> [String]? { windows(Data(json.utf8)) }
private func windows(_ data: Data) -> [String]? {
    guard case .success(let parsed) = AntigravityProvider.parseQuota(data) else { return nil }
    return parsed.map { window in
        let reset = window.resetsAt.map { String(Int($0.timeIntervalSince1970)) } ?? "nil"
        return "\(window.id)|\(window.label)|\(window.shortLabel)|\(window.usedPercent)|\(reset)|\(window.notStarted)"
    }
}
/// 单组、给定 bucket 列表的响应。
private func oneGroup(_ buckets: String, name: String? = "Gemini Models") -> String {
    let displayName = name.map { #""displayName":"\#($0)","# } ?? ""
    return #"{"response":{"groups":[{\#(displayName)"buckets":[\#(buckets)]}]}}"#
}

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    func record(_ request: URLRequest) { lock.withLock { sent.append(request) } }
    var requests: [URLRequest] { lock.withLock { sent } }
}

private func okResponse() -> HTTPResponse { HTTPResponse(status: 200, headers: [:], body: fixtureData("antigravity/quota_ok.json")) }

private func makeTempHome() -> (home: URL, daemon: URL) {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore 单测 \(UUID().uuidString)", isDirectory: true)
    let daemon = home.appendingPathComponent(".gemini/antigravity/daemon")
    try! FileManager.default.createDirectory(at: daemon, withIntermediateDirectories: true)
    return (home, daemon)
}
private func write(_ data: Data, to url: URL, age: TimeInterval) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
    try! FileManager.default.setAttributes([.modificationDate: referenceNow - age], ofItemAtPath: url.path)
}

// MARK: 发现文件

@Test func hubFileRequiresValidPidPortAndToken() {
    func parse(_ data: Data) -> AntigravityEndpoint? { AntigravityProvider.parseHubFile(data, modified: referenceNow) }
    let expected = AntigravityEndpoint(pid: 60105, httpPort: 64413, csrfToken: sentinelToken, modified: referenceNow)

    #expect(parse(fixtureData("antigravity/hub_ok.json")) == expected)
    #expect(parse(fixtureData("antigravity/hub_no_token.json")) == nil)
    #expect(parse(hubJSON(port: 1))?.httpPort == 1)
    #expect(parse(hubJSON(port: 65535))?.httpPort == 65535)
    #expect(parse(hubJSON(pid: Int(Int32.max)))?.pid == Int32.max)

    #expect(parse(hubJSON(pid: 0)) == nil)
    #expect(parse(hubJSON(pid: -1)) == nil)
    #expect(parse(hubJSON(pid: Int(Int32.max) + 1)) == nil, "放不进 pid_t")
    #expect(parse(hubJSON(pid: 1.5)) == nil)
    #expect(parse(hubJSON(pid: "60105")) == nil)
    #expect(parse(hubJSON(pid: true)) == nil)
    #expect(parse(hubJSON(port: 0)) == nil)
    #expect(parse(hubJSON(port: 65536)) == nil)
    #expect(parse(hubJSON(port: "64413")) == nil)
    #expect(parse(hubJSON(token: "")) == nil)
    #expect(parse(hubJSON(token: 12345)) == nil)
    #expect(parse(Data("[1,2]".utf8)) == nil)
    #expect(parse(Data(#"{"pid":60105,"httpPort":64413,"csrfTo"#.utf8)) == nil, "写到一半的文件")
    #expect(parse(Data()) == nil)
}

@Test func endpointDescriptionNeverContainsToken() throws {
    let endpoint = try #require(AntigravityProvider.parseHubFile(fixtureData("antigravity/hub_ok.json"), modified: referenceNow))
    #expect(String(describing: endpoint) == "AntigravityEndpoint(pid: 60105, port: 64413)")
    #expect("\(endpoint)" == "AntigravityEndpoint(pid: 60105, port: 64413)")
    #expect(!String(reflecting: endpoint).contains("SENTINEL"))
    #expect(!"\([endpoint])".contains("SENTINEL"))
    #expect(!"\(Optional(endpoint) as Any)".contains("SENTINEL"))
}

@Test func discoverKeepsNewestLiveHubFileOfTopLevelOnly() {
    let (home, daemon) = makeTempHome()
    defer { try? FileManager.default.removeItem(at: home) }
    func discover(alive: Set<Int32>) -> Int? {
        AntigravityProvider.discover(daemonDirectory: daemon, isAlive: { alive.contains($0) })?.httpPort
    }

    #expect(discover(alive: [1, 2, 3]) == nil, "空目录")
    #expect(AntigravityProvider.discover(daemonDirectory: home.appendingPathComponent("missing"), isAlive: { _ in true }) == nil)

    write(hubJSON(pid: 1, port: 5001), to: daemon.appendingPathComponent("hub_old.json"), age: 300)
    write(hubJSON(pid: 2, port: 5002), to: daemon.appendingPathComponent("hub_mid.json"), age: 100)
    write(hubJSON(pid: 3, port: 5003), to: daemon.appendingPathComponent("hub_new.json"), age: 10)
    // 以下都不得被采用：文件名不匹配、位于子目录、同名目录、内容非法、超过大小上限
    write(hubJSON(pid: 2, port: 6001), to: daemon.appendingPathComponent("other.json"), age: 1)
    write(hubJSON(pid: 2, port: 6002), to: daemon.appendingPathComponent("hub_x.json.bak"), age: 1)
    write(hubJSON(pid: 2, port: 6003), to: daemon.appendingPathComponent("xhub_y.json"), age: 1)
    write(hubJSON(pid: 2, port: 6004), to: daemon.appendingPathComponent("sub/hub_z.json"), age: 1)
    try! FileManager.default.createDirectory(at: daemon.appendingPathComponent("hub_dir.json"), withIntermediateDirectories: true)
    write(hubJSON(pid: 2, port: 6005, token: nil), to: daemon.appendingPathComponent("hub_bad.json"), age: 1)
    var oversized = hubJSON(pid: 2, port: 6006)
    oversized.append(Data(repeating: UInt8(ascii: " "), count: AntigravityProvider.maxHubFileBytes))
    write(oversized, to: daemon.appendingPathComponent("hub_big.json"), age: 1)

    #expect(discover(alive: [1, 2, 3]) == 5003)
    #expect(discover(alive: [1, 2]) == 5002, "最新的进程已退出时取次新的")
    #expect(discover(alive: [1]) == 5001)
    #expect(discover(alive: []) == nil)

    let endpoint = AntigravityProvider.discover(daemonDirectory: daemon, isAlive: { $0 == 2 })
    #expect(endpoint == AntigravityEndpoint(pid: 2, httpPort: 5002, csrfToken: sentinelToken, modified: referenceNow - 100))
}

// MARK: 额度解析

@Test func quotaFixturesParseInGroupThenWindowOrder() {
    let expected = ["gemini-5h|Gemini 5h|G5h|6|1797061875|false", "gemini-weekly|Gemini 周|G周|98|1797132057|false",
                    "3p-5h|Claude and GPT 5h|C5h|0|nil|true", "3p-weekly|Claude and GPT 周|C周|0|nil|true"]
    #expect(windows(fixtureData("antigravity/quota_ok.json")) == expected)
    #expect(windows(fixtureData("antigravity/quota_flat_groups.json")) == expected)
    #expect(windows(fixtureData("antigravity/quota_disabled.json")) == expected.filter { !$0.hasPrefix("gemini-weekly") })
    #expect(AntigravityProvider.parseQuota(fixtureData("antigravity/quota_empty.json")) == .failure(.unparseable))
}

@Test func quotaRejectsResponsesWithoutUsableWindows() {
    for json in ["", "not json", "[]", "{}", #"{"response":{}}"#, #"{"response":{"groups":null}}"#, #"{"groups":[]}"#,
                 #"{"groups":"x"}"#, #"{"groups":[1,"a",null]}"#, #"{"groups":[{"displayName":"G"}]}"#,
                 oneGroup(""), oneGroup(#"{"bucketId":"a","window":"5h"}"#),
                 oneGroup(#"{"bucketId":"a","window":"5h","remainingFraction":"0.5"}"#),
                 oneGroup(#"{"bucketId":"a","window":"5h","remainingFraction":true}"#),
                 oneGroup(#"{"bucketId":"a","remainingFraction":0.5}"#),
                 oneGroup(#"{"bucketId":"a","window":"5h","remainingFraction":0.5,"disabled":true}"#)] {
        #expect(AntigravityProvider.parseQuota(Data(json.utf8)) == .failure(.unparseable), "输入 \(json)")
    }
    // response 存在但没有 groups 时取顶层
    #expect(windows(#"{"response":{"description":"x"},"groups":[{"displayName":"A","buckets":[{"bucketId":"a","window":"5h","remainingFraction":0.5}]}]}"#)
            == ["a|A 5h|A5h|50|nil|false"])
}

@Test func quotaPercentRoundingClampAndNotStarted() {
    func one(_ fields: String) -> String? { windows(oneGroup(#"{"bucketId":"b","window":"5h",\#(fields)}"#))?.first }

    #expect(one(#""remainingFraction":0.995"#) == "b|Gemini 5h|G5h|1|nil|false", "0.5% 进位为 1")
    #expect(one(#""remainingFraction":0.996"#) == "b|Gemini 5h|G5h|0|nil|false")
    #expect(one(#""remainingFraction":0"#) == "b|Gemini 5h|G5h|100|nil|false")
    #expect(one(#""remainingFraction":-3"#) == "b|Gemini 5h|G5h|100|nil|false")
    #expect(one(#""remainingFraction":7"#) == "b|Gemini 5h|G5h|0|nil|true")
    // 有重置时间即已开始计时；重置时间无法解析时没有重置时间，也不算未开始
    #expect(one(#""remainingFraction":1,"resetTime":"2026-12-12T07:51:15Z""#) == "b|Gemini 5h|G5h|0|1797061875|false")
    #expect(one(#""remainingFraction":1,"resetTime":"soon""#) == "b|Gemini 5h|G5h|0|nil|false")
    #expect(one(#""remainingFraction":1,"resetTime":null"#) == "b|Gemini 5h|G5h|0|nil|true")
    // disabled 只认布尔 true
    #expect(one(#""remainingFraction":0.5,"disabled":false"#) == "b|Gemini 5h|G5h|50|nil|false")
    #expect(one(#""remainingFraction":0.5,"disabled":1"#) == "b|Gemini 5h|G5h|50|nil|false")
}

@Test func quotaIdsFallBackToGroupAndWindowNames() {
    #expect(windows(oneGroup(#"{"window":"weekly","displayName":"Weekly Limit","remainingFraction":0.5}"#)) == ["Gemini Models.weekly|Gemini 周|G周|50|nil|false"])
    #expect(windows(oneGroup(#"{"displayName":"Burst","remainingFraction":0.5}"#)) == ["Gemini Models.Burst|Gemini Burst|GBurst|50|nil|false"])
    #expect(windows(oneGroup(#"{"bucketId":"","window":"daily","remainingFraction":0.5}"#)) == ["Gemini Models.daily|Gemini 日|G日|50|nil|false"])
    // 组名缺失时按组序号命名
    #expect(windows(oneGroup(#"{"window":"5h","remainingFraction":0.5}"#, name: nil)) == ["Group1.5h|Group1 5h|G5h|50|nil|false"])
    // 同一个 id 出现多次时依次编号，保证本家内唯一
    #expect(windows(oneGroup(#"{"bucketId":"x","window":"5h","remainingFraction":0.5},{"bucketId":"x","window":"5h","remainingFraction":0.25},{"bucketId":"x","window":"weekly","remainingFraction":0.5}"#))
            == ["x|Gemini 5h|G5h|50|nil|false", "x.2|Gemini 5h|G5h|75|nil|false", "x.3|Gemini 周|G周|50|nil|false"])
}

@Test func groupPrefixesStayDistinctAndWindowsSortStably() {
    func bucket(_ id: String, _ window: String) -> String { #"{"bucketId":"\#(id)","window":"\#(window)","remainingFraction":0.5}"# }
    func group(_ name: String, _ buckets: [String]) -> String { #"{"displayName":"\#(name)","buckets":[\#(buckets.joined(separator: ","))]}"# }
    let json = #"{"groups":["# + [
        group("Gemini Models", [bucket("a1", "yearly"), bucket("a2", "weekly"), bucket("a3", "monthly"), bucket("a4", "daily"), bucket("a5", "5h")]),
        group("gemma models", [bucket("b", "5h")]),
        group("Germ Models", [bucket("c", "5h")]),
        group("G", [bucket("d", "5h")]),
        group("Models", [bucket("e", "5h")]),
        group(" Models", [bucket("f", "5h")]),
        group("思考 Models", [bucket("g", "5h")]),
    ].joined(separator: ",") + "]}"

    #expect(windows(json) == [
        "a5|Gemini 5h|G5h|50|nil|false", "a4|Gemini 日|G日|50|nil|false", "a2|Gemini 周|G周|50|nil|false",
        "a1|Gemini yearly|Gyearly|50|nil|false", "a3|Gemini monthly|Gmonthly|50|nil|false",
        "b|gemma 5h|Ge5h|50|nil|false",
        "c|Germ 5h|G35h|50|nil|false",
        "d|G 5h|G45h|50|nil|false",
        "e|Models 5h|M5h|50|nil|false",
        "f| Models 5h| 5h|50|nil|false",
        "g|思考 5h|思5h|50|nil|false",
    ])
}

@Test func mixedGroupsCombinePrefixClashSortingClampAndNonASCIINames() {
    let json = #"""
    {"response":{"groups":[
     {"displayName":"Gemini Models","buckets":[
       {"bucketId":"g-w","window":"weekly","remainingFraction":0.5,"resetTime":"2026-12-13T03:20:57Z"},
       {"bucketId":"g-m","window":"monthly","remainingFraction":0.25},
       {"bucketId":"g-d","window":"daily","remainingFraction":0.75},
       {"bucketId":"g-5","window":"5h","remainingFraction":1.5},
       {"bucketId":"g-x","displayName":"Burst","remainingFraction":0.9}]},
     {"displayName":"gemma models","buckets":[{"bucketId":"ge-5","window":"5h","remainingFraction":-0.2,"resetTime":"2026-12-12T07:51:15Z"}]},
     {"displayName":"Germ Models","buckets":[{"bucketId":"gr-5","window":"5h","remainingFraction":0.5}]},
     {"displayName":"思考 Models","buckets":[{"bucketId":"zh-5","window":"5h","remainingFraction":0.5}]}]}}
    """#
    #expect(windows(json) == [
        "g-5|Gemini 5h|G5h|0|nil|true", "g-d|Gemini 日|G日|25|nil|false", "g-w|Gemini 周|G周|50|1797132057|false",
        "g-m|Gemini monthly|Gmonthly|75|nil|false", "g-x|Gemini Burst|GBurst|10|nil|false",
        "ge-5|gemma 5h|Ge5h|100|1797061875|false", "gr-5|Germ 5h|G35h|50|nil|false", "zh-5|思考 5h|思5h|50|nil|false",
    ])
}

// MARK: 请求

@Test func fetchQuotaSendsOneLocalRPCAndMapsFailures() async {
    let endpoint = AntigravityEndpoint(pid: 60105, httpPort: 64413, csrfToken: sentinelToken, modified: referenceNow)
    func fetch(_ reply: @escaping @Sendable () throws -> HTTPResponse) async -> (Result<AgentReading, AgentIssue>, [URLRequest]) {
        let log = RequestLog()
        let result = await AntigravityProvider.fetchQuota(endpoint: endpoint, transport: { request in
            log.record(request)
            return try reply()
        }, now: referenceNow)
        return (result, log.requests)
    }

    let (result, sent) = await fetch { okResponse() }
    guard case .success(let reading) = result else { Issue.record("应成功"); return }
    #expect(reading.source == .antigravityLocal)
    #expect(reading.dataTime == referenceNow)
    #expect(reading.windows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"])
    #expect(reading.balance == nil && reading.platform == nil)
    // token 不进入读数的编码结果与描述
    let encoded = String(decoding: try! JSONEncoder().encode(reading), as: UTF8.self)
    #expect(!encoded.contains("SENTINEL") && !String(describing: reading).contains("SENTINEL"))

    #expect(sent.count == 1)
    let request = sent[0]
    #expect(request.url?.absoluteString == "http://127.0.0.1:64413/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")
    #expect(request.url?.host == "127.0.0.1")
    #expect(request.httpMethod == "POST")
    #expect(request.timeoutInterval == 20)
    #expect(request.allHTTPHeaderFields == ["Content-Type": "application/json", "x-codeium-csrf-token": sentinelToken])
    #expect(request.httpBody == Data(#"{"forceRefresh":true}"#.utf8))

    // 只有"端口无人监听"判为未运行
    #expect(await fetch { throw URLError(.cannotConnectToHost) }.0 == .failure(.notRunning))
    #expect(await fetch { throw NSError(domain: NSURLErrorDomain, code: -1004) }.0 == .failure(.notRunning))
    #expect(await fetch { throw NSError(domain: "other", code: -1004) }.0 == .failure(.network(code: 0)))
    #expect(await fetch { throw URLError(.timedOut) }.0 == .failure(.network(code: -1001)))
    #expect(await fetch { throw URLError(.networkConnectionLost) }.0 == .failure(.network(code: -1005)))
    #expect(await fetch { throw URLError(.appTransportSecurityRequiresSecureConnection) }.0 == .failure(.network(code: -1022)))

    #expect(await fetch { HTTPResponse(status: 401, headers: [:], body: Data()) }.0 == .failure(.unauthorized))
    #expect(await fetch { HTTPResponse(status: 403, headers: [:], body: Data()) }.0 == .failure(.unauthorized))
    #expect(await fetch { HTTPResponse(status: 429, headers: ["retry-after": "30"], body: Data()) }.0 == .failure(.rateLimited(retryAfter: 30)))
    #expect(await fetch { HTTPResponse(status: 500, headers: [:], body: Data(sentinelToken.utf8)) }.0 == .failure(.httpStatus(500)))
    #expect(await fetch { HTTPResponse(status: 200, headers: [:], body: Data("{}".utf8)) }.0 == .failure(.unparseable))
}

// MARK: 取数流程

@Test func fetcherReportsNotRunningBeforeBackoffAndSendsNothing() async {
    let (home, daemon) = makeTempHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let log = RequestLog()
    func run(alive: Set<Int32>, backoffUntil: Date? = nil) async -> FetchOutcome {
        let fetcher = AntigravityProvider.makeFetcher(homeDirectory: home, transport: { request in
            log.record(request)
            return okResponse()
        }, isProcessAlive: { alive.contains($0) })
        return await fetcher(FetchContext(now: referenceNow, previous: nil, backoffUntil: backoffUntil))
    }

    #expect(await run(alive: [60105]) == FetchOutcome(reading: nil, issue: .notRunning), "没有发现文件")
    write(fixtureData("antigravity/hub_ok.json"), to: daemon.appendingPathComponent("hub_main.json"), age: 60)
    #expect(await run(alive: []) == FetchOutcome(reading: nil, issue: .notRunning), "进程已退出")
    #expect(await run(alive: [], backoffUntil: referenceNow + 300) == FetchOutcome(reading: nil, issue: .notRunning), "未运行优先于退避")
    #expect(await run(alive: [60105], backoffUntil: referenceNow + 300) == FetchOutcome(reading: nil, issue: .backoff(until: referenceNow + 300)))
    #expect(log.requests.isEmpty)

    let outcome = await run(alive: [60105])
    #expect(outcome.issue == nil)
    #expect(outcome.reading?.source == .antigravityLocal)
    #expect(log.requests.map { $0.url?.port } == [64413])
    let encoded = String(decoding: try! JSONEncoder().encode(outcome.reading), as: UTF8.self)
    #expect(!encoded.contains("SENTINEL") && !String(describing: outcome).contains("SENTINEL"))
}

@Test func fetcherRetriesOnceOnlyWhenPortOrTokenChangedAfterUnauthorized() async {
    let (home, daemon) = makeTempHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let hub = daemon.appendingPathComponent("hub_main.json")

    /// 第一次请求回 401，并在回包前执行 onFirstRequest（模拟 Antigravity 此时重启并改写发现文件）。
    func run(onFirstRequest: @escaping @Sendable () -> Void, retryStatus: Int = 200) async -> (FetchOutcome, [URLRequest]) {
        write(hubJSON(pid: 60105, port: 5001, token: "token-A"), to: hub, age: 60)
        let log = RequestLog()
        let fetcher = AntigravityProvider.makeFetcher(homeDirectory: home, transport: { request in
            log.record(request)
            if log.requests.count == 1 {
                onFirstRequest()
                return HTTPResponse(status: 401, headers: [:], body: Data())
            }
            return retryStatus == 200 ? okResponse() : HTTPResponse(status: retryStatus, headers: [:], body: Data())
        }, isProcessAlive: { $0 == 60105 || $0 == 60200 })
        let outcome = await fetcher(FetchContext(now: referenceNow, previous: nil, backoffUntil: nil))
        return (outcome, log.requests)
    }
    func target(_ request: URLRequest) -> String { "\(request.url?.port ?? 0)/\(request.value(forHTTPHeaderField: "x-codeium-csrf-token") ?? "")" }

    var (outcome, sent) = await run(onFirstRequest: {})
    #expect(outcome == FetchOutcome(reading: nil, issue: .unauthorized), "发现文件未变")
    #expect(sent.map(target) == ["5001/token-A"])

    (outcome, sent) = await run(onFirstRequest: { write(hubJSON(pid: 60105, port: 5001, token: "token-A"), to: hub, age: 1) })
    #expect(outcome == FetchOutcome(reading: nil, issue: .unauthorized), "只有修改时间变化不算变化")
    #expect(sent.count == 1)

    (outcome, sent) = await run(onFirstRequest: { write(hubJSON(pid: 60200, port: 5002, token: "token-A"), to: hub, age: 1) })
    #expect(outcome.issue == nil && outcome.reading != nil, "端口变化后重试")
    #expect(sent.map(target) == ["5001/token-A", "5002/token-A"])

    (outcome, sent) = await run(onFirstRequest: { write(hubJSON(pid: 60105, port: 5001, token: "token-B"), to: hub, age: 1) })
    #expect(outcome.issue == nil && outcome.reading != nil, "token 变化后重试")
    #expect(sent.map(target) == ["5001/token-A", "5001/token-B"])

    (outcome, sent) = await run(onFirstRequest: { write(hubJSON(pid: 60105, port: 5001, token: "token-B"), to: hub, age: 1) }, retryStatus: 401)
    #expect(outcome == FetchOutcome(reading: nil, issue: .unauthorized), "重试仍 401 时不再重试")
    #expect(sent.count == 2)

    (outcome, sent) = await run(onFirstRequest: { try? FileManager.default.removeItem(at: hub) })
    #expect(outcome == FetchOutcome(reading: nil, issue: .unauthorized), "重新发现失败时保留原结果")
    #expect(sent.count == 1)
}

// MARK: 进程存活判定

@Test func languageServerExecutableNameCheck() {
    #expect(AntigravityProvider.isLanguageServerExecutable(path: "/Applications/Antigravity.app/Contents/Resources/bin/language_server"))
    #expect(AntigravityProvider.isLanguageServerExecutable(path: "/x/language_server_macos_arm"))
    #expect(AntigravityProvider.isLanguageServerExecutable(path: "language_server"))
    #expect(!AntigravityProvider.isLanguageServerExecutable(path: "/x/language_server/helper"), "只看文件名，不看目录名")
    #expect(!AntigravityProvider.isLanguageServerExecutable(path: "/x/my_language_server"))
    #expect(!AntigravityProvider.isLanguageServerExecutable(path: "/x/Language_Server"))
    #expect(!AntigravityProvider.isLanguageServerExecutable(path: "/usr/bin/true"))
    #expect(!AntigravityProvider.isLanguageServerExecutable(path: ""))
}

@Test func liveIsAliveRejectsInvalidExitedAndUnrelatedProcesses() throws {
    #expect(!AntigravityProvider.liveIsAlive(0))
    #expect(!AntigravityProvider.liveIsAlive(-1))
    #expect(!AntigravityProvider.liveIsAlive(Int32.min))
    // 本测试进程存在，但可执行文件不是 language server
    #expect(kill(getpid(), 0) == 0)
    #expect(!AntigravityProvider.liveIsAlive(getpid()))

    // 本测试自己启动并已回收的子进程：pid 不再存在
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try child.run()
    child.waitUntilExit()
    #expect(!AntigravityProvider.liveIsAlive(child.processIdentifier))
}
