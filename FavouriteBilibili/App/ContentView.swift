import SwiftUI

/// 底部四个 tab：推荐 / 追番 / 搜索 / 我的。
enum AppTab: Hashable {
    case home
    case anime
    case search
    case profile
}

struct ContentView: View {
    @State private var selectedTab: AppTab = .home

    /// 追番数据是跨 tab 的：首页 / 搜索点进详情页后也能直接加入追番，
    /// 所以统一在这里持有，再注入给每个 tab，避免各页面各拿一份内存副本。
    @StateObject private var animeStore = AnimeStore()

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(selectedTab: $selectedTab)
                .tabItem {
                    Label("推荐", systemImage: "house")
                }
                .tag(AppTab.home)

            AnimeView()
                .tabItem {
                    Label("追番", systemImage: "calendar")
                }
                .tag(AppTab.anime)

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
        .environmentObject(animeStore)
        .environmentObject(VideoCache.shared)
        .task {
            await animeStore.loadIfNeeded()
            await VideoCache.shared.loadIfNeeded()
            // 启动时按保留策略清一次：追番 3 天、搜索 1 天默认开启，关注流永久。
            _ = await VideoCache.shared.applyPolicyIfNeeded()
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(AuthStore())
}
