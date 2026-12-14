// HTTP 层与格式化白盒单测（INTERFACE 3.3、3.4）。网络请求全部由 URLProtocol 桩在进程内应答，不发真实请求。
import Testing
import Foundation
@testable import UsageCore

/// 按路径应答：/redirect 回 302 并通知重定向；/headers 回 200 带混合大小写的头；/fail 报连接失败；
/// 主机为 followed.invalid 表示重定向被跟随，回 200。
private final class UnitStubProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var recorded: [URL] = []
    static var seen: [URL] { lock.withLock { recorded } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        Self.lock.withLock { Self.recorded.append(url) }
        func respond(_ status: Int, _ headers: [String: String], _ body: String) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if url.host == "followed.invalid" { return respond(200, [:], "followed") }
        switch url.path {
        case "/redirect":
            let target = URL(string: "https://followed.invalid/x")!
            let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
            client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case "/headers":
            respond(429, ["Retry-After": " 574 ", "X-Mixed-CASE": "Value"], "body-文本")
        case "/fail":
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        default:
            respond(204, [:], "")
        }
    }
}

private func stubbedTransport() -> HTTPTransport {
    let configuration = HTTP.makeSessionConfiguration()
    configuration.protocolClasses = [UnitStubProtocol.self]
    return HTTP.makeTransport(configuration: configuration)
}

private func request(_ path: String) -> URLRequest {
    var request = URLRequest(url: URL(string: "https://unit-stub.invalid\(path)")!)
    request.timeoutInterval = 10
    return request
}

@Test(.timeLimit(.minutes(1)))
func transportReturns3xxWithoutFollowingRedirect() async throws {
    let response = try await stubbedTransport()(request("/redirect"))
    #expect(response.status == 302)
    #expect(response.headers["location"] == "https://followed.invalid/x")
    #expect(HTTP.classify(response) == .httpStatus(302))
    #expect(!UnitStubProtocol.seen.contains { $0.host == "followed.invalid" })
}

@Test(.timeLimit(.minutes(1)))
func transportLowercasesHeaderNamesAndPassesBodyThrough() async throws {
    let response = try await stubbedTransport()(request("/headers"))
    #expect(response.status == 429)
    #expect(response.headers["retry-after"] == " 574 ")
    #expect(response.headers["x-mixed-case"] == "Value")
    #expect(response.headers.keys.allSatisfy { $0 == $0.lowercased() })
    #expect(response.body == Data("body-文本".utf8))
    #expect(HTTP.classify(response) == .rateLimited(retryAfter: 574))

    let empty = try await stubbedTransport()(request("/empty"))
    #expect(empty.status == 204)
    #expect(empty.body.isEmpty)
    #expect(HTTP.classify(empty) == nil)
}

@Test(.timeLimit(.minutes(1)))
func transportFailureMapsToNetworkIssue() async {
    do {
        _ = try await stubbedTransport()(request("/fail"))
        Issue.record("应当抛出传输错误")
    } catch {
        #expect(HTTP.issue(for: error) == .network(code: -1004))
    }
}

@Test func liveSessionConfigurationIsEphemeralAndIndependentPerCall() {
    let first = HTTP.makeSessionConfiguration()
    first.protocolClasses = []
    first.httpAdditionalHeaders = ["X-Test": "1"]
    // 每次调用给出新的配置对象：调用方改动不影响下一次取得的配置
    let second = HTTP.makeSessionConfiguration()
    #expect(second.httpAdditionalHeaders == nil)
    #expect(second.protocolClasses?.isEmpty == false)
    #expect(second.urlCache == nil)
    #expect(second.httpCookieStorage == nil)
    #expect(second.urlCredentialStorage == nil)
}

@Test(arguments: [
    ("0", 0), ("574", 574), (" 574 ", 574), ("\t12\r\n", 12), ("007", 7), ("9223372036854775807", Int.max),
    (nil, nil), ("", nil), ("   ", nil), ("-5", nil), ("+5", nil), ("1.5", nil), ("1e3", nil), ("5 0", nil),
    ("0x10", nil), ("９", nil), ("٣", nil), ("9223372036854775808", nil), ("99999999999999999999", nil),
    ("Wed, 21 Oct 2026 07:28:00 GMT", nil),
] as [(String?, Int?)])
func retryAfterAcceptsOnlyPlainASCIIDigits(_ value: String?, _ expected: Int?) {
    #expect(HTTP.retryAfterSeconds(value) == expected)
}

