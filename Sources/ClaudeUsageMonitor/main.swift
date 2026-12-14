import AppKit
import SwiftUI
import Combine
import UsageCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var settingsStore: SettingsStore!
    private var usageStore: UsageStore!
    /// 当前自动刷新循环使用的间隔；只有间隔真的变了才重建循环，否则改任何设置都会把睡眠计时归零。
    private var autoRefreshInterval = AppSettings.minimumRefreshInterval
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // 不在 Dock 显示

        // 图标先建好并画上占位（`--`），不等设置与数据：首次启动的登录检测要运行钥匙串子进程，可能耗时数秒
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.imagePosition = .imageOnly
        }
        drawMenubar(Menubar.model(settings: AppSettings(), states: [:]))

        // 启动顺序固定：旧 HTTP 缓存清理 → 旧额度缓存迁移 → 设置 → 调度器。
        // 迁移必须先于 UsageStore：它在初始化时读取各家状态键。
        let defaults = UserDefaults.standard
        let environment = ProviderEnvironment.live()
        if let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            _ = LegacyHTTPCachePurge.run(libraryDirectory: library, bundleID: Bundle.main.bundleIdentifier,
                                         defaults: defaults, fileManager: .default)
        }
        LegacyMigration.migrateUsageCache(defaults: defaults, now: Date())

        // 与 SettingsStore.init 的第一步判断相同：已有可解码的新版设置时它不做登录检测，这里直接完成启动
        if let data = defaults.data(forKey: SettingsStore.key), (try? JSONDecoder().decode(AppSettings.self, from: data)) != nil {
            finishLaunching(defaults: defaults, environment: environment, detected: nil)
            return
        }
        // 没有可用的新版设置（首次启动、从 0.2.8 升级）：登录检测放到后台队列，启动的后半段挂起等结果，
        // 主线程照常处理事件；拿到结果后在主线程走完其余步骤
        let homeDirectory = environment.homeDirectory
        Task { [weak self] in
            let detected = await withCheckedContinuation { continuation in
                // 子进程的等待是阻塞调用，放到全局队列，不占用协作线程池
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Self.detectLoggedIn(homeDirectory: homeDirectory))
                }
            }
            self?.finishLaunching(defaults: defaults, environment: environment, detected: detected)
        }
    }

    private nonisolated static func detectLoggedIn(homeDirectory: URL) -> Set<AgentID> {
        Providers.detectLoggedIn(homeDirectory: homeDirectory,
                                 fileExists: { FileManager.default.fileExists(atPath: $0) },
                                 keychainItemExists: Providers.liveKeychainItemProbe)
    }

    /// 启动的后半段：设置 → 调度器 → 面板 → 订阅 → 自动刷新 → 首次强制刷新。
    /// `detected` 为后台预先算好的登录检测结果；nil 表示启动时判断不需要检测。
    private func finishLaunching(defaults: UserDefaults, environment: ProviderEnvironment, detected: Set<AgentID>?) {
        settingsStore = SettingsStore(defaults: defaults) {
            // 正常情况下只返回算好的结果。上面的判断与 SettingsStore 不一致时（预期不会发生）退回当场检测，
            // 结果仍然正确，代价是这一次阻塞主线程
            detected ?? Self.detectLoggedIn(homeDirectory: environment.homeDirectory)
        }
        usageStore = UsageStore(defaults: defaults, fetchers: Providers.makeFetchers(environment),
                                enabledAgents: settingsStore.settings.enabledAgents)

        // 面板高度随内容变化；内容区的限高与滚动在 PopoverView 内
        let hosting = NSHostingController(rootView: PopoverView(usageStore: usageStore, settingsStore: settingsStore))
        hosting.sizingOptions = .preferredContentSize
        popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = hosting

        // @Published 在 willSet 阶段发布：回调里一律使用随事件送来的新值，不回读 store 上的旧值。
        // 订阅建立时会立即收到当前值，菜单栏因此在启动时就画出缓存数据。
        usageStore.$states
            .sink { [weak self] states in
                guard let self else { return }
                self.drawMenubar(Menubar.model(settings: self.settingsStore.settings, states: states))
            }
            .store(in: &cancellables)
        settingsStore.$settings
            .dropFirst()
            .sink { [weak self] settings in self?.settingsChanged(settings) }
            .store(in: &cancellables)

        // 系统外观切换时刷新菜单栏配色
        DistributedNotificationCenter.default.addObserver(
            self,
            selector: #selector(appearanceChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )

        // 自动刷新循环先睡眠后刷新，启动后的第一次刷新靠下面这次强制刷新
        autoRefreshInterval = settingsStore.settings.refreshIntervalSeconds
        usageStore.startAutoRefresh(intervalSeconds: autoRefreshInterval)
        Task { [usageStore] in await usageStore?.refresh(force: true) }
    }

    private func settingsChanged(_ settings: AppSettings) {
        // 启用集合以设置为准：关闭的家在这里被取消并清数值，新开启的家立即刷新（退避中的不会发请求）
        let newlyEnabled = settings.enabledAgents.subtracting(usageStore.enabledAgents)
        usageStore.setEnabledAgents(settings.enabledAgents)
        if !newlyEnabled.isEmpty {
            Task { [usageStore] in await usageStore?.refresh(force: true, only: newlyEnabled) }
        }

        let interval = max(AppSettings.minimumRefreshInterval, settings.refreshIntervalSeconds)
        if interval != autoRefreshInterval {
            autoRefreshInterval = interval
            usageStore.startAutoRefresh(intervalSeconds: interval)
        }
        drawMenubar(Menubar.model(settings: settings, states: usageStore.states))
    }

    @objc private func appearanceChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.drawMenubar(Menubar.model(settings: self.settingsStore.settings, states: self.usageStore.states))
        }
    }

    private func drawMenubar(_ model: MenubarModel) {
        guard let button = statusItem.button else { return }
        button.attributedTitle = NSAttributedString()
        button.title = ""
        button.image = renderTwoLineImage(model)
        button.imagePosition = .imageOnly
    }

    /// 两行布局：上行 label 小字灰、下行数值大字（百分比按渐变色，金额为中性色，告警为红色）。透明背景。
    private func renderTwoLineImage(_ model: MenubarModel) -> NSImage {
        let isDark = isMenubarDark()
        let alpha: CGFloat = model.dimmed ? 0.55 : 1.0

        let labelFont = NSFont.systemFont(ofSize: 8.5, weight: .medium)
        let valueFont = NSFont.systemFont(ofSize: 11.5, weight: .bold)

        // 标签灰色，跟随菜单栏外观
        let labelColor: NSColor = (isDark
            ? NSColor.white.withAlphaComponent(0.62 * alpha)
            : NSColor.black.withAlphaComponent(0.55 * alpha))

        let cellGap: CGFloat = 7
        let menubarHeight: CGFloat = 22

        // 文字在这里一次排好，绘制闭包只负责落笔；每格宽取标签与数值的较大值
        let cells = model.cells.map { cell -> (label: NSAttributedString, value: NSAttributedString, width: CGFloat) in
            // 告警（余额不足）用渐变色的红色端，与高百分比的红保持同一色调
            let valueColor = gradientColor(percent: cell.isAlert ? 100 : cell.percent, isDark: isDark)
                .withAlphaComponent(alpha)
            let label = NSAttributedString(string: cell.label, attributes: [.font: labelFont, .foregroundColor: labelColor])
            let value = NSAttributedString(string: cell.value, attributes: [.font: valueFont, .foregroundColor: valueColor])
            return (label, value, max(label.size().width, value.size().width))
        }
        let totalWidth = cells.reduce(0) { $0 + $1.width } + cellGap * CGFloat(max(0, cells.count - 1))

        let image = NSImage(size: NSSize(width: max(totalWidth, 1), height: menubarHeight), flipped: false) { _ in
            var x: CGFloat = 0
            for cell in cells {
                // 上行 label（居中、底部 y≈12），下行数值（居中、底部 y≈0）
                cell.label.draw(at: NSPoint(x: x + (cell.width - cell.label.size().width) / 2, y: 12))
                cell.value.draw(at: NSPoint(x: x + (cell.width - cell.value.size().width) / 2, y: -1))
                x += cell.width + cellGap
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// 绿(120°)→红(0°) 渐变；自动跟随菜单栏外观调整亮度/饱和度保证对比。percent 为 nil 时用中性色。
    private func gradientColor(percent: Int?, isDark: Bool) -> NSColor {
        guard let raw = percent else {
            return isDark ? .white : .black
        }
        let p = CGFloat(max(0, min(100, raw))) / 100.0
        // ease-in：低 % 保持绿，超过 50% 后快速变红
        let t = pow(p, 0.85)
        let hue: CGFloat = (120 - 120 * t) / 360.0
        // 深色菜单栏：高亮高饱和；浅色：降亮度提对比
        let sat: CGFloat = isDark ? 0.80 : 0.95
        let bri: CGFloat = isDark ? 1.00 : 0.55
        return NSColor(hue: hue, saturation: sat, brightness: bri, alpha: 1.0)
    }

    private func isMenubarDark() -> Bool {
        if let appearance = statusItem.button?.effectiveAppearance {
            return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
        return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    @objc private func togglePopover(_ sender: Any?) {
        // 首次启动的登录检测还没完成时面板尚未建好，点击不做任何事
        guard let button = statusItem.button, let popover, let usageStore else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            // 打开面板触发一次非强制刷新：120 秒内成功过的家跳过
            Task { await usageStore.refresh(force: false) }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
