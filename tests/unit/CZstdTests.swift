// CZstd 白盒单测：直接调用内嵌解码器，覆盖正常帧、截断帧、非 zstd 数据与容量不足。
// 夹具为 tests/fixtures/claude-desktop 下的缓存条目（布局见 make_entries.py），只读使用。
import Testing
import Foundation
import CZstd

/// 条目中 key 之后的全部字节（zstd 帧 + 尾块）。头部 24 字节，偏移 12 为小端 UInt32 的 key 长度。
private func payloadAfterKey(_ entry: Data) -> Data {
    let bytes = [UInt8](entry)
    let keyLength = Int(bytes[12]) | Int(bytes[13]) << 8 | Int(bytes[14]) << 16 | Int(bytes[15]) << 24
    return Data(bytes[(24 + keyLength)...])
}

private func frameCompressedSize(_ source: Data) -> Int? {
    let size = source.withUnsafeBytes { ZSTD_findFrameCompressedSize($0.baseAddress, $0.count) }
    return ZSTD_isError(size) == 0 ? size : nil
}

private func frameContentSize(_ source: Data) -> UInt64 {
    source.withUnsafeBytes { ZSTD_getFrameContentSize($0.baseAddress, $0.count) }
}

/// 把 source 当作完整帧解压到 capacity 字节的缓冲区；解码器报错时返回 nil。
private func decompress(_ source: Data, capacity: Int) -> Data? {
    var output = [UInt8](repeating: 0, count: capacity)
    let written = source.withUnsafeBytes { src in
        output.withUnsafeMutableBytes { dst in
            ZSTD_decompress(dst.baseAddress, dst.count, src.baseAddress, src.count)
        }
    }
    guard ZSTD_isError(written) == 0 else { return nil }
    return Data(output[..<written])
}

@Test func zstdDecompressesDesktopCacheFrameToOriginalJSON() throws {
    let original = try Data(contentsOf: unitFixtureURL("claude/oauth_usage_ok.json"))
    let payload = payloadAfterKey(try Data(contentsOf: unitFixtureURL("claude-desktop/entry_a_new.bin")))
    #expect(Array(payload.prefix(4)) == [0x28, 0xB5, 0x2F, 0xFD])

    // 帧长度由解码器给出，帧之后紧跟尾块
    let frameSize = try #require(frameCompressedSize(payload))
    #expect(frameSize < payload.count)
    #expect(Array(payload.dropFirst(frameSize).prefix(12)) == Array("\0\0\0\0HTTP/1.1".utf8))

    let frame = payload.prefix(frameSize)
    #expect(frameContentSize(frame) == UInt64(original.count))
    #expect(decompress(frame, capacity: 262_144) == original)
    // 容量恰好等于原文长度也能解出
    #expect(decompress(frame, capacity: original.count) == original)
}

@Test func zstdTruncatedFrameReportsErrorWithoutCrashing() throws {
    // entry_truncated.bin 的帧只保留前一半、无尾块
    let truncated = payloadAfterKey(try Data(contentsOf: unitFixtureURL("claude-desktop/entry_truncated.bin")))
    #expect(Array(truncated.prefix(4)) == [0x28, 0xB5, 0x2F, 0xFD])
    #expect(frameCompressedSize(truncated) == nil)
    #expect(decompress(truncated, capacity: 262_144) == nil)

    // 对完整帧逐字节截短：任何前缀都报错，不越界、不崩溃
    let payload = payloadAfterKey(try Data(contentsOf: unitFixtureURL("claude-desktop/entry_a_new.bin")))
    let frameSize = try #require(frameCompressedSize(payload))
    for length in 1..<frameSize {
        let prefix = payload.prefix(length)
        #expect(frameCompressedSize(prefix) == nil, "前缀长度 \(length)")
        #expect(decompress(prefix, capacity: 262_144) == nil, "前缀长度 \(length)")
    }
}

@Test func zstdRejectsNonZstdDataAndTooSmallOutput() throws {
    // gzip 体（魔数 1F 8B）与空输入都不是 zstd 帧
    let gzipPayload = payloadAfterKey(try Data(contentsOf: unitFixtureURL("claude-desktop/entry_gzip.bin")))
    #expect(Array(gzipPayload.prefix(2)) == [0x1F, 0x8B])
    #expect(frameCompressedSize(gzipPayload) == nil)
    #expect(frameContentSize(gzipPayload) == CZSTD_CONTENTSIZE_ERROR)
    #expect(decompress(gzipPayload, capacity: 262_144) == nil)
    // 空输入：ZSTD_decompress 视为零个帧，返回 0 字节且不报错；只有 ZSTD_findFrameCompressedSize 报错。
    // 调用方必须先用后者确认帧完整，并拒绝长度为 0 的解压结果。
    #expect(frameCompressedSize(Data()) == nil)
    #expect(decompress(Data(), capacity: 16) == Data())

    // 输出缓冲区小于原文时报错，不写出界
    let original = try Data(contentsOf: unitFixtureURL("claude/oauth_usage_ok.json"))
    let payload = payloadAfterKey(try Data(contentsOf: unitFixtureURL("claude-desktop/entry_a_new.bin")))
    let frame = payload.prefix(try #require(frameCompressedSize(payload)))
    #expect(decompress(frame, capacity: original.count - 1) == nil)
    #expect(decompress(frame, capacity: 0) == nil)
}
