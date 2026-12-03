import SwiftUI

struct SearchView: View {
    @State private var keyword = ""
    @State private var results: [VideoSummary] = []
    @State private var phase: LoadingPhase = .idle

    /// 分页状态：接口一页 20 条，滑到底自动续页。
    @State private var page = 1
    @State private var hasMore = false
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?
    /// 当前结果对应的关键词。翻页必须沿用它，否则用户改了输入框再往下滑会串词。
    @State private var activeKeyword = ""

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
                Task { await retrySearch() }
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
                resultList
            }
        }
    }

    private var resultList: some View {
        List {
            ForEach(results) { video in
                NavigationLink(value: video) {
                    SearchResultRow(video: video)
                }
                .onAppear {
                    // 只在最后一条出现时续页，避免刚进页面就多拉一页。
                    guard video.bvid == results.last?.bvid else { return }
                    Task { await loadMore() }
                }
            }

            listFooter
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private var listFooter: some View {
        if let loadMoreError {
            VStack(spacing: 8) {
                Text(loadMoreError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await loadMore() }
                }
                .font(.footnote.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        } else if hasMore {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(isLoadingMore ? "正在加载更多…" : "继续下滑加载更多")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            // 兜底：第一页结果不足一屏时，底部这行也会先出现，顺手把下一页拉上来。
            .onAppear {
                Task { await loadMore() }
            }
        } else {
            Text("没有更多了")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }

    @MainActor
    private func search(_ raw: String? = nil) async {
        let query = (raw ?? keyword).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        activeKeyword = query
        page = 1
        hasMore = false
        loadMoreError = nil
        isLoadingMore = false
        phase = .loading

        do {
            // 搜索接口需要 WBI 签名，统一走 FollowFeedService 的签名链路（见 searchVideos 注释）。
            let result = try await FollowFeedService.shared.searchVideos(keyword: query, page: 1)
            guard query == activeKeyword else { return }
            results = result.videos
            hasMore = result.hasMore
            phase = .loaded
        } catch {
            SafeLog.error(error)
            guard query == activeKeyword else { return }
            results = []
            phase = .failed(error.localizedDescription)
        }
    }

    /// 重试沿用「上一次真正搜过的词」。
    /// 直接读输入框会在「改了文字但没提交，然后点重试」时串成另一个词，用户看到的结果和失败那次对不上。
    @MainActor
    private func retrySearch() async {
        let previous = activeKeyword.isEmpty ? keyword : activeKeyword
        await search(previous)
    }

    @MainActor
    private func loadMore() async {
        guard hasMore, !isLoadingMore, phase == .loaded else { return }
        let query = activeKeyword
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }

        let nextPage = page + 1
        do {
            let result = try await FollowFeedService.shared.searchVideos(keyword: query, page: nextPage)
            guard query == activeKeyword else { return }

            let existing = Set(results.map { $0.bvid })
            results.append(contentsOf: result.videos.filter { !existing.contains($0.bvid) })
            page = nextPage
            hasMore = result.hasMore && !result.videos.isEmpty
        } catch {
            SafeLog.error(error)
            guard query == activeKeyword else { return }
            loadMoreError = "这一页没取到，点重试。"
        }
    }
}

private struct SearchResultRow: View {
    let video: VideoSummary

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RemoteImage(url: video.coverURL, aspectRatio: 16.0 / 9.0, cornerRadius: 8, maxPixel: 400)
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
