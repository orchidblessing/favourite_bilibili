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

    /// 清晰度弹层。
    @State private var isQualityPresented = false

    /// UP 的关注态。`nil` = 还没取到（加载中 / 未登录 / 失败）。
    @State private var relation: RelationState?
    @State private var relationError: String?
    /// 这个页面压根不需要关注按钮（没登录）：加载中 / 失败才有占位可言。
    @State private var relationUnavailable = false
    /// 现在的关注态是按哪个账号取的：切账号后要整块重来，不能沿用上一个账号的「已关注」。
    @State private var relationAccount: Int64?
    /// 账号里的关注分组，弹层单选要用；关注态拿到之后再懒加载。
    @State private var groups: [FollowGroup] = []
    @State private var isFollowSheetPresented = false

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
                    // 清晰度的固定入口。播放页自己也有这个菜单，但它藏在控件栏里、闲置还会收起，
                    // 这里给一个始终在角落的入口，用户不用先把控件栏点出来。
                    .overlay(alignment: .topTrailing) {
                        qualityChip
                            .padding(8)
                    }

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
        // 关注态要等详情回来才知道 `mid`（列表模型里没有 UP 的 mid）；
        // key 里带上当前账号：切了账号再回到这一页，必须按新账号重取，否则会显示错状态。
        .task(id: relationKey) {
            guard let mid = detail?.owner.mid else { return }
            await loadRelation(mid: mid)
        }
        .onAppear {
            // 进页面就把倍速同步给网页；页面加载完 Coordinator 还会补一次。
            player.setRate(playbackRate)
        }
        .onChange(of: player.qualityFailure) { notice in
            guard let notice else { return }
            // 全屏时这一页整个压在横屏容器后面：提示弹了也看不见，还会顺手清掉通知，
            // 让真正可见的全屏容器收不到。全屏里的提示由 FullscreenPlayerViewController 自己弹。
            guard !PlayerOrientationGate.isFullscreenActive else { return }
            showToast(notice)
            player.clearQualityFailure()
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

    // MARK: - 清晰度

    /// 按钮上写「实际在播」的档位：没权限被回落时，显示回落后的真实档位才不误导。
    private var qualityLabel: String {
        (player.actualQuality ?? player.quality).short
    }

    private var qualityChip: some View {
        Button {
            isQualityPresented = true
        } label: {
            HStack(spacing: 3) {
                Text(qualityLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.45), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放清晰度，当前 \(qualityLabel)，点开可切换")
        .sheet(isPresented: $isQualityPresented) { qualitySheet }
    }

    private var qualitySheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(PlayerQuality.all) { item in
                        Button {
                            selectQuality(item)
                        } label: {
                            qualityRow(item)
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text(qualityFootnote)
                }
            }
            .navigationTitle("清晰度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { isQualityPresented = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func qualityRow(_ item: PlayerQuality) -> some View {
        let selected = item.qn == player.quality.qn
        let playing = player.actualQuality?.qn == item.qn

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(.system(size: 14, weight: selected ? .semibold : .regular))
                        .foregroundStyle(Color.primary)
                    if let badge = item.badge {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(item.requiresVip ? Theme.levelGold : Theme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                (item.requiresVip ? Theme.levelGold : Theme.accent).opacity(0.14),
                                in: Capsule()
                            )
                    }
                }
                Text(playing ? "\(item.note) · 当前在播" : item.note)
                    .font(.system(size: 11))
                    .foregroundStyle(playing ? Theme.accent : Color.secondary)
            }

            Spacer(minLength: 6)

            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    private var qualityFootnote: String {
        if let actual = player.actualQuality, actual.qn != player.quality.qn {
            return "当前实际在播 \(actual.name)，不是所选档位：可能权限不足、片源没有这一档，或在官方控件里手动改过。再选一次会重新应用。"
        }
        return "默认 720P（画质与流量的折中档）。档位受登录态与大会员权限约束，没权限的会自动回落；选择跨视频记住。"
    }

    private func selectQuality(_ item: PlayerQuality) {
        let sameAsStored = item.qn == player.quality.qn
        if sameAsStored {
            // 同一档再点一次：不是「没反应」，而是重新应用一遍 —— 档位被回落、
            // 或用户在官方控件里手动改过之后，「再选一次」是最自然的纠正动作。
            player.retryQuality()
        } else {
            player.setQuality(item)
        }
        isQualityPresented = false

        if sameAsStored {
            showToast("正在重新应用 \(item.name)")
            return
        }
        let suffix = item.requiresVip ? "，没权限会自动回落" : ""
        showToast("清晰度已切到 \(item.name)\(suffix)")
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
                    .lineLimit(1)
                if let meta = ownerMeta {
                    Text(meta)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            followControl
        }
    }

    /// 头像下那行小字：发布时间 + 关注态（能拿到分组就一起写出来）。
    private var ownerMeta: String? {
        var parts: [String] = []
        if let date = detail?.publishDateText { parts.append(date) }
        if let followMeta { parts.append(followMeta) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var followMeta: String? {
        guard let relation else { return nil }
        guard relation.isFollowing else { return "未关注" }

        let state = relation.isMutual ? "互相关注" : "已关注"
        guard let tagId = relation.primaryTagId else { return "\(state) · 默认分组" }
        // 分组名要另外拉一次 tags；没拉到就只写关注态，别把 tagid 摊给用户看。
        guard let name = groups.first(where: { $0.id == tagId })?.name else { return state }
        return "\(state) · 分组「\(name)」"
    }

    // MARK: - 关注 / 取关

    @ViewBuilder
    private var followControl: some View {
        if let relation {
            Button {
                openFollowSheet()
            } label: {
                followBadge(following: relation.isFollowing)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(relation.isFollowing ? "已关注，点开管理分组" : "关注这位 UP 主")
            .sheet(isPresented: $isFollowSheetPresented) {
                FollowGroupSheet(
                    mid: relation.mid,
                    upName: detail?.owner.name ?? video.ownerName,
                    groups: groups,
                    initial: relation
                ) { updated, message in
                    let previous = self.relation
                    self.relation = updated
                    relationError = nil
                    // 弹层的 shows 由父视图这个标志兜底：写成功时父视图会重算，
                    // 只靠弹层里的 dismiss() 偶尔会留下一个空壳。
                    isFollowSheetPresented = false
                    showToast(message)
                    // 分组角标在服务里本地加减（关注 +1、取关 -1、换组两个分组各动一次），
                    // 首页收到通知立刻刷新；同时作废成员名单，新关注的 UP 不用等 TTL 才进流。
                    Task {
                        await FollowFeedService.shared.applyRelationChange(from: previous, to: updated)
                        await loadGroups()
                    }
                }
            }
        } else if relationUnavailable || (detail == nil && loadError != nil) {
            // 没登录，或者详情都没回来（拿不到 mid，关注态本来就无从取起）：不占位。
            EmptyView()
        } else if relationError != nil {
            // 自动补了几轮还是没取到，只留一个安静的刷新入口。
            // 不再写「重试」两个字：那是把失败摆在按钮的位置上，比加载慢更刺眼。
            Button {
                guard let mid = detail?.owner.mid else { return }
                Task { await loadRelation(mid: mid) }
            } label: {
                followRetryChip
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关注状态没取到，点一下重试")
        } else {
            followPlaceholder
        }
    }

    /// 关注态还在路上：摆一个和按钮同宽的占位，避免这行内容左右跳。
    /// 用中性灰而不是主题色 —— 主色胶囊看着像「能点」，点了却没反应更糟。
    private var followPlaceholder: some View {
        HStack(spacing: 4) {
            ProgressView()
                .controlSize(.mini)
            Text("关注")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
        .allowsHitTesting(false)
        .accessibilityLabel("正在获取关注状态")
    }

    private var followRetryChip: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 29)
            .background(Capsule().fill(Color.secondary.opacity(0.1)))
    }

    private func followBadge(following: Bool) -> some View {
        HStack(spacing: 3) {
            if following {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(following ? "已关注" : "关注")
                .font(.system(size: 12.5, weight: .semibold))
            if following {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
        }
        .foregroundStyle(following ? Color.secondary : Color.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background {
            if following {
                Capsule().stroke(Color.secondary.opacity(0.35), lineWidth: 1)
            } else {
                Capsule().fill(Theme.accent)
            }
        }
        .contentShape(Capsule())
    }

    /// 打开分组弹层。分组列表还没拿到就在后台补一次 —— 弹层里至少还有「默认分组」可用。
    private func openFollowSheet() {
        isFollowSheetPresented = true
        guard groups.isEmpty else { return }
        Task { await loadGroups() }
    }

    /// 关注态的刷新键：UP 的 mid + 当前账号。任一变化都要重取。
    private var relationKey: String? {
        guard let mid = detail?.owner.mid else { return nil }
        return "\(mid)-\(CredentialStore.shared.activeMid ?? 0)"
    }

    /// 关注态取不到时的自动补取间隔：0.6s → 1.2s → 2.4s。
    ///
    /// 取不到的大多是瞬时故障（刚从后台回来、弱网切换）。这时候把按钮翻成「重试」，
    /// 等于把一次网络抖动交给用户处理；先自己补三轮，按钮全程停在加载态。
    private static let relationRetryDelays: [UInt64] = [600_000_000, 1_200_000_000, 2_400_000_000]

    @MainActor
    private func loadRelation(mid: Int64) async {
        guard CredentialStore.shared.activeMid != nil else {
            // 没登录就不显示关注按钮，也不报错：详情页本身不要求登录。
            relation = nil
            relationError = nil
            relationUnavailable = true
            return
        }

        relationUnavailable = false
        relationError = nil
        // 换了视频或换了账号：先把上一个 UP / 上一个账号的「已关注」清掉，
        // 否则在新状态回来之前，这一行显示的是别人的关系。
        let activeMid = CredentialStore.shared.activeMid
        if relation?.mid != mid || relationAccount != activeMid {
            relation = nil
        }
        relationAccount = activeMid

        for attempt in 0...Self.relationRetryDelays.count {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: Self.relationRetryDelays[attempt - 1])
                // 切了账号 / 换了视频时这个 task 会被取消，别再往下打。
                if Task.isCancelled { return }
            }

            do {
                let state = try await RelationService.shared.state(mid: mid)
                relation = state
                relationError = nil
                break
            } catch {
                SafeLog.error(error)
                // 未登录 / 缺 csrf 要用户自己动手，风控有 60 秒静默期 —— 这几种重试只是白等。
                if !Self.isRetryable(error) || attempt == Self.relationRetryDelays.count {
                    relationError = error.localizedDescription
                    break
                }
            }
        }

        // 分组名要给头像下面那行小字和弹层用，跟「关注态取没取到」无关，所以放在失败分支外面：
        // `FollowFeedService` 有 5 分钟缓存（按账号隔离），连着看几条视频不会重复打 tags。
        await loadGroups()
    }

    /// 这类错误重试没有意义：得用户动手（重新登录、补 csrf），或者要等风控静默期过去。
    private static func isRetryable(_ error: Error) -> Bool {
        if error is RelationError { return false }
        let mapped = APIError.mapped(error)
        if mapped.indicatesSessionExpired { return false }
        if case .api = mapped { return false }
        return true
    }

    @MainActor
    private func loadGroups() async {
        do {
            groups = try await FollowFeedService.shared.groups()
        } catch {
            // 分组拉不到不影响关注本身，弹层里退回「默认分组」。
            SafeLog.error(error)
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

/// 关注 / 换分组 / 取关的弹层。
///
/// B 站一个 UP 同一时间只归一个分组（`tagid` 只有一个），所以选项是单选，不是多选。
/// 「取消关注」放在左下角：它比「保存分组」更不可逆，不该和主操作并排等权。
///
/// 这是 App 里第一个会写服务端数据的弹层，所以失败必须停在原地给出可重试的提示 ——
/// 直接关掉弹层会让人以为关注上了。
private struct FollowGroupSheet: View {
    let mid: Int64
    let upName: String
    /// 进弹层时的状态：用来判断这次是「新关注」还是「换分组」，也用来写提示文案。
    let initial: RelationState
    var onFinish: (RelationState, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var state: RelationState
    @State private var selection: Int64
    @State private var isSubmitting = false
    @State private var error: String?
    /// 分组列表自己持一份：详情页传进来的可能是空数组（tags 还没回来），
    /// 弹层打开后再补一次，不然用户只能选「默认分组」。
    @State private var groupList: [FollowGroup]
    @State private var isLoadingGroups = false

    private let accent = Theme.accent

    init(
        mid: Int64,
        upName: String,
        groups: [FollowGroup],
        initial: RelationState,
        onFinish: @escaping (RelationState, String) -> Void
    ) {
        self.mid = mid
        self.upName = upName
        self.initial = initial
        self.onFinish = onFinish
        _state = State(initialValue: initial)
        _selection = State(initialValue: initial.primaryTagId ?? 0)
        _groupList = State(initialValue: groups)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: state.isFollowing ? "checkmark.circle.fill" : "person.badge.plus")
                            .font(.system(size: 15))
                            .foregroundStyle(state.isFollowing ? accent : Color.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(upName)
                                .font(.system(size: 14, weight: .medium))
                                .lineLimit(1)
                            Text(state.isFollowing
                                 ? "换分组只改归类，不会掉关注。"
                                 : "关注后，TA 的新投稿会出现在首页的这个分组里。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    ForEach(options) { option in
                        Button {
                            selection = option.id
                        } label: {
                            optionRow(option)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("关注分组")
                } footer: {
                    if isLoadingGroups {
                        Text("正在获取分组列表…")
                    } else if options.count <= 1 {
                        Text("分组列表没取到，这次只能归到「默认分组」；网络恢复后重新打开可以再选。")
                    } else {
                        Text("一个 UP 只归一个分组；「全部关注」是聚合视图，不作为归类项。")
                    }
                }

                if let error {
                    Section {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.linkDead)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .navigationTitle(state.isFollowing ? "关注分组" : "关注到分组")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { footerBar }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task { await loadGroupsIfNeeded() }
        }
        .presentationDetents([.medium, .large])
    }

    /// 可选项 = 账号里的真实分组 + 「默认分组」。
    private var options: [FollowGroup] {
        var list = groupList.filter { !$0.isAll }
        list.append(FollowGroup(id: 0, name: "默认分组", count: nil))
        return list
    }

    @MainActor
    private func loadGroupsIfNeeded() async {
        guard options.count <= 1 else { return }
        isLoadingGroups = true
        defer { isLoadingGroups = false }
        if let list = try? await FollowFeedService.shared.groups() {
            groupList = list
        }
    }

    /// 已关注时，选中的分组没变就没必要发写请求。
    private var changed: Bool {
        guard state.isFollowing else { return true }
        return (state.primaryTagId ?? 0) != selection
    }

    private func optionRow(_ option: FollowGroup) -> some View {
        let selected = option.id == selection

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(option.name)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Color.primary)
                Text(option.id == 0 ? "不细分" : (option.count.map { "\($0) 位" } ?? ""))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
            }

            Spacer(minLength: 6)

            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3)
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if isSubmitting {
                ProgressView()
                    .controlSize(.small)
            }

            if state.isFollowing {
                Button {
                    submit(unfollow: true)
                } label: {
                    Text("取消关注")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.signOut)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Theme.signOut.opacity(0.35), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)

                Button {
                    submit(unfollow: false)
                } label: {
                    primaryLabel("保存分组", enabled: changed)
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting || !changed)
            } else {
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)

                Button {
                    submit(unfollow: false)
                } label: {
                    primaryLabel("关注", enabled: true)
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Material.bar)
    }

    private func primaryLabel(_ title: String, enabled: Bool) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(enabled ? 1 : 0.4))
            }
    }

    private func submit(unfollow: Bool) {
        guard !isSubmitting else { return }
        isSubmitting = true
        error = nil

        // 先把参数取出来再起 Task：Task 不保证继承主线程上下文，@State 只在主线程读。
        let requestedTagId: Int64? = selection > 0 ? selection : nil
        let isUnfollowing = unfollow

        Task {
            do {
                let updated: RelationState
                if isUnfollowing {
                    updated = try await RelationService.shared.unfollow(mid: mid)
                } else {
                    updated = try await RelationService.shared.follow(mid: mid, tagId: requestedTagId)
                }
                let message = summary(for: updated, unfollow: isUnfollowing, requestedTagId: requestedTagId)

                await MainActor.run {
                    isSubmitting = false
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onFinish(updated, message)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    self.error = "没成功：\(error.localizedDescription) 可以直接再点一次。"
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            }
        }
    }

    private func summary(for updated: RelationState, unfollow: Bool, requestedTagId: Int64?) -> String {
        if unfollow || !updated.isFollowing {
            return "已取消关注「\(upName)」"
        }

        // 写接口成功不等于分组改成功：服务端可能不认这一次归类。以返回值为准，别谎报。
        let landed = updated.primaryTagId ?? 0
        if landed != (requestedTagId ?? 0) {
            if let name = groupName(updated.primaryTagId) {
                return "已关注「\(upName)」，但分组仍是「\(name)」"
            }
            return "已关注「\(upName)」，分组没有改动"
        }

        guard let name = groupName(updated.primaryTagId) else {
            return initial.isFollowing ? "已更新「\(upName)」的分组" : "已关注「\(upName)」"
        }
        return initial.isFollowing
            ? "已把「\(upName)」移到「\(name)」"
            : "已关注「\(upName)」，归到「\(name)」"
    }

    /// 分组名：默认分组（tagid 0 / 没有）给固定文案，其余去分组列表里查。
    private func groupName(_ tagId: Int64?) -> String? {
        guard let tagId, tagId > 0 else { return "默认分组" }
        return groupList.first { $0.id == tagId }?.name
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
