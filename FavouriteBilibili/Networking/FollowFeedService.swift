import Foundation

/// 一页关注流内容。首屏和「加载更多」返回同一个形状，界面不用分两套逻辑。
struct FeedPage {
    let videos: [FeedVideo]
    /// 还有没有下一页（池子里还有没发过的，或者还有 UP 没拉过）。
    let hasMore: Bool
    /// 缓存池里一共有多少位 UP。
    let upCount: Int
    let updatedAt: Date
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
    private let upsPerRun = 6
    private let videosPerUp = 8
    private let minRequestInterval: TimeInterval = 0.4
    private let mixinTTL: TimeInterval = 6 * 3600
    private let maxCachedUps = 90
    private let membersTTL: TimeInterval = 10 * 60
    private let searchPageSize = 20

    /// 一页多少条。首屏与「加载更多」共用。
    static let pageSize = 12

    // MARK: - 状态

    private var lastRequestAt = Date.distantPast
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
    func groups() async throws -> [FollowGroup] {
        let nav = try await navRequest()
        guard nav.isLogin else { throw FeedError.needLogin }

        guard let url = url("/x/relation/tags") else { throw APIError.invalidURL }
        let tags: [RelationTagPayload] = try await get(url, as: [RelationTagPayload].self)

        var result: [FollowGroup] = [.all]
        result += tags.compactMap { tag -> FollowGroup? in
            guard let name = tag.name, !name.isEmpty else { return nil }
            return FollowGroup(id: tag.tagid, name: name, count: tag.count)
        }
        return result
    }

    // MARK: - 分页

