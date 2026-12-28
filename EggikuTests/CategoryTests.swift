import EggikuSourceAPI
import Foundation
import Testing
@testable import Eggiku

@MainActor struct CategoryTests {
    private func open(_ folder: URL) async -> LibraryStore {
        let library = LibraryStore(folder: folder, sources: SourceRegistry(all: [DemoSource()]))
        await library.load()
        return library
    }
    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    @Test func emptyCategoriesAndTheirOrderAreKept() async {
        let place = folder(), library = await open(place)
        await library.addCategory("Weekend")
        await library.addCategory(" Action ")
        #expect(library.categories == ["Favorites", "Weekend", "Action"])
        await library.arrangeCategories(["Action", "Favorites", "Weekend"])
        #expect(await open(place).categories == ["Action", "Favorites", "Weekend"])
    }

    @Test func namesCannotRepeatOrBeEmpty() async {
        let library = await open(folder())
        for name in ["Weekend", "weekend", "  ", "favorites", "all"] { await library.addCategory(name) }
        #expect(library.categories == ["Favorites", "Weekend"])
        #expect(library.freeName("WEEKEND", replacing: "Weekend") == "WEEKEND")
    }

    @Test func renamingKeepsTheSeriesAndThePlace() async {
        let place = folder(), library = await open(place), key = DemoSource.series(0).key
        await library.add(DemoSource.series(0))
        await library.addCategory("A")
        await library.addCategory("B")
        await library.setCategory("A", true, key: key)
        await library.renameCategory("A", to: "B")
        #expect(library.categories == ["Favorites", "A", "B"])
        await library.renameCategory("A", to: "Later")
        await library.renameCategory("Favorites", to: "Other")
        let again = await open(place)
        #expect(again.categories == ["Favorites", "Later", "B"])
        #expect(again.entry(key)?.categories == ["Favorites", "Later"])
    }

    @Test func deletingNeverRemovesASeries() async {
        let place = folder(), library = await open(place)
        let first = DemoSource.series(0), second = DemoSource.series(1)
        await library.add(first)
        await library.add(second)
        await library.setCategory("Later", true, keys: [first.key, second.key])
        await library.setCategory("Favorites", false, key: first.key)
        #expect(library.sortedFavorites == [second.key])
        await library.deleteCategory("Later")
        await library.deleteCategory("Favorites")
        let again = await open(place)
        #expect(again.categories == ["Favorites"])
        #expect(again.entries.map(\.categories) == [["Favorites"], ["Favorites"]])
    }

    @Test func severalSeriesMoveAndLeaveTogether() async {
        let library = await open(folder())
        for index in 0..<3 { await library.add(DemoSource.series(index)) }
        let keys: Set = [DemoSource.series(0).key, DemoSource.series(1).key]
        await library.setCategory("Later", true, keys: keys)
        await library.setCategory("later", true, keys: keys)
        #expect(library.entries.map(\.categories) == [["Favorites", "Later"], ["Favorites", "Later"], ["Favorites"]])
        await library.remove(keys)
        #expect(library.entries.map(\.id) == [DemoSource.series(2).key])
        #expect(library.categories.contains("Later"))
    }

    @Test func aRestoredSeriesIsOnlyInFavoritesWhenItHadNoCategory() async {
        let library = await open(folder())
        _ = await library.restore([
            LibraryStore.Arrival(series: DemoSource.series(0), marks: [:], categories: ["Up next"], lastRead: nil),
            LibraryStore.Arrival(series: DemoSource.series(1), marks: [:], categories: [], lastRead: nil),
        ])
        #expect(library.entries.map(\.categories) == [["Up next"], ["Favorites"]])
    }

    @Test func anAndroidBackupKeepsItsOrderButNotOverYours() async {
        let place = folder(), library = await open(place)
        await library.add(DemoSource.series(0))
        await library.setCategory("Apple", true, key: DemoSource.series(0).key)
        await library.bringCategories(["Zebra", "Apple", "Empty"])
        #expect(await open(place).categories == ["Favorites", "Apple", "Zebra", "Empty"])
        let fresh = await open(folder())
        await fresh.bringCategories(["Zebra", "Apple", "Empty"])
        #expect(fresh.categories == ["Favorites", "Zebra", "Apple", "Empty"])
    }

    @Test func aBackupBringsCategoriesInOrder() async throws {
        let first = await open(folder()), second = await open(folder())
        await first.add(DemoSource.series(0))
        for name in ["Zebra", "Apple"] { await first.addCategory(name) }
        let file = folder()
        try await first.makeBackup().data().write(to: file)
        #expect(await second.restore(try await LibraryBackup.read(file)))
        #expect(second.categories == ["Favorites", "Zebra", "Apple"])
    }
}
