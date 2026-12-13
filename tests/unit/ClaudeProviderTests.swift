// Claude 数据源白盒单测（INTERFACE 3.5）：缓存条目的切片与长度边界、手工构造的 zstd 帧头、
// 扫描上限与符号链接、凭证解析与选择、子进程超时、取数流程。
// 全部使用夹具、临时目录与注入的假 transport / 钥匙串；不读真实用户目录、不访问真实钥匙串、不发网络请求。
import Testing
import Foundation
import CZstd
@testable import UsageCore

private let referenceNow = Date(timeIntervalSince1970: 1_797_049_500)   // 2026-12-12T04:25:00Z
private let organizationA = "11111111-2222-4333-8444-555555555555"
private let usageKeyA = "1/0/https://claude.ai/api/organizations/\(organizationA)/usage?via=plan&pace=1"
private let fixtureEntryDate = Date(timeIntervalSince1970: 1_797_049_222)

private func fixtureData(_ rel: String) -> Data { try! Data(contentsOf: unitFixtureURL(rel)) }

private func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
}

/// 按 Simple Cache 布局拼一个条目；`declaredKeyLength` 可与真实 key 长度不同，用于越界用例。
private func cacheEntry(key: [UInt8], payload: [UInt8], magic: UInt64 = 0xfcfb_6d1b_a772_5c30,
                        declaredKeyLength: UInt32? = nil) -> Data {
    var bytes = littleEndianBytes(magic) + littleEndianBytes(UInt32(5))
    bytes += littleEndianBytes(declaredKeyLength ?? UInt32(key.count)) + [UInt8](repeating: 0, count: 8)
    return Data(bytes + key + payload)
}

/// 夹具 entry_a_new.bin 中的完整 zstd 帧（内容为 oauth_usage_ok.json）。
private let fixtureFrame: [UInt8] = {
    let entry = [UInt8](fixtureData("claude-desktop/entry_a_new.bin"))
    let payload = Array(entry[(24 + usageKeyA.utf8.count)...])
    let size = payload.withUnsafeBytes { ZSTD_findFrameCompressedSize($0.baseAddress, $0.count) }
    precondition(ZSTD_isError(size) == 0)
    return Array(payload[..<size])
}()

private func responseTail(_ dateItem: String?) -> [UInt8] {
    var items = ["HTTP/1.1 200", "content-type:application/json"]
    if let dateItem { items.append(dateItem) }
    return [0, 0, 0, 0] + Array(items.joined(separator: "\0").utf8) + [0, 0]
}

private let zstdMagic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]
/// zstd 块头（3 字节小端）：最低位为"最后一块"，其后 2 位为类型（0 原样、1 RLE），其余为长度。
private func blockHeader(last: Bool, type: UInt32, size: UInt32) -> [UInt8] {
    Array(littleEndianBytes((last ? 1 : 0) | type << 1 | size << 3).prefix(3))
}
private func rleBlock(last: Bool, size: UInt32, byte: UInt8) -> [UInt8] { blockHeader(last: last, type: 1, size: size) + [byte] }
private func rawBlock(_ content: [UInt8]) -> [UInt8] { blockHeader(last: true, type: 0, size: UInt32(content.count)) + content }

private func frameSizeAccepted(_ frame: [UInt8]) -> Bool {
    frame.withUnsafeBytes { ZSTD_isError(ZSTD_findFrameCompressedSize($0.baseAddress, $0.count)) == 0 }
}
private func declaredContentSize(_ frame: [UInt8]) -> UInt64 {
    frame.withUnsafeBytes { ZSTD_getFrameContentSize($0.baseAddress, $0.count) }
}

private func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore 单测 \(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
private func write(_ data: Data, to url: URL, modified: Date? = nil) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
    if let modified { try! FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
}

private final class Recorder<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []
    func append(_ value: Value) -> Int { lock.withLock { values.append(value); return values.count } }
    var all: [Value] { lock.withLock { values } }
}

// MARK: 缓存条目

@Test func cacheKeyAndParseEntryAcceptSlicedData() throws {
    let entry = fixtureData("claude-desktop/entry_a_new.bin")
    // 条目前后各垫若干字节再切片：startIndex 不为 0
    let padded = Data(repeating: 0xEE, count: 37) + entry + Data(repeating: 0xEE, count: 5)
    let slice = padded[37 ..< 37 + entry.count]
    #expect(slice.startIndex == 37)
    #expect(ClaudeDesktopCache.cacheKey(inEntry: slice) == usageKeyA)

    let parsed = try #require(ClaudeDesktopCache.parseEntry(slice))
    #expect(parsed == ClaudeDesktopCache.parseEntry(entry))
    #expect(parsed.organizationID == organizationA)
    #expect(parsed.body == fixtureData("claude/oauth_usage_ok.json"))
    #expect(parsed.date == fixtureEntryDate)
    // 只含头部与 key 的切片（扫描时的读法）同样能取出 key
    #expect(ClaudeDesktopCache.cacheKey(inEntry: padded[37 ..< 37 + 24 + usageKeyA.utf8.count]) == usageKeyA)
}

