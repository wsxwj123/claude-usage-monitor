// 白盒单测目标的冒烟用例：确认 UnitTests 目标能编译、能 @testable import UsageCore、能定位共用夹具。
import Testing
import Foundation
@testable import UsageCore

/// tests/ 目录（由 #filePath 回溯，不用 Bundle.module）。
func unitTestsRoot(file: String = #filePath) -> URL {
    var url = URL(fileURLWithPath: file)
    while url.lastPathComponent != "tests" && url.path != "/" { url.deleteLastPathComponent() }
    return url
}
func unitFixtureURL(_ rel: String) -> URL {
    unitTestsRoot().appendingPathComponent("fixtures").appendingPathComponent(rel)
}

@Test func smokeUsageCoreIsReachable() {
    // allCases 顺序即面板与设置页的显示顺序
    #expect(AgentID.allCases == [.claude, .codex, .deepseek, .antigravity])
    #expect(FileManager.default.fileExists(atPath: unitFixtureURL("claude/oauth_usage_ok.json").path))
}
