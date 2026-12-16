// 接口桩（2026-12-16 pin-order 验收测试设计阶段建立）：只为让验收测试目标能够编译。
// 声明按 INTERFACE 3.10、3.17 原样给出；实现体一律 fatalError("未实现")，由开发阶段替换为真实逻辑。

public enum OrderAction: String, CaseIterable, Sendable {
    case pin, moveUp, moveDown          // allCases 顺序即标题行三个按钮槽位从左到右的顺序
    public var title: String { fatalError("未实现") }    // "置顶" / "上移" / "下移"
}

extension AppSettings {
    /// 四家的完整先后（含关闭的家）；赋值时归一，读出恒为四家各出现一次（3.10）。
    public var agentOrder: [AgentID] {
        get { fatalError("未实现") }
        set { fatalError("未实现") }
    }

    /// agentOrder 中已开启的家，保持 agentOrder 的先后（3.10）。
    public var visibleAgents: [AgentID] { fatalError("未实现") }

    /// 规则见 3.17。
    public func orderActions(for agent: AgentID) -> [OrderAction] { fatalError("未实现") }

    /// 规则见 3.17。
    @discardableResult public mutating func applyOrderAction(_ action: OrderAction, to agent: AgentID) -> Bool { fatalError("未实现") }

    /// 规则见 3.17。
    @discardableResult public mutating func setEnabled(_ enabled: Bool, for agent: AgentID) -> Bool { fatalError("未实现") }
}