@Test func cacheKeyRejectsBadHeaderAndKeyLengthOutOfRange() {
    let key = Array(usageKeyA.utf8)
    let maxKey = [UInt8](repeating: UInt8(ascii: "k"), count: ClaudeDesktopCache.maxKeyBytes)

    #expect(ClaudeDesktopCache.cacheKey(inEntry: Data()) == nil)
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: [], payload: [])) == nil, "恰好 24 字节")
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: [], payload: [1, 2, 3])) == nil, "key 长度为 0")
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: key, payload: [], magic: 0)) == nil, "魔数错误")
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: key, payload: [])) == usageKeyA, "key 恰好到条目末尾")
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: key, payload: [], declaredKeyLength: UInt32(key.count + 1))) == nil,
            "声明长度比剩余字节多 1")
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: key, payload: [], declaredKeyLength: .max)) == nil)
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: maxKey, payload: [])) == String(decoding: maxKey, as: UTF8.self),
            "恰好 maxKeyBytes")
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: maxKey + [UInt8(ascii: "k")], payload: [])) == nil,
            "超过 maxKeyBytes，即使数据足够")
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: [0xFF, 0xFE, 0x41], payload: [])) == nil, "非法 UTF-8")
    // 声明长度小于真实 key：按声明长度截取
    #expect(ClaudeDesktopCache.cacheKey(inEntry: cacheEntry(key: key, payload: [], declaredKeyLength: 3)) == "1/0")
}

@Test(arguments: [
    ("1/0/https://claude.ai/api/organizations/abc/usage?via=plan&pace=1", "abc"),
    ("1/0/https://claude.ai/api/organizations/abc/usage#frag", "abc"),
    ("https://api.anthropic.com/api/organizations/Org-1/usage", "Org-1"),
    ("1/0/https://claude.ai/api/organizations/abc/usage/history", nil),
    ("1/0/https://claude.ai/api/organizations/abc/usage/", nil),
    ("1/0/https://claude.ai/api/organizations/abc/usages", nil),
    ("1/0/https://claude.ai/api/organizations/abc", nil),
    ("1/0/https://claude.ai/api/organizations/abc?x=/usage", nil),
    ("1/0/https://example.com/api/organizations/abc/usage", nil),
    ("1/0/https://claude.ai/api/organizations//usage", nil),
    ("1/0/https://claude.ai/api/organizations/", nil),
    ("", nil),
] as [(String, String?)])
func usageOrganizationRequiresExactlyIDThenUsage(_ key: String, _ expected: String?) {
    #expect(ClaudeDesktopCache.usageOrganization(inKey: key) == expected)
}

@Test func parseEntryRejectsHandBuiltFramesWithHostileDeclaredSizes() throws {
    let key = Array(usageKeyA.utf8)
    func parse(_ frame: [UInt8]) -> ClaudeDesktopCache.Entry? {
        ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: frame + responseTail("date:Sat, 12 Dec 2026 04:20:22 GMT")))
    }

    // 帧头声明 1 TiB（单段、8 字节长度字段），实际只有 1 字节：帧结构完整，必须在分配内存前按声明长度拒绝
    let hugeDeclared = zstdMagic + [0xE0] + littleEndianBytes(UInt64(1) << 40) + rawBlock([0x7B])
    #expect(frameSizeAccepted(hugeDeclared))
    #expect(declaredContentSize(hugeDeclared) == UInt64(1) << 40)
    #expect(parse(hugeDeclared) == nil)

    // 声明长度比上限多 1
    let justOver = zstdMagic + [0xA0] + littleEndianBytes(UInt32(ClaudeDesktopCache.maxDecompressedBytes + 1)) + rawBlock([0x7B])
    #expect(frameSizeAccepted(justOver))
    #expect(declaredContentSize(justOver) == UInt64(ClaudeDesktopCache.maxDecompressedBytes + 1))
    #expect(parse(justOver) == nil)

    // 声明长度为 0 的合法空帧
    let declaredEmpty = zstdMagic + [0x20, 0x00] + rawBlock([])
    #expect(frameSizeAccepted(declaredEmpty))
    #expect(declaredContentSize(declaredEmpty) == 0)
    #expect(parse(declaredEmpty) == nil)

    // 未声明长度且解出 0 字节
    let unknownEmpty = zstdMagic + [0x00, 0x50] + rawBlock([])
    #expect(frameSizeAccepted(unknownEmpty))
    #expect(declaredContentSize(unknownEmpty) == CZSTD_CONTENTSIZE_UNKNOWN)
    #expect(parse(unknownEmpty) == nil)

    // 未声明长度，三个 128 KiB 的 RLE 块共 384 KiB：十几个字节的输入解出超过上限的数据
    let block = UInt32(131_072)
    let bomb = zstdMagic + [0x00, 0x50] + rleBlock(last: false, size: block, byte: 0x41)
        + rleBlock(last: false, size: block, byte: 0x41) + rleBlock(last: true, size: block, byte: 0x41)
    #expect(frameSizeAccepted(bomb))
    #expect(declaredContentSize(bomb) == CZSTD_CONTENTSIZE_UNKNOWN)
    #expect(parse(bomb) == nil)

    // 声明长度小于实际内容
    let underDeclared = zstdMagic + [0x20, 0x05] + rawBlock(Array("123456789".utf8))
    #expect(frameSizeAccepted(underDeclared))
    #expect(parse(underDeclared) == nil)

    // 对照：未声明长度、恰好等于上限的帧可以解出，说明以上拒绝来自长度判断而不是帧构造有误
    let atLimit = zstdMagic + [0x00, 0x50] + rleBlock(last: false, size: block, byte: 0x41) + rleBlock(last: true, size: block, byte: 0x41)
    let parsed = try #require(parse(atLimit))
    #expect(parsed.body == Data(repeating: 0x41, count: ClaudeDesktopCache.maxDecompressedBytes))
    #expect(parsed.date == fixtureEntryDate)
}

