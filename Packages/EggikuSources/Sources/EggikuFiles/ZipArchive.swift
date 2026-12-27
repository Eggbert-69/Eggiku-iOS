#if canImport(Compression)
import Compression
import Foundation

/// Reads files out of a ZIP or CBZ. Nothing is written to disk, so names inside can't point anywhere.
public struct ZipArchive: Sendable {
    public enum Failure: Error { case notAnArchive, unsupported, damaged, tooLarge }

    public struct Entry: Sendable, Hashable {
        public var name: String
        public var size: Int
        var packedSize: Int
        var method: Int
        var headerOffset: Int
    }

    public let entries: [Entry]
    private let data: Data
    private static let largestFile = 200 * 1024 * 1024

    public init(url: URL) throws { try self.init(data: Data(contentsOf: url, options: .mappedIfSafe)) }

    public init(data: Data) throws {
        self.data = data
        let reader = Reader(data: data)
        guard data.count >= 22 else { throw Failure.notAnArchive }
        // The index is found from the end, which may be followed by a comment.
        var end: Int?
        for offset in stride(from: data.count - 22, through: max(0, data.count - 22 - 65_535), by: -1) where reader.u32(offset) == 0x0605_4b50 {
            end = offset
            break
        }
        guard let end, let count = reader.u16(end + 10), let start = reader.u32(end + 16) else { throw Failure.notAnArchive }
        guard count != 0xffff, start != 0xffff_ffff else { throw Failure.unsupported }
        var offset = start
        var entries: [Entry] = []
        for _ in 0..<count {
            guard reader.u32(offset) == 0x0201_4b50, let flags = reader.u16(offset + 8), let method = reader.u16(offset + 10),
                  let packed = reader.u32(offset + 20), let size = reader.u32(offset + 24), let nameLength = reader.u16(offset + 28),
                  let extra = reader.u16(offset + 30), let comment = reader.u16(offset + 32), let header = reader.u32(offset + 42),
                  let name = reader.bytes(offset + 46, nameLength)
            else { throw Failure.damaged }
            if flags & 1 == 0 {
                entries.append(Entry(name: String(decoding: name, as: UTF8.self), size: size, packedSize: packed, method: method, headerOffset: header))
            }
            offset += 46 + nameLength + extra + comment
        }
        self.entries = entries
    }

    /// The pictures in reading order.
    public var images: [Entry] {
        let kinds: Set = ["jpg", "jpeg", "png", "webp", "gif", "heic", "avif"]
        return entries.filter { entry in
            let file = entry.name.split(separator: "/").last.map(String.init) ?? ""
            return !file.hasPrefix(".") && !entry.name.hasPrefix("__MACOSX/") && kinds.contains((file as NSString).pathExtension.lowercased())
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func read(_ entry: Entry) throws -> Data {
        guard entry.size <= Self.largestFile else { throw Failure.tooLarge }
        let reader = Reader(data: data)
        guard reader.u32(entry.headerOffset) == 0x0403_4b50, let name = reader.u16(entry.headerOffset + 26), let extra = reader.u16(entry.headerOffset + 28),
              let packed = reader.bytes(entry.headerOffset + 30 + name + extra, entry.packedSize)
        else { throw Failure.damaged }
        switch entry.method {
        case 0: return Data(packed)
        case 8:
            guard entry.size > 0, !packed.isEmpty else { return Data() }
            var output = Data(count: entry.size)
            let written = output.withUnsafeMutableBytes { target in
                packed.withUnsafeBytes { source in
                    compression_decode_buffer(
                        target.bindMemory(to: UInt8.self).baseAddress!, entry.size,
                        source.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == entry.size else { throw Failure.damaged }
            return output
        default: throw Failure.unsupported
        }
    }
}

/// Little-endian reads that return nil instead of running past the end.
private struct Reader {
    let data: Data

    func bytes(_ offset: Int, _ count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset <= data.count - count else { return nil }
        let start = data.startIndex + offset
        return data[start..<start + count]
    }
    func u16(_ offset: Int) -> Int? { bytes(offset, 2).map { $0.reversed().reduce(0) { $0 << 8 | Int($1) } } }
    func u32(_ offset: Int) -> Int? { bytes(offset, 4).map { $0.reversed().reduce(0) { $0 << 8 | Int($1) } } }
}
#endif
