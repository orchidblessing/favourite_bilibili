import Foundation

/// 关注流数据服务。
///
/// 参考 resource-hub（Electron 版）已验证过的链路：
/// `nav` 校验 → 关注分组 / 成员 → 逐个 UP 拉最新投稿（WBI 签名）→ 池化打散。
///
/// 几个关键约束：
/// - **节流**：相邻两次请求至少间隔 400ms，B 站对 api 有频率风控（-352 / -412）。
/// - **缓存**：每个 UP 的投稿缓存 12 小时，单次刷新最多补 6 个 UP，
///   宁可多刷两次，也不把账号送进验证码。
/// - **缓存按账号隔离**：文件里记录 mid，切账号会重新拉，不会串内容。
actor FollowFeedService {
    static let shared = FollowFeedService()

    // MARK: - 调参

    private let perUpTTL: TimeInterval = 12 * 3600
    private let upsPerRun = 6
    private let videosPerUp = 8
    private let minRequestInterval: TimeInterval = 0.4
    private let mixinTTL: TimeInterval = 6 * 3600
    private let maxCachedUps = 60
    private let searchPageSize = 20

    // MARK: - 状态

    private var lastRequestAt = Date.distantPast
    private var mixin: String?
    private var mixinFetchedAt = Date.distantPast
    private var cache = FeedCache(mid: 0, ups: [:])
    private var lastNav: NavResponse?
    private var lastNavAt = Date.distantPast
    private var cacheMid: Int64 = 0

    // MARK: - 对外接口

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

    /// 拉取某个分组下的瀑布流内容。
    func makeFeed(tagId: Int64, forceRefresh: Bool = false, limit: Int = 36) async throws -> FeedSnapshot {
        let nav = try await navRequest()
        guard nav.isLogin else { throw FeedError.needLogin }
        guard let mid = CredentialStore.shared.activeMid else { throw FeedError.needLogin }

        if cacheMid != mid {
            // 换账号：上一个账号的 nav、签名素材、缓存都不能复用。
            lastNav = nil
            mixin = nil
            mixinFetchedAt = .distantPast
        }
        prepareCache(for: mid)

        let members = try await loadMembers(tagId: tagId)
        guard !members.isEmpty else { throw FeedError.emptyGroup }

        let now = Date()
        let stale = members
            .filter { up in
                guard let cached = cache.ups[String(up.mid)] else { return true }
                let age = now.timeIntervalSince(cached.at)
                if age > perUpTTL { return true }
                return forceRefresh && age > 5 * 60
            }
            .sorted { left, right in
                let a = cache.ups[String(left.mid)]?.at ?? .distantPast
                let b = cache.ups[String(right.mid)]?.at ?? .distantPast
                return a < b
            }

        var blocked = false
        for up in stale.prefix(upsPerRun) {
            do {
                let fetched = try await videos(of: up)
                let previous = cache.ups[String(up.mid)]
                cache.ups[String(up.mid)] = CachedUp(
                    name: up.name.isEmpty ? (previous?.name ?? "UP \(up.mid)") : up.name,
                    face: up.face ?? previous?.face,
                    at: Date(),
                    videos: fetched
                )
            } catch {
                SafeLog.error(error)
                if isRiskControl(error) { blocked = true }
                // 单个 UP 失败不清空它的历史缓存。
            }
        }

        // 只保留当前分组里还在的人，并限制总条数。
        let alive = Set(members.map { String($0.mid) })
        cache.ups = cache.ups.filter { alive.contains($0.key) }
        if cache.ups.count > maxCachedUps {
            let kept = cache.ups.sorted { $0.value.at > $1.value.at }.prefix(maxCachedUps)
            cache.ups = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        saveCache()

        var pool: [FeedVideo] = []
        var seen = Set<String>()
        for cached in cache.ups.values {
            for video in cached.videos where !seen.contains(video.bvid) {
                seen.insert(video.bvid)
                pool.append(video)
            }
        }

        guard !pool.isEmpty else {
            throw blocked ? FeedError.blocked : FeedError.noUsableData
        }

        pool.sort { $0.pubdate > $1.pubdate }

        return FeedSnapshot(
            videos: Array(pool.prefix(limit)),
            upCount: cache.ups.count,
            updatedAt: Date(),
            usedCacheOnly: stale.isEmpty
        )
    }

    /// 「我的」页的清空缓存。
    func clearCache() {
        cache = FeedCache(mid: cacheMid, ups: [:])
        if let file = cacheFileURL {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - 成员

    private struct FeedUp {
        let mid: Int64
        let name: String
        let face: String?
    }

    private func loadMembers(tagId: Int64) async throws -> [FeedUp] {
        if tagId == FollowGroup.allId {
            return try await loadFollowings()
        }

        guard let url = url("/x/relation/tag", query: ["tagid": String(tagId)]) else {
            throw APIError.invalidURL
        }
        let list: [RelationTagMember] = try await get(url, as: [RelationTagMember].self)
        return list.map { FeedUp(mid: $0.mid, name: $0.uname ?? "", face: $0.face) }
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
    /// 未签名的请求会被风控直接返回 **HTTP 412**（表现就是「搜索报网络请求失败（HTTP 412）」，
    /// 多点几次偶尔能过，因为风控放行带随机性）。所以搜索必须复用与 space 投稿同一套 mixinKey。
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

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue(BilibiliEndpoint.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        if let cookie = CredentialStore.shared.cookieHeader {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 412 { throw FeedError.blocked }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.httpStatus(http.statusCode)
        }
        return data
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