@Test func parseEntryRejectsMissingOrIncompleteFrames() {
    let key = Array(usageKeyA.utf8)
    #expect(ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: [])) == nil, "key 之后没有数据")
    #expect(ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: Array(zstdMagic.prefix(3)))) == nil)
    #expect(ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: zstdMagic)) == nil, "只有帧魔数")
    #expect(ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: [0, 0, 0, 0] + fixtureFrame)) == nil, "帧不紧跟 key")
    for length in stride(from: 5, to: fixtureFrame.count, by: 7) {
        #expect(ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: Array(fixtureFrame.prefix(length)))) == nil,
                "帧截断到 \(length) 字节")
    }
    // 非 usage key 即使帧完好也不解析
    let otherKey = Array("1/0/https://claude.ai/api/organizations/\(organizationA)/usage/history".utf8)
    #expect(ClaudeDesktopCache.parseEntry(cacheEntry(key: otherKey, payload: fixtureFrame)) == nil)
}

@Test(arguments: [
    ("date:Sat, 12 Dec 2026 04:20:22 GMT", 1_797_049_222.0),
    ("Date: Sat, 12 Dec 2026 04:20:22 GMT", 1_797_049_222.0),   // 冒号后带空格
    ("date:not a date", nil),
    ("DATE:Sat, 12 Dec 2026 04:20:22 GMT", nil),                 // 只认 date 与 Date 两种写法
    ("x-date:Sat, 12 Dec 2026 04:20:22 GMT", nil),               // 前一个字节不是 \0
    (nil, nil),
] as [(String?, Double?)])
func parseEntryReadsResponseDateFromTailBlock(_ dateItem: String?, _ expected: Double?) throws {
    let entry = cacheEntry(key: Array(usageKeyA.utf8), payload: fixtureFrame + responseTail(dateItem))
    let parsed = try #require(ClaudeDesktopCache.parseEntry(entry))
    #expect(parsed.date?.timeIntervalSince1970 == expected)
}

@Test func parseEntryToleratesTailWithoutTerminator() throws {
    let key = Array(usageKeyA.utf8)
    // 帧之后没有任何字节
    #expect(try #require(ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: fixtureFrame))).date == nil)
    // date 项后没有结尾的 \0：取到末尾
    let unterminated = fixtureFrame + [0] + Array("date:Sat, 12 Dec 2026 04:20:22 GMT".utf8)
    #expect(try #require(ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: unterminated))).date == fixtureEntryDate)
    // 尾块恰好以 "\0date" 结束：不越界
    #expect(try #require(ClaudeDesktopCache.parseEntry(cacheEntry(key: key, payload: fixtureFrame + [0] + Array("date".utf8)))).date == nil)
}

@Test func scanOnlyLooksAtNewestEntriesAndIgnoresSymlinksAndDirectories() throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("Cache_Data", isDirectory: true)
    let outside = root.appendingPathComponent("outside.bin")
    let usageEntry = fixtureData("claude-desktop/entry_a_new.bin")
    let otherEntry = fixtureData("claude-desktop/entry_not_usage.bin")
    write(usageEntry, to: outside)

    // 指向目录外有效条目的符号链接、以 _0 结尾的子目录：都不读
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("dddddddddddddd01_0"), withDestinationURL: outside)
    try FileManager.default.createDirectory(at: directory.appendingPathComponent("dddddddddddddd02_0"), withIntermediateDirectories: true)
    #expect(ClaudeDesktopCache.scan(directory: directory, organizationID: organizationA) == .miss(.noUsageEntry))

    // maxScannedEntries 个较新的无关条目把唯一的 usage 条目挤出扫描范围
    let usageFile = directory.appendingPathComponent("ffffffffffffffff_0")
    write(usageEntry, to: usageFile, modified: referenceNow - 10_000)
    for index in 0 ..< ClaudeDesktopCache.maxScannedEntries {
        write(otherEntry, to: directory.appendingPathComponent(String(format: "%016x_0", index)), modified: referenceNow - Double(index))
    }
    #expect(ClaudeDesktopCache.scan(directory: directory, organizationID: organizationA) == .miss(.noUsageEntry))

    // 它变成最新的之后即被取到
    try FileManager.default.setAttributes([.modificationDate: referenceNow + 1], ofItemAtPath: usageFile.path)
    guard case .found(let reading) = ClaudeDesktopCache.scan(directory: directory, organizationID: organizationA) else {
        Issue.record("应取到 usage 条目")
        return
    }
    #expect(reading.source == .claudeDesktopCache)
    #expect(reading.dataTime == fixtureEntryDate)
    #expect(reading.windows.map(\.id) == ["session", "weekly_all", "weekly_scoped"])

    // 目录路径本身是普通文件
    #expect(ClaudeDesktopCache.scan(directory: outside, organizationID: organizationA) == .miss(.directoryUnavailable))
    // 组织 ID 为空串不匹配任何条目
    #expect(ClaudeDesktopCache.scan(directory: directory, organizationID: "") == .miss(.noUsageEntry))
}

