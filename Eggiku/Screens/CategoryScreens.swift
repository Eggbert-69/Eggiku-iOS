import SwiftUI

/// Make, rename, delete and reorder categories.
struct CategoriesScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    /// The one showing in Library, so it stays open when it's renamed.
    @AppStorage("library.category") private var showing = ""
    @State private var adds = false
    @State private var renaming: String?
    @State private var deleting: String?
    @State private var text = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(library.categories, id: \.self) { name in
                        row(name).deleteDisabled(name == LibraryStore.favorites)
                    }
                    .onMove { from, to in
                        var names = library.categories
                        names.move(fromOffsets: from, toOffset: to)
                        Task { await library.arrangeCategories(names) }
                    }
                    .onDelete { places in
                        guard let place = places.first else { return }
                        let name = library.categories[place]
                        // Only worth asking about when there's something in it.
                        if count(name) == 0 { Task { await library.deleteCategory(name) } } else { deleting = name }
                    }
                    Button("New category", systemImage: "plus") { text = ""; adds = true }
                } footer: {
                    Text("Drag to change the order. Favorites holds anything that isn't in another category.")
                }
                let both = library.sortedFavorites
                if !both.isEmpty {
                    Section {
                        Button("Tidy Favorites") { Task { await library.setCategory(LibraryStore.favorites, false, keys: both) } }
                    } footer: {
                        Text("Takes \(both.count) series out of Favorites that are already in another category. They stay in your library.")
                    }
                }
            }
            // Keeps the drag handles showing.
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Categories").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .modifier(NameAlert(title: "New category", action: "Add", isShown: $adds, text: $text, isFree: library.freeName(text) != nil) {
            await library.addCategory(text)
        })
        .background {
            Color.clear.modifier(NameAlert(title: "Rename category", action: "Save", isShown: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                                           text: $text, isFree: library.freeName(text, replacing: renaming) != nil) { [renaming] in
                guard let renaming, let name = library.freeName(text, replacing: renaming) else { return }
                await library.renameCategory(renaming, to: name)
                if showing == renaming { showing = name }
            })
        }
        .background {
            Color.clear.alert("Delete \(deleting ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { name in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { Task { await library.deleteCategory(name) } }
            } message: { _ in Text("Its series stay in your library. Any that aren't in another category go to Favorites.") }
        }
    }

    private func count(_ name: String) -> Int { library.entries.count { $0.categories.contains(name) } }

    private func row(_ name: String) -> some View {
        HStack(spacing: 12) {
            Text(name).lineLimit(1)
            Spacer(minLength: 8)
            Text(count(name), format: .number).foregroundStyle(.secondary).accessibilityLabel("\(count(name)) series")
            if name != LibraryStore.favorites {
                Button("Rename \(name)", systemImage: "pencil") { text = name; renaming = name }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).frame(minWidth: 44, minHeight: 44)
            }
        }
        .frame(minHeight: 44)
    }
}

/// Puts one or more series in categories. A tap adds them all, or takes them all out.
struct CategoryChoiceScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    var keys: Set<SeriesKey>
    var done: () -> Void = {}
    @State private var adds = false
    @State private var text = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(library.categories, id: \.self) { name in
                        let inside = library.entries.count { keys.contains($0.id) && $0.categories.contains(name) }
                        Button { Task { await library.setCategory(name, inside < keys.count, keys: keys) } } label: {
                            HStack {
                                Text(name)
                                Spacer(minLength: 12)
                                if inside == keys.count { Image(systemName: "checkmark").fontWeight(.semibold) }
                                else if inside > 0 { Text("\(inside) of \(keys.count)").foregroundStyle(.secondary) }
                            }
                            .contentShape(.rect)
                        }
                        .accessibilityAddTraits(inside == keys.count ? .isSelected : [])
                    }
                    Button("New category", systemImage: "plus") { text = ""; adds = true }
                } footer: { Text("A series can be in more than one.") }
            }
            .navigationTitle(keys.count == 1 ? "Categories" : "\(keys.count) series").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss(); done() } } }
        }
        .presentationDetents([.medium, .large])
        // Covers showing through made the names hard to read.
        .presentationBackground(.thickMaterial)
        .modifier(NameAlert(title: "New category", action: "Add", isShown: $adds, text: $text, isFree: library.freeName(text) != nil) {
            await library.setCategory(text, true, keys: keys)
        })
    }
}

/// Asks for a category name, and won't take one that's empty or already used.
private struct NameAlert: ViewModifier {
    var title: LocalizedStringKey
    var action: LocalizedStringKey
    @Binding var isShown: Bool
    @Binding var text: String
    var isFree: Bool
    var save: () async -> Void

    func body(content: Content) -> some View {
        content.alert(title, isPresented: $isShown) {
            TextField("Name", text: $text)
            Button("Cancel", role: .cancel) {}
            Button(action) { Task { await save() } }.disabled(!isFree)
        }
    }
}
