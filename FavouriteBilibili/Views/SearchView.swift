import SwiftUI

struct SearchView: View {
    @State private var keyword = ""
    @State private var results: [VideoSummary] = []
    @State private var phase: LoadingPhase = .idle

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("搜索")
                .navigationDestination(for: VideoSummary.self) { video in
                    VideoDetailView(video: video, origin: .search)
                }
                .searchable(
                    text: $keyword,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "搜索视频"
                )
                .onSubmit(of: .search) {
                    Task { await search() }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .idle:
            EmptyStateView(
                title: "输入关键词开始搜索",
                systemImage: "magnifyingglass",
                message: "数据直接来自 B 站公开接口，不经过任何第三方服务器。"
            )
        case .loading:
            ProgressView("搜索中…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ErrorStateView(message: message) {
                Task { await search() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded:
            if results.isEmpty {
                EmptyStateView(
                    title: "没有找到相关视频",
                    systemImage: "questionmark.circle",
                    message: "换个关键词试试。"
                )
            } else {
                List(results) { video in
                    NavigationLink(value: video) {
                        SearchResultRow(video: video)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    @MainActor
    private func search() async {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        phase = .loading
        do {
            // 搜索接口需要 WBI 签名，统一走 FollowFeedService 的签名链路（见 searchVideos 注释）。
            results = try await FollowFeedService.shared.searchVideos(keyword: query)
            phase = .loaded
        } catch {
            SafeLog.error(error)
            results = []
            phase = .failed(error.localizedDescription)
        }
    }
}

private struct SearchResultRow: View {
    let video: VideoSummary

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RemoteImage(url: video.coverURL, aspectRatio: 16.0 / 9.0, cornerRadius: 8)
                .frame(width: 132)

            VStack(alignment: .leading, spacing: 6) {
                Text(video.title)
                    .font(.subheadline)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    Text(video.ownerName)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let views = video.viewCount {
                        Text("\(views.playCountText) 播放")
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
        }
        .padding(.vertical, 6)
    }
}

#Preview {
    SearchView()
}
