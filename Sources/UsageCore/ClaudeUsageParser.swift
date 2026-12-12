// Claude 用量响应解析（INTERFACE 3.5.1）：`/api/oauth/usage` 与 Desktop 缓存中的同构 JSON → 窗口。
import Foundation

public enum ClaudeUsageParser {
    public static func parse(_ data: Data) -> Result<[QuotaWindow], AgentIssue> {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.unparseable)
        }
        let limits = (root["limits"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        var windows: [QuotaWindow] = []
        var usedIDs: Set<String> = []

        func append(base: String, label: String, shortLabel: String, percent: Int, resetsAt: Any?) {
            // 同名窗口依次编号为 base、base.2、base.3；只有实际产出的窗口占编号
            var id = base
            var suffix = 2
            while usedIDs.contains(id) {
                id = "\(base).\(suffix)"
                suffix += 1
            }
            usedIDs.insert(id)
            windows.append(QuotaWindow(id: id, label: label, shortLabel: shortLabel, usedPercent: percent,
                                       resetsAt: (resetsAt as? String).flatMap(Fmt.parseISO8601), notStarted: false))
        }

        // 固定字段优先；为空时回退到 limits[] 中同类的第一个有效项（服务端两种结构并存）
        func appendPrimary(field: String, kind: String, id: String, label: String) {
            if let block = root[field] as? [String: Any], let percent = roundedPercent(block["utilization"]) {
                append(base: id, label: label, shortLabel: label, percent: percent, resetsAt: block["resets_at"])
                return
            }
            for item in limits where item["kind"] as? String == kind {
                guard let percent = roundedPercent(item["percent"]) else { continue }
                append(base: id, label: label, shortLabel: label, percent: percent, resetsAt: item["resets_at"])
                return
            }
        }
        appendPrimary(field: "five_hour", kind: "session", id: "session", label: "5h")
        appendPrimary(field: "seven_day", kind: "weekly_all", id: "weekly_all", label: "周")

        for item in limits where item["kind"] as? String == "weekly_scoped" {
            guard let percent = roundedPercent(item["percent"]) else { continue }
            let name = modelDisplayName(item) ?? "单模型"
            append(base: "weekly_scoped", label: name, shortLabel: name, percent: percent, resetsAt: item["resets_at"])
        }

        // 服务端新增的窗口类型原样展示，不必等 app 更新
        for item in limits {
            guard let kind = item["kind"] as? String, !kind.isEmpty,
                  !["session", "weekly_all", "weekly_scoped"].contains(kind),
                  let percent = roundedPercent(item["percent"]) else { continue }
            let name = modelDisplayName(item) ?? kind
            append(base: kind, label: name, shortLabel: name, percent: percent, resetsAt: item["resets_at"])
        }

        return windows.isEmpty ? .failure(.unparseable) : .success(windows)
    }

    /// Int 或 Double → 四舍五入的百分比；布尔值、字符串、非有限值与放不进 Int 的数都视为无效。
    private static func roundedPercent(_ value: Any?) -> Int? {
        // JSONSerialization 把 true/false 也桥接成 NSNumber，需按类型排除
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number.doubleValue.rounded(.toNearestOrAwayFromZero))
    }

    private static func modelDisplayName(_ item: [String: Any]) -> String? {
        let scope = item["scope"] as? [String: Any]
        let model = scope?["model"] as? [String: Any]
        guard let name = model?["display_name"] as? String,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return name
    }
}
