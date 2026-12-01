import SwiftUI

/// 底部三个 tab：推荐 / 搜索 / 我的。
enum AppTab: Hashable {
    case home
    case search
    case profile
}

struct ContentView: View {
    @State private var selectedTab: AppTab = .home

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(selectedTab: $selectedTab)
                .tabItem {
                    Label("推荐", systemImage: "house")
                }
                .tag(AppTab.home)

            SearchView()
                .tabItem {
                    Label("搜索", systemImage: "magnifyingglass")
                }
                .tag(AppTab.search)

            ProfileView()
                .tabItem {
                    Label("我的", systemImage: "person.crop.circle")
                }
                .tag(AppTab.profile)
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(AuthStore())
}
