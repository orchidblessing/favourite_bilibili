import SwiftUI
import UIKit

/// 首页：当前账号关注分组 → 各 UP 最新投稿的瀑布流。
struct HomeView: View {
    @Binding var selectedTab: AppTab

    @EnvironmentObject private var auth: AuthStore
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = FollowFeedViewModel()

    @State private var isShowingLogin = false
    @State private var isShowingGroupOrder = false
    /// 离开前台的时间，用来区分「切出去几秒」和「隔了一会儿再打开」。
    @State private var leftActiveAt: Date?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if auth.isSignedIn {
                    groupChips
                    metaLine
                }
                content
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: VideoSummary.self) { summary in
                VideoDetailView(video: summary)
            }
            .task {
                if auth.isSignedIn { await model.bootstrap() }
            }
            .onChange(of: auth.isSignedIn) { signedIn in
                guard signedIn else { return }
                Task { await model.bootstrap() }
            }
            .onChange(of: auth.accountVersion) { _ in
                guard auth.isSignedIn else {
                    model.unloadForGuest()
                    return
                }
                Task { await model.reloadForAccountChange() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .feedGroupOrderChanged)) { _ in
                model.reloadOrder()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .background {
                    leftActiveAt = Date()
                } else if phase == .active {
                    // 只有离开得够久才视为「重新打开」；切出去回个消息不会被拽回默认页。
                    let away = leftActiveAt.map { Date().timeIntervalSince($0) } ?? 0
                    leftActiveAt = nil
                    guard auth.isSignedIn, away >= 300 else { return }
                    model.returnToDefaultPage()
                }
            }
            .sheet(isPresented: $isShowingLogin) {
                BilibiliLoginSheet()
                    .environmentObject(auth)
            }
            .sheet(isPresented: $isShowingGroupOrder) {
                GroupOrderSheet()
                    .environmentObject(auth)
            }
        }
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                selectedTab = .profile
            } label: {
                HStack(spacing: 8) {
                    avatar
                    HStack(spacing: 5) {
                        Text(auth.displayName ?? "未登录")
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        if let level = auth.level {
                            Text("LV\(level)")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(Color(red: 0.75, green: 0.55, blue: 0.15))
                                .padding(.horizontal, 3)
                                .padding(.vertical, 1)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .stroke(Color(red: 0.85, green: 0.68, blue: 0.3).opacity(0.5), lineWidth: 0.8)
                                )
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            if auth.isSignedIn {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    isShowingGroupOrder = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var avatar: some View {
        Group {
            if let url = auth.avatarURL {
                RemoteImage(url: url, aspectRatio: 1, cornerRadius: 17)
            } else {
                ZStack {
                    Circle().fill(Color(uiColor: .tertiarySystemFill))
                    Text(auth.isSignedIn ? "B" : "?")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 34, height: 34)
    }

    // MARK: - 分组 tab

    private var groupChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.groups) { group in
                    chip(for: group)
                }

                Button {
                    isShowingGroupOrder = true
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .overlay(
                            Capsule().stroke(Color(uiColor: .separator), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private func chip(for group: FollowGroup) -> some View {
        let isActive = group.id == model.selectedGroupId
        let accent = Color(red: 0.98, green: 0.45, blue: 0.60)

        return Button {
            model.select(group.id)
        } label: {
            HStack(spacing: 5) {
                Text(shortName(group))
                    .font(.system(size: 12.5, weight: .semibold))
                if let count = group.count {
                    Text("\(count)")
                        .font(.system(size: 10))
                        .foregroundStyle(isActive ? accent.opacity(0.9) : Color.secondary)
                }
            }
            .foregroundStyle(isActive ? accent : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(isActive ? accent.opacity(0.16) : Color(uiColor: .tertiarySystemFill)))
            .overlay(Capsule().stroke(isActive ? accent.opacity(0.35) : Color.clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var metaLine: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.videos.isEmpty ? Color.secondary : Color.green)
                .frame(width: 5, height: 5)

            Text(model.metaText)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if !auth.isSignedIn {
            guestView
        } else if model.videos.isEmpty {
            emptyOrLoading
        } else {
            waterfall
        }
    }

    private var guestView: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.circle")
                .font(.system(size: 42))
                .foregroundStyle(.tertiary)
            Text("首页只喂给你关注的人")
                .font(.subheadline.weight(.semibold))
            Text("登录一次 B 站账号，之后打开就是关注 UP 主的最新投稿，不掺平台推荐。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button {
                isShowingLogin = true
            } label: {
                Text("登录 B 站账号")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(Color("AccentColor"), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)

            Text("凭证只存本机 Keychain · 可随时退出")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var emptyOrLoading: some View {
        if case .failed(let message) = model.phase {
            ScrollView {
                ErrorStateView(message: message) {
                    Task { await model.loadAll() }
                }
                .padding(.top, 60)
            }
        } else if model.phase == .loading || model.phase == .idle {
            skeleton
        } else {
            ScrollView {
                EmptyStateView(
                    title: "这个分组下暂时没内容",
                    systemImage: "tray",
                    message: "可能分组里没人，或这些 UP 最近没发投稿。换个分组，或下拉刷新试试。"
                )
                .padding(.top, 60)
            }
            .refreshable { await model.refresh() }
        }
    }

    private var skeleton: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 10) {
                skeletonColumn(heights: [150, 190])
                skeletonColumn(heights: [190, 140])
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
        .scrollDisabled(true)
    }

    private func skeletonColumn(heights: [CGFloat]) -> some View {
        VStack(spacing: 10) {
            ForEach(heights.indices, id: \.self) { index in
                let height = heights[index]
                VStack(alignment: .leading, spacing: 7) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemFill))
                        .frame(height: height)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemFill))
                        .frame(height: 10)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemFill))
                        .frame(width: 88, height: 10)
                }
                .padding(6)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var waterfall: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 10) {
                column(model.leftColumn)
                column(model.rightColumn)
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)

            Text("已经到底了")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.vertical, 20)
        }
        .refreshable { await model.refresh() }
    }

    private func column(_ videos: [FeedVideo]) -> some View {
        LazyVStack(spacing: 10) {
            ForEach(videos) { video in
                NavigationLink(value: video.summary) {
                    FeedCardView(video: video)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func shortName(_ group: FollowGroup) -> String {
        if group.isAll { return "全部" }
        return group.name.count > 5 ? String(group.name.prefix(5)) : group.name
    }
}

// MARK: - ViewModel

@MainActor
final class FollowFeedViewModel: ObservableObject {
    @Published private(set) var groups: [FollowGroup] = [.all]
    @Published private(set) var videos: [FeedVideo] = []
    @Published private(set) var phase: LoadingPhase = .idle
    @Published private(set) var updatedAt: Date?
    @Published private(set) var upCount: Int = 0
    /// 冷启动第一帧就落在「排序第一位」，而不是固定的「全部关注」。
    @Published private(set) var selectedGroupId: Int64 = FeedGroupOrder.defaultGroupId

    private var didBootstrap = false
    /// 分组列表到手后是否已经按默认页落位；只做一次，之后尊重用户手动切换。
    private var hasPickedInitialGroup = false

    nonisolated init() {}

    // MARK: 派生数据

    var leftColumn: [FeedVideo] { columns.0 }
    var rightColumn: [FeedVideo] { columns.1 }

    private var columns: ([FeedVideo], [FeedVideo]) {
        var left: [FeedVideo] = []
        var right: [FeedVideo] = []
        var leftHeight: CGFloat = 0
        var rightHeight: CGFloat = 0

        for video in videos {
            let height = 150 / max(video.coverAspect, 1) + 58
            if leftHeight <= rightHeight {
                left.append(video)
                leftHeight += height
            } else {
                right.append(video)
                rightHeight += height
            }
        }
        return (left, right)
    }

    var newCount: Int {
        videos.filter { $0.isNew }.count
    }

    var metaText: String {
        var parts: [String] = ["共 \(videos.count) 条"]
        if newCount > 0 { parts.append("\(newCount) 条带 NEW") }
        parts.append("\(upCount) 位 UP")
        if let stamp = updatedAt {
            parts.append("更新于 \(Self.relative(stamp))")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 加载

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true

        // 先按持久化的「排序第一位」同步落位，不等分组接口回来 ——
        // 这样即使网络慢 / 分组请求失败，选中的也是用户设的默认页，而不是「全部」。
        if !hasPickedInitialGroup {
            hasPickedInitialGroup = true
            selectedGroupId = FeedGroupOrder.defaultGroupId
        }

        await loadAll()
    }

    func loadAll() async {
        if videos.isEmpty { phase = .loading }

        do {
            let fetched = try await FollowFeedService.shared.groups()
            groups = ordered(fetched)
            applyDefaultSelectionIfNeeded()
        } catch {
            SafeLog.error(error)
            if videos.isEmpty { phase = .failed(Self.message(for: error)) }
            return
        }

        await loadFeed()
    }

    func loadFeed(force: Bool = false) async {
        if videos.isEmpty { phase = .loading }

        do {
            let snapshot = try await FollowFeedService.shared.makeFeed(
                tagId: selectedGroupId,
                forceRefresh: force
            )
            videos = snapshot.videos
            upCount = snapshot.upCount
            updatedAt = snapshot.updatedAt
            phase = .loaded
        } catch {
            SafeLog.error(error)
            if videos.isEmpty {
                phase = .failed(Self.message(for: error))
            }
        }
    }

    func refresh() async {
        await loadFeed(force: true)
    }

    func select(_ id: Int64) {
        guard id != selectedGroupId else { return }
        selectedGroupId = id
        videos = []
        phase = .loading
        Task { await loadFeed() }
    }

    func reloadForAccountChange() async {
        didBootstrap = false
        hasPickedInitialGroup = false
        selectedGroupId = FeedGroupOrder.defaultGroupId
        videos = []
        upCount = 0
        updatedAt = nil
        phase = .loading
        await bootstrap()
    }

    func unloadForGuest() {
        didBootstrap = false
        hasPickedInitialGroup = false
        videos = []
        upCount = 0
        updatedAt = nil
        phase = .idle
        groups = [.all]
        selectedGroupId = FollowGroup.allId
    }

    /// 排序弹层保存后由通知触发：只重排现有分组，需要换分组时才重新拉内容。
    ///
    /// 停在默认页（原来的第一位）时跟着新的第一位走；用户手动切到了别的分组就不打扰他。
    func reloadOrder() {
        let previousDefault = groups.first?.id
        groups = ordered(groups)
        let newDefault = groups.first?.id ?? FollowGroup.allId

        let selectedStillExists = groups.contains { $0.id == selectedGroupId }
        if !selectedStillExists || (selectedGroupId == previousDefault && newDefault != selectedGroupId) {
            select(newDefault)
        }
    }

    // MARK: 默认分组

    /// 分组列表到手后只做一件事：选中的分组已不存在（被删 / 换了账号）就回退。
    ///
    /// 默认页本身在 `bootstrap()` 里已经按 `FeedGroupOrder.defaultGroupId` 落好，
    /// 这里不再用 `groups.first` 覆盖，避免服务端顺序跟本地排序不一致时把人拽去「全部」。
    private func applyDefaultSelectionIfNeeded() {
        if !groups.contains(where: { $0.id == selectedGroupId }) {
            selectedGroupId = groups.first?.id ?? FollowGroup.allId
        }
    }

    /// 从后台回到前台（离开较久）时回到默认页；已经停在默认页就什么都不做。
    func returnToDefaultPage() {
        let saved = FeedGroupOrder.defaultGroupId
        let hasRealGroups = groups.contains { !$0.isAll }
        // 分组列表还没到手时先信持久化的 id；已到手则校验它是否还在（被删 / 换账号）。
        let target: Int64 = (hasRealGroups && !groups.contains { $0.id == saved })
            ? (groups.first?.id ?? saved)
            : saved

        guard target != selectedGroupId else { return }
        select(target)
    }

    // MARK: 顺序持久化

    private func ordered(_ fetched: [FollowGroup]) -> [FollowGroup] {
        let saved = FeedGroupOrder.savedIds

        var result: [FollowGroup] = []
        for id in saved {
            if let group = fetched.first(where: { $0.id == id }),
               !result.contains(where: { $0.id == id }) {
                result.append(group)
            }
        }
        for group in fetched where !result.contains(where: { $0.id == group.id }) {
            result.append(group)
        }
        return result
    }

    // MARK: 文案

    private static func relative(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前" }
        return "\(Int(seconds / 86400)) 天前"
    }

    nonisolated static func message(for error: Error) -> String {
        if let feedError = error as? FeedError {
            switch feedError {
            case .needLogin:
                return "登录状态已失效，请重新登录。"
            case .emptyGroup:
                return "这个分组里还没取到投稿。"
            case .blocked:
                return "请求太频繁被 B 站拦了一下，等一分钟再刷新。"
            case .noUsableData:
                return "暂时没有拿到内容，稍后再试。"
            }
        }
        if let apiError = error as? APIError, apiError.indicatesSessionExpired {
            return "登录状态已失效，请重新登录。"
        }
        return error.localizedDescription
    }
}
