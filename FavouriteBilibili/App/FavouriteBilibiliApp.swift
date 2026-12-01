import SwiftUI

@main
struct FavouriteBilibiliApp: App {
    @StateObject private var authStore = AuthStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(authStore)
                .tint(Color("AccentColor"))
        }
    }
}
