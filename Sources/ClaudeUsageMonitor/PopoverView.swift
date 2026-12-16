import SwiftUI
import UsageCore

struct PopoverView: View {
    @ObservedObject var usageStore: UsageStore
    @ObservedObject var settingsStore: SettingsStore
    @State private var showSettings = false
    @State private var contentHeight: CGFloat = 0
    /// 鼠标所在标题行的那一家；排序按钮只在这一行上显示。
    @State private var hoveredAgent: AgentID?

    /// 顶栏、分隔线与上下留白占用的高度（估算值），从面板总高上限中扣除后才是内容区的上限。
    private static let chromeHeight: CGFloat = 76

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            // ScrollView 没有固有高度：量出内容高度后显式设高，不超过上限时面板贴合内容，超过时在面板内滚动
            ScrollView(.vertical) {
                sections
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                    })
            }
            .frame(height: min(contentHeight, maxContentHeight))
            .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
        }
        .padding(14)
        .frame(width: 440)   // 一行放名称、进度条、百分比与"重置 X月X日 HH:MM"，再窄进度条就没有长度了
        .sheet(isPresented: $showSettings) {
            SettingsView(settingsStore: settingsStore, usageStore: usageStore)
        }
        // 弹窗关闭后视图与状态原样保留，onDisappear 不触发，鼠标离开事件也可能不来：
        // 不清空的话，再次打开时上次悬停那一行的排序按钮仍然显示。
        // 本 app 只有这一个 NSPopover，所以不按通知的 object 过滤
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didCloseNotification)) { _ in
            hoveredAgent = nil
        }
    }

    /// 面板总高不超过屏幕可见高度减 80pt。
    private var maxContentHeight: CGFloat {
        let visibleHeight = NSScreen.main?.visibleFrame.height ?? 800
        return max(120, visibleHeight - 80 - Self.chromeHeight)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text("Claude Usage")
                .font(.headline)
            Spacer()
            // 手动刷新全部已启用的家；退避中的家由调度器拦下，不发请求
            Button(action: { Task { await usageStore.refresh(force: true) } }) {
                ZStack {
                    if usageStore.refreshing.isEmpty {
                        Image(systemName: "arrow.clockwise")
                    } else {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                    }
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("立即刷新")

            Button(action: { showSettings = true }) {
                Image(systemName: "gearshape")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("设置")

            Button(action: { NSApp.terminate(nil) }) {
                Image(systemName: "power")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("退出")
        }
    }

    private var sections: some View {
        // 只显示设置中开启的家，先后取自设置中保存的顺序
        let agents = settingsStore.settings.visibleAgents
        let now = Date()
        return VStack(alignment: .leading, spacing: 12) {
            if agents.isEmpty {
                Text("在设置中启用至少一个 agent")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            ForEach(Array(agents.enumerated()), id: \.element) { index, agent in
                if index > 0 { Divider() }
                agentSection(agent, now: now)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func agentSection(_ agent: AgentID, now: Date) -> some View {
        let state = usageStore.states[agent] ?? AgentState()
        return VStack(alignment: .leading, spacing: 6) {
            titleRow(agent)
            if agent == .deepseek {
                balanceRows(state.reading, now: now)
            } else if let windows = state.reading?.windows, !windows.isEmpty {
                ForEach(windows, id: \.id) { window in
                    windowRow(label: window.label, percent: window.usedPercent,
                              trailing: window.notStarted ? "未开始" : window.resetsAt.map { "重置 \(Fmt.resetText($0, timeZone: .current))" })
                }
            } else {
                windowRow(label: "额度", percent: nil, trailing: nil)
            }
            if let issue = state.issue {
                issueText(issue, agent: agent, now: now)
            }
            if let reading = state.reading {
                Text("数据时间 \(Fmt.dataTimeText(reading.dataTime, now: now, timeZone: .current)) · \(reading.source.displayName)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// 标题行：名称在左，行尾三个固定槽位依次为置顶、上移、下移。
    /// 按钮始终参与布局、只切换可见性：悬停时行高不变，同一屏幕位置恒为同一功能。
    private func titleRow(_ agent: AgentID) -> some View {
        let applicable = settingsStore.settings.orderActions(for: agent)
        let isHovered = hoveredAgent == agent
        return HStack(spacing: 10) {
            Text(agent.info.displayName)
                .font(.subheadline.weight(.semibold))
                // 按钮只在鼠标悬停时显示，旁白与全键盘控制够不到：把该家当前适用的排序操作
                // 挂在标题上（旁白的"操作"菜单），执行路径与点击按钮相同
                .accessibilityActions {
                    ForEach(applicable, id: \.self) { action in
                        Button(action.title) { applyOrder(action, to: agent) }
                    }
                }
            Spacer()
            ForEach(OrderAction.allCases, id: \.self) { action in
                let isShown = isHovered && applicable.contains(action)
                Button(action: { applyOrder(action, to: agent) }) {
                    Image(systemName: Self.orderIcon(action))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help(isShown ? action.title : "")
                .accessibilityLabel(action.title)
                // 透明度为 0 的按钮仍可点击，须同时关掉点击并对辅助功能隐藏（标题上已有同样的操作，不重复暴露）
                .opacity(isShown ? 1 : 0)
                .allowsHitTesting(isShown)
                .accessibilityHidden(!isShown)
            }
        }
        .contentShape(Rectangle())
        .onHover { isInside in
            if isInside {
                hoveredAgent = agent
            } else if hoveredAgent == agent {
                // 重排后进出事件的先后可能颠倒：只有仍指向本行时才清空，避免清掉另一行刚设的值
                hoveredAgent = nil
            }
        }
    }

    private static func orderIcon(_ action: OrderAction) -> String {
        switch action {
        case .pin: return "pin"
        case .moveUp: return "chevron.up"
        case .moveDown: return "chevron.down"
        }
    }

    /// 每次点击各执行一次；顺序有变才把副本一次赋回，写入设置与重画菜单栏各发生一次。
    private func applyOrder(_ action: OrderAction, to agent: AgentID) {
        var updated = settingsStore.settings
        if updated.applyOrderAction(action, to: agent) {
            settingsStore.settings = updated
        }
    }

    /// 每窗口一行：名称、进度条、百分比、重置时间。percent 为 nil 表示无数据：进度条为空、显示 --%。
    private func windowRow(label: String, percent: Int?, trailing: String?) -> some View {
        let color = tintForPercent(percent)
        return HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 120, alignment: .leading)
            // 进度条长度按 0…100 钳制，文字显示原值（服务端可能给出超过 100 的百分比）
            ProgressView(value: Double(max(0, min(100, percent ?? 0))) / 100.0)
                .progressViewStyle(.linear)
                .tint(color)
            Text(Fmt.percentText(percent))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(color)
                .frame(width: 44, alignment: .trailing)
            Text(trailing ?? "")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(width: 112, alignment: .trailing)
        }
    }

    /// 余额型的一节（目前只有 DeepSeek）：余额、充值与赠送、平台累计花费与近 30 天用量。
    @ViewBuilder
    private func balanceRows(_ reading: AgentReading?, now: Date) -> some View {
        let balance = reading?.balance
        let insufficient = balance?.isInsufficient == true
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(balance.map { Fmt.money(currency: $0.currency, amount: $0.total) } ?? "--")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(insufficient ? .red : .primary)
            if insufficient {
                Text("余额不足")
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        if let balance {
            let parts = [balance.toppedUp.map { "充值 \(Fmt.money(currency: balance.currency, amount: $0))" },
                         balance.granted.map { "赠送 \(Fmt.money(currency: balance.currency, amount: $0))" }].compactMap { $0 }
            if !parts.isEmpty {
                Text(parts.joined(separator: " · "))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        if let platform = reading?.platform {
            if let totalCost = platform.totalCost {
                // 平台币种缺失只会出现在旧数据解码的边角情况，此时退到余额的币种
                Text("累计花费 \(Fmt.money(currency: platform.currency ?? balance?.currency ?? "", amount: totalCost).trimmingCharacters(in: .whitespaces))")
                    .font(.caption)
            }
            if let usage = platform.last30Days {
                // 输入 = 缓存命中 + 缓存未命中
                Text("近 30 天：\(Fmt.tokenCount(usage.requests)) 次请求 · 输入 \(Fmt.tokenCount(usage.cacheHitTokens + usage.cacheMissTokens))（缓存命中 \(Fmt.tokenCount(usage.cacheHitTokens))）· 输出 \(Fmt.tokenCount(usage.outputTokens))")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 平台部分的问题只影响这几行，余额行照常显示
            if let issue = platform.issue {
                issueText(issue, agent: .deepseek, now: now)
            }
        }
    }

    private func issueText(_ issue: AgentIssue, agent: AgentID, now: Date) -> some View {
        Text(issue.message(agent: agent, now: now))
            .font(.caption)
            .foregroundColor(issue.isDegraded ? .orange : .red)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func tintForPercent(_ percent: Int?) -> Color {
        guard let raw = percent else { return .gray }
        let p = Double(max(0, min(100, raw))) / 100.0
        let t = pow(p, 0.85)
        // 绿(120°) → 红(0°)
        let hue = (120 - 120 * t) / 360.0
        return Color(hue: hue, saturation: 0.80, brightness: 0.85)
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