@Test func scanReportsUnparseableWhenBodyIsNotUsageJSON() {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    // 帧完好但内容不是用量 JSON（384 KiB 的炸弹帧同理被拒）
    let notJSON = zstdMagic + [0x20, 0x03] + rawBlock(Array("abc".utf8))
    write(cacheEntry(key: Array(usageKeyA.utf8), payload: notJSON), to: root.appendingPathComponent("00000000000000a1_0"))
    #expect(ClaudeDesktopCache.scan(directory: root, organizationID: organizationA) == .miss(.unparseable))
}

// MARK: 用量解析

private func windowIDs(_ json: String) -> [String]? {
    guard case .success(let windows) = ClaudeUsageParser.parse(Data(json.utf8)) else { return nil }
    return windows.map { "\($0.id)=\($0.usedPercent)" }
}

@Test func usageParserSkipsNonNumericPercentAndKeepsIDsUnique() {
    // 布尔值不是数字；放不进 Int 的数跳过
    #expect(windowIDs(#"{"five_hour":{"utilization":true},"seven_day":{"utilization":1e300},"limits":[{"kind":"session","percent":false}]}"#) == nil)
    // 固定字段无效时取 limits 中第一个有效的同类项
    #expect(windowIDs(#"{"five_hour":{"utilization":"20"},"limits":[{"kind":"session"},{"kind":"session","percent":7},{"kind":"session","percent":9}]}"#)
            == ["session=7"])
    // 负数与半数按远离零方向取整
    #expect(windowIDs(#"{"five_hour":{"utilization":-0.5},"seven_day":{"utilization":0.5}}"#) == ["session=-1", "weekly_all=1"])
    // 未知 kind 重名时编号；与已有 id 相同的 kind 不产生重复 id；非字符串与空 kind 跳过
    #expect(windowIDs(#"{"limits":[{"kind":"x","percent":1},{"kind":"weekly_scoped","percent":2},{"kind":"weekly_scoped","percent":3},{"kind":"x","percent":4},{"kind":"weekly_scoped.2","percent":5},{"kind":7,"percent":6},{"kind":"","percent":8},"junk"]}"#)
            == ["weekly_scoped=2", "weekly_scoped.2=3", "x=1", "x.2=4", "weekly_scoped.2.2=5"])
    // limits 不是数组、固定字段不是对象
    #expect(windowIDs(#"{"five_hour":3,"seven_day":[],"limits":{"kind":"session","percent":1}}"#) == nil)
}

// MARK: 凭证与组织

@Test func keychainServicesDeriveSuffixFromHomePath() {
    let expected = ["Claude Code-credentials", "Claude Code-credentials-ee16a9f4"]
    #expect(ClaudeCredentials.keychainServices(homeDirectory: URL(fileURLWithPath: "/Users/tester")) == expected)
    #expect(ClaudeCredentials.keychainServices(homeDirectory: URL(fileURLWithPath: "/Users/tester/", isDirectory: true)) == expected)
    #expect(ClaudeCredentials.keychainServices(homeDirectory: URL(fileURLWithPath: "/Users/other"))[1] != expected[1])
}

