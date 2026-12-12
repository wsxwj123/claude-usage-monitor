// Claude Desktop 缓存读取（INTERFACE 3.5.2）：Chromium Simple Cache 条目解析、zstd 解压、目录扫描。
// 输入是另一个程序随时可能改写的文件：所有长度先校验再使用，任何不符都返回 nil，不得崩溃。
// 只读，不写该目录；非本组织 usage 的条目内容不离开局部变量。
import Foundation
import CZstd

public enum ClaudeDesktopCache {
    public static let headerSize = 24
    public static let maxEntryBytes = 524_288          // 大于此值的条目不读
    public static let maxScannedEntries = 400          // 按 mtime 只看最新 400 个
    public static let maxKeyBytes = 8_192
    public static let maxDecompressedBytes = 262_144

    public struct Entry: Equatable, Sendable {
        public let organizationID: String
        public let body: Data       // 解压后的 JSON
        public let date: Date?      // 响应头 Date
    }

    private static let entryMagic: UInt64 = 0xfcfb_6d1b_a772_5c30
    private static let zstdFrameMagic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]

    public static func cacheKey(inEntry bytes: Data) -> String? {
        guard let range = keyRange(inEntry: bytes) else { return nil }
        return String(data: bytes[range], encoding: .utf8)
    }

    public static func usageOrganization(inKey key: String) -> String? {
        guard key.contains("claude.ai") || key.contains("anthropic.com"),
              let marker = key.range(of: "/api/organizations/") else { return nil }
        // 查询串与片段不属于路径
        let path = key[marker.upperBound...].prefix { $0 != "?" && $0 != "#" }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 2, !segments[0].isEmpty, segments[1] == "usage" else { return nil }
        return String(segments[0])
    }

    public static func parseEntry(_ bytes: Data) -> Entry? {
        guard let keyRange = keyRange(inEntry: bytes),
              let key = String(data: bytes[keyRange], encoding: .utf8),
              let organizationID = usageOrganization(inKey: key) else { return nil }
        let payload = bytes[keyRange.upperBound...]
        guard payload.count >= zstdFrameMagic.count, payload.prefix(zstdFrameMagic.count).elementsEqual(zstdFrameMagic),
              let (body, frameSize) = decompressFirstFrame(payload) else { return nil }
        return Entry(organizationID: organizationID, body: body, date: responseDate(in: payload.dropFirst(frameSize)))
    }

    public static func scan(directory: URL, organizationID: String) -> DesktopCacheScan {
        let propertyKeys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(propertyKeys), options: []) else {
            return .miss(.directoryUnavailable)
        }

        var files: [(url: URL, size: Int, modified: Date)] = []
        for url in children where url.lastPathComponent.hasSuffix("_0") {
            // 符号链接的 isRegularFile 为 false，不会被跟随到目录之外
            guard let values = try? url.resourceValues(forKeys: propertyKeys), values.isRegularFile == true,
                  let size = values.fileSize, size > headerSize, size <= maxEntryBytes,
                  let modified = values.contentModificationDate else { continue }
            files.append((url, size, modified))
        }
        files.sort { $0.modified > $1.modified }

        let wantedOrganization = organizationID.lowercased()
        var sawUsageKey = false
        var best: AgentReading?
        for file in files.prefix(maxScannedEntries) {
            // 先只读头部取 key，绝大多数条目与用量无关，不必读全文
            guard let head = readPrefix(of: file.url, count: min(file.size, headerSize + maxKeyBytes)),
                  let key = cacheKey(inEntry: head),
                  usageOrganization(inKey: key)?.lowercased() == wantedOrganization else { continue }
            sawUsageKey = true
            // 读头部与读全文之间文件可能被改写：重新核对大小与组织
            guard let bytes = try? Data(contentsOf: file.url), bytes.count <= maxEntryBytes,
                  let entry = parseEntry(bytes), entry.organizationID.lowercased() == wantedOrganization,
                  case .success(let windows) = ClaudeUsageParser.parse(entry.body) else { continue }
            let dataTime = entry.date ?? file.modified
            if best.map({ dataTime > $0.dataTime }) ?? true {
                best = AgentReading(windows: windows, balance: nil, platform: nil,
                                    source: .claudeDesktopCache, dataTime: dataTime)
            }
        }
        if let best { return .found(best) }
        return .miss(sawUsageKey ? .unparseable : .noUsageEntry)
    }

    /// key 在条目中的字节范围。`bytes` 可能是切片，下标一律从 `startIndex` 起算。
    private static func keyRange(inEntry bytes: Data) -> Range<Data.Index>? {
        guard bytes.count > headerSize,
              littleEndian(UInt64.self, in: bytes, at: 0) == entryMagic else { return nil }
        let keyLength = Int(littleEndian(UInt32.self, in: bytes, at: 12))
        guard keyLength > 0, keyLength <= maxKeyBytes, keyLength <= bytes.count - headerSize else { return nil }
        let start = bytes.startIndex + headerSize
        return start ..< start + keyLength
    }

    /// 调用方保证 `offset + T 的字节数 <= bytes.count`。
    private static func littleEndian<T: FixedWidthInteger & UnsignedInteger>(_ type: T.Type, in bytes: Data, at offset: Int) -> T {
        var value: T = 0
        for index in 0 ..< MemoryLayout<T>.size {
            value |= T(bytes[bytes.startIndex + offset + index]) << (8 * index)
        }
        return value
    }

    /// 解出 `source` 起始处的第一个完整 zstd 帧；返回解压结果与该帧的压缩长度。
    private static func decompressFirstFrame(_ source: Data) -> (body: Data, frameSize: Int)? {
        source.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> (Data, Int)? in
            guard let base = raw.baseAddress else { return nil }
            // ZSTD_decompress 对空输入或半截帧不一定报错，先由解码器确认第一帧完整，并只把这一帧交给它
            let frameSize = ZSTD_findFrameCompressedSize(base, raw.count)
            guard ZSTD_isError(frameSize) == 0, frameSize > 0, frameSize <= raw.count else { return nil }

            // 声明长度来自文件，不可信：先与上限比较，再决定缓冲区大小，不按声明值分配内存
            let declared = ZSTD_getFrameContentSize(base, frameSize)
            let capacity: Int
            if declared == CZSTD_CONTENTSIZE_UNKNOWN {
                capacity = maxDecompressedBytes
            } else if declared != CZSTD_CONTENTSIZE_ERROR, declared >= 1, declared <= UInt64(maxDecompressedBytes) {
                capacity = Int(declared)
            } else {
                return nil
            }

            var output = Data(count: capacity)
            let written = output.withUnsafeMutableBytes { destination in
                ZSTD_decompress(destination.baseAddress, capacity, base, frameSize)
            }
            // 实际长度超过缓冲区时解码器报错；长度为 0 的结果同样不接受
            guard ZSTD_isError(written) == 0, written >= 1, written <= capacity else { return nil }
            output.removeSubrange(written...)
            return (output, frameSize)
        }
    }

    /// 帧之后的响应头块中第一个 `\0date:` 或 `\0Date:` 到下一个 `\0` 之间的文本，按 RFC 1123 解析。
    private static func responseDate(in tail: Data) -> Date? {
        let bytes = [UInt8](tail)
        let suffix = Array("ate:".utf8)
        var index = 0
        while index + 1 + 1 + suffix.count <= bytes.count {
            defer { index += 1 }
            guard bytes[index] == 0, bytes[index + 1] == UInt8(ascii: "d") || bytes[index + 1] == UInt8(ascii: "D"),
                  bytes[(index + 2) ..< (index + 2 + suffix.count)].elementsEqual(suffix) else { continue }
            let valueStart = index + 2 + suffix.count
            let valueEnd = bytes[valueStart...].firstIndex(of: 0) ?? bytes.count
            guard let text = String(bytes: bytes[valueStart ..< valueEnd], encoding: .utf8) else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func readPrefix(of url: URL, count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }
}

public enum DesktopCacheMiss: String, Equatable, Sendable {
    case noOrganization, directoryUnavailable, noUsageEntry, unparseable
}
public enum DesktopCacheScan: Equatable, Sendable {
    case found(AgentReading)        // source = .claudeDesktopCache
    case miss(DesktopCacheMiss)
}
