#if canImport(Compression)
import Compression
import Foundation

public enum Gzip {
    /// Unpacks a .gz file. Data that isn't packed comes back as it is.
    public static func unpack(_ data: Data, limit: Int = 400 << 20) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes[0] == 0x1f, bytes[1] == 0x8b else {
            guard bytes.count <= limit else { throw ZipArchive.Failure.tooLarge }
            return data
        }
        guard bytes.count >= 18, bytes[2] == 8 else { throw ZipArchive.Failure.damaged }
        let flags = bytes[3]
        var start = 10
        if flags & 4 != 0 { start += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }
        for flag in [UInt8(8), 16] where flags & flag != 0 {
            guard start < bytes.count, let end = bytes[start...].firstIndex(of: 0) else { throw ZipArchive.Failure.damaged }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        let end = bytes.count - 8
        guard start < end else { throw ZipArchive.Failure.damaged }
        // The last four bytes are the unpacked size.
        let size = bytes.suffix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
        guard size <= limit else { throw ZipArchive.Failure.tooLarge }
        guard size > 0 else { return Data() }
        // One spare byte shows when there's more than the file said.
        var output = Data(count: size + 1)
        let written = output.withUnsafeMutableBytes { target in
            bytes[start..<end].withUnsafeBufferPointer { source in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, size + 1, source.baseAddress!, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ZipArchive.Failure.damaged }
        return output.prefix(size)
    }
}
#endif
