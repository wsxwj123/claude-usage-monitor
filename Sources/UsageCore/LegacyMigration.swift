// 旧数据清理与迁移（INTERFACE 3.13）：0.2.8 的额度缓存迁入新状态；一次性删除本 app 旧版留下的 HTTP 缓存与 cookie 库。
import Foundation

public enum LegacyMigration {
    public static let snapshotKey = "UsageStore.cachedUsage.v1"
    public static let lastUpdatedKey = "UsageStore.lastUpdated.v1"

    /// 0.2.8 的额度快照 → Claude 状态。只取三个百分比、单模型名称与时间；旧快照里的响应体全文与错误文案不读取。
    public static func claudeState(fromV1Snapshot data: Data, lastUpdated: Date?, now: Date) -> AgentState? {
        guard let snapshot = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func percent(_ key: String) -> Int? {
            jsonNumber(snapshot[key]).flatMap { Int(exactly: $0.rounded(.toNearestOrAwayFromZero)) }
        }
        let scopedLabel = snapshot["weekScopedLabel"] as? String ?? "单模型"
        // 旧快照只存了格式化后的重置时间文本，无法还原为时刻，重置时间留空，等第一次刷新补上
        let windows = [("session", "5h", "sessionPercent"), ("weekly_all", "周", "weekAllPercent"),
                       ("weekly_scoped", scopedLabel, "weekScopedPercent")].compactMap { id, label, key in
            percent(key).map { QuotaWindow(id: id, label: label, shortLabel: label, usedPercent: $0, resetsAt: nil, notStarted: false) }
        }
        guard !windows.isEmpty else { return nil }

        // fetchedAt 由 JSONEncoder 默认策略写入，是距 2001-01-01 的秒数
        let fetchedAt = jsonNumber(snapshot["fetchedAt"]).map { Date(timeIntervalSinceReferenceDate: $0) }
        var state = AgentState()
        state.reading = AgentReading(windows: windows, balance: nil, platform: nil, source: .claudeOAuth,
                                     dataTime: lastUpdated ?? fetchedAt ?? now)
        return state
    }

    /// 在建 UsageStore 之前调用。已有新状态时不覆盖；无论是否迁移成功，旧键都删除（旧快照含响应体全文，不得继续留在磁盘）。
    public static func migrateUsageCache(defaults: UserDefaults, now: Date) {
        defer {
            defaults.removeObject(forKey: snapshotKey)
            defaults.removeObject(forKey: lastUpdatedKey)
        }
        let stateKey = AgentState.storageKey(.claude)
        guard defaults.object(forKey: stateKey) == nil,
              let snapshot = defaults.data(forKey: snapshotKey),
              let state = claudeState(fromV1Snapshot: snapshot, lastUpdated: defaults.object(forKey: lastUpdatedKey) as? Date, now: now),
              let encoded = try? JSONEncoder().encode(state) else { return }
        defaults.set(encoded, forKey: stateKey)
    }
}

public enum LegacyHTTPCachePurge {
    public static let doneKey = "Migration.legacyHTTPCachePurged.v1"

    public static func targets(libraryDirectory: URL, bundleID: String) -> [URL] {
        relativePaths(bundleID: bundleID).map { libraryDirectory.appendingPathComponent($0) }
    }

    /// 删除清单中存在的项并返回被删除的 URL。清单项全部不存在后才记为完成；有删不掉的项时下次启动再试。
    public static func run(libraryDirectory: URL, bundleID: String?, defaults: UserDefaults, fileManager: FileManager) -> [URL] {
        guard !defaults.bool(forKey: doneKey) else { return [] }
        // 用 swift run 直接运行时没有 bundle id；它被拼进路径，必须是单个普通路径组件，否则清单会指到两个目录之外
        guard let bundleID, !bundleID.isEmpty, bundleID != ".", bundleID != "..",
              !bundleID.contains("/"), !bundleID.contains("\0") else { return [] }

        // attributesOfItem 不跟随末级符号链接：悬空链接也算存在，链接指向的目标不参与判断
        func itemType(_ url: URL) -> FileAttributeType? {
            (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        }
        var removed: [URL] = []
        var allGone = true
        for relativePath in relativePaths(bundleID: bundleID) {
            let target = libraryDirectory.appendingPathComponent(relativePath)
            guard itemType(target) != nil else { continue }
            // removeItem 对末级符号链接只删链接本身，但会沿着上级目录的符号链接走到别处：
            // Library 之下任一级上级目录是符号链接时不删，留给用户自行处理
            var parent = libraryDirectory
            var parentIsSymbolicLink = false
            for component in relativePath.split(separator: "/").dropLast() {
                parent.appendPathComponent(String(component))
                if itemType(parent) == .typeSymbolicLink { parentIsSymbolicLink = true }
            }
            if !parentIsSymbolicLink, (try? fileManager.removeItem(at: target)) != nil {
                removed.append(target)
            } else {
                allGone = false
            }
        }
        if allGone { defaults.set(true, forKey: doneKey) }
        return removed
    }

    /// 相对 Library 目录的固定清单：URLCache 的数据库与大响应体目录、HTTPStorages 的数据库、cookie 库。
    private static func relativePaths(bundleID: String) -> [String] {
        ["Caches/\(bundleID)/Cache.db", "Caches/\(bundleID)/Cache.db-shm", "Caches/\(bundleID)/Cache.db-wal",
         "Caches/\(bundleID)/fsCachedData",
         "HTTPStorages/\(bundleID)/httpstorages.sqlite", "HTTPStorages/\(bundleID)/httpstorages.sqlite-shm",
         "HTTPStorages/\(bundleID)/httpstorages.sqlite-wal", "HTTPStorages/\(bundleID).binarycookies"]
    }
}
