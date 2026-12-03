import Foundation
import SwiftUI

/// 落盘的完整数据结构，字段与「新番时间表」的 `新番数据.json` 对齐，便于互换备份。
struct AnimeLibrary: Codable {
    var version: Int
    /// 毫秒时间戳，与桌面版一致。
    var updatedAt: Int
    var items: [AnimeItem]
    var autoAdvance: Bool
    var showFinished: Bool

    init(
        version: Int = 1,
        updatedAt: Int = 0,
        items: [AnimeItem] = [],
        autoAdvance: Bool = true,
        showFinished: Bool = true
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.items = items
        self.autoAdvance = autoAdvance
        self.showFinished = showFinished
    }

    enum CodingKeys: String, CodingKey {
        case version, updatedAt, items, autoAdvance, showFinished
    }

    /// 桌面版可能裁剪字段，这里逐项兜底，避免一个缺失键就让整份备份读不进来。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        updatedAt = (try? container.decodeIfPresent(Int.self, forKey: .updatedAt)) ?? 0
        items = (try? container.decodeIfPresent([AnimeItem].self, forKey: .items)) ?? []
        autoAdvance = (try? container.decodeIfPresent(Bool.self, forKey: .autoAdvance)) ?? true
        showFinished = (try? container.decodeIfPresent(Bool.self, forKey: .showFinished)) ?? true
    }
}

/// 追番数据仓库：本地 JSON 文件 + 内存状态。
///
/// 数据量很小（几十部），所以每次变更直接同步写盘，不做 debounce，
/// 避免「改完立刻杀进程」丢数据。
@MainActor
final class AnimeStore: ObservableObject {
    @Published private(set) var items: [AnimeItem] = []
    @Published var autoAdvance: Bool = true { didSet { persist() } }
    @Published var showFinished: Bool = true { didSet { persist() } }
    @Published private(set) var storageError: String?
    @Published private(set) var lastSavedAt: Date?
    /// 正在检测链接的番剧 id。
    @Published private(set) var checkingLinkIDs: Set<String> = []
    /// 批量检测进度文案，nil 表示没在跑。
    @Published private(set) var checkProgress: String?

    private var didLoad = false
    private var suppressPersist = false
    /// 本地文件读不出来时锁住写入，见 `loadIfNeeded()`。
    private var writeBlocked = false
    /// 批量检测的停止标记，见 `cancelCheckAllLinks()`。
    private var checkShouldStop = false

    nonisolated init() {}

    // MARK: - 存储位置

