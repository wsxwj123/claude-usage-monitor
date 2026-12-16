import SwiftUI
import UsageCore

struct SettingsView: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var usageStore: UsageStore
    @Environment(\.dismiss) private var dismiss
    @State private var launchAtLogin: Bool = LaunchAtLogin.isEnabled

    var body: some View {
        let settings = settingsStore.settings
        return VStack(alignment: .leading, spacing: 14) {
            Text("设置").font(.headline)

            Divider()

            // 各家设置块按保存的顺序排列，含关闭的家
            ForEach(settings.agentOrder, id: \.self) { agent in
                agentBlock(agent, settings: settings)
            }

            Divider()

            Toggle("开机自动启动", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { newValue in
                    let ok = LaunchAtLogin.setEnabled(newValue)
                    if !ok {
                        launchAtLogin = LaunchAtLogin.isEnabled
                    }
                }

            HStack {
                Text("刷新间隔")
                Spacer()
                Picker("", selection: $settingsStore.settings.refreshIntervalSeconds) {
                    ForEach(intervalOptions(current: settings.refreshIntervalSeconds), id: \.self) { seconds in
                        Text(intervalTitle(seconds)).tag(seconds)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
            }

            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 每家一块：启用开关 + 菜单栏显示哪个窗口。
    private func agentBlock(_ agent: AgentID, settings: AppSettings) -> some View {
        let isEnabled = settings.enabledAgents.contains(agent)
        let options = Menubar.windowOptions(for: agent, reading: usageStore.states[agent]?.reading,
                                            current: settings.menubarWindow(for: agent))
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(agent.info.displayName, isOn: enabledBinding(agent))
            HStack {
                Text("菜单栏窗口")
                    .font(.callout)
                    .foregroundColor(.secondary)
                Spacer()
                Picker("", selection: windowBinding(agent)) {
                    ForEach(options, id: \.id) { option in
                        Text(option.title).tag(option.id)
                    }
                }
                .labelsHidden()
                .frame(width: 190)
                .disabled(!isEnabled)
            }
            .padding(.leading, 20)
        }
    }

    private func enabledBinding(_ agent: AgentID) -> Binding<Bool> {
        Binding(get: { settingsStore.settings.enabledAgents.contains(agent) },
                set: { isOn in
                    // 开启时可能要把菜单栏那家移到顺序最前：顺序与启用集合在副本上改好后一次赋回，没有中间状态
                    var updated = settingsStore.settings
                    if updated.setEnabled(isOn, for: agent) {
                        settingsStore.settings = updated
                    }
                })
    }

    private func windowBinding(_ agent: AgentID) -> Binding<String> {
        Binding(get: { settingsStore.settings.menubarWindow(for: agent) },
                set: { settingsStore.settings.menubarWindows[agent.rawValue] = $0 })
    }

    /// 从旧版迁移来的间隔可能不在固定选项内：把当前值补成一项，否则选择器没有选中项。
    private func intervalOptions(current: Int) -> [Int] {
        let options = AppSettings.refreshIntervalOptions
        return options.contains(current) ? options : (options + [current]).sorted()
    }

    private func intervalTitle(_ seconds: Int) -> String {
        seconds % 60 == 0 ? "\(seconds / 60) 分钟" : "\(seconds) 秒"
    }
}
