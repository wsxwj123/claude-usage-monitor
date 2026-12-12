// 菜单栏模型（INTERFACE 3.12）：由设置与各家状态算出菜单栏要画的格子；绘制在可执行目标中。
import Foundation

public struct MenubarCell: Equatable, Sendable {
    public let label: String
    public let value: String
    public let percent: Int?     // 用于取色；nil 为中性色
    public let isAlert: Bool     // true → 红色
}
public struct MenubarModel: Equatable, Sendable {
    public let cells: [MenubarCell]
    public let dimmed: Bool
}
public struct MenubarWindowOption: Equatable, Sendable { public let id: String; public let title: String }

public enum Menubar {
    /// 余额型 agent 的窗口选择值：菜单栏显示余额，没有可选的额度窗口。
    private static let balanceWindow = "balance"
    private static let allWindows = "all"

    public static func effectiveAgent(settings: AppSettings) -> AgentID? {
        if settings.enabledAgents.contains(settings.menubarAgent) { return settings.menubarAgent }
        // 所选的家被关闭后，按显示顺序退到第一个已启用的
        return AgentID.allCases.first(where: settings.enabledAgents.contains)
    }

    public static func windowOptions(for agent: AgentID, reading: AgentReading?, current: String) -> [MenubarWindowOption] {
        var options: [MenubarWindowOption]
        if AppSettings.defaultMenubarWindow(for: agent) == balanceWindow {
            options = [MenubarWindowOption(id: balanceWindow, title: "余额")]
        } else {
            options = [MenubarWindowOption(id: allWindows, title: "全部")]
                + (reading?.windows ?? []).map { MenubarWindowOption(id: $0.id, title: $0.label) }
        }
        // 已保存的选择暂时不在列表中（尚无数据，或该窗口本周期未返回）：保留为一项，否则设置页的选择器会没有选中项
        if !options.contains(where: { $0.id == current }) {
            options.append(MenubarWindowOption(id: current, title: "当前选择（暂无数据）"))
        }
        return options
    }

    public static func model(settings: AppSettings, states: [AgentID: AgentState]) -> MenubarModel {
        guard let agent = effectiveAgent(settings: settings) else {
            return MenubarModel(cells: [MenubarCell(label: "--", value: Fmt.percentText(nil), percent: nil, isAlert: false)], dimmed: false)
        }
        let info = agent.info
        let state = states[agent]
        // 只看所选的家：它有任何问题就整体变暗，数值保持上次
        let dimmed = state?.issue != nil
        func single(_ value: String, isAlert: Bool = false) -> MenubarModel {
            MenubarModel(cells: [MenubarCell(label: info.menubarTag, value: value, percent: nil, isAlert: isAlert)], dimmed: dimmed)
        }

        if let balance = state?.reading?.balance {
            return single(Fmt.money(currency: balance.currency, amount: balance.total), isAlert: balance.isInsufficient)
        }
        guard let reading = state?.reading else {
            return single(AppSettings.defaultMenubarWindow(for: agent) == balanceWindow ? "--" : Fmt.percentText(nil))
        }
        guard let firstWindow = reading.windows.first else { return single(Fmt.percentText(nil)) }

        let selection = settings.menubarWindow(for: agent)
        // 所选窗口本周期不存在时退到第一个窗口，避免菜单栏变空
        let shown = selection == allWindows ? reading.windows : [reading.windows.first { $0.id == selection } ?? firstWindow]
        let cells = shown.enumerated().map { index, window in
            MenubarCell(label: index == 0 && info.prefixesMenubarLabel ? "\(info.menubarTag) \(window.shortLabel)" : window.shortLabel,
                        value: Fmt.percentText(window.usedPercent), percent: window.usedPercent, isAlert: false)
        }
        return MenubarModel(cells: cells, dimmed: dimmed)
    }
}
