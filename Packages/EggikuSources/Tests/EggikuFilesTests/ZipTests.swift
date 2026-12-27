#if canImport(Compression)
import EggikuFiles
import Foundation
import Testing

// Holds p10.jpg (packed), p2.jpg (stored), a text file and two hidden files.
private let sample = Data(base64Encoded: "UEsDBBQAAAAIACsgm109rWG+CwAAAFgCAAAHAAAAcDEwLmpwZytJzSsZRaOI2ggAUEsDBBQAAAAAACsgm11misoRAwAAAAMAAAAGAAAAcDIuanBndHdvUEsDBBQAAAAAACsgm12sKpPYAgAAAAIAAAAJAAAAbm90ZXMudHh0aGlQSwMEFAAAAAAAKyCbXYMW3IwBAAAAAQAAABEAAABfX01BQ09TWC8uX3AyLmpwZ3hQSwMEFAAAAAAAKyCbXYMW3IwBAAAAAQAAAAsAAAAuaGlkZGVuLnBuZ3hQSwECFAAUAAAACAArIJtdPa1hvgsAAABYAgAABwAAAAAAAAAAAAAAgAEAAAAAcDEwLmpwZ1BLAQIUABQAAAAAACsgm11misoRAwAAAAMAAAAGAAAAAAAAAAAAAACAATAAAABwMi5qcGdQSwECFAAUAAAAAAArIJtdrCqT2AIAAAACAAAACQAAAAAAAAAAAAAAgAFXAAAAbm90ZXMudHh0UEsBAhQAFAAAAAAAKyCbXYMW3IwBAAAAAQAAABEAAAAAAAAAAAAAAIABgAAAAF9fTUFDT1NYLy5fcDIuanBnUEsBAhQAFAAAAAAAKyCbXYMW3IwBAAAAAQAAAAsAAAAAAAAAAAAAAIABsAAAAC5oaWRkZW4ucG5nUEsFBgAAAAAFAAUAGAEAANoAAAAPAG1hZGUgZm9yIGEgdGVzdA==")!

@Test func readsPicturesInOrder() throws {
    let archive = try ZipArchive(data: sample)
    #expect(archive.entries.count == 5)
    #expect(archive.images.map(\.name) == ["p2.jpg", "p10.jpg"])
    #expect(try archive.read(archive.images[0]) == Data("two".utf8))
    #expect(try archive.read(archive.images[1]) == Data(String(repeating: "ten", count: 200).utf8))
}

@Test func damagedArchivesFailWithoutCrashing() throws {
    #expect(throws: (any Error).self) { try ZipArchive(data: Data()) }
    #expect(throws: (any Error).self) { try ZipArchive(data: Data(repeating: 7, count: 500)) }
    for index in sample.indices {
        var broken = sample
        broken[index] = 0xff
        guard let archive = try? ZipArchive(data: broken) else { continue }
        for entry in archive.entries { _ = try? archive.read(entry) }
    }
    for length in 0..<sample.count { _ = try? ZipArchive(data: sample.prefix(length)) }
}
#endif