@Test(arguments: [
    (#"{"oauthAccount":{"organizationUuid":"org-1","emailAddress":"SENTINEL@example.com"}}"#, ClaudeJSONOrganization.found("org-1")),
    (#"{"oauthAccount":{"organizationUuid":""}}"#, .absent),
    (#"{"oauthAccount":{"organizationUuid":42}}"#, .absent),
    (#"{"oauthAccount":{"organizationUuid":null}}"#, .absent),
    (#"{"oauthAccount":"text"}"#, .absent),
    (#"{"oauthAccount":null}"#, .absent),
    ("{}", .absent),
    ("[]", .unreadable),
    ("null", .unreadable),
    (#""text""#, .unreadable),
    (#"{"oauthAccount":{"organizationUuid":"org-1""#, .unreadable),
    ("", .unreadable),
])
func organizationIDDistinguishesAbsentFromUnreadable(_ json: String, _ expected: ClaudeJSONOrganization) {
    #expect(ClaudeCredentials.organizationID(fromClaudeJSON: Data(json.utf8)) == expected)
}

@Test func organizationCacheHandlesFirstReadFailureAndSymlinkedFile() throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent(".claude.json")

    // 第一次就读到半截文件：没有可沿用的值；文件写完后（修改时间不变也要）能读到
    let cache = ClaudeOrganizationCache(fileURL: file)
    write(Data(#"{"oauthAccount":{"organ"#.utf8), to: file, modified: referenceNow - 100)
    #expect(cache.current() == nil)
    write(Data(#"{"oauthAccount":{"organizationUuid":"org-1"}}"#.utf8), to: file, modified: referenceNow - 100)
    #expect(cache.current() == "org-1")

    // 符号链接：按目标文件的修改时间失效
    let target = root.appendingPathComponent("real.json")
    let link = root.appendingPathComponent("link.json")
    write(Data(#"{"oauthAccount":{"organizationUuid":"org-1"}}"#.utf8), to: target, modified: referenceNow - 100)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let linked = ClaudeOrganizationCache(fileURL: link)
    #expect(linked.current() == "org-1")
    write(Data(#"{"oauthAccount":{"organizationUuid":"org-2"}}"#.utf8), to: target, modified: referenceNow - 50)
    #expect(linked.current() == "org-2")
    try FileManager.default.removeItem(at: target)
    #expect(linked.current() == nil)
}

@Test func keychainPayloadParsingOnlyNeedsAccessToken() {
    func parse(_ json: String) -> ClaudeOAuthCredential? { ClaudeCredentials.parse(keychainPayload: Data(json.utf8)) }
    let expiry = Date(timeIntervalSince1970: 1_797_067_570)
    #expect(parse(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":1797067570000}}"#) == ClaudeOAuthCredential(accessToken: "t", expiresAt: expiry))
    #expect(parse(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":1797067570000.0}}"#)?.expiresAt == expiry)
    #expect(parse(#"{"claudeAiOauth":{"accessToken":""}}"#) == ClaudeOAuthCredential(accessToken: "", expiresAt: nil))
    #expect(parse(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":"1797067570000"}}"#)?.expiresAt == nil)
    #expect(parse(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":true}}"#)?.expiresAt == nil)
    #expect(parse(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":null}}"#)?.expiresAt == nil)
    #expect(parse(#"{"claudeAiOauth":{"accessToken":123}}"#) == nil)
    #expect(parse(#"{"claudeAiOauth":{"accessToken":null}}"#) == nil)
    #expect(parse(#"{"claudeAiOauth":{}}"#) == nil)
    #expect(parse(#"{"claudeAiOauth":"text"}"#) == nil)
    #expect(parse(#"{"mcpOAuth":{}}"#) == nil)
    #expect(parse("[]") == nil)
    #expect(parse("") == nil)
    #expect(parse("not json") == nil)
}

@Test func credentialSelectionPrefersLatestExpiryAmongNonEmptyTokens() {
    func credential(_ token: String, _ offset: TimeInterval?) -> ClaudeOAuthCredential {
        ClaudeOAuthCredential(accessToken: token, expiresAt: offset.map { referenceNow + $0 })
    }
    func select(_ candidates: [ClaudeOAuthCredential]) -> Result<ClaudeOAuthCredential, AgentIssue> {
        ClaudeCredentials.select(candidates, now: referenceNow)
    }
    #expect(select([]) == .failure(.notLoggedIn))
    #expect(select([credential("", 100), credential("", nil)]) == .failure(.credentialExpired))
    #expect(select([credential("a", 100), credential("b", 200)]) == .success(credential("b", 200)))
    #expect(select([credential("b", 200), credential("a", 100)]) == .success(credential("b", 200)))
    // 没有过期时间的排在有过期时间的之后；只有它时视为未过期
    #expect(select([credential("n", nil), credential("a", 100)]) == .success(credential("a", 100)))
    #expect(select([credential("n", nil)]) == .success(credential("n", nil)))
    // 最新的一条已过期：不回退到更旧的；恰好等于 now 也算过期
    #expect(select([credential("a", -10), credential("n", nil)]) == .failure(.credentialExpired))
    #expect(select([credential("a", 0)]) == .failure(.credentialExpired))
    #expect(select([credential("a", 1)]) == .success(credential("a", 1)))
    // 空 token 的条目即使过期时间更晚也不参与选择
    #expect(select([credential("", 900), credential("a", 100)]) == .success(credential("a", 100)))
}

@Test func credentialDescriptionNeverContainsToken() {
    let credential = ClaudeOAuthCredential(accessToken: "sk-ant-oat01-SENTINEL-ACCESS", expiresAt: referenceNow)
    #expect("\(credential)" == "ClaudeOAuthCredential(<redacted>)")
    #expect(!String(describing: [credential]).contains("SENTINEL"))
    #expect(!String(describing: Optional(credential)).contains("SENTINEL"))
}

// MARK: 子进程（只运行 echo / sh / sleep，不运行 security）

@Test func keychainLookupMapsExitStatus() {
    typealias Outcome = ClaudeCredentials.SubprocessResult
    #expect(ClaudeCredentials.keychainLookup(from: Outcome(status: 0, exitedNormally: true, output: Data("{\"a\":1}\n".utf8)))
            == .found(Data("{\"a\":1}".utf8)))
    #expect(ClaudeCredentials.keychainLookup(from: Outcome(status: 0, exitedNormally: true, output: Data("x\r\n\n".utf8))) == .found(Data("x".utf8)))
    #expect(ClaudeCredentials.keychainLookup(from: Outcome(status: 0, exitedNormally: true, output: Data())) == .found(Data()))
    #expect(ClaudeCredentials.keychainLookup(from: Outcome(status: 44, exitedNormally: true, output: Data())) == .notFound)
    #expect(ClaudeCredentials.keychainLookup(from: Outcome(status: 51, exitedNormally: true, output: Data())) == .failed, "用户拒绝访问")
    #expect(ClaudeCredentials.keychainLookup(from: Outcome(status: 1, exitedNormally: true, output: Data("partial".utf8))) == .failed)
    #expect(ClaudeCredentials.keychainLookup(from: Outcome(status: 15, exitedNormally: false, output: Data())) == .failed, "超时被终止")
    #expect(ClaudeCredentials.keychainLookup(from: Outcome(status: 0, exitedNormally: false, output: Data("x".utf8))) == .failed)
    #expect(ClaudeCredentials.keychainLookup(from: nil) == .failed, "无法启动")
}

@Test(.timeLimit(.minutes(1))) func subprocessCollectsOutputAndIsTerminatedOnTimeout() throws {
    let echo = try #require(ClaudeCredentials.runSubprocess(
        executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["a b", "$HOME;", "-n"], timeout: 10))
    // 参数原样传递，不经过 shell 展开
    #expect(echo == .init(status: 0, exitedNormally: true, output: Data("a b $HOME; -n\n".utf8)))

    let exit44 = try #require(ClaudeCredentials.runSubprocess(
        executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo out; echo err >&2; exit 44"], timeout: 10))
    #expect(exit44 == .init(status: 44, exitedNormally: true, output: Data("out\n".utf8)), "标准错误不进入输出")

    let started = Date()
    let hung = try #require(ClaudeCredentials.runSubprocess(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], timeout: 0.3))
    #expect(!hung.exitedNormally)
    #expect(Date().timeIntervalSince(started) < 10)
    #expect(ClaudeCredentials.keychainLookup(from: hung) == .failed)

    #expect(ClaudeCredentials.runSubprocess(
        executable: URL(fileURLWithPath: "/nonexistent-dir/no-such-tool"), arguments: [], timeout: 1) == nil)
}

/// 超时后的返回上限：`timeout` 加不超过 3 秒的宽限，与子进程是否响应信号、是否留下孙进程无关。
private let subprocessGraceLimit: TimeInterval = 3

private func runShell(_ script: String, timeout: TimeInterval) throws -> (result: ClaudeCredentials.SubprocessResult, elapsed: TimeInterval) {
    let started = Date()
    let result = try #require(ClaudeCredentials.runSubprocess(
        executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: timeout))
    return (result, Date().timeIntervalSince(started))
}

@Test(.timeLimit(.minutes(1))) func subprocessIgnoringSIGTERMIsKilledAfterGrace() throws {
    // 被忽略的信号在 exec 后仍被忽略：sleep 不响应 SIGTERM，只有 SIGKILL 能结束它
    let stubborn = try runShell("trap '' TERM; exec /bin/sleep 30", timeout: 0.3)
    #expect(stubborn.elapsed < 0.3 + subprocessGraceLimit)
    #expect(stubborn.result == .init(status: SIGKILL, exitedNormally: false, output: Data()))
    #expect(ClaudeCredentials.keychainLookup(from: stubborn.result) == .failed)
    #expect(Providers.keychainItemExists(from: stubborn.result) == nil)
}

@Test(.timeLimit(.minutes(1))) func subprocessTimeoutIsNeverReportedAsNormalExit() throws {
    // 子进程捕获 SIGTERM 后以 0 退出：仍按超时归类，已输出的半截内容不会被当成完整结果
    let graceful = try runShell("trap 'exit 0' TERM; echo partial; while :; do /bin/sleep 0.1; done", timeout: 0.3)
    #expect(graceful.elapsed < 0.3 + subprocessGraceLimit)
    #expect(!graceful.result.exitedNormally)
    #expect(graceful.result.output == Data("partial\n".utf8))
    #expect(ClaudeCredentials.keychainLookup(from: graceful.result) == .failed)
    #expect(Providers.keychainItemExists(from: graceful.result) == nil)
}

@Test(.timeLimit(.minutes(1))) func subprocessReturnsWhileGrandchildHoldsPipe() throws {
    // 孙进程继承了标准输出，子进程自己先退出：管道写端仍开着，EOF 要等孙进程结束才到
    let exited = try runShell("/bin/sleep 6 & echo out; exit 44", timeout: 10)
    #expect(exited.elapsed < subprocessGraceLimit)
    #expect(exited.result == .init(status: 44, exitedNormally: true, output: Data("out\n".utf8)))

    // 三种情况叠加：超时、子进程忽略 SIGTERM、孙进程持有管道
    let hung = try runShell("trap '' TERM; /bin/sleep 6 & echo out; exec /bin/sleep 30", timeout: 0.3)
    #expect(hung.elapsed < 0.3 + subprocessGraceLimit)
    #expect(hung.result == .init(status: SIGKILL, exitedNormally: false, output: Data("out\n".utf8)))
}

@Test(.timeLimit(.minutes(1))) func subprocessCollectsOutputLargerThanPipeBuffer() throws {
    // 超过管道缓冲（64 KB）的输出必须边运行边读，否则子进程阻塞在写入直到超时
    let large = try runShell("i=0; while [ $i -lt 4000 ]; do echo 0123456789012345678901234567890123456789012345678; i=$((i+1)); done", timeout: 20)
    #expect(large.result.exitedNormally && large.result.status == 0)
    #expect(large.result.output.count == 4000 * 50)
}

// MARK: 取数流程（临时 home + 假 transport / 钥匙串）

private struct FetchSetup {
    var organizationFile = false
    var desktopEntryAge: TimeInterval? = nil
    var baseScript: [KeychainLookup] = [.notFound]
    var suffixedScript: [KeychainLookup] = [.notFound]
    var statuses: [Int] = [200]
    var backoffUntil: Date? = nil
}
private struct FetchRun {
    let outcome: FetchOutcome
    let requests: [URLRequest]
    let keychainCalls: [String]
    var bearerTokens: [String?] { requests.map { $0.value(forHTTPHeaderField: "authorization") } }
}

private func keychainPayload(token: String, expiresIn: TimeInterval? = 3600) -> KeychainLookup {
    let expiry = expiresIn.map { ",\"expiresAt\":\(Int((referenceNow + $0).timeIntervalSince1970 * 1000))" } ?? ""
    return .found(Data("{\"claudeAiOauth\":{\"accessToken\":\"\(token)\"\(expiry),\"refreshToken\":\"SENTINEL-REFRESH\"}}".utf8))
}

private func runFetch(_ setup: FetchSetup) async -> FetchRun {
    let home = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: home) }
    if setup.organizationFile { write(fixtureData("claude/claude_json.json"), to: home.appendingPathComponent(".claude.json")) }
    if let age = setup.desktopEntryAge {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let entry = cacheEntry(key: Array(usageKeyA.utf8),
                               payload: fixtureFrame + responseTail("date:" + date.string(from: referenceNow - age)))
        write(entry, to: home.appendingPathComponent("Library/Application Support/Claude/Cache/Cache_Data/0123456789abcdef_0"))
    }
    let requests = Recorder<URLRequest>()
    let keychainCalls = Recorder<String>()
    let transport: HTTPTransport = { request in
        let status = setup.statuses[min(requests.append(request), setup.statuses.count) - 1]
        if status == 0 { throw URLError(.timedOut) }
        return HTTPResponse(status: status, headers: status == 429 ? ["retry-after": "574"] : [:],
                            body: status == 200 ? fixtureData("claude/oauth_usage_ok.json") : Data("SENTINEL-BODY".utf8))
    }
    let keychain: KeychainReader = { service in
        let all = keychainCalls.all
        _ = keychainCalls.append(service)
        let script = service == ClaudeCredentials.baseService ? setup.baseScript : setup.suffixedScript
        return script[min(all.filter { $0 == service }.count, script.count - 1)]
    }
    let fetcher = ClaudeProvider.makeFetcher(homeDirectory: home, transport: transport, keychain: keychain)
    let outcome = await fetcher(FetchContext(now: referenceNow, previous: nil, backoffUntil: setup.backoffUntil))
    return FetchRun(outcome: outcome, requests: requests.all, keychainCalls: keychainCalls.all)
}

@Test func fetcherUsesFreshDesktopCacheWithoutKeychainOrNetwork() async {
    let run = await runFetch(FetchSetup(organizationFile: true, desktopEntryAge: 120, baseScript: [keychainPayload(token: "tok-1")]))
    #expect(run.outcome.issue == nil)
    #expect(run.outcome.reading?.source == .claudeDesktopCache)
    #expect(run.outcome.reading?.dataTime == referenceNow - 120)
    #expect(run.requests.isEmpty)
    #expect(run.keychainCalls.isEmpty)
}

@Test func fetcherFallsBackToOAuthWithExactLegacyHeaders() async throws {
    // 缓存 20 分钟前：不够新鲜，走 OAuth；成功后用接口数据
    let run = await runFetch(FetchSetup(organizationFile: true, desktopEntryAge: 1200, baseScript: [keychainPayload(token: "tok-1")]))
    #expect(run.outcome.issue == nil)
    #expect(run.outcome.reading?.source == .claudeOAuth)
    #expect(run.outcome.reading?.dataTime == referenceNow)
    #expect(run.keychainCalls.count == 2 && run.keychainCalls[0] == ClaudeCredentials.baseService
            && run.keychainCalls[1].hasPrefix(ClaudeCredentials.baseService + "-"))

    let request = try #require(run.requests.first)
    #expect(run.requests.count == 1)
    #expect(request.url == ClaudeProvider.usageURL)
    #expect(request.httpMethod == "GET")
    #expect(request.timeoutInterval == 12)
    #expect(request.httpBody == nil)
    // 恰为 0.2.8 的四项，无多余请求头（键名大小写由 URLRequest 规范化，比较时统一小写）
    let sentHeaders = Dictionary(uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) })
    #expect(sentHeaders == [
        "authorization": "Bearer tok-1", "anthropic-beta": "oauth-2025-04-20",
        "anthropic-version": "2023-06-01", "user-agent": "claude-code/2.1.179",
    ])
}

@Test func fetcherKeepsStaleDesktopReadingWhenOAuthFails() async {
    // 缓存 20 分钟前 + 接口限流：缓存兜底并报告限流
    let limited = await runFetch(FetchSetup(organizationFile: true, desktopEntryAge: 1200,
                                            baseScript: [keychainPayload(token: "tok-1")], statuses: [429]))
    #expect(limited.outcome.issue == .rateLimited(retryAfter: 574))
    #expect(limited.outcome.reading?.source == .claudeDesktopCache)
    #expect(limited.requests.count == 1)

    // 退避期：不读钥匙串、不联网
    let backoff = await runFetch(FetchSetup(organizationFile: true, desktopEntryAge: 1200,
                                            baseScript: [keychainPayload(token: "tok-1")], backoffUntil: referenceNow + 300))
    #expect(backoff.outcome.issue == .backoff(until: referenceNow + 300))
    #expect(backoff.outcome.reading?.source == .claudeDesktopCache)
    #expect(backoff.requests.isEmpty && backoff.keychainCalls.isEmpty)

    // 传输层错误与非 2xx 的响应体都不进入结果
    let timedOut = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-1")], statuses: [0]))
    #expect(timedOut.outcome == FetchOutcome(reading: nil, issue: .network(code: -1001)))
    let serverError = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-1")], statuses: [500]))
    #expect(serverError.outcome == FetchOutcome(reading: nil, issue: .httpStatus(500)))
    #expect(!String(describing: serverError.outcome).contains("SENTINEL"))
}

@Test func fetcherRetriesOnceAfter401OnlyWhenTokenChanged() async {
    let rotated = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-1"), keychainPayload(token: "tok-2")], statuses: [401, 200]))
    #expect(rotated.outcome.issue == nil)
    #expect(rotated.outcome.reading?.source == .claudeOAuth)
    #expect(rotated.bearerTokens == ["Bearer tok-1", "Bearer tok-2"])

    let unchanged = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-1")], statuses: [401, 200]))
    #expect(unchanged.outcome == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(unchanged.bearerTokens == ["Bearer tok-1"])

    // 新 token 仍被拒：只重试一次
    let stillRejected = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-1"), keychainPayload(token: "tok-2"), keychainPayload(token: "tok-3")],
                                                  statuses: [401]))
    #expect(stillRejected.outcome == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(stillRejected.bearerTokens == ["Bearer tok-1", "Bearer tok-2"])

    // 重读时钥匙串失败或条目已过期：保持 401 的结论，不再请求
    let rereadFailed = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-1"), .failed], statuses: [401, 200]))
    #expect(rereadFailed.outcome == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(rereadFailed.requests.count == 1)
    let rereadExpired = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-1"), keychainPayload(token: "tok-2", expiresIn: -1)],
                                                  statuses: [401, 200]))
    #expect(rereadExpired.outcome == FetchOutcome(reading: nil, issue: .unauthorized))
    #expect(rereadExpired.requests.count == 1)

    // 403 与 401 同样处理
    let forbidden = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-1"), keychainPayload(token: "tok-2")], statuses: [403, 200]))
    #expect(forbidden.bearerTokens == ["Bearer tok-1", "Bearer tok-2"])
}

