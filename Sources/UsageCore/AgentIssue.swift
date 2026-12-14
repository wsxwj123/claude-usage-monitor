// 统一错误契约（INTERFACE 3.2）：四家的失败都归到这个枚举，文案只由枚举生成，
// 不拼接服务器响应正文、URL、token 或系统 localizedDescription。
import Foundation

public enum AgentIssue: Error, Codable, Equatable, Sendable {
    case notLoggedIn            // 凭证来源不存在（文件或钥匙串条目缺失、登录方式不对）
    case credentialUnreadable   // 凭证存在但读不出
    case credentialExpired      // 本地判定已过期，或凭证存在但 token 为空串；未发请求
    case unauthorized           // HTTP 401/403，或 DeepSeek 平台 code 40002/40003
    case apiKeyRejected         // 仅 DeepSeek：余额接口（API key）得到 401/403，而余额已由平台接口取得（见 3.7）
    case rateLimited(retryAfter: Int?)  // 本次请求得到 HTTP 429
    case backoff(until: Date)   // 处于退避期，本次未发请求
    case notRunning             // Antigravity 未运行或本机服务连不上
    case network(code: Int)     // 传输层错误，code 为 URLError 码
    case httpStatus(Int)        // 其他非 2xx（含被拒绝跟随的 3xx）
    case serviceError(code: Int) // 2xx 但响应体带业务错误码
    case unparseable            // 2xx 但取不到任何有效数据

    public func message(agent: AgentID, now: Date) -> String {
        let info = agent.info
        let name = info.displayName
        // 只有 Claude 有不走限流接口的第一级来源（桌面版缓存），所以只对它给出这条建议
        let rateLimitAdvice = agent == .claude ? "；打开 Claude Desktop 可避免限流" : ""
        switch self {
        case .notLoggedIn:
            guard let loginHint = info.loginHint else { return "未检测到 \(name) 登录" }
            return "未检测到 \(name) 登录，\(loginHint)"
        case .credentialUnreadable:
            return "无法读取 \(name) 凭证，显示上次数据"
        case .credentialExpired:
            return "\(name) 登录已过期，显示上次数据；\(info.renewHint)"
        case .unauthorized:
            return "\(name) 凭证未通过验证，显示上次数据；\(info.renewHint)"
        case .rateLimited:
            return "接口限流中，显示上次数据（已自动延长重试）" + rateLimitAdvice
        case .backoff(let until):
            // 上限只为防止极端日期在转 Int 时溢出；正常退避最长 3600 秒
            let remaining = min(max(until.timeIntervalSince(now), 1).rounded(.up), 1_000_000_000)
            return "接口限流中，显示上次数据（\(Int(remaining))s 后自动重试）" + rateLimitAdvice
        case .notRunning:
            return "\(name) 未运行，显示上次数据；打开 \(name) 后自动更新"
        case .network(let code):
            return "网络错误（\(Self.networkDescription(code))），显示上次数据"
        case .httpStatus(let status):
            return "\(name) 接口返回 HTTP \(status)，显示上次数据"
        case .serviceError(let code):
            return "\(name) 接口返回错误码 \(code)，显示上次数据"
        case .unparseable:
            return "\(name) 数据格式无法识别，显示上次数据"
        case .apiKeyRejected:
            // 固定文案：该 case 只由 DeepSeek 产生。余额是本次从平台取得的，不写"显示上次数据"
            return "DeepSeek API key 未通过验证，余额改用平台数据；请在 DeepSeek Harness 中更新 API key"
        }
    }

    /// true → 橙色提示（可自行恢复的降级）；false → 红色。
    public var isDegraded: Bool {
        switch self {
        case .credentialExpired, .unauthorized, .apiKeyRejected, .rateLimited, .backoff, .notRunning:
            return true
        case .notLoggedIn, .credentialUnreadable, .network, .httpStatus, .serviceError, .unparseable:
            return false
        }
    }

    private static func networkDescription(_ code: Int) -> String {
        switch code {
        case -1009: return "未连接网络"
        case -1001: return "请求超时"
        case -1003: return "找不到服务器"
        case -1004: return "无法连接服务器"
        case -1005: return "连接中断"
        case -1022: return "被 ATS 拦截"
        case -1206 ... -1200: return "安全连接失败"
        default: return "代码 \(code)"
        }
    }
}
