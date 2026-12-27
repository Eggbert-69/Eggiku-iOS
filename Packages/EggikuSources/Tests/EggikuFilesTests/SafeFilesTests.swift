import EggikuFiles
import Foundation
import Testing

private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

@Test func damagedFilesAreNeverOverwritten() async throws {
    let place = folder()
    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    let damaged = Data("{\"cut off".utf8)
    try damaged.write(to: place.appending(path: "a.json"))
    let files = SafeFiles(folder: place)
    await #expect(throws: SafeFiles.Failure.unreadable) { try await files.load([Int].self, "a.json") }
    await #expect(throws: SafeFiles.Failure.unreadable) { try await files.save([1], "a.json", revision: 1) }
    #expect(try Data(contentsOf: place.appending(path: "a.json")) == damaged)
}

@Test func missingFilesStartEmptyAndNewestSaveWins() async throws {
    let files = SafeFiles(folder: folder())
    #expect(try await files.load([Int].self, "x/b.json") == nil)
    try await files.save([2], "x/b.json", revision: 2)
    try await files.save([1], "x/b.json", revision: 1)
    #expect(try await files.load([Int].self, "x/b.json") == [2])
}

@Test func aFailedSaveCanBeTriedAgain() async throws {
    let place = folder()
    try Data().write(to: place) // a file where the folder should be
    let files = SafeFiles(folder: place)
    await #expect(throws: (any Error).self) { try await files.save([1], "a.json", revision: 1) }
    try FileManager.default.removeItem(at: place)
    try await files.save([1], "a.json", revision: 1)
    #expect(try await files.load([Int].self, "a.json") == [1])
}
