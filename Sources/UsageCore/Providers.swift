// 各家取数共用的内部流程（INTERFACE 3.6–3.8 的 makeFetcher 步骤）。fetcher 装配与本机检测的接口仍是桩，见 OtherProviders.swift。
import Foundation

extension Providers {
    /// 凭证问题优先于退避；退避期内不发请求；整家结果为 `.unauthorized` 时重读凭证，变化了才重试一次，不自行刷新。
    /// 凭证读取失败一律不带读数。
    static func fetchWithCredentialRetry<Credential: Equatable>(
        context: FetchContext,
        loadCredential: () -> Result<Credential, AgentIssue>,
        fetch: (Credential) async -> FetchOutcome
    ) async -> FetchOutcome {
        let credential: Credential
        switch loadCredential() {
        case .success(let loaded): credential = loaded
        case .failure(let issue): return FetchOutcome(reading: nil, issue: issue)
        }
        if let until = context.backoffUntil { return FetchOutcome(reading: nil, issue: .backoff(until: until)) }

        let first = await fetch(credential)
        guard first.issue == .unauthorized, case .success(let renewed) = loadCredential(), renewed != credential else {
            return first
        }
        return await fetch(renewed)
    }
}

extension FetchOutcome {
    /// 单请求的结果：成功即读数，失败不带读数（上次数据由调度器保留）。
    init(_ result: Result<AgentReading, AgentIssue>) {
        switch result {
        case .success(let reading): self.init(reading: reading, issue: nil)
        case .failure(let issue): self.init(reading: nil, issue: issue)
        }
    }
}
