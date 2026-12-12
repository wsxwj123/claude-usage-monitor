// Antigravity：本机服务发现、配额解析、请求格式与连接失败（INTERFACE 3.8）。
import Testing
import Foundation
@testable import UsageCore

let agCSRF = "SENTINEL-CSRF-0000-0000-000000000000"
let agOK = [W("gemini-5h", "Gemini 5h", "G5h", 6, 1797061875), W("gemini-weekly", "Gemini 周", "G周", 98, 1797132057),
            W("3p-5h", "Claude and GPT 5h", "C5h", 0, nil, notStarted: true),
            W("3p-weekly", "Claude and GPT 周", "C周", 0, nil, notStarted: true)]
let agPrefixQuota = json(#"""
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
"""#)

struct Hub: Sendable { let path: String; let pid: Int; let port: Int; var csrf: String? = agCSRF; let age: Double }
struct AGCase: Sendable, CustomTestStringConvertible {
    let name: String
    var hubs: [Hub] = [Hub(path: "hub_ok.json", pid: 60105, port: 64413, age: 300)]
    var alive: Set<Int32> = [60105]
    var quota: Data = fixture("antigravity/quota_ok.json")
    var status = 200
    var transportError: URLError.Code? = nil
    var backoff = false
    let expected: ParseExpect
    var port: Int? = 64413          // nil = 不应发请求
    var testDescription: String { name }
}
let agCases: [AGCase] = [
    .init(name: "正常_四个窗口按组与窗口排序", expected: .windows(agOK)),
    .init(name: "禁用的窗口不显示", quota: fixture("antigravity/quota_disabled.json"), expected: .windows(agOK.filter { $0.id != "gemini-weekly" })),
    .init(name: "分组位于顶层", quota: fixture("antigravity/quota_flat_groups.json"), expected: .windows(agOK)),
    .init(name: "前缀冲突、窗口排序、越界比例与中文组名", quota: agPrefixQuota, expected: .windows([
        W("g-5", "Gemini 5h", "G5h", 0, nil, notStarted: true), W("g-d", "Gemini 日", "G日", 25),
        W("g-w", "Gemini 周", "G周", 50, 1797132057), W("g-m", "Gemini monthly", "Gmonthly", 75),
        W("g-x", "Gemini Burst", "GBurst", 10), W("ge-5", "gemma 5h", "Ge5h", 100, 1797061875),
        W("gr-5", "Germ 5h", "G35h", 50), W("zh-5", "思考 5h", "思5h", 50)])),
    .init(name: "没有分组", quota: fixture("antigravity/quota_empty.json"), expected: .failure(.unparseable)),
    .init(name: "没有 hub 文件_未运行", hubs: [], expected: .failure(.notRunning), port: nil),
    .init(name: "hub 记录的进程已退出_未运行", alive: [], expected: .failure(.notRunning), port: nil),
    .init(name: "多个 hub 文件_取存活且最新的", hubs: [
        Hub(path: "hub_ok.json", pid: 60105, port: 64413, age: 300), Hub(path: "hub_b.json", pid: 70000, port: 50001, age: 100),
        Hub(path: "hub_c.json", pid: 80000, port: 50002, age: 10), Hub(path: "hub_d.json", pid: 70000, port: 50003, csrf: nil, age: 5),
        Hub(path: "other.json", pid: 70000, port: 40000, age: 1), Hub(path: "sub/hub_x.json", pid: 70000, port: 40001, age: 1)],
          alive: [60105, 70000], expected: .windows(agOK), port: 50001),
    .init(name: "hub 字段越界或为空_未运行", hubs: [
        Hub(path: "hub_1.json", pid: 60105, port: 0, age: 1), Hub(path: "hub_2.json", pid: 60105, port: 65536, age: 2),
        Hub(path: "hub_3.json", pid: 0, port: 64413, age: 3), Hub(path: "hub_4.json", pid: 60105, port: 64413, csrf: "", age: 4)],
          alive: [0, 60105], expected: .failure(.notRunning), port: nil),
    .init(name: "端口无人监听_未运行", transportError: .cannotConnectToHost, expected: .failure(.notRunning)),
    .init(name: "本机服务超时_网络错误", transportError: .timedOut, expected: .failure(.network(code: -1001))),
    .init(name: "401 且 hub 未变_不重试", status: 401, expected: .failure(.unauthorized)),
    .init(name: "HTTP 500", status: 500, expected: .failure(.httpStatus(500))),
    .init(name: "退避中_不发请求", backoff: true, expected: .failure(.backoff(until: T0 + 300)), port: nil),
]

@Test(arguments: agCases)
func Antigravity取数端到端_发现本机服务解析配额与连接失败(_ c: AGCase) async {
    let home = makeTempDir(); defer { removeDir(home) }
    let daemon = home.appendingPathComponent(".gemini/antigravity/daemon")
    try! FileManager.default.createDirectory(at: daemon, withIntermediateDirectories: true)
    for hub in c.hubs {
        var object: [String: Any] = ["pid": hub.pid, "httpPort": hub.port, "httpsPort": hub.port - 1, "lsVersion": "2.39.0"]
        if let csrf = hub.csrf { object["csrfToken"] = csrf }
        put(try! JSONSerialization.data(withJSONObject: object), daemon.appendingPathComponent(hub.path), mtime: T0 - hub.age)
    }
    let quota = c.quota, status = c.status, error = c.transportError
    let transport = FakeTransport { _, _ in
        if let error { throw URLError(error) }
        return (status, [:], status == 200 ? quota : Data())
    }
    let fetch = AntigravityProvider.makeFetcher(makeEnv(home: home, transport: transport, alive: c.alive))
    let outcome = await fetch(FetchContext(now: T0, previous: nil, backoffUntil: c.backoff ? T0 + 300 : nil))

    switch c.expected {
    case let .windows(ws): #expect(outcome == FetchOutcome(reading: reading(ws, .antigravityLocal, T0), issue: nil))
    case let .failure(issue): #expect(outcome == FetchOutcome(reading: nil, issue: issue))
    }
    let sent = transport.requests.get()
    #expect(sent.count == (c.port == nil ? 0 : 1))
    for request in sent {
        #expect(request.url?.absoluteString == "http://127.0.0.1:\(c.port ?? 0)\(AntigravityProvider.rpcPath)")
        #expect(request.httpMethod == "POST")
        #expect(request.timeoutInterval == 20)
        #expect(headers(request) == ["content-type": "application/json", "x-codeium-csrf-token": agCSRF])
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Bool]
        #expect(body == ["forceRefresh": true])
    }
}
