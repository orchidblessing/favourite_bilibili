import SwiftUI
import UIKit

struct HomeView: View {
    @State private var videos: [VideoSummary] = []
    @State private var phase: LoadingPhase = .idle

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 18) {
                    ForEach(videos) { video in
                        NavigationLink(value: video) {
                            VideoCardView(video: video)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("推荐")
            .navigationDestination(for: VideoSummary.self) { video in
                VideoDetailView(video: video)
            }
            .refreshable {
                await load()
            }
            .task {
                if videos.isEmpty {
                    await load()
                }
            }
            .overlay {
                statusOverlay
            }
        }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch phase {
        case .idle, .loading:
            if videos.isEmpty {
                ProgressView("正在加载推荐…")
            }
        case .failed(let message):
            if videos.isEmpty {
                ErrorStateView(message: message) {
                    Task { await load() }
                }
            }
        case .loaded:
            if videos.isEmpty {
                EmptyStateView(
                    title: "暂无推荐内容",
                    systemImage: "play.slash",
                    message: "稍后下拉刷新试试。"
                )
            }
        }
    }

    @MainActor
    private func load() async {
        if videos.isEmpty {
            phase = .loading
        }

        do {
            let feed = try await APIClient.shared.fetch(.recommendedFeed(page: 1), as: RecommendedFeed.self)
            videos = (feed.item ?? []).compactMap { $0.summary }
            phase = .loaded
        } catch {
            SafeLog.error(error)
            phase = .failed(error.localizedDescription)
        }
    }
}

#Preview {
    HomeView()
}