@Test func classifyReadsOnlyLowercaseRetryAfterHeader() {
    // 约定 headers 键名一律小写；429 的 Retry-After 非法时仍判为限流
    let limited = HTTPResponse(status: 429, headers: ["retry-after": "abc"], body: Data())
    #expect(HTTP.classify(limited) == .rateLimited(retryAfter: nil))
    #expect(HTTP.classify(HTTPResponse(status: 0, headers: [:], body: Data())) == .httpStatus(0))
    #expect(HTTP.classify(HTTPResponse(status: 300, headers: [:], body: Data())) == .httpStatus(300))
    #expect(HTTP.issue(for: URLError(.cancelled)) == .network(code: -999))
}

@Test(arguments: [
    ("2026-12-12T08:20:00Z", 1_797_063_600.0),
    ("2026-12-12T08:20:00.5Z", 1_797_063_600.5),
    ("2026-12-12T08:20:00.000000000Z", 1_797_063_600.0),
    ("2026-12-12T03:20:00-05:00", 1_797_063_600.0),
    ("2026-12-12T13:50:00+05:30", 1_797_063_600.0),
    ("2028-02-29T00:00:00Z", 1_835_395_200.0),
    ("1970-01-01T00:00:00Z", 0.0),
    ("1969-12-31T23:59:59Z", -1.0),
] as [(String, Double)])
func parseISO8601AcceptsOffsetsFractionsAndLeapDays(_ text: String, _ expected: Double) throws {
    let parsed = try #require(Fmt.parseISO8601(text))
    #expect(abs(parsed.timeIntervalSince1970 - expected) < 0.000_01)
}

@Test(arguments: [
    "2027-02-29T00:00:00Z", "2026-02-30T00:00:00Z", "2026-00-10T00:00:00Z", "2026-04-31T00:00:00Z",
    "2026-12-12T24:00:00Z", "2026-12-12T08:60:00Z", "2026-12-12T08:20:60Z",
    "2026-12-12T08:20:00", "2026-12-12 08:20:00Z", "2026-12-12t08:20:00z", "2026-12-12T08:20:00.Z",
    "2026-12-12T08:20:00.1234567890Z", "2026-12-12T08:20:00+0800", "2026-12-12T08:20:00+24:00",
    "2026-12-12T08:20:00+08:60", " 2026-12-12T08:20:00Z", "2026-12-12T08:20:00Z\n", "2026-12-12",
    "２０２６-12-12T08:20:00Z",
])
func parseISO8601RejectsInvalidInput(_ text: String) {
    #expect(Fmt.parseISO8601(text) == nil)
}

@Test func timeTextsFollowGivenTimeZoneAcrossDayAndYearBoundaries() {
    let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    let newYearUTC = Date(timeIntervalSince1970: 1_798_761_600)   // 2027-01-01T00:00:00Z
    #expect(Fmt.resetText(newYearUTC, timeZone: shanghai) == "1月1日 08:00")
    #expect(Fmt.resetText(newYearUTC, timeZone: losAngeles) == "12月31日 16:00")
    // 同月同日但不同年：不算同一天
    let now = Date(timeIntervalSince1970: 1_797_049_500)
    #expect(Fmt.dataTimeText(now.addingTimeInterval(-365 * 86400), now: now, timeZone: shanghai) == "12月12日 12:25")
    #expect(Fmt.dataTimeText(now, now: now, timeZone: shanghai) == "12:25")
    // 本地日的首尾两端
    #expect(Fmt.dataTimeText(Date(timeIntervalSince1970: 1_797_004_800), now: now, timeZone: shanghai) == "00:00")
    #expect(Fmt.dataTimeText(Date(timeIntervalSince1970: 1_797_004_799), now: now, timeZone: shanghai) == "12月11日 23:59")
}

@Test(arguments: [
    (Fmt.money(currency: "CNY", amount: 0.005), "¥0.01"), (Fmt.money(currency: "CNY", amount: -1.5), "¥-1.50"),
    (Fmt.money(currency: "", amount: 1), "1.00 "), (Fmt.money(currency: "cny", amount: 1), "1.00 cny"),
    (Fmt.durationLabel(seconds: 3600), "1h"), (Fmt.durationLabel(seconds: 60), "1m"),
    (Fmt.durationLabel(seconds: 61), "61s"), (Fmt.durationLabel(seconds: 90000), "25h"),
    (Fmt.durationLabel(seconds: 31 * 86400), "31天"), (Fmt.durationLabel(seconds: Int.min), "0s"),
    (Fmt.tokenCount(0), "0"), (Fmt.tokenCount(-5), "-5"), (Fmt.tokenCount(10_049), "1.0万"),
    (Fmt.tokenCount(10_050), "1.0万"), (Fmt.tokenCount(10_600), "1.1万"),
    (Fmt.tokenCount(250_000_000), "2.5亿"), (Fmt.percentText(0), "0%"),
])
func textFormattingBoundaries(_ actual: String, _ expected: String) {
    #expect(actual == expected)
}
