import Foundation

extension Notification.Name {
    /// 关注 / 取关 / 换组之后广播。
    ///
    /// 首页据此把顶上那排分组角标刷一遍：角标数字在 `FollowFeedService` 里已经本地加减过，
    /// 收到通知只需要重新读一次缓存（不发请求），所以是立刻生效，不用等 5 分钟 TTL。
    static let feedGroupCountChanged = Notification.Name("FavouriteBilibili.feedGroupCountChanged")
}

/// 一页关注流内容。首屏和「加载更多」返回同一个形状，界面不用分两套逻辑。
struct FeedPage {
    let videos: [FeedVideo]
    /// 还有没有下一页（池子里还有没发过的，或者还有 UP 没拉过）。
    let hasMore: Bool
    /// 缓存池里一共有多少位 UP。
    let upCount: Int
    /// 这批内容真正拉到手的时间。缓存首屏时是上一次抓取的时间，不是「现在」。
    let updatedAt: Date?
}

/// 一页搜索结果。`hasMore` 由接口返回的 `numPages` 推导，界面据此决定要不要继续翻。
struct SearchResultPage {
    let videos: [VideoSummary]
    let page: Int
    let hasMore: Bool
}

/// 关注流数据服务。
///
/// 链路：`nav` 校验 → 关注分组 / 成员 → 逐个 UP 拉最新投稿（WBI 签名）→ 汇成缓存池 → 按页切给界面。
///
/// 几个关键约束：
/// - **节流**：相邻两次请求至少间隔 400ms，B 站对 api 有频率风控（-352 / -412）。
/// - **缓存按账号隔离，但不按分组裁剪**。之前每次拉完都执行「只留当前分组的 UP」，
///   切一次分组就把别的分组缓存全删了，切回去又得重拉 —— 这就是「老是要加载」的根因。
///   现在只按总量上限淘汰，分组只决定「从池子里挑谁的内容」。
/// - **分页走日期游标**：页面从缓存池按 `(pubdate, bvid)` 往下切，新拉到的视频不会插队导致重复；
///   池子不够了再补最多 6 位 UP。首屏缓存够就直接出，不发任何请求。
actor FollowFeedService {
    static let shared = FollowFeedService()

    // MARK: - 调参

    private let perUpTTL: TimeInterval = 12 * 3600
    private let forcedRefreshGrace: TimeInterval = 5 * 60
    /// 两次「下拉刷新」之间至少隔这么久才真的再打一批 space 请求。
    /// 一次刷新要打 6 个接口，手抖连拉两下就是 12 个 —— 这是最容易把账号拉进风控的动作。
    private let forcedRefreshCooldown: TimeInterval = 45
    private let upsPerRun = 6
    /// 同时最多几位 UP 在飞。首发实现是严格串行：6 位 × (400ms 节流 + 一次往返)，
    /// 冷启动首屏要等 4~6 秒才出内容。改成 2 路并发后首屏大约减半，
    /// 而 `RequestPacer` 会保证「任意两次请求的发起时间仍相隔 ≥400ms」，总速率没变，风控风险不变。
    private let upsConcurrency = 2
    /// 每位 UP 取多少条投稿。
    ///
    /// 这个数和 `upsPerRun` 共同决定「一批补多少」：6 × 12 = 72 条 ≈ 6 页。
    /// 用法上真正的常态是**上滑翻页**（大多直接切池子里已有的），下拉刷新只是偶尔一次 ——
    /// 所以优化点不在「刷新少打几个」，而在「同一批请求换更多内容」：
    /// ps 从 8 提到 12，请求数不变，补池频率降 1/3，长期总请求反而更少。
    /// 代价是每位 UP 的投稿会往历史多翻 4 条（B 站网页端自己用 30，12 完全在正常范围）。
    private let videosPerUp = 12
    private let mixinTTL: TimeInterval = 6 * 3600
    /// 缓存下限（位 UP）。真实上限见 `maxCachedUps`。
    private let minCachedUps = 90
    private let membersTTL: TimeInterval = 10 * 60
    /// 关注分组列表的缓存时间。首页和「分组与排序」共用，没必要每次弹层都重拉。
    private let groupsTTL: TimeInterval = 5 * 60
    private let searchPageSize = 20

    /// 一页多少条。首屏与「加载更多」共用。
    static let pageSize = 12

    // MARK: - 状态

    /// 复用同一个 decoder：`get` 在首屏链路上会被连着调用好几次，没必要每次新建。
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
    private var groupsCache: [FollowGroup]?
    private var groupsCachedAt = Date.distantPast
    /// 这份分组缓存是哪个账号的。切账号后必须作废 —— 分组是账号级的，
    /// 拿上一个账号的 tagid 去关注，轻则归错组，重则直接被服务端拒。
    private var groupsAccountMid: Int64?
    /// 每个分组各自记一次「上次真的刷过」的时间：冷却按分组算，
    /// 切到另一个分组立刻下拉不该被上一个分组的冷却拦住。
    private var lastForcedRefreshAt: [Int64: Date] = [:]
    /// 被风控后的静默期。期间一律不发请求，直接失败。
    ///
    /// B 站 -352 是**会升级**的：被拦之后继续重打，处罚时长和范围都会变大。
    /// 以前的处理只是「停掉这一批」，用户随手再拉一下就又打上去了。
    private var blockedUntil = Date.distantPast
    private let riskCooldown: TimeInterval = 60
    private var mixin: String?
    private var mixinFetchedAt = Date.distantPast
    private var cache = FeedCache(mid: 0, ups: [:])
    private var lastNav: NavResponse?
    private var lastNavAt = Date.distantPast
    private var cacheMid: Int64 = 0
    private var membersCache: [Int64: CachedMembers] = [:]
    private var sessions: [Int64: FeedSession] = [:]
    /// 上一轮 nav 请求是否因网络失败。断网时直接跳过逐 UP 抓取，
    /// 否则一页要等 6 次超时（每次 20s）才出结果。
    private var networkUnavailable = false

    // MARK: - 分组

    /// 当前账号的关注分组（第一条固定是「全部关注」）。
    ///
    /// 5 分钟内复用上一次结果：首页启动拉一次、点开「分组与排序」又拉一次，
    /// 同一份数据打两遍 `/x/relation/tags` 没有意义。分组增删不频繁，短暂延迟可以接受。
    func groups() async throws -> [FollowGroup] {
        let accountMid = CredentialStore.shared.activeMid ?? 0
        if let groupsCache,
           groupsAccountMid == accountMid,
           Date().timeIntervalSince(groupsCachedAt) < groupsTTL {
            return groupsCache
        }

        let nav = try await navRequest()
        guard nav.isLogin else {
            // nav 明确说未登录：本地登录态已经不成立了，广播出去让它同步清掉这个账号。
            SessionExpiry.note(FeedError.needLogin)
            throw FeedError.needLogin
        }

        guard let url = url("/x/relation/tags") else { throw APIError.invalidURL }
        let tags: [RelationTagPayload] = try await get(url, as: [RelationTagPayload].self)

        var result: [FollowGroup] = [.all]
        result += tags.compactMap { tag -> FollowGroup? in
            guard let name = tag.name, !name.isEmpty else { return nil }
            return FollowGroup(id: tag.tagid, name: name, count: tag.count)
        }
        groupsCache = result
        groupsCachedAt = Date()
        groupsAccountMid = accountMid
        return result
    }

    /// 详情页关注 / 取关 / 换组成功之后调用。
    ///
    /// 做两件事：
    /// 1. **本地先修正分组角标**（+1 / -1 / 两个分组各动一次）。服务端的人数要等下一次
    ///    `/x/relation/tags` 才变，本地先改，首页 tab 立刻能看到；改完广播一次，
    ///    首页重新读缓存即可 —— 这条路径不出网。
    /// 2. **作废成员名单**（不动分页会话）：新关注的 UP 下次补池就会进流，不必等 10 分钟 TTL；
    ///    已经翻出来的列表和游标保持原样，不会因为一次关注就把人拽回第一页。
    ///
    /// `old` 为 nil 表示进这页时没取到关注态，那就只做第 2 步，不猜数字。
    func applyRelationChange(from old: RelationState?, to new: RelationState) {
        if let old {
            let oldTag = old.isFollowing ? old.primaryTagId : nil
            let newTag = new.isFollowing ? new.primaryTagId : nil
            if old.isFollowing != new.isFollowing || oldTag != newTag {
                if let oldTag { bumpGroupCount(oldTag, by: -1) }
                if let newTag { bumpGroupCount(newTag, by: 1) }
                // 这个 actor 不在主线程上，通知放到主队列再发：订阅方（首页）直接拿到就能刷新，
                // 不用每个订阅点都自己再 hop 一次。
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .feedGroupCountChanged, object: nil)
                }
            }
        }
        membersCache.removeAll()
    }

    /// 改一个分组的人数。没有缓存 / 不是真实分组（「全部关注」是聚合视图）就跳过。
    ///
    /// 只改本地数字，不改服务端：下一次 tags 请求回来会以服务端为准。
    private func bumpGroupCount(_ tagId: Int64, by delta: Int) {
        guard var cached = groupsCache,
              let index = cached.firstIndex(where: { $0.id == tagId && !$0.isAll }) else {
            return
        }
        let current = cached[index].count ?? 0
        cached[index] = FollowGroup(
            id: cached[index].id,
            name: cached[index].name,
            count: max(0, current + delta)
        )
        groupsCache = cached
    }

    // MARK: - 分页

    /// 某个分组的第一页。缓存池够一页就完全不出网（冷启动秒开）。
    func firstPage(tagId: Int64) async throws -> FeedPage {
        try await prepare()
        let members = try await loadMembers(tagId: tagId)

        var session = FeedSession()
        session.pool = buildPool(members: members)
        session.updatedAt = latestCacheTime(members: members)

        // 池子不足一页：补一批 UP 再切。
        if session.pool.count < Self.pageSize {
            let result = await fetchBatch(members: members)
            session.exhausted = result.exhausted
            if result.fetched > 0 {
                session.pool = buildPool(members: members)
                session.updatedAt = Date()
            }
        }

        let page = slice(from: &session, limit: Self.pageSize)
        sessions[tagId] = session

        // 池子空说明这一轮既没缓存也没拉到东西（断网 / 风控）。
        // 交给上层提示「暂时没有拿到内容」，比显示「这个分组没内容」准确。
        guard !session.pool.isEmpty else { throw FeedError.noUsableData }

        return makePage(page: page, session: session)
    }

    /// 下一页。池子剩余不足一页时先补 UP，再切。
    func nextPage(tagId: Int64) async throws -> FeedPage {
        try await prepare()
        let members = try await loadMembers(tagId: tagId)

        var session: FeedSession
        if let existing = sessions[tagId] {
            session = existing
        } else {
            // 没走过首屏（比如从后台恢复）：拿缓存池当底。
            session = FeedSession()
            session.pool = buildPool(members: members)
            session.updatedAt = latestCacheTime(members: members)
        }

        var page = slice(from: &session, limit: Self.pageSize)

        // 提前两页开始补：补一批要 6 个请求、按 400ms 排队算差不多 2.4 秒，
        // 等只剩最后一页才动手，滑得快的人会撞上空白。多留一页缓冲只是把同一批请求提前发，
        // 数量不变，踩到底的概率小很多。
        let remaining = remainingCount(in: session)
        if page.count < Self.pageSize || remaining < Self.pageSize * 2 {
            let result = await fetchBatch(members: members)
            if result.fetched > 0 {
                session.pool = buildPool(members: members)
                session.updatedAt = Date()
                if page.count < Self.pageSize {
                    let more = slice(from: &session, limit: Self.pageSize - page.count)
                    page.append(contentsOf: more)
                }
            }
            if result.exhausted {
                session.exhausted = true
            }
        }

        sessions[tagId] = session
        return makePage(page: page, session: session)
    }

    /// 下拉刷新：补一批 UP，只把「比已加载部分更新、且还没发过」的条目交给界面。
    ///
    /// 关键是**不重置会话**：`served` 与 `cursor` 都保留。所以界面可以把这批新内容插在最前面，
    /// 而「继续下滑」依然从原来的游标往下翻 —— 既不会重复，也不会把已加载的分页丢掉
    /// （旧实现每次都从池子顶部重新切 12 条，刷一下就退回第一页）。
    func refresh(tagId: Int64) async throws -> FeedPage {
        try await prepare()
        let members = try await loadMembers(tagId: tagId)

        var session = sessions[tagId] ?? FeedSession()
        if session.pool.isEmpty {
            session.pool = buildPool(members: members)
            session.updatedAt = latestCacheTime(members: members)
        }

        // 45 秒内重复下拉只重算、不再打请求：一次刷新就是 6 个 space 接口，
        // 手指连拉两下能翻倍。冷却期内返回空页，界面保持原列表不变（不会退回第一页）。
        let lastRefresh = lastForcedRefreshAt[tagId] ?? .distantPast
        let cooled = Date().timeIntervalSince(lastRefresh) < forcedRefreshCooldown
        var fetched = 0
        if !cooled {
            let result = await fetchBatch(members: members, force: true)
            // 只有真的把请求发出去了才记起点：断网那一下不该连累 45 秒后的重试。
            if result.attempted {
                lastForcedRefreshAt[tagId] = Date()
            }
            fetched = result.fetched
        }
        if fetched > 0 {
            session.pool = buildPool(members: members)
            session.updatedAt = Date()
        }

        let page: [FeedVideo]
        if session.cursor == nil {
            // 还没有分页上下文（首屏没走成，直接下拉）：按首屏处理，别把池子提前标成「已发」。
            page = slice(from: &session, limit: Self.pageSize)
        } else {
            // 游标之上（更新）且没发过的，就是这一轮的新内容。
            let fresh = session.pool.filter { video in
                guard !session.served.contains(video.bvid) else { return false }
                guard let cursor = session.cursor else { return true }
                return (video.pubdate, video.bvid) > (cursor.pubdate, cursor.bvid)
            }
            // 全部标成已发：这些条目都在游标之上，「继续下滑」按游标往下走是取不到它们的，
            // 不标记就会在每次刷新时重复出现。极端积压时只把最新一页交给界面，其余等下次冷启动。
            for video in fresh {
                session.served.insert(video.bvid)
            }
            page = Array(fresh.prefix(Self.pageSize))
        }

        sessions[tagId] = session
        return makePage(page: page, session: session)
    }

    /// 清空关注流列表缓存（「我的 → 缓存管理」里的手动清理）。
    @discardableResult
    func clearCache() -> Int {
        let count = cache.ups.count
        cache = FeedCache(mid: cacheMid, ups: [:])
        sessions.removeAll()
        membersCache.removeAll()
        if let file = cacheFileURL {
            // 放到同一条队列上删：否则一个还在排队的写入会在删除之后把文件又写回来。
            Self.cacheIOQueue.async {
                try? FileManager.default.removeItem(at: file)
            }
        }
        return count
    }

    /// 当前缓存了多少位 UP（缓存管理页展示用）。
    /// 还没走过任何请求时顺手把磁盘缓存读进来，避免显示成 0。
    func cachedUpCount() async -> Int {
        if cache.ups.isEmpty, let mid = CredentialStore.shared.activeMid {
            await prepareCache(for: mid)
        }
        return cache.ups.count
    }

    // MARK: - 内部结构

    private struct FeedUp: Codable {
        let mid: Int64
        let name: String
        let face: String?
    }

    private struct CachedMembers: Codable {
        let members: [FeedUp]
        let at: Date
    }

    /// 一页游标：上一页最后一条的 `(pubdate, bvid)`。
    private struct FeedCursor {
        let pubdate: Int
        let bvid: String
    }

    private struct FeedSession {
        var pool: [FeedVideo] = []
        var served: Set<String> = []
        var cursor: FeedCursor?
        var updatedAt: Date?
        /// 没有更多可补的 UP 了。
        var exhausted: Bool = false
    }

    /// 单个 UP 的抓取结果，带错误一起穿过 `TaskGroup`（子任务里不好直接抛给外层）。
    private struct UpFetchResult: @unchecked Sendable {
        let up: FeedUp
        let videos: [FeedVideo]?
        let error: Error?
    }

    // MARK: - 池子与切片

    private func buildPool(members: [FeedUp]) -> [FeedVideo] {
        var seen = Set<String>()
        var pool: [FeedVideo] = []
        for up in members {
            guard let cached = cache.ups[String(up.mid)] else { continue }
            for video in cached.videos {
                guard seen.insert(video.bvid).inserted else { continue }
                pool.append(video)
            }
        }
        pool.sort { left, right in
            if left.pubdate == right.pubdate {
                return left.bvid > right.bvid
            }
            return left.pubdate > right.pubdate
        }
        return pool
    }

    /// 从游标往下切一页，同时推进游标、记下已发过的 bvid。
    private func slice(from session: inout FeedSession, limit: Int) -> [FeedVideo] {
        guard limit > 0 else { return [] }
        var result: [FeedVideo] = []
        for video in session.pool {
            if let cursor = session.cursor,
               !((video.pubdate, video.bvid) < (cursor.pubdate, cursor.bvid)) {
                continue
            }
            guard !session.served.contains(video.bvid) else { continue }
            session.served.insert(video.bvid)
            session.cursor = FeedCursor(pubdate: video.pubdate, bvid: video.bvid)
            result.append(video)
            if result.count >= limit { break }
        }
        return result
    }

    private func remainingCount(in session: FeedSession) -> Int {
        session.pool.reduce(0) { partial, video in
            guard !session.served.contains(video.bvid) else { return partial }
            if let cursor = session.cursor,
               !((video.pubdate, video.bvid) < (cursor.pubdate, cursor.bvid)) {
                return partial
            }
            return partial + 1
        }
    }

    private func makePage(page: [FeedVideo], session: FeedSession) -> FeedPage {
        let remaining = remainingCount(in: session)
        let hasMore = !session.pool.isEmpty && (remaining > 0 || !session.exhausted)
        return FeedPage(
            videos: page,
            hasMore: hasMore,
            upCount: cache.ups.count,
            updatedAt: session.updatedAt
        )
    }

    /// 这个分组里最近一次「真的把数据拉回来」的时间。
    ///
    /// 首屏常常直接吃缓存、一个请求都不发，这时候显示「更新于 刚刚」是在骗人：
    /// 内容可能已经是 12 小时前的。取缓存时间才让「新不新」可判断。
    private func latestCacheTime(members: [FeedUp]) -> Date? {
        members.compactMap { cache.ups[String($0.mid)]?.at }.max()
    }

    // MARK: - 补 UP

    /// 补一批 UP 的投稿。返回本次成功拉到几位、后面还有没有待补的、以及是否真的发了请求。
    private func fetchBatch(
        members: [FeedUp],
        force: Bool = false
    ) async -> (fetched: Int, exhausted: Bool, attempted: Bool) {
        // 已知断网：不再逐位试，直接把这一轮当成「补不动」。
        guard !networkUnavailable else { return (0, true, false) }

        let now = Date()
        var stale: [FeedUp] = []
        for up in members {
            guard let cached = cache.ups[String(up.mid)] else {
                stale.append(up)
                continue
            }
            let age = now.timeIntervalSince(cached.at)
            if age > perUpTTL {
                stale.append(up)
            } else if force, age > forcedRefreshGrace {
                stale.append(up)
            }
        }

        guard !stale.isEmpty else { return (0, true, false) }

        // 越久没更新的越先补，避免每次刷新都只碰名单头部那几位。
        stale.sort { left, right in
            let a = cache.ups[String(left.mid)]?.at ?? .distantPast
            let b = cache.ups[String(right.mid)]?.at ?? .distantPast
            return a < b
        }

        // 从「最久没刷的前 3 倍名额」里随机挑：完全不随机的话，一批固定 6 位会反复被刷，
        // 名单中后段很难轮到；全池随机又会把陈旧度抹平。窗口内洗牌是两者的折中。
        let window = Array(stale.prefix(min(stale.count, upsPerRun * 3)))
        let targets = Array(window.shuffled().prefix(upsPerRun))

        var fetched = 0
        var cursor = 0
        var stopped = false

        // 分批发：每批 `upsConcurrency` 位同时飞，批内做完再开下一批。
        // 不一次性把 6 个都放出去，是为了被风控时能立刻停手。
        while cursor < targets.count, !stopped {
            let end = min(cursor + upsConcurrency, targets.count)
            let chunk = Array(targets[cursor..<end])

            let results = await withTaskGroup(of: UpFetchResult.self, returning: [UpFetchResult].self) { group in
                for up in chunk {
                    group.addTask { await self.fetchOutcome(for: up) }
                }
                var collected: [UpFetchResult] = []
                for await result in group {
                    collected.append(result)
                }
                return collected
            }

            for result in results {
                if let list = result.videos {
                    let previous = cache.ups[String(result.up.mid)]
                    cache.ups[String(result.up.mid)] = CachedUp(
                        name: result.up.name.isEmpty ? (previous?.name ?? "UP \(result.up.mid)") : result.up.name,
                        face: result.up.face ?? previous?.face,
                        at: Date(),
                        videos: list
                    )
                    fetched += 1
                    continue
                }

                guard let error = result.error else { continue }
                SafeLog.error(error)
                // 被风控就停手：继续打只会让账号更危险；历史缓存不清。
                if isRiskControl(error) {
                    stopped = true
                } else if isNetworkError(error) {
                    // 断网 / 超时：这一轮别再把剩下的 UP 也等到超时。
                    networkUnavailable = true
                    stopped = true
                }
            }

            cursor = end
        }

        trimCache()
        saveCache()

        // 本轮把候选全试过了才算「补不动」。中途被风控 / 断网打断时不能这么算 ——
        // 那样会误判成「没有更多了」，用户只能下拉刷新才能继续翻。失败的几位下次仍在 stale 里。
        let exhausted = !stopped && stale.count <= targets.count
        return (fetched, exhausted, true)
    }

    /// 拉单个 UP 的投稿，把结果和错误都带回来，方便放进 `TaskGroup`。
    private func fetchOutcome(for up: FeedUp) async -> UpFetchResult {
        do {
            let list = try await videos(of: up)
            return UpFetchResult(up: up, videos: list, error: nil)
        } catch {
            return UpFetchResult(up: up, videos: nil, error: error)
        }
    }

    /// 只按总量淘汰，不再按分组裁剪 —— 切分组不该把别的分组的缓存删掉。
    /// 上限不是写死的 90，而是「至少 90，且不小于已知的分组成员总数」。
    /// 之前固定 90，可「全部关注」最多能拉 150 人：关注超过 90 位时，每次刷新补 6 位、
    /// 同时把 6 位挤出去，池子永远在原地打转，剩下几十位的投稿怎么翻都刷不到。
    private func trimCache() {
        let limit = maxCachedUps
        guard cache.ups.count > limit else { return }
        let kept = cache.ups
            .sorted { $0.value.at > $1.value.at }
            .prefix(limit)
        cache.ups = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    private var maxCachedUps: Int {
        // 各分组成员快照加起来是「上界」，把同一个 UP 在多个分组里重复计入也没关系 ——
        // 这里要的是「别把谁挤掉」，宁可多留一点。
        let known = (cache.members ?? [:]).values.reduce(0) { $0 + $1.members.count }
        return max(minCachedUps, known)
    }

    // MARK: - 成员

    /// 每次出页前的前置动作：校验登录态、重置换账号状态、把磁盘缓存读进来。
    ///
    /// 关键点：**断网时不要让整个流程失败**。缓存已经有了，就应该能离线往下翻；
    /// 只有「一张缓存都没有」时才把网络错误抛给界面。
    private func prepare() async throws {
        guard let mid = CredentialStore.shared.activeMid else { throw FeedError.needLogin }

        if cacheMid != mid {
            // 换账号：上一个账号的 nav、签名素材、成员、分组与分页状态都不能复用。
            lastNav = nil
            mixin = nil
            mixinFetchedAt = .distantPast
            membersCache = [:]
            sessions = [:]
            groupsCache = nil
            groupsCachedAt = .distantPast
            lastForcedRefreshAt = [:]
        }
        await prepareCache(for: mid)

        do {
            let nav = try await navRequest()
            guard nav.isLogin else {
                SessionExpiry.note(FeedError.needLogin)
                throw FeedError.needLogin
            }
            networkUnavailable = false
        } catch let error as FeedError {
            // 登录失效必须让用户知道，不能拿缓存糊过去。
            if case .needLogin = error { throw error }
            // 其它 FeedError（例如刚被风控、还在静默期）：有缓存就继续用缓存，
            // 别再往风控上撞 —— 这种时候报错反而会诱导用户反复下拉。
            guard !cache.ups.isEmpty else { throw error }
            networkUnavailable = true
            SafeLog.error(error)
        } catch {
            guard !cache.ups.isEmpty else { throw error }
            // 有缓存：记一笔日志，继续离线翻。
            networkUnavailable = true
            SafeLog.error(error)
        }
    }

    private func loadMembers(tagId: Int64) async throws -> [FeedUp] {
        if let cached = membersCache[tagId], Date().timeIntervalSince(cached.at) < membersTTL {
            return cached.members
        }

        do {
            let members: [FeedUp]
            if tagId == FollowGroup.allId {
                members = try await loadFollowings()
            } else {
                guard let url = url("/x/relation/tag", query: ["tagid": String(tagId)]) else {
                    throw APIError.invalidURL
                }
                let list: [RelationTagMember] = try await get(url, as: [RelationTagMember].self)
                members = list.map { FeedUp(mid: $0.mid, name: $0.uname ?? "", face: $0.face) }
            }
            guard !members.isEmpty else { throw FeedError.emptyGroup }
            let snapshot = CachedMembers(members: members, at: Date())
            membersCache[tagId] = snapshot
            var memberMap = cache.members ?? [:]
            memberMap[String(tagId)] = snapshot
            cache.members = memberMap
            saveCache()
            return members
        } catch {
            // 成员列表拉不到时（断网 / 风控）退回上一次的结果，让用户还能翻缓存。
            if let cached = membersCache[tagId] {
                return cached.members
            }
            if let persisted = cache.members?[String(tagId)] {
                membersCache[tagId] = persisted
                return persisted.members
            }
            throw error
        }
    }

    /// 「全部关注」用关注列表（最多 3 页 / 150 人），再按缓存轮换取投稿。
    private func loadFollowings() async throws -> [FeedUp] {
        guard let selfMid = CredentialStore.shared.activeMid else { throw FeedError.needLogin }

        var result: [FeedUp] = []
        for page in 1...3 {
            let query = [
                "vmid": String(selfMid),
                "pn": String(page),
                "ps": "50",
                "order": "attention",
                "order_type": "attention"
            ]
            guard let url = url("/x/relation/followings", query: query) else { throw APIError.invalidURL }
            let payload: FollowingPayload = try await get(url, as: FollowingPayload.self)
            result += payload.list.map { FeedUp(mid: $0.mid, name: $0.uname ?? "", face: $0.face) }
            if payload.list.count < 50 { break }
        }
        return result
    }

    // MARK: - 单个 UP 的投稿

    private func videos(of up: FeedUp) async throws -> [FeedVideo] {
        let key = try await ensureMixin()

        // dm_* 是网页端每次请求 space 接口都会带的风控指纹。
        // 以前只在「被拦之后」才补，等于每次被拦都白打一个请求，还容易被判成可疑客户端；
        // 现在从头就带，把那次注定失败的往返省掉。
        var params: [String: String] = [
            "mid": String(up.mid),
            "ps": String(videosPerUp),
            "pn": "1",
            "order": "pubdate",
            "index": "0",
            "platform": "web"
        ]
        params.merge(Self.dmParams) { _, new in new }

        var list = try await spaceSearch(params: params, mixin: key)
        if list == nil {
            // 真被拦了：等一拍再来一次。立刻重打只会连中，风控等级反而更上一层。
            try? await Task.sleep(nanoseconds: 900_000_000)
            list = try await spaceSearch(params: params, mixin: key)
        }

        guard let list else { throw FeedError.blocked }
        return list.compactMap { item -> FeedVideo? in
            guard let bvid = item.bvid, bvid.hasPrefix("BV") else { return nil }
            let author = (item.author?.isEmpty == false) ? item.author : nil
            return FeedVideo(
                bvid: bvid,
                title: (item.title ?? "无标题").strippingHTMLTags,
                cover: item.pic,
                durationText: FeedVideo.formatDuration(item.length),
                play: item.play ?? 0,
                pubdate: item.created ?? 0,
                upMid: item.mid ?? up.mid,
                upName: author ?? (up.name.isEmpty ? "UP \(up.mid)" : up.name),
                upFace: up.face
            )
        }
    }

    /// 带签名请求 space 投稿列表；失败返回 nil，交给外层决定是否补 dm 参数重试。
    private func spaceSearch(params: [String: String], mixin: String) async throws -> [SpaceSearchPayload.SpaceVideo]? {
        let query = WBI.signedQuery(params, mixin: mixin)
        guard let url = URL(string: "https://api.bilibili.com/x/space/wbi/arc/search?" + query) else {
            throw APIError.invalidURL
        }

        do {
            let payload: SpaceSearchPayload = try await get(url, as: SpaceSearchPayload.self)
            return payload.list?.vlist ?? []
        } catch {
            if isRiskControl(error) { return nil }
            throw error
        }
    }

    // MARK: - 全站搜索

    /// 搜索视频，返回已剥掉 `<em>` 高亮标签的卡片数据。
    ///
    /// 为什么放在这里而不是 `APIClient`：
    /// `/x/web-interface/search/type` 从 2023 年起**必须带 WBI 签名**（`wts` + `w_rid`），
    /// 未签名的请求会被风控直接返回 **HTTP 412**。所以搜索必须复用与 space 投稿同一套 mixinKey。
    func searchVideos(keyword: String, page: Int = 1) async throws -> SearchResultPage {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SearchResultPage(videos: [], page: page, hasMore: false) }

        let key = try await ensureMixin()
        let base: [String: String] = [
            "search_type": "video",
            "keyword": trimmed,
            "page": String(page),
            "page_size": String(searchPageSize)
        ]

        var payload = try await searchPage(params: base, mixin: key)
        if payload == nil {
            // 被风控拦了一次：等一拍再补一次（连打只会让风控更严）。
            try? await Task.sleep(nanoseconds: 900_000_000)
            payload = try await searchPage(params: base, mixin: key)
        }

        guard let payload else { throw FeedError.blocked }
        let items = payload.result ?? []
        let videos = items.compactMap { $0.summary }

        // 优先用接口给的总页数；拿不到时退化成「这一页装满了就还有下一页」。
        let totalPages = payload.numPages ?? 0
        let hasMore = totalPages > 0 ? page < totalPages : items.count >= searchPageSize
        return SearchResultPage(videos: videos, page: page, hasMore: hasMore)
    }

    /// 带签名请求搜索；失败返回 nil，交给外层决定是否补 dm 参数重试。
    private func searchPage(params: [String: String], mixin: String) async throws -> SearchPayload? {
        let query = WBI.signedQuery(params, mixin: mixin)
        guard let target = URL(string: BilibiliEndpoint.apiHost + "/x/web-interface/search/type?" + query) else {
            throw APIError.invalidURL
        }

        do {
            return try await get(target, as: SearchPayload.self)
        } catch {
            if isRiskControl(error) { return nil }
            throw error
        }
    }

    /// B 站 2024 年起给 space 接口加的风控指纹参数，网页端每次请求都会带。
    ///
    /// 这几个值是社区通用的静态值（WebGL 版本串），不需要真实设备信息：
    /// 带上它们只是让请求「看起来像网页端」，缺了才会显得可疑。
    private static let dmParams: [String: String] = [
        "dm_img_list": "[]",
        "dm_img_str": "V2ViR0wgMS4wIChPcGVuR0wgRVMgMi4wIENocm9taXVtKQ",
        "dm_cover_img_str": "QU5HTEUgKE5WSURJQSwgTlZJRElBIEdlRm9yY2UgR1RYIDEwNjAgNkdCIERpcmVjdDNEMTEgdnNfNV8wIHBzXzVfMCwgRDNEMTEpR29vZ2xlIEluYy4gKE5WSURJQS",
        "dm_img_inter": "{\"ds\":[],\"wh\":[0,0,0],\"of\":[0,0,0]}"
    ]

    // MARK: - 网络

    private func navRequest(force: Bool = false) async throws -> NavResponse {
        if !force, let cached = lastNav, Date().timeIntervalSince(lastNavAt) < 300 {
            return cached
        }
        guard let url = url("/x/web-interface/nav") else { throw APIError.invalidURL }
        let nav: NavResponse = try await get(url, as: NavResponse.self)
        lastNav = nav
        lastNavAt = Date()

        let key = nav.wbiMixin
        if !key.isEmpty {
            mixin = key
            mixinFetchedAt = Date()
        }
        return nav
    }

    private func ensureMixin() async throws -> String {
        if let cachedMixin = mixin, Date().timeIntervalSince(mixinFetchedAt) < mixinTTL {
            return cachedMixin
        }
        let nav = try await navRequest(force: true)
        return nav.wbiMixin
    }

    private func get<T: Decodable>(_ url: URL, as type: T.Type) async throws -> T {
        let data = try await send(url)

        guard let envelope = try? decoder.decode(BiliEnvelope<T>.self, from: data) else {
            throw APIError.decodingFailed
        }
        guard envelope.code == 0 else {
            let error = APIError.api(code: envelope.code, message: envelope.message ?? "")
            // 风控错误码：进入静默期，别让后面排队的人继续撞。
            if isRiskControl(error) { enterRiskCooldown() }
            SessionExpiry.note(error)
            throw error
        }
        guard let payload = envelope.data else {
            throw APIError.emptyPayload
        }
        return payload
    }

    private func send(_ url: URL) async throws -> Data {
        // 静默期内直接失败，一个包都不发。
        guard Date() >= blockedUntil else { throw FeedError.blocked }

        // 全局限速：和 APIClient 共用同一个闸门（nav / 详情 / 相关推荐也走这里排队）。
        await RequestPacer.shared.wait()

        let result: (Data, URLResponse)
        do {
            result = try await BiliSession.api.data(for: BiliSession.request(url))
        } catch {
            throw APIError.mapped(error)
        }

        guard let http = result.1 as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 412 {
            enterRiskCooldown()
            throw FeedError.blocked
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.httpStatus(http.statusCode)
        }
        return result.0
    }

    /// 进入静默期。只延不缩：已经在冷静期里就取更晚的那个。
    private func enterRiskCooldown() {
        let until = Date().addingTimeInterval(riskCooldown)
        if until > blockedUntil {
            blockedUntil = until
        }
    }

    /// 请求节流已经收口到 `RequestPacer`（见 `BiliSession.swift`）。
    ///
    /// 之前这里是 actor 内部的一份节流状态，只对本服务内的请求生效；
    /// `APIClient` 打 nav / 详情 / 相关推荐时完全绕过它，两条路径叠在一起就会出现密集请求。
    /// 现在统一排队，连带「先占位再睡」那个防重入的处理也一起搬了过去。
    private func url(_ path: String, query: [String: String] = [:]) -> URL? {
        var components = URLComponents(string: BilibiliEndpoint.apiHost + path)
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return components?.url
    }

    private func isRiskControl(_ error: Error) -> Bool {
        if let feedError = error as? FeedError, case .blocked = feedError {
            return true
        }
        if let apiError = error as? APIError, case .api(let code, _) = apiError {
            return code == -352 || code == -412 || code == -403
        }
        return false
    }

    private func isNetworkError(_ error: Error) -> Bool {
        guard let apiError = error as? APIError else { return false }
        switch apiError {
        case .offline, .timeout:
            return true
        default:
            return false
        }
    }

    // MARK: - 缓存

    private struct BiliEnvelope<T: Decodable>: Decodable {
        let code: Int
        let message: String?
        let data: T?
    }

    private struct CachedUp: Codable {
        var name: String
        var face: String?
        var at: Date
        var videos: [FeedVideo]
    }

    private struct FeedCache: Codable {
        /// 落盘格式版本。旧文件没有这个字段，读的时候按 1 处理。
        var version: Int?
        var mid: Int64
        var ups: [String: CachedUp]
        /// 分组成员快照（key 是 tagId 字符串）。
        /// 落盘是为了断网时仍然知道「这个分组该翻谁」——没有它，离线只能看到空列表。
        var members: [String: CachedMembers]? = nil
    }

    /// 缓存文件的读写都走这条串行队列，别占着 actor 执行器。
    ///
    /// 之前 `saveCache()` 是「编码整包 JSON + 原子写」同步跑在 actor 上，
    /// 每补一批 UP 就阻塞一次，期间其他页面的 `firstPage / nextPage` 只能排队。
    private static let cacheIOQueue = DispatchQueue(label: "app.favouritebilibili.feed-cache", qos: .utility)

    /// 当前落盘格式版本。结构变更时 +1，旧版本按空缓存重建（并留一条日志）。
    ///
    /// 本次只是**新增**了可选字段 `version`，旧文件仍然能读（缺字段按 1 处理），
    /// 所以维持 1 —— 不为了加个版本号就把用户已有的缓存清掉。
    private static let cacheVersion = 1

    private var cacheFileURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let folder = base.appendingPathComponent("FavouriteBilibili", isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder.appendingPathComponent("feed-cache.json")
    }

    /// 切账号时重建缓存，避免串到上一个账号的分组内容。
    private func prepareCache(for mid: Int64) async {
        guard cacheMid != mid else { return }
        cacheMid = mid
        cache = FeedCache(mid: mid, ups: [:])

        guard let file = cacheFileURL else { return }
        guard let data = await Self.readData(at: file) else { return }

        guard let decoded = try? JSONDecoder().decode(FeedCache.self, from: data) else {
            SafeLog.info("关注流缓存解码失败，按空缓存继续")
            return
        }
        guard decoded.mid == mid else { return }
        // 旧版本（含没有 version 字段的 v1）一律按空缓存重建，避免读到结构对不上的数据。
        guard (decoded.version ?? 1) >= Self.cacheVersion else {
            SafeLog.info("关注流缓存版本过旧，按空缓存重建")
            return
        }
        cache = decoded
    }

    /// 读盘放到后台队列：`prepare()` 在首屏链路上，不能为了读一个 JSON 卡住 actor。
    nonisolated private static func readData(at url: URL) async -> Data? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            cacheIOQueue.async {
                continuation.resume(returning: try? Data(contentsOf: url))
            }
        }
    }

    private func saveCache() {
        guard let file = cacheFileURL else { return }
        var snapshot = cache
        snapshot.version = Self.cacheVersion
        Self.cacheIOQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else {
                SafeLog.info("关注流缓存编码失败，本次不落盘")
                return
            }
            do {
                try data.write(to: file, options: .atomic)
            } catch {
                SafeLog.info("关注流缓存写入失败：\(type(of: error))")
            }
        }
    }
}
