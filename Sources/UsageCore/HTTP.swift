// 接口桩：INTERFACE 3.3、3.4。
import Foundation

public struct HTTPResponse: Equatable, Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data
    public init(status: Int, headers: [String: String], body: Data) { fatalError("未实现") }
}
public typealias HTTPTransport = @Sendable (URLRequest) async throws -> HTTPResponse

public enum HTTP {
    public static func makeSessionConfiguration() -> URLSessionConfiguration { fatalError("未实现") }
    public static func makeTransport(configuration: URLSessionConfiguration) -> HTTPTransport { fatalError("未实现") }
    public static let liveTransport: HTTPTransport = { _ in fatalError("未实现") }
    public static func classify(_ response: HTTPResponse) -> AgentIssue? { fatalError("未实现") }
    public static func retryAfterSeconds(_ value: String?) -> Int? { fatalError("未实现") }
    public static func issue(for error: Error) -> AgentIssue { fatalError("未实现") }
}

public enum Fmt {
    public static func parseISO8601(_ text: String) -> Date? { fatalError("未实现") }
    public static func resetText(_ date: Date, timeZone: TimeZone) -> String { fatalError("未实现") }
    public static func dataTimeText(_ date: Date, now: Date, timeZone: TimeZone) -> String { fatalError("未实现") }
    public static func money(currency: String, amount: Double) -> String { fatalError("未实现") }
    public static func durationLabel(seconds: Int) -> String { fatalError("未实现") }
    public static func tokenCount(_ n: Int) -> String { fatalError("未实现") }
    public static func percentText(_ p: Int?) -> String { fatalError("未实现") }
}
