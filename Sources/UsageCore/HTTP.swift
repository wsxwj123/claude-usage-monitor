// HTTP 层（INTERFACE 3.3）：唯一的网络会话配置、拒绝重定向的 transport、状态分类与错误映射。
import Foundation

public struct HTTPResponse: Equatable, Sendable {
    public let status: Int
    public let headers: [String: String]   // 键名一律小写
    public let body: Data

    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}
public typealias HTTPTransport = @Sendable (URLRequest) async throws -> HTTPResponse

public enum HTTP {
    /// 不落盘缓存、不存 cookie、不用凭证库；不设代理（沿用系统设置）；请求头全部按请求设置。
    public static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    public static func makeTransport(configuration: URLSessionConfiguration) -> HTTPTransport {
        let owner = SessionOwner(configuration: configuration)
        return { request in
            let (body, response) = try await owner.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                guard let name = name as? String else { continue }
                headers[name.lowercased()] = value as? String ?? "\(value)"
            }
            return HTTPResponse(status: http.statusCode, headers: headers, body: body)
        }
    }

    public static let liveTransport: HTTPTransport = makeTransport(configuration: makeSessionConfiguration())

    public static func classify(_ response: HTTPResponse) -> AgentIssue? {
        switch response.status {
        case 200...299: return nil
        case 401, 403: return .unauthorized
        case 429: return .rateLimited(retryAfter: retryAfterSeconds(response.headers["retry-after"]))
        default: return .httpStatus(response.status)
        }
    }

    /// 只接受纯 ASCII 数字的秒数；HTTP 日期、带符号、小数、超出 Int 范围都返回 nil。
    public static func retryAfterSeconds(_ value: String?) -> Int? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
              trimmed.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        return Int(trimmed)
    }

    public static func issue(for error: Error) -> AgentIssue {
        // URLError 桥接为 NSError 后 domain 同为 NSURLErrorDomain，code 即 URLError 码
        let nsError = error as NSError
        return .network(code: nsError.domain == NSURLErrorDomain ? nsError.code : 0)
    }
}

/// 拒绝一切 HTTP 重定向：自定义凭证头不得被带到其他主机，3xx 响应原样交还调用方。
private final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 持有会话；URLSession 强引用其委托直到失效，transport 闭包释放时在这里解除。
private final class SessionOwner: Sendable {
    let session: URLSession

    init(configuration: URLSessionConfiguration) {
        session = URLSession(configuration: configuration, delegate: RedirectRefusingDelegate(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }
}
