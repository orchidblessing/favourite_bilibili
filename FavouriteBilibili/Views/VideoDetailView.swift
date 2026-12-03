import SwiftUI
import UIKit

struct VideoDetailView: View {
    let video: VideoSummary
    /// 这条视频是从哪个入口点进来的：影响缓存来源标记与「按来源清理」的归属。
    var origin: CacheSource = .feed

    @EnvironmentObject private var animeStore: AnimeStore
    @EnvironmentObject private var videoCache: VideoCache
    @Environment(\.openURL) private var openURL
    /// 用来向播放页下发倍速、接播放进度。
    @StateObject private var player = PlayerController()
    /// 上次看到的位置。进页面时定一次，之后不再跟着刷新变。
    @State private var resumeAt: Double
    /// 倍速跨视频记住（同一个人的习惯基本固定）。
    @AppStorage("player.rate") private var playbackRate: Double = 1

    @State private var detail: VideoDetail?
    @State private var loadError: String?
    @State private var isQuickAddPresented = false
    @State private var toast: String?
    @State private var related: [VideoSummary] = []
    @State private var relatedTarget: VideoSummary?
    /// 退出转场时 `relatedTarget` 会被清空，留一份用来撑住目标页，避免闪一下空视图。
    @State private var lastRelatedTarget: VideoSummary?

    init(video: VideoSummary, origin: CacheSource = .feed) {
        self.video = video
        self.origin = origin
        _resumeAt = State(initialValue: PlaybackProgress.position(for: video.bvid))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BilibiliPlayerView(bvid: video.bvid, startAt: resumeAt, controller: player)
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

                    if !related.isEmpty {
                        Divider()
                        relatedSection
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
                speedMenu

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
        .navigationDestination(isPresented: Binding(
            get: { relatedTarget != nil },
            set: { if !$0 { relatedTarget = nil } }
        )) {
            if let target = relatedTarget ?? lastRelatedTarget {
                VideoDetailView(video: target, origin: origin)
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
        .task {
            await loadRelated()
        }
        .onAppear {
            // 进页面就把倍速同步给网页；页面加载完 Coordinator 还会补一次。
            player.setRate(playbackRate)
        }
        .onDisappear {
            // 网页每 8 秒自己报一次进度，这里再兜一次，别把最后几秒丢了。
            player.flushProgress()
        }
    }

    // MARK: - 相关推荐

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("相关推荐")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)

            ForEach(related) { item in
                Button {
                    lastRelatedTarget = item
                    relatedTarget = item
                } label: {
                    RelatedVideoRow(summary: item)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 倍速

    private static let rateOptions: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    private var speedMenu: some View {
        Menu {
            ForEach(Self.rateOptions, id: \.self) { value in
                Button {
                    playbackRate = value
                    player.setRate(value)
                } label: {
                    if abs(playbackRate - value) < 0.01 {
                        Label(Self.rateLabel(value), systemImage: "checkmark")
                    } else {
                        Text(Self.rateLabel(value))
                    }
                }
            }
        } label: {
            Text(Self.rateLabel(playbackRate))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
        }
        .accessibilityLabel("播放速度")
    }

    private static func rateLabel(_ value: Double) -> String {
        switch value {
        case 0.5: return "0.5x"
        case 0.75: return "0.75x"
        case 1: return "1x"
        case 1.25: return "1.25x"
        case 1.5: return "1.5x"
        case 2: return "2x"
        default: return String(format: "%.2gx", value)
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

        // 十分钟内看过这条视频：直接复用，不再打 `/x/web-interface/view`。
        // 从列表点回来、从相关推荐绕回来都会命中这里。
        if detail == nil, let cached = videoCache.freshDetail(for: video.bvid) {
            detail = cached
            loadError = nil
            return
        }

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

    /// 相关推荐失败就静默留空 —— 详情页的主体信息更重要，不该为推荐位弹错误。
    @MainActor
    private func loadRelated() async {
        // 30 分钟内进过同一条视频：推荐位直接复用，不再请求。
        if let cached = videoCache.related(for: video.bvid) {
            related = cached
            return
        }

        do {
            let list = try await APIClient.shared.fetch(.relatedVideos(bvid: video.bvid), as: [RelatedVideo].self)
            var seen: Set<String> = [video.bvid]
            var picked: [VideoSummary] = []
            for item in list {
                guard let summary = item.summary, !summary.bvid.isEmpty else { continue }
                guard seen.insert(summary.bvid).inserted else { continue }
                picked.append(summary)
                if picked.count >= 8 { break }
            }
            related = picked
            videoCache.saveRelated(picked, for: video.bvid)
        } catch {
            SafeLog.error(error)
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

/// 相关推荐的一行：左封面右文案，和搜索结果的排布一致，滚动时不会有跳变。
private struct RelatedVideoRow: View {
    let summary: VideoSummary

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RemoteImage(url: summary.coverURL, aspectRatio: 16.0 / 9.0, cornerRadius: 8, maxPixel: 400)
                .frame(width: 124)

            VStack(alignment: .leading, spacing: 6) {
                Text(summary.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    Text(summary.ownerName)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let views = summary.viewCount {
                        Text("\(views.playCountText) 播放")
                            .monospacedDigit()
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
        }
        .contentShape(Rectangle())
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
