import Foundation

public enum BackupError: Error, Sendable, Equatable { case damaged, tooLarge }

/// Reads protobuf, the format Eggiku for Android saves in. Unknown fields are skipped.
struct WireReader {
    struct Field {
        var number: Int
        var value: UInt64 = 0
        var bytes: ArraySlice<UInt8> = []
        var isBytes = false
    }

    private let data: ArraySlice<UInt8>
    private var place: Int

    init(_ data: ArraySlice<UInt8>) {
        self.data = data
        place = data.startIndex
    }

    mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from: 0, to: 70, by: 7) {
            guard place < data.endIndex else { throw BackupError.damaged }
            let byte = data[place]
            place += 1
            if shift == 63, byte > 1 { throw BackupError.damaged }
            result |= UInt64(byte & 0x7f) << UInt64(shift)
            if byte & 0x80 == 0 { return result }
        }
        throw BackupError.damaged
    }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= data.endIndex - place else { throw BackupError.damaged }
        defer { place += count }
        return data[place..<place + count]
    }

    private mutating func fixed(_ count: Int) throws -> UInt64 {
        try take(count).reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    mutating func next() throws -> Field? {
        guard place < data.endIndex else { return nil }
        let tag = try varint()
        guard tag >> 3 > 0, tag >> 3 < 1 << 29 else { throw BackupError.damaged }
        var field = Field(number: Int(tag >> 3))
        switch tag & 7 {
        case 0: field.value = try varint()
        case 1: field.value = try fixed(8)
        case 2:
            let length = try varint()
            guard length <= UInt64(Int32.max) else { throw BackupError.damaged }
            field.bytes = try take(Int(length))
            field.isBytes = true
        case 5: field.value = try fixed(4)
        default: throw BackupError.damaged
        }
        return field
    }

    static func each(_ data: ArraySlice<UInt8>, _ body: (Field) throws -> Void) throws {
        var reader = WireReader(data)
        while let field = try reader.next() { try body(field) }
    }
}

extension WireReader.Field {
    var text: String { String(decoding: bytes, as: UTF8.self) }
    var int: Int64 { Int64(bitPattern: value) }

    /// A repeated number, sent one at a time or packed together.
    func numbers() throws -> [Int64] {
        guard isBytes else { return [int] }
        var reader = WireReader(bytes)
        var result: [Int64] = []
        while !reader.isAtEnd { result.append(Int64(bitPattern: try reader.varint())) }
        return result
    }
}

extension WireReader { var isAtEnd: Bool { place >= data.endIndex } }

public struct WireWriter: Sendable {
    public private(set) var bytes: [UInt8] = []
    public init() {}

    private mutating func varint(_ value: UInt64) {
        var value = value
        while value >= 0x80 {
            bytes.append(UInt8(value & 0x7f) | 0x80)
            value >>= 7
        }
        bytes.append(UInt8(value))
    }

    public mutating func number(_ field: Int, _ value: Int64) {
        varint(UInt64(field) << 3)
        varint(UInt64(bitPattern: value))
    }
    public mutating func float(_ field: Int, _ value: Float) {
        varint(UInt64(field) << 3 | 5)
        withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
    }
    public mutating func data(_ field: Int, _ value: [UInt8]) {
        varint(UInt64(field) << 3 | 2)
        varint(UInt64(value.count))
        bytes.append(contentsOf: value)
    }
    public mutating func text(_ field: Int, _ value: String) { data(field, Array(value.utf8)) }
}
