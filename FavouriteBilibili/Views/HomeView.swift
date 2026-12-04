import SwiftUI
import UIKit

/// 首页：当前账号关注分组 → 各 UP 最新投稿的瀑布流，支持向下继续加载。
struct HomeView: View {
    @Binding var selectedTab: AppTab

    @EnvironmentObject private var auth: AuthStore
    /// 「已看」标记来自本地缓存：点进去过的视频会在这里留一条记录。
    @EnvironmentObject private var videoCache: VideoCache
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
            .background(
                // 量一次真实宽度，交给 ViewModel 分列 —— 之前用固定 150 估宽，
                // 在 393pt 的机器上差了近 20%，两列会越滚越不平。
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { model.updateLayout(width: proxy.size.width) }
                        .onChange(of: proxy.size.width) { width in
                            model.updateLayout(width: width)
                        }
                }
            )
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: VideoSummary.self) { summary in
                VideoDetailView(video: summary, origin: .feed)
            }
            .task {
                if auth.isSignedIn { await model.bootstrap() }
            }
            .onChange(of: auth.accountVersion) { _ in
                // 登录 / 切换 / 退出都只走这一个入口。
                //
                // 之前还单独监听了 `isSignedIn`，而登录时 `reloadFromStore` 和 `bumpVersion`
                // 都会触发，于是首屏连拉两轮 —— 一轮 6 个 space 请求，白白翻倍，还容易触发风控。
                guard auth.isSignedIn else {
                    model.unloadForGuest()
                    return
                }
                Task { await model.reloadForAccountChange() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .feedGroupOrderChanged)) { _ in
                model.reloadOrder()
            }
            // 详情页关注 / 取关 / 换组之后：只重新读一次分组缓存（服务里已经本地加减过人数），
            // 不出网，所以顶上那排 tab 的角标立刻就变。
            .onReceive(NotificationCenter.default.publisher(for: .feedGroupCountChanged)) { _ in
                Task { await model.reloadGroupCounts() }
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
                                .foregroundStyle(Theme.levelGold)
                                .padding(.horizontal, 3)
                                .padding(.vertical, 1)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .stroke(Theme.levelGoldStroke.opacity(0.5), lineWidth: 0.8)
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
                        .background(Theme.fill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新关注流")

                Button {
                    isShowingGroupOrder = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Theme.fill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("管理分组排序")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var avatar: some View {
        Group {
            if let url = auth.avatarURL {
                RemoteImage(url: url, aspectRatio: 1, cornerRadius: 17, maxPixel: 160)
            } else {
                ZStack {
                    Circle().fill(Theme.fill)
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

        return Button {
            model.select(group.id)
        } label: {
            HStack(spacing: 5) {
                Text(shortName(group))
                    .font(.system(size: 12.5, weight: .semibold))
                if let count = group.count {
                    Text("\(count)")
                        .font(.system(size: 10))
                        .foregroundStyle(isActive ? Theme.accent.opacity(0.9) : Color.secondary)
                }
            }
            .foregroundStyle(isActive ? Theme.accent : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(isActive ? Theme.accent.opacity(0.16) : Theme.fill))
            .overlay(Capsule().stroke(isActive ? Theme.accent.opacity(0.35) : Color.clear, lineWidth: 1))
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
                .lineLimit(1)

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
                    Task { await model.loadGroupsAndFirstPage() }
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
                        .fill(Theme.fill)
                        .frame(height: height)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Theme.fill)
                        .frame(height: 10)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Theme.fill)
                        .frame(width: 88, height: 10)
                }
                .padding(6)
                .background(
                    Theme.card,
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

            footer
        }
        .refreshable { await model.refresh() }
    }

    private func column(_ videos: [FeedVideo]) -> some View {
        LazyVStack(spacing: 10) {
            ForEach(videos) { video in
                NavigationLink(value: video.summary) {
                    FeedCardView(video: video, isWatched: videoCache.entries[video.bvid] != nil)
                }
                .buttonStyle(.plain)
                .onAppear {
                    // 只在「最后一条」出现时续页 —— LazyVStack 才会按滚动懒创建，
                    // 把触发点放在卡片上比放在 ScrollView 底部可靠（后者一进页面就 onAppear）。
                    model.loadMoreIfNeeded(video)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    /// 底部状态：自动续页 / 失败重试 / 到底了。
    @ViewBuilder
    private var footer: some View {
        if let error = model.loadMoreError {
            VStack(spacing: 8) {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    Task { await model.loadMore() }
                } label: {
                    Text("重试")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(Theme.accent.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 18)
        } else if model.hasMore {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(model.isLoadingMore ? "正在加载更多…" : "继续下滑加载更多")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        } else if !model.videos.isEmpty {
            Text("没有更多了")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.vertical, 20)
        }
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
    @Published private(set) var leftColumn: [FeedVideo] = []
    @Published private(set) var rightColumn: [FeedVideo] = []
    @Published private(set) var phase: LoadingPhase = .idle
    @Published private(set) var hasMore = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var loadMoreError: String?
    @Published private(set) var updatedAt: Date?
    @Published private(set) var upCount: Int = 0
    /// 冷启动第一帧就落在「排序第一位」，而不是固定的「全部关注」。
    @Published private(set) var selectedGroupId: Int64 = FeedGroupOrder.defaultGroupId

    private var didBootstrap = false
    /// 分组列表到手后是否已经按默认页落位；只做一次，之后尊重用户手动切换。
    private var hasPickedInitialGroup = false
    private var columnWidth: CGFloat = 0
    /// 每次切分组 / 换账号自增，用来作废在途请求，避免旧结果覆盖新页面。
    private var generation = 0

    nonisolated init() {}

    // MARK: - 派生数据

    var newCount: Int {
        videos.filter { $0.isNew }.count
    }

    var metaText: String {
        var parts: [String] = ["已加载 \(videos.count) 条"]
        if newCount > 0 { parts.append("\(newCount) 条 NEW") }
        parts.append("\(upCount) 位 UP")
        if let stamp = updatedAt {
            parts.append("更新于 \(Self.relative(stamp))")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 加载

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true

        // 先按持久化的「排序第一位」同步落位，不等分组接口回来 ——
        // 这样即使网络慢 / 分组请求失败，选中的也是用户设的默认页，而不是「全部」。
        if !hasPickedInitialGroup {
            hasPickedInitialGroup = true
            selectedGroupId = FeedGroupOrder.defaultGroupId
        }

        await loadGroupsAndFirstPage()
    }

    /// 先拿分组列表，再拉第一页。失败重试也走这里。
    func loadGroupsAndFirstPage() async {
        generation += 1
        let token = generation

        if videos.isEmpty { phase = .loading }
        loadMoreError = nil

        do {
            let fetched = try await FollowFeedService.shared.groups()
            guard token == generation else { return }
            groups = ordered(fetched)
            applyDefaultSelectionIfNeeded()
        } catch {
            SafeLog.error(error)
            guard token == generation else { return }
            // 分组列表拿不到（多半是断网）：不直接判失败 —— 先按本地默认分组把缓存翻出来；
            // 如果真的一条缓存都没有，下面的 loadFirstPage 会把网络错误透出来。
        }

        await loadFirstPage(token: token)
    }

    private func loadFirstPage(token: Int) async {
        if videos.isEmpty { phase = .loading }

        do {
            let page = try await FollowFeedService.shared.firstPage(tagId: selectedGroupId)
            guard token == generation else { return }
            apply(page, replacing: true)
            phase = .loaded
        } catch {
            SafeLog.error(error)
            guard token == generation else { return }
            if videos.isEmpty { phase = .failed(Self.message(for: error)) }
        }
    }

    /// 向下续页。
    func loadMore() async {
        guard hasMore, !isLoadingMore, !videos.isEmpty, loadMoreError == nil else { return }

        isLoadingMore = true
        let token = generation
        defer { isLoadingMore = false }

        do {
            let page = try await FollowFeedService.shared.nextPage(tagId: selectedGroupId)
            guard token == generation else { return }

            guard !page.videos.isEmpty else {
                // 缓存池切完了、也没有可补的 UP：先停住。下拉刷新会重新开一轮。
                hasMore = false
                return
            }
            apply(page, replacing: false)
        } catch {
            SafeLog.error(error)
            guard token == generation else { return }
            loadMoreError = Self.message(for: error)
        }
    }

    /// 最后一张卡片出现时续页。
    ///
    /// 触发点放在卡片上而不是 ScrollView 底部：`ScrollView` 的内容是立即创建的，
    /// 底部视图一进页面就 `onAppear`，会变成「一打开就连拉两页」。
    func loadMoreIfNeeded(_ video: FeedVideo) {
        guard video.bvid == videos.last?.bvid else { return }
        Task { await loadMore() }
    }

    func refresh() async {
        // 不递增 generation：刷新是「在现有列表上插新内容」，不会让已加载的分页失效。
        // 递增反而会把在途续页的结果丢掉 —— 而服务端已经把这 12 条标成「发过了」，
        // 界面就再也拿不到它们，等于凭空少一截内容。
        let token = generation
        loadMoreError = nil

        do {
            let page = try await FollowFeedService.shared.refresh(tagId: selectedGroupId)
            guard token == generation else { return }

            guard !page.videos.isEmpty else {
                // 没有新内容：保持现有列表与分页状态，不要退回第一页。
                if videos.isEmpty {
                    phase = .failed("这一轮没取到内容，稍后再试。")
                } else {
                    updatedAt = page.updatedAt ?? updatedAt
                    hasMore = page.hasMore
                    phase = .loaded
                }
                return
            }

            if videos.isEmpty {
                apply(page, replacing: true)
            } else {
                // 已加载的分页保留，新内容插在最前面。
                apply(page, replacing: false, prepending: true)
            }
            phase = .loaded
        } catch {
            SafeLog.error(error)
            guard token == generation else { return }
            if videos.isEmpty { phase = .failed(Self.message(for: error)) }
        }
    }

    func select(_ id: Int64) {
        guard id != selectedGroupId else { return }
        selectedGroupId = id
        generation += 1
        videos = []
        leftColumn = []
        rightColumn = []
        hasMore = false
        loadMoreError = nil
        phase = .loading
        let token = generation
        Task { await loadFirstPage(token: token) }
    }

    func reloadForAccountChange() async {
        didBootstrap = false
        hasPickedInitialGroup = false
        selectedGroupId = FeedGroupOrder.defaultGroupId
        videos = []
        leftColumn = []
        rightColumn = []
        upCount = 0
        updatedAt = nil
        hasMore = false
        loadMoreError = nil
        phase = .loading
        await bootstrap()
    }

    func unloadForGuest() {
        generation += 1
        didBootstrap = false
        hasPickedInitialGroup = false
        videos = []
        leftColumn = []
        rightColumn = []
        upCount = 0
        updatedAt = nil
        hasMore = false
        loadMoreError = nil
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

    /// 关注关系变了之后刷新分组角标。
    ///
    /// 走的是 `groups()` 的缓存（`FollowFeedService` 里已经按动作加减过人数），所以这里
    /// 不发请求、也不动分页会话 —— 只是把同一份数据重新读一遍，让 tab 上的数字跟着变。
    func reloadGroupCounts() async {
        do {
            let fetched = try await FollowFeedService.shared.groups()
            groups = ordered(fetched)
        } catch {
            // 角标刷新失败不值得打扰用户，下一次自然刷新会对上。
            SafeLog.error(error)
        }
    }

    // MARK: - 布局

    /// 用真实列宽分列。估算卡片高度：封面按宽高比，标题最多两行，再加 UP 行。
    func updateLayout(width: CGFloat) {
        let newWidth = max((width - 34) / 2, 120)
        guard abs(newWidth - columnWidth) > 0.5 else { return }
        columnWidth = newWidth
        recomputeColumns()
    }

    private func apply(_ page: FeedPage, replacing: Bool, prepending: Bool = false) {
        if replacing {
            videos = page.videos
        } else if prepending {
            // 刷新的新内容插到最前面，已加载的分页原样保留。
            let incoming = Set(page.videos.map { $0.bvid })
            videos = page.videos + videos.filter { !incoming.contains($0.bvid) }
        } else {
            let existing = Set(videos.map { $0.bvid })
            let fresh = page.videos.filter { !existing.contains($0.bvid) }
            videos.append(contentsOf: fresh)
        }

        hasMore = page.hasMore
        if let stamp = page.updatedAt { updatedAt = stamp }
        upCount = page.upCount
        recomputeColumns()
    }

    private func recomputeColumns() {
        guard !videos.isEmpty else {
            leftColumn = []
            rightColumn = []
            return
        }

        let width = columnWidth > 0 ? columnWidth : 170
        var left: [FeedVideo] = []
        var right: [FeedVideo] = []
        var leftHeight: CGFloat = 0
        var rightHeight: CGFloat = 0

        for video in videos {
            let height = cardHeight(for: video, width: width)
            if leftHeight <= rightHeight {
                left.append(video)
                leftHeight += height
            } else {
                right.append(video)
                rightHeight += height
            }
        }
        leftColumn = left
        rightColumn = right
    }

    private func cardHeight(for video: FeedVideo, width: CGFloat) -> CGFloat {
        let aspect = max(video.coverAspect, 0.5)
        let coverHeight = width / aspect
        let estimatedLines = min(2, max(1, Int((Double(video.title.count) / 12.0).rounded(.up))))
        return coverHeight + CGFloat(estimatedLines) * 18 + 40
    }

    // MARK: - 默认分组

    /// 分组列表到手后只做一件事：选中的分组已不存在（被删 / 换了账号）就回退。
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

    // MARK: - 顺序持久化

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

    // MARK: - 文案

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
                // 真失效的话账号已经被清掉、首页回到未登录引导了，这句话看不到；
                // 能看到它说明 nav 复核下来还登录着（多半是一次偶发的 -101），别吓唬人去重登。
                return "这一轮请求被要求重新登录，稍后刷新试试；一直这样再重新登录。"
            case .emptyGroup:
                return "这个分组里还没取到投稿。"
            case .blocked:
                return "请求太频繁被 B 站拦了一下，等一分钟再刷新。"
            case .noUsableData:
                return "暂时没有拿到内容，稍后再试。"
            }
        }
        if let apiError = error as? APIError, apiError.indicatesSessionExpired {
            return "这一轮请求被要求重新登录，稍后刷新试试；一直这样再重新登录。"
        }
        return error.localizedDescription
    }
}
