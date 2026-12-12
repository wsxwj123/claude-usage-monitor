// 界面文字格式化（INTERFACE 3.4）。时间一律按显式传入的时区计算，不读系统时钟与系统时区；
// 月日与时分由日历分量直接拼出，不受用户的 12/24 小时制与地区格式偏好影响。
import Foundation

public enum Fmt {
    private static let iso8601Pattern = try! NSRegularExpression(
        // 用 [0-9] 与 \z：\d 会匹配全角等非 ASCII 数字，$ 会放过结尾的换行
        pattern: #"^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.([0-9]{1,9}))?(?:Z|([+-])([0-9]{2}):([0-9]{2}))\z"#)

    /// 接受 `Z` 或 `±HH:MM` 时区、0–9 位小数秒；日期分量非法（如 13 月、2 月 30 日）返回 nil。
    public static func parseISO8601(_ text: String) -> Date? {
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = iso8601Pattern.firstMatch(in: text, range: whole) else { return nil }
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        func number(_ index: Int) -> Int? { group(index).flatMap { Int($0) } }
        guard let year = number(1), let month = number(2), let day = number(3),
              let hour = number(4), let minute = number(5), let second = number(6),
              hour <= 23, minute <= 59, second <= 59 else { return nil }

        var components = DateComponents()
        components.calendar = gregorian(TimeZone(secondsFromGMT: 0)!)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        // isValidDate 拒绝越界的月、日（含非闰年的 2 月 29 日），Calendar 自身会把它们进位成别的日期
        guard components.isValidDate, let utcDate = components.date else { return nil }

        let fraction = group(7).flatMap { Double("0." + $0) } ?? 0
        var offsetSeconds = 0
        if let sign = group(8), let offsetHour = number(9), let offsetMinute = number(10) {
            guard offsetHour <= 23, offsetMinute <= 59 else { return nil }
            offsetSeconds = (offsetHour * 3600 + offsetMinute * 60) * (sign == "-" ? -1 : 1)
        }
        return utcDate.addingTimeInterval(fraction - TimeInterval(offsetSeconds))
    }

    /// `M月d日 HH:mm`。
    public static func resetText(_ date: Date, timeZone: TimeZone) -> String {
        let parts = gregorian(timeZone).dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日 \(clockText(date, timeZone: timeZone))"
    }

    /// 与 now 同一本地日 → `HH:mm`；否则 `M月d日 HH:mm`。
    public static func dataTimeText(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        gregorian(timeZone).isDate(date, inSameDayAs: now)
            ? clockText(date, timeZone: timeZone)
            : resetText(date, timeZone: timeZone)
    }

    /// 保留两位小数，千位不分组。
    public static func money(currency: String, amount: Double) -> String {
        let number = String(format: "%.2f", amount)
        switch currency {
        case "CNY": return "¥" + number
        case "USD": return "$" + number
        default: return "\(number) \(currency)"
        }
    }

    public static func durationLabel(seconds: Int) -> String {
        guard seconds > 0 else { return "0s" }
        if seconds % 86400 == 0 {
            switch seconds / 86400 {
            case 1: return "日"
            case 7: return "周"
            case 30: return "月"
            case let days: return "\(days)天"
            }
        }
        if seconds % 3600 == 0 { return "\(seconds / 3600)h" }
        if seconds % 60 == 0 { return "\(seconds / 60)m" }
        return "\(seconds)s"
    }

    public static func tokenCount(_ n: Int) -> String {
        if n < 10_000 { return "\(n)" }
        if n < 100_000_000 { return String(format: "%.1f万", Double(n) / 10_000) }
        return String(format: "%.1f亿", Double(n) / 100_000_000)
    }

    public static func percentText(_ p: Int?) -> String {
        p.map { "\($0)%" } ?? "--%"
    }

    private static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func clockText(_ date: Date, timeZone: TimeZone) -> String {
        let parts = gregorian(timeZone).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}
