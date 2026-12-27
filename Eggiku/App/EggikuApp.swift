import EggikuSourceAPI
import SwiftUI

@main
struct EggikuApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    var body: some View {
        ContentUnavailableView("Eggiku", systemImage: "books.vertical", description: Text("Nothing here yet"))
    }
}
