import SwiftUI
import UIKit

struct VideoDetailView: View {
    let video: VideoSummary
    /// 这条视频是从哪个入口点进来的：影响缓存来源标记与「按来源清理」的归属。
    var origin: CacheSource = .feed

    @EnvironmentObject private var animeStore: AnimeStore
    @EnvironmentObject private var videoCache: VideoCache
    @Environment(\.openURL) private var openURL
    @State private var detail: VideoDetail?
    @State private var loadError: String?
    @State private var isQuickAddPresented = false
    @State private var toast: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BilibiliPlayerView(bvid: video.bvid)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .background(Color.black)

                VStack(alignment: .leading, spacing: 14) {
                    Text(detail?.title ?? video.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)

                    statsRow

                    Divider()

                    ownerRow

                    if let desc = detail?.desc, !desc.isEmpty {
                        Text(desc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }

                    if let loadError {
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text("视频内容版权归哔哩哔哩及原作者所有。本应用仅用于个人学习研究，不提供下载与二次分发。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("视频")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    isQuickAddPresented = true
                } label: {
                    Image(systemName: isTracked ? "calendar.badge.checkmark" : "calendar.badge.plus")
                }
                .accessibilityLabel(isTracked ? "已在追番列表，可更新链接" : "加入追番")

                Button {
                    openInBilibiliApp()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .accessibilityLabel("在哔哩哔哩客户端中打开")
            }
        }
        .sheet(isPresented: $isQuickAddPresented) {
            AnimeQuickAddSheet(
                bvid: video.bvid,
                title: detail?.title ?? video.title,
                coverURL: video.coverURL,
                ownerName: detail?.owner.name ?? video.ownerName
            ) { message in
                showToast(message)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(uiColor: .darkGray).opacity(0.92), in: Capsule())
                    .padding(.bottom, 26)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task {
            await loadDetail()
        }
    }
    /// 这条视频是不是已经作为主链接 / 备用链接存在追番列表里。
    private var isTracked: Bool {
        animeStore.items.contains { item in
            AnimeLink.bvid(in: item.url) == video.bvid
                || item.altLinks.contains { AnimeLink.bvid(in: $0) == video.bvid }
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.18)) { toast = text }
        let snapshot = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if toast == snapshot {
                withAnimation(.easeIn(duration: 0.18)) { toast = nil }
            }
        }
    }

    private var statsRow: some View {
        HStack(spacing: 14) {
            if let views = detail?.stat.view ?? video.viewCount {
                label("play.circle", views.playCountText)
            }
            if let danmaku = detail?.stat.danmaku {
                label("text.bubble", danmaku.playCountText)
            }
            if let like = detail?.stat.like {
                label("hand.thumbsup", like.playCountText)
            }
            if let durationText = detail?.durationText ?? video.durationText {
                label("clock", durationText)
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func label(_ systemImage: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.caption2)
            Text(text)
                .monospacedDigit()
        }
    }

    private var ownerRow: some View {
        HStack(spacing: 10) {
            RemoteImage(url: URL.bilibiliImage(detail?.owner.face), aspectRatio: 1, cornerRadius: 22)
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(detail?.owner.name ?? video.ownerName)
                    .font(.subheadline.weight(.medium))
                if let date = detail?.publishDateText {
                    Text(date)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
    }

    @MainActor
    private func loadDetail() async {
        // 先落一条缓存记录（同时刷新「最后打开时间」，保留策略按它算）。
        // 这样断网再进来，标题、简介和 UP 信息都还在。
        videoCache.recordOpen(video, origin: origin)

        // 本地有详情就先用它渲染，断网也不至于白屏。
        if detail == nil, let cached = videoCache.detail(for: video.bvid) {
            detail = cached
        }

        do {
            let fetched = try await APIClient.shared.fetch(.videoDetail(bvid: video.bvid), as: VideoDetail.self)
            detail = fetched
            loadError = nil
            videoCache.saveDetail(fetched, origin: origin, summary: video)
        } catch {
            SafeLog.error(error)
            if detail == nil {
                loadError = error.localizedDescription
            } else {
                // 有缓存时降级成提示，不打断阅读。
                loadError = "网络没连上，正在显示本地缓存。"
            }
        }
    }

    private func openInBilibiliApp() {
        guard let appURL = URL(string: "bilibili://video/\(video.bvid)") else { return }
        let webURL = URL(string: "https://www.bilibili.com/video/\(video.bvid)")

        openURL(appURL) { accepted in
            guard !accepted, let webURL else { return }
            _ = openURL(webURL)
        }
    }
}

#Preview {
    NavigationStack {
        VideoDetailView(
            video: VideoSummary(
                bvid: "BV1xx411c7mD",
                title: "示例视频标题",
                coverURL: nil,
                ownerName: "示例 UP 主",
                viewCount: 123_456,
                durationText: "3:20"
            )
        )
    }
    .environmentObject(AnimeStore())
    .environmentObject(VideoCache.shared)
}
