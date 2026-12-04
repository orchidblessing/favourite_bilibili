import Foundation

/// 缓存文件的读写都走这条串行队列：主线程只管内存字典，别在读盘 / 编码上停顿。
private let videoCacheIOQueue = DispatchQueue(
    label: "app.favouritebilibili.video-cache",
    qos: .utility
)

/// 一条「已落地」的视频记录：卡片信息 + 可选详情 + 来源标记。
///
/// 注意边界：这里缓存的是**卡片信息、简介和封面**，不是视频文件。
/// 播放仍然走官方 iframe 播放器，需要联网 —— 所以界面文案统一说「已缓存」而不是「可离线播放」。
struct CachedVideo: Codable, Identifiable {
    let bvid: String
    var title: String
    var cover: String?
    var upMid: Int64?
    var upName: String
    var upFace: String?
    var durationText: String
    var play: Int
    var pubdate: Int
    /// 这条视频是从哪些入口进来的。同一视频可能同时属于关注流和追番。
    var sources: Set<CacheSource>
    /// 打开过详情页才有；有详情 = 卡片、简介、UP 信息都已落盘。
    var detail: VideoDetail?
    var firstCachedAt: Date
    var lastOpenedAt: Date
    var detailCachedAt: Date?

    var id: String { bvid }

    var coverURL: URL? { URL.bilibiliImage(cover) }
    var upAvatarURL: URL? { URL.bilibiliImage(upFace) }
}

/// 视频信息缓存。
///
/// 设计要点：
/// - **按视频（bvid）存，不按分组存**：这样切分组、切账号都不会互相踩掉对方的缓存，
///   关注流的分页只负责「从缓存池里切页」，不再顺手删别人的条目。
/// - **按账号分文件**（v1.5.0）：「已看」角标与详情缓存都挂在条目上，共用一份文件会造成
///   跨账号串味 —— 切到 B 账号能看到 A 看过的视频、A 抓下来的简介。
/// - **打开过才落条目**：列表本身由 `FollowFeedService` 的 feed-cache 管，
///   这里只记你真正点进去看过的视频，卡片上的「已看」才不至于满屏都是。
/// - **来源是集合**：清理「追番」不该误删你同时从关注流存的同一条视频。
@MainActor
final class VideoCache: ObservableObject {
    static let shared = VideoCache()

    /// bvid → 条目。
    @Published private(set) var entries: [String: CachedVideo] = [:]
    @Published private(set) var policy: CachePolicy = CachePolicy.load()
    @Published private(set) var stats: CacheStats = .empty

    private var didLoad = false
    /// 当前这份缓存属于哪个账号。切账号要换文件，见 `reloadForAccount(_:)`。
    private var scopedMid: Int64?

    private init() {
        scopedMid = CredentialStore.shared.activeMid
    }

    // MARK: - 存储位置