    /// 某个分组的第一页。缓存池够一页就完全不出网（冷启动秒开）。
    func firstPage(tagId: Int64) async throws -> FeedPage {
        try await prepare()
        let members = try await loadMembers(tagId: tagId)

        var session = FeedSession()
        session.pool = buildPool(members: members)
        session.updatedAt = Date()

        // 池子不足一页：补一批 UP 再切。
        if session.pool.count < Self.pageSize {
            let result = await fetchBatch(members: members, startIndex: session.lastUpIndex)
            session.exhausted = result.exhausted
            session.lastUpIndex = result.nextIndex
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
        }

        var page = slice(from: &session, limit: Self.pageSize)

        let remaining = remainingCount(in: session)
        if page.count < Self.pageSize || remaining < Self.pageSize {
            let result = await fetchBatch(members: members, startIndex: session.lastUpIndex)
            session.lastUpIndex = result.nextIndex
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

    /// 下拉刷新：强制补一批 UP，游标回到最新。
    func refresh(tagId: Int64) async throws -> FeedPage {
        try await prepare()
        let members = try await loadMembers(tagId: tagId)

        var session = FeedSession()
        session.pool = buildPool(members: members)

        let result = await fetchBatch(members: members, startIndex: 0, force: true)
        session.exhausted = result.exhausted
        session.lastUpIndex = result.nextIndex
        if result.fetched > 0 {
            session.pool = buildPool(members: members)
            session.updatedAt = Date()
        }

        let page = slice(from: &session, limit: Self.pageSize)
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
            try? FileManager.default.removeItem(at: file)
        }
        return count
    }

    /// 当前缓存了多少位 UP（缓存管理页展示用）。
    /// 还没走过任何请求时顺手把磁盘缓存读进来，避免显示成 0。
    func cachedUpCount() -> Int {
        if cache.ups.isEmpty, let mid = CredentialStore.shared.activeMid {
            prepareCache(for: mid)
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
        var updatedAt: Date = .distantPast
        /// 没有更多可补的 UP 了。
        var exhausted: Bool = false
        /// 轮换补 UP 的起点，避免每次都从名单头部那几位开始。
        var lastUpIndex: Int = 0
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

    // MARK: - 补 UP

    /// 补一批 UP 的投稿。
    /// 返回值里带 `nextIndex`，由调用方写回 session —— 避免 async 函数用 `inout` 参数。
    private func fetchBatch(
        members: [FeedUp],
        startIndex: Int = 0,
        force: Bool = false
    ) async -> (fetched: Int, exhausted: Bool, nextIndex: Int) {
        // 已知断网：不再逐位试，直接把这一轮当成「补不动」。
        guard !networkUnavailable else { return (0, true, startIndex) }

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

        guard !stale.isEmpty else { return (0, true, startIndex) }

        // 越久没更新的越先补，避免每次刷新都只碰名单头部那几位。
        stale.sort { left, right in
            let a = cache.ups[String(left.mid)]?.at ?? .distantPast
            let b = cache.ups[String(right.mid)]?.at ?? .distantPast
            return a < b
        }

        let ordered = rotate(stale, by: startIndex)
        var fetched = 0
        for up in ordered.prefix(upsPerRun) {
            do {
                let list = try await videos(of: up)
                let previous = cache.ups[String(up.mid)]
                cache.ups[String(up.mid)] = CachedUp(
                    name: up.name.isEmpty ? (previous?.name ?? "UP \(up.mid)") : up.name,
                    face: up.face ?? previous?.face,
                    at: Date(),
                    videos: list
                )
                fetched += 1
            } catch {
                SafeLog.error(error)
                // 被风控就停手：继续打只会让账号更危险；历史缓存不清。
                if isRiskControl(error) { break }
                // 断网 / 超时：这一轮别再把剩下 5 位也等到超时。
                if isNetworkError(error) {
                    networkUnavailable = true
                    break
                }
            }
        }

        trimCache()
        saveCache()

        // 本次之后还剩多少待补的人（失败的那几位仍算待补）。
        let stillStale = max(stale.count - upsPerRun, 0)
        return (fetched, stillStale == 0, startIndex + fetched)
    }

    private func rotate(_ list: [FeedUp], by offset: Int) -> [FeedUp] {
        guard !list.isEmpty, offset > 0 else { return list }
        let index = offset % list.count
        return Array(list[index...]) + Array(list[..<index])
    }

    /// 只按总量淘汰，不再按分组裁剪 —— 切分组不该把别的分组的缓存删掉。
    private func trimCache() {
        guard cache.ups.count > maxCachedUps else { return }
        let kept = cache.ups
            .sorted { $0.value.at > $1.value.at }
            .prefix(maxCachedUps)
        cache.ups = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    // MARK: - 成员

    /// 每次出页前的前置动作：校验登录态、重置换账号状态、把磁盘缓存读进来。
    ///
    /// 关键点：**断网时不要让整个流程失败**。缓存已经有了，就应该能离线往下翻；
    /// 只有「一张缓存都没有」时才把网络错误抛给界面。
    private func prepare() async throws {
        guard let mid = CredentialStore.shared.activeMid else { throw FeedError.needLogin }

        if cacheMid != mid {
            // 换账号：上一个账号的 nav、签名素材、成员与分页状态都不能复用。
            lastNav = nil
            mixin = nil
            mixinFetchedAt = .distantPast
            membersCache = [:]
            sessions = [:]
        }
        prepareCache(for: mid)

        do {
            let nav = try await navRequest()
            guard nav.isLogin else { throw FeedError.needLogin }
            networkUnavailable = false
        } catch let error as FeedError {
            // 登录失效必须让用户知道，不能拿缓存糊过去。
            throw error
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

        let base: [String: String] = [
            "mid": String(up.mid),
            "ps": String(videosPerUp),
            "pn": "1",
            "order": "pubdate",
            "index": "0",
            "platform": "web"
        ]

        let firstAttempt = try await spaceSearch(params: base, mixin: key)
        let collected: [SpaceSearchPayload.SpaceVideo]?
        if let attempt = firstAttempt {
            collected = attempt
        } else {
            // 被风控拦了一次：补上 dm 指纹参数再试一次。
            collected = try await spaceSearch(params: base.merging(Self.dmParams) { _, new in new }, mixin: key)
        }

        guard let list = collected else { throw FeedError.blocked }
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
    func searchVideos(keyword: String, page: Int = 1) async throws -> [VideoSummary] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let key = try await ensureMixin()
        let base: [String: String] = [
            "search_type": "video",
            "keyword": trimmed,
            "page": String(page),
            "page_size": String(searchPageSize)
        ]

        var items = try await searchPage(params: base, mixin: key)
        if items == nil {
            // 被风控拦了一次：补上 dm 指纹参数再试一次。
            items = try await searchPage(params: base.merging(Self.dmParams) { _, new in new }, mixin: key)
        }

        guard let items else { throw FeedError.blocked }
        return items.compactMap { $0.summary }
    }

    /// 带签名请求搜索；失败返回 nil，交给外层决定是否补 dm 参数重试。
    private func searchPage(params: [String: String], mixin: String) async throws -> [SearchVideoItem]? {
        let query = WBI.signedQuery(params, mixin: mixin)
        guard let target = URL(string: BilibiliEndpoint.apiHost + "/x/web-interface/search/type?" + query) else {
            throw APIError.invalidURL
        }

        do {
            let payload: SearchPayload = try await get(target, as: SearchPayload.self)
            return payload.result ?? []
        } catch {
            if isRiskControl(error) { return nil }
            throw error
        }
    }

    /// B 站 2024 年起给 space 接口加的风控指纹，缺省也能过，被拦时补上再试一次。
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

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let envelope = try? decoder.decode(BiliEnvelope<T>.self, from: data) else {
            throw APIError.decodingFailed
        }
        guard envelope.code == 0 else {
            throw APIError.api(code: envelope.code, message: envelope.message ?? "")
        }
        guard let payload = envelope.data else {
            throw APIError.emptyPayload
        }
        return payload
    }

    private func send(_ url: URL) async throws -> Data {
        await throttle()

        let result: (Data, URLResponse)
        do {
            result = try await BiliSession.api.data(for: BiliSession.request(url))
        } catch {
            throw APIError.mapped(error)
        }

        guard let http = result.1 as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 412 { throw FeedError.blocked }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.httpStatus(http.statusCode)
        }
        return result.0
    }

    private func throttle() async {
        let elapsed = Date().timeIntervalSince(lastRequestAt)
        if elapsed < minRequestInterval {
            let wait = UInt64((minRequestInterval - elapsed) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: wait)
        }
        lastRequestAt = Date()
    }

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
        var mid: Int64
        var ups: [String: CachedUp]
        /// 分组成员快照（key 是 tagId 字符串）。
        /// 落盘是为了断网时仍然知道「这个分组该翻谁」——没有它，离线只能看到空列表。
        var members: [String: CachedMembers]? = nil
    }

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
    private func prepareCache(for mid: Int64) {
        guard cacheMid != mid else { return }
        cacheMid = mid
        cache = FeedCache(mid: mid, ups: [:])

        guard let file = cacheFileURL,
              let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(FeedCache.self, from: data),
              decoded.mid == mid else {
            return
        }
        cache = decoded
    }

    private func saveCache() {
        guard let file = cacheFileURL, let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