@Test func fetcherMapsKeychainStatesWithoutSendingRequests() async {
    let cases: [(FetchSetup, AgentIssue)] = [
        (FetchSetup(), .notLoggedIn),
        (FetchSetup(baseScript: [.failed]), .credentialUnreadable),
        (FetchSetup(baseScript: [.notFound], suffixedScript: [.failed]), .credentialUnreadable),
        // 条目内容不是凭证 JSON：一个都没收集到，另一条读取失败时按读不出，否则按未登录
        (FetchSetup(baseScript: [.found(Data("garbage".utf8))], suffixedScript: [.failed]), .credentialUnreadable),
        (FetchSetup(baseScript: [.found(Data("garbage".utf8))]), .notLoggedIn),
        (FetchSetup(baseScript: [keychainPayload(token: "")]), .credentialExpired),
        (FetchSetup(baseScript: [keychainPayload(token: "tok-1", expiresIn: -60)]), .credentialExpired),
    ]
    for (setup, issue) in cases {
        let run = await runFetch(setup)
        #expect(run.outcome == FetchOutcome(reading: nil, issue: issue))
        #expect(run.requests.isEmpty)
    }
    // 一条读取失败、另一条可用：用可用的那条
    let partial = await runFetch(FetchSetup(baseScript: [.failed], suffixedScript: [keychainPayload(token: "tok-s")]))
    #expect(partial.outcome.issue == nil)
    #expect(partial.bearerTokens == ["Bearer tok-s"])
    // 带后缀条目到期更晚：取它
    let newerSuffixed = await runFetch(FetchSetup(baseScript: [keychainPayload(token: "tok-old", expiresIn: 60)],
                                                  suffixedScript: [keychainPayload(token: "tok-new", expiresIn: 7200)]))
    #expect(newerSuffixed.bearerTokens == ["Bearer tok-new"])
}