    /// `nonisolated`：落盘发生在后台队列里，不能要求主线程隔离。
    nonisolated private static var directory: URL {
        let manager = FileManager.default
        let base = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FavouriteBilibili", isDirectory: true)
        if !manager.fileExists(atPath: base.path) {
            try? manager.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base
    }

    /// 每个账号一份文件；未登录时是 `guest`。
    nonisolated private static func fileURL(for mid: Int64?) -> URL {
        let scope = mid.map { String($0) } ?? "guest"
        return directory.appendingPathComponent("video-cache.\(scope).json")
    }

    /// v1.4.0 及之前的设备级文件，升级后按当前账号认领一次（见 `migrateLegacyFileIfNeeded`）。
    nonisolated private static var legacyFileURL: URL {
        directory.appendingPathComponent("video-cache.json")
    }

    private struct CacheFile: Codable {
        var version: Int
        var entries: [CachedVideo]
    }

    // MARK: - 读

    func loadIfNeeded() async {
        guard !didLoad else { return }
        didLoad = true
        await loadFromDisk()
    }

    /// 切换 / 退出账号后换一份缓存文件。
    ///
    /// 由 `ContentView` 监听 `AuthStore.accountVersion` 调用：切账号是「换一个人在用这台手机」，
    /// 已看角标、详情缓存、缓存管理里的条数都该跟着换。
    func reloadForAccount(_ mid: Int64?) async {
        guard mid != scopedMid else { return }
        scopedMid = mid
        didLoad = true
        entries = [:]
        relatedCache.removeAll(keepingCapacity: true)
        stats = .empty
        await loadFromDisk()
    }

    private func loadFromDisk() async {
        let url = Self.fileURL(for: scopedMid)
        await Self.migrateLegacyFileIfNeeded(to: url)

        // 读盘 + 解码放到后台队列：上限 600 条、每条还带完整详情（含简介），
        // 主线程解一遍会有可感知的停顿，而这一步正好在冷启动链路上。
        if let file = await Self.readFile(url) {
            // 用逐条写入而不是 uniqueKeysWithValues：文件损坏出现重复 bvid 时不会崩。
            var map: [String: CachedVideo] = [:]
            for entry in file.entries {
                map[entry.bvid] = entry
            }
            entries = map
        }
        recalculateCounts()
        await refreshStats()
    }

    /// 升级迁移：旧的设备级文件「认领」给当前账号。
    ///
    /// 用 rename 而不是 copy：只留一份，别的账号也不会读到一个陈旧的副本。
    nonisolated private static func migrateLegacyFileIfNeeded(to url: URL) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            videoCacheIOQueue.async {
                let manager = FileManager.default
                guard !manager.fileExists(atPath: url.path),
                      manager.fileExists(atPath: legacyFileURL.path) else {
                    continuation.resume()
                    return
                }
                do {
                    try manager.moveItem(at: legacyFileURL, to: url)
                } catch {
                    SafeLog.info("视频缓存迁移失败：\(type(of: error))")
                }
                continuation.resume()
            }
        }
    }

    nonisolated private static func readFile(_ url: URL) async -> CacheFile? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CacheFile?, Never>) in
            videoCacheIOQueue.async {
                guard let data = try? Data(contentsOf: url),
                      let file = try? JSONDecoder().decode(CacheFile.self, from: data) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: file)
            }
        }
    }

    func detail(for bvid: String) -> VideoDetail? {
        entries[bvid]?.detail
    }

    /// 还在保鲜期内的详情（默认 10 分钟）。
    ///
    /// 详情页每次打开都会重新拉一遍 `/x/web-interface/view`，但反复进同一条视频很常见
    /// （退回列表又点进来、从相关推荐绕一圈回来）。十分钟内直接复用，省掉一次请求。
    func freshDetail(for bvid: String, maxAge: TimeInterval = 10 * 60) -> VideoDetail? {
        guard let entry = entries[bvid],
              let cachedAt = entry.detailCachedAt,
              Date().timeIntervalSince(cachedAt) < maxAge else { return nil }
        return entry.detail
    }

    // MARK: - 相关推荐（内存缓存，不落盘）

    /// 推荐位属于「看完就走」的内容，没必要进 JSON；但同一条视频 30 分钟内反复进
    /// 就不该反复请求。上限 20 条，超了直接清空重来 —— 这点数据不值得做 LRU。
    private var relatedCache: [String: (videos: [VideoSummary], at: Date)] = [:]
    private let relatedTTL: TimeInterval = 30 * 60

    func related(for bvid: String) -> [VideoSummary]? {
        guard let entry = relatedCache[bvid], Date().timeIntervalSince(entry.at) < relatedTTL else {
            return nil
        }
        return entry.videos
    }

    func saveRelated(_ videos: [VideoSummary], for bvid: String) {
        if relatedCache.count >= 20 {
            relatedCache.removeAll(keepingCapacity: true)
        }
        relatedCache[bvid] = (videos, Date())
    }

    var totalCount: Int { entries.count }

    func count(for source: CacheSource) -> Int {
        entries.values.reduce(0) { $0 + ($1.sources.contains(source) ? 1 : 0) }
    }

    /// 最后打开时间早于 `days` 天前的条数，用于清理前的提示。
    func countOpenedBefore(days: Int) -> Int {
        guard days > 0 else { return 0 }
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        return entries.values.reduce(0) { $0 + ($1.lastOpenedAt < cutoff ? 1 : 0) }
    }

    // MARK: - 写

    /// 打开视频时先记一条（此时详情可能还没到手），保证「已缓存」状态立刻可见。
    func recordOpen(_ video: VideoSummary, origin: CacheSource) {
        let now = Date()
        if var existing = entries[video.bvid] {
            existing.sources.insert(origin)
            existing.lastOpenedAt = now
            if existing.title.isEmpty { existing.title = video.title }
            if existing.cover == nil { existing.cover = video.coverURL?.absoluteString }
            if existing.upName.isEmpty { existing.upName = video.ownerName }
            entries[video.bvid] = existing
        } else {
            entries[video.bvid] = CachedVideo(
                bvid: video.bvid,
                title: video.title,
                cover: video.coverURL?.absoluteString,
                upMid: nil,
                upName: video.ownerName,
                upFace: nil,
                durationText: video.durationText ?? "",
                play: video.viewCount ?? 0,
                pubdate: 0,
                sources: [origin],
                detail: nil,
                firstCachedAt: now,
                lastOpenedAt: now,
                detailCachedAt: nil
            )
        }
        didMutate()
    }

    /// 详情到手后补齐条目：标题、封面、UP、简介、统计数据都以详情为准。
    func saveDetail(_ detail: VideoDetail, origin: CacheSource, summary: VideoSummary? = nil) {
        let now = Date()
        var entry = entries[detail.bvid] ?? CachedVideo(
            bvid: detail.bvid,
            title: detail.title,
            cover: detail.pic,
            upMid: detail.owner.mid,
            upName: detail.owner.name,
            upFace: detail.owner.face,
            durationText: detail.durationText ?? "",
            play: detail.stat.view ?? 0,
            pubdate: detail.pubdate ?? 0,
            sources: [origin],
            detail: nil,
            firstCachedAt: now,
            lastOpenedAt: now,
            detailCachedAt: nil
        )

        entry.title = detail.title
        entry.cover = detail.pic ?? entry.cover
        entry.upMid = detail.owner.mid
        entry.upName = detail.owner.name
        entry.upFace = detail.owner.face
        entry.durationText = detail.durationText ?? entry.durationText
        entry.play = detail.stat.view ?? entry.play
        entry.pubdate = detail.pubdate ?? entry.pubdate
        entry.detail = detail
        entry.detailCachedAt = now
        entry.lastOpenedAt = now
        entry.sources.insert(origin)

        if let summary {
            if entry.durationText.isEmpty { entry.durationText = summary.durationText ?? "" }
            if entry.play == 0 { entry.play = summary.viewCount ?? 0 }
            if entry.cover == nil { entry.cover = summary.coverURL?.absoluteString }
        }

        entries[detail.bvid] = entry
        didMutate()
    }

    /// 只更新时间戳，不动内容（重新打开已有缓存的视频时用）。
    func touch(_ bvid: String) {
        guard var entry = entries[bvid] else { return }
        entry.lastOpenedAt = Date()
        entries[bvid] = entry
        schedulePersist()
    }

    // MARK: - 清理

    /// 只清某个来源：一条视频若还属于别的来源，则保留条目、只摘掉这个来源标记。
    @discardableResult
    func purge(source: CacheSource) async -> Int {
        await loadIfNeeded()

        let affected = entries.values.filter { $0.sources.contains(source) }
        var removed: [CachedVideo] = []
        for entry in affected {
            var updated = entry
            updated.sources.remove(source)
            if updated.sources.isEmpty {
                entries.removeValue(forKey: entry.bvid)
                removed.append(entry)
            } else {
                entries[entry.bvid] = updated
            }
        }

        guard !removed.isEmpty else { return 0 }
        didMutate()
        await purgeImages(for: removed)
        await refreshStats()
        return removed.count
    }

    /// 清掉「最后打开时间早于 N 天前」的条目。传 0 或负数时什么都不做。
    @discardableResult
    func purge(olderThanDays days: Int) async -> Int {
        guard days > 0 else { return 0 }
        await loadIfNeeded()

        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        let targets = entries.values.filter { $0.lastOpenedAt < cutoff }
        guard !targets.isEmpty else { return 0 }

        for entry in targets {
            entries.removeValue(forKey: entry.bvid)
        }
        didMutate()
        await purgeImages(for: targets)
        await refreshStats()
        return targets.count
    }

    /// 全清：包括封面文件。
    @discardableResult
    func purgeAll() async -> Int {
        await loadIfNeeded()
        let count = entries.count
        entries.removeAll()
        relatedCache.removeAll()
        didMutate()
        _ = await ImageDiskCache.shared.purgeAll()
        await refreshStats()
        return count
    }

    /// 按保留策略自动清理。返回清掉的条数。
    ///
    /// 只有「这条视频的全部来源都过期」才删 —— 一条视频若同时在关注流（永久）和追番（3 天），
    /// 不该因为追番那条规则把它带走。
    @discardableResult
    func applyPolicyIfNeeded() async -> Int {
        await loadIfNeeded()
        guard policy.enabled else { return 0 }

        let now = Date()
        let targets = entries.values.filter { entry in
            entry.sources.allSatisfy { source in
                let days = policy.days(for: source)
                guard days > 0 else { return false }
                let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
                return entry.lastOpenedAt < cutoff
            }
        }
        guard !targets.isEmpty else { return 0 }

        for entry in targets {
            entries.removeValue(forKey: entry.bvid)
        }
        didMutate()
        await purgeImages(for: targets)
        await refreshStats()
        return targets.count
    }

    // MARK: - 策略

    func setRetention(days: Int, for source: CacheSource) {
        var updated = policy
        updated.setDays(days, for: source)
        policy = updated
        updated.save()
    }

    func setPolicyEnabled(_ enabled: Bool) {
        var updated = policy
        updated.enabled = enabled
        policy = updated
        updated.save()
    }

    // MARK: - 统计

    func refreshStats() async {
        let imageBytes = await ImageDiskCache.shared.totalBytes()
        let attributes = try? FileManager.default.attributesOfItem(atPath: Self.fileURL(for: scopedMid).path)
        let size = (attributes ?? [:])[.size] as? NSNumber
        stats.imageBytes = imageBytes
        stats.metaBytes = size?.int64Value ?? 0
    }

    private func recalculateCounts() {
        stats.count = entries.count
        stats.detailCount = entries.values.reduce(0) { $0 + ($1.detail != nil ? 1 : 0) }
    }

    // MARK: - 落盘

    private func didMutate() {
        trimIfNeeded()
        recalculateCounts()
        schedulePersist()
    }

    /// 兜底上限：保留策略可能是「永久」，长期使用不能无限长。
    /// 超过上限时按最后打开时间淘汰最旧的，不动来源与时间策略。
    ///
    /// 这里**只删条目、不删图片**：图片缓存按 URL 全局共享，同一条视频的封面
    /// 很可能还在首页瀑布流里显示着，删掉只会让首页重新下载一遍。
    /// 图片的收敛交给 `ImageDiskCache` 自己的 120MB 上限；真正该连图一起删的是
    /// 用户手动清理（见 `purge(source:)` / `purge(olderThanDays:)` / `purgeAll()`）。
    private func trimIfNeeded() {
        let limit = 600
        guard entries.count > limit else { return }
        let kept = entries.values
            .sorted { $0.lastOpenedAt > $1.lastOpenedAt }
            .prefix(limit)
        var map: [String: CachedVideo] = [:]
        for entry in kept {
            map[entry.bvid] = entry
        }
        entries = map
    }

    private func schedulePersist() {
        let snapshot = Array(entries.values)
        let url = Self.fileURL(for: scopedMid)
        videoCacheIOQueue.async {
            guard let data = try? JSONEncoder().encode(CacheFile(version: 1, entries: snapshot)) else {
                SafeLog.info("视频缓存编码失败，本次不落盘")
                return
            }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                SafeLog.info("视频缓存写入失败：\(type(of: error))")
            }
        }
    }

    private func purgeImages(for targets: [CachedVideo]) async {
        var urls: [URL] = []
        for entry in targets {
            if let cover = entry.coverURL { urls.append(cover) }
            if let face = entry.upAvatarURL { urls.append(face) }
        }
        guard !urls.isEmpty else { return }
        _ = await ImageDiskCache.shared.purge(urls: urls)
    }
}
