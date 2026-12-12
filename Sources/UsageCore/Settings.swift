// 设置存储与迁移（INTERFACE 3.10）：v2 设置模型与容错解码、设置存储、0.2.8 设置迁移与首次启动默认值。
import Foundation
import Combine

public struct AppSettings: Codable, Equatable, Sendable {
    public static let minimumRefreshInterval = 180
    public static let refreshIntervalOptions = [180, 300, 600]
    public var refreshIntervalSeconds: Int = 180
    public var menubarAgent: AgentID = .claude
    public var enabledAgents: Set<AgentID> = []
    public var menubarWindows: [String: String] = [:]   // 键 AgentID.rawValue，值为 "all" 或窗口 id

    public init() {}

    public func menubarWindow(for agent: AgentID) -> String {
        menubarWindows[agent.rawValue] ?? Self.defaultMenubarWindow(for: agent)
    }

    public static func defaultMenubarWindow(for agent: AgentID) -> String {
        switch agent {
        case .claude: return "session"
        case .codex: return "rate_limit.18000"
        case .deepseek: return "balance"
        case .antigravity: return "gemini-5h"
        }
    }
}
extension AppSettings {
    // 每个字段各自容错：以后的版本增减字段或 agent 时，旧数据不会整体失效
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        refreshIntervalSeconds = container.lenient(Int.self, .refreshIntervalSeconds) ?? refreshIntervalSeconds
        // 未知的 agent 名（新版本写入、旧版本读取）解码失败，回到默认
        menubarAgent = container.lenient(AgentID.self, .menubarAgent) ?? menubarAgent
        // 逐项解码：未知 agent 名或非字符串项只丢弃该项
        let enabledNames = container.lenient([LossyElement<String>].self, .enabledAgents) ?? []
        enabledAgents = Set(enabledNames.compactMap { $0.value.flatMap(AgentID.init(rawValue:)) })
        menubarWindows = (container.lenient([String: LossyElement<String>].self, .menubarWindows) ?? [:]).compactMapValues(\.value)
    }
}

@MainActor public final class SettingsStore: ObservableObject {
    public static let key = "AppSettings.v2"
    public static let legacyKey = "AppSettings.v1"

    @Published public var settings: AppSettings {
        didSet {
            // 低于 180 秒的间隔会触发接口限流：先抬到下限再写入。抬高后的值已满足下限，不会反复改写
            let normalized = Self.normalized(settings)
            if normalized != settings { settings = normalized }
            save()
        }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults, detectLoggedIn: () -> Set<AgentID>) {
        self.defaults = defaults
        let loaded: AppSettings
        if let data = defaults.data(forKey: Self.key), let current = try? JSONDecoder().decode(AppSettings.self, from: data) {
            loaded = current
        } else {
            // 登录检测要启动钥匙串子进程，只在没有可用的新版设置时执行一次
            let detected = detectLoggedIn()
            if let legacy = defaults.data(forKey: Self.legacyKey), let migrated = SettingsMigration.fromV1(legacy, detected: detected) {
                loaded = migrated
            } else {
                loaded = SettingsMigration.firstLaunch(detected: detected)
            }
        }
        // init 内的赋值不触发 didSet，这里显式写入；旧版键保持不动，便于回退到 0.2.8
        settings = Self.normalized(loaded)
        save()
    }

    private static func normalized(_ settings: AppSettings) -> AppSettings {
        var result = settings
        result.refreshIntervalSeconds = max(AppSettings.minimumRefreshInterval, result.refreshIntervalSeconds)
        return result
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

public enum SettingsMigration {
    /// 0.2.8 的设置 → v2。旧字段任一可缺失；"显示百分比数字"与"显示单模型占比"两项已取消，不迁移。
    public static func fromV1(_ data: Data, detected: Set<AgentID>) -> AppSettings? {
        guard let legacy = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var settings = AppSettings()
        let legacyInterval = jsonNumber(legacy["refreshIntervalSeconds"]).flatMap { Int(exactly: $0.rounded()) }
        settings.refreshIntervalSeconds = max(AppSettings.minimumRefreshInterval, legacyInterval ?? AppSettings.minimumRefreshInterval)
        // 旧版只有 Claude 一家，升级后保持开启
        settings.enabledAgents = detected.union([.claude])
        let legacyWindows = ["all": "all", "session": "session", "weekAll": "weekly_all", "weekScoped": "weekly_scoped"]
        settings.menubarWindows[AgentID.claude.rawValue] = (legacy["menubarMetric"] as? String).flatMap { legacyWindows[$0] } ?? "session"
        return settings
    }

    public static func firstLaunch(detected: Set<AgentID>) -> AppSettings {
        var settings = AppSettings()
        settings.enabledAgents = detected
        settings.menubarAgent = AgentID.allCases.first(where: detected.contains) ?? .claude
        return settings
    }
}