    static var fileURL: URL {
        let manager = FileManager.default
        let base = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FavouriteBilibili", isDirectory: true)
        if !manager.fileExists(atPath: base.path) {
            try? manager.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base.appendingPathComponent("anime-library.json")
    }

    // MARK: - 读取

    /// 首次进入追番页时读一次磁盘。做成 async 是为了能直接在 `.task` 里 `await`。
    ///
    /// 读失败**绝不能**带着空列表继续往下走：`items` 一空，用户随手改个开关或加一部番，
    /// `persist()` 就会拿着空列表把原文件原子覆盖掉，整份追番库直接没了。
    /// 所以这里先把原文件改名隔离，再锁住写入，等用户导入备份时解锁。
    func loadIfNeeded() async {
        guard !didLoad else { return }
        didLoad = true

        let url = Self.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        do {
            let data = try Data(contentsOf: url)
            try apply(data)
        } catch {
            let backup = Self.quarantine(url)
            writeBlocked = true
            if let backup {
                storageError = "本地追番数据读取失败，原文件已备份为「\(backup.lastPathComponent)」。可在管理页导入之前的备份恢复；在此之前不会写入新数据，避免把原文件覆盖掉。"
            } else {
                storageError = "本地追番数据读取失败（\(error.localizedDescription)），为避免覆盖已锁住写入。"
            }
        }
    }

    /// 把读不出来的文件改名留档，返回备份地址。改名失败时返回 nil（此时仍然锁写，不动原文件）。
    private static func quarantine(_ url: URL) -> URL? {
        let stamp = Int(Date().timeIntervalSince1970)
        let target = url.deletingLastPathComponent()
            .appendingPathComponent("anime-library.broken-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }

    private func apply(_ data: Data) throws {
        let library = try JSONDecoder().decode(AnimeLibrary.self, from: data)
        suppressPersist = true
        items = library.items
        autoAdvance = library.autoAdvance
        showFinished = library.showFinished
        suppressPersist = false
    }

    // MARK: - 写入

    private func persist() {
        guard didLoad, !suppressPersist, !writeBlocked else { return }

        let library = AnimeLibrary(
            version: 1,
            updatedAt: Int(Date().timeIntervalSince1970 * 1000),
            items: items,
            autoAdvance: autoAdvance,
            showFinished: showFinished
        )

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(library)
            try data.write(to: Self.fileURL, options: .atomic)
            lastSavedAt = Date()
            storageError = nil
        } catch {
            storageError = "保存失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 查询

    func item(id: String) -> AnimeItem? {
        items.first { $0.id == id }
    }

    func items(on day: Int, includeFinished: Bool, autoAdvance: Bool) -> [AnimeItem] {
        items
            .filter { $0.day == day }
            .filter { includeFinished || !$0.isFinished(autoAdvance: autoAdvance) }
            .sorted { lhs, rhs in
                let left = lhs.time.isEmpty ? "99:99" : lhs.time
                let right = rhs.time.isEmpty ? "99:99" : rhs.time
                if left == right {
                    return lhs.displayEpisode(autoAdvance: autoAdvance) < rhs.displayEpisode(autoAdvance: autoAdvance)
                }
                return left < right
            }
    }

    var liveCount: Int {
        items.filter { !$0.isFinished(autoAdvance: autoAdvance) }.count
    }

    var finishedCount: Int { items.count - liveCount }

    // MARK: - 增删改

    func upsert(_ item: AnimeItem) {
        var value = item
        value.url = AnimeLink.normalize(value.url)
        value.cover = AnimeLink.normalize(value.cover)

        if let index = items.firstIndex(where: { $0.id == value.id }) {
            let old = items[index]
            // 在编辑页直接改链接时，也把旧地址收进备用，避免手滑把还能用的地址弄丢。
            if !old.url.isEmpty, old.url != value.url, !value.altLinks.contains(old.url) {
                value.altLinks.append(old.url)
            }
            if old.url != value.url {
                value.linkState = .unknown
                value.lastCheckedAt = nil
            }
            value.altLinks.removeAll { $0 == value.url }
            items[index] = value
        } else {
            items.append(value)
        }
        persist()
    }

    func delete(id: String) {
        items.removeAll { $0.id == id }
        persist()
    }

    /// 「+1 集」：以当前显示集数为准 +1，并把计时基准重置到本周。
    @discardableResult
    func bumpEpisode(id: String) -> AnimeItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        var item = items[index]
        let current = item.displayEpisode(autoAdvance: autoAdvance)
        item.ep = current + 1
        item.epWeek = AnimeWeek.thisMondayISO
        items[index] = item
        persist()
        return item
    }

    /// 手动把集数改成某个值（编辑页保存时使用），同时重置基准周。
    func updateEpisode(id: String, episode: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].ep = max(episode, 0)
        items[index].epWeek = AnimeWeek.thisMondayISO
        persist()
    }

    // MARK: - 链接维护

    /// 替换主链接，旧链接自动进备用列表。
    func setPrimaryLink(id: String, url: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let normalized = AnimeLink.normalize(url)
        guard !normalized.isEmpty else { return }

        var item = items[index]
        if normalized == item.url { return }

        if !item.url.isEmpty, !item.altLinks.contains(item.url), item.url != normalized {
            item.altLinks.append(item.url)
        }
        item.url = normalized
        item.altLinks.removeAll { $0 == normalized }
        item.linkState = .unknown
        item.lastCheckedAt = nil
        items[index] = item
        persist()
    }

    /// 把某个备用链接设为主链接，原来的主链接留在备用里，随时能切回来。
    func promoteAltLink(id: String, url: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[index].altLinks.contains(url) else { return }
        setPrimaryLink(id: id, url: url)
    }

    func addAltLink(id: String, url: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let normalized = AnimeLink.normalize(url)
        guard !normalized.isEmpty else { return }
        guard normalized != items[index].url,
              !items[index].altLinks.contains(normalized) else { return }
        items[index].altLinks.append(normalized)
        persist()
    }

    func removeAltLink(id: String, url: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].altLinks.removeAll { $0 == url }
        persist()
    }

    func setLinkState(id: String, state: AnimeLinkState, checked: Bool = false) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].linkState = state
        if checked {
            items[index].lastCheckedAt = Int(Date().timeIntervalSince1970 * 1000)
        }
        persist()
    }

    func checkLink(id: String) async {
        guard let stored = item(id: id), stored.hasLink else { return }
        checkingLinkIDs.insert(id)
        let state = await AnimeMetadataService.shared.checkLinkState(stored.url)
        checkingLinkIDs.remove(id)

        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].linkState = state
        items[index].lastCheckedAt = Int(Date().timeIntervalSince1970 * 1000)
        persist()
    }

    /// 依次检测所有链接。故意串行：站点大多有反爬，并发容易被一起拦。
    ///
    /// 每测一条再补 400ms 间隔 —— 批量是几十个请求，接到一起打只会让对方直接封 UA，
    /// 结果就是满屏「站点受限」，看着像链接全挂了，其实是被拦了。
    ///
    /// 支持中途停止：`cancelCheckAllLinks()` 只置标记，当前这一次请求走完就收尾，
    /// 已检测到的结果照常写回，不会白跑。
    func checkAllLinks() async {
        guard checkProgress == nil, !items.isEmpty else { return }
        checkShouldStop = false
        let total = items.count

        for (offset, snapshot) in items.enumerated() {
            if checkShouldStop { break }

            checkProgress = "正在检测 \(offset + 1)/\(total)"
            checkingLinkIDs.insert(snapshot.id)
            let state = await AnimeMetadataService.shared.checkLinkState(snapshot.url)
            checkingLinkIDs.remove(snapshot.id)

            if let index = items.firstIndex(where: { $0.id == snapshot.id }) {
                items[index].linkState = state
                items[index].lastCheckedAt = Int(Date().timeIntervalSince1970 * 1000)
                persist()
            }

            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        checkShouldStop = false
        checkProgress = nil
    }

    /// 停止批量检测。当前进行中的那一次请求会走完，结果照常保存。
    func cancelCheckAllLinks() {
        guard checkProgress != nil else { return }
        checkShouldStop = true
        checkProgress = "正在停止…"
    }

    // MARK: - 备份

    func exportData() throws -> Data {
        let library = AnimeLibrary(
            version: 1,
            updatedAt: Int(Date().timeIntervalSince1970 * 1000),
            items: items,
            autoAdvance: autoAdvance,
            showFinished: showFinished
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(library)
    }

    /// 生成一份临时备份文件，供 `ShareLink` 分享。
    func makeBackupFile() -> URL? {
        do {
            let data = try exportData()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmm"
            let name = "追番备份-\(formatter.string(from: Date())).json"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            storageError = "导出失败：\(error.localizedDescription)"
            return nil
        }
    }

    func previewImportCount(_ data: Data) -> Int? {
        guard let library = try? JSONDecoder().decode(AnimeLibrary.self, from: data),
              !library.items.isEmpty else { return nil }
        return library.items.count
    }

    /// 导入并覆盖当前数据，返回导入条数。
    @discardableResult
    func importData(_ data: Data) throws -> Int {
        let library = try JSONDecoder().decode(AnimeLibrary.self, from: data)
        guard !library.items.isEmpty else { throw AnimeStoreError.emptyBackup }
        suppressPersist = true
        items = library.items
        autoAdvance = library.autoAdvance
        showFinished = library.showFinished
        suppressPersist = false
        // 导入成功说明当前内存状态是可信的，解除「读取失败锁写」。
        writeBlocked = false
        persist()
        return library.items.count
    }
}

enum AnimeStoreError: LocalizedError {
    case emptyBackup

    var errorDescription: String? {
        switch self {
        case .emptyBackup:
            return "备份里没有番剧数据"
        }
    }
}

/// 用 `.sheet(item:)` 打开浏览器时需要 `Identifiable`。
struct BrowserTarget: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// 用 `.sheet(item:)` 在弹层里打开站内详情页时需要 `Identifiable`。
struct VideoTarget: Identifiable {
    let summary: VideoSummary
    var id: String { summary.bvid }
}
