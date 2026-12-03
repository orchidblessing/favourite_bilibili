import Foundation

/// 缓存条目的来源。
///
/// 同一个视频可能同时出现在多个来源里（关注流刷到、又搜到、又从追番点进去），
/// 所以来源是**集合**而不是单值 —— 清理「关注流」时不该误删你从追番里存的同一条。
enum CacheSource: String, Codable, CaseIterable, Identifiable {
    case feed
    case anime
    case search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .feed:
            return "关注流"
        case .anime:
            return "追番"
        case .search:
            return "搜索"
        }
    }

    var detail: String {
        switch self {
        case .feed:
            return "关注 UP 的投稿，常看常新，默认长期保留"
        case .anime:
            return "追番条目，看过一次基本不再看，默认 3 天后自动清理"
        case .search:
            return "临时搜到的视频，默认 1 天后自动清理"
        }
    }

    var systemImage: String {
        switch self {
        case .feed:
            return "person.2"
        case .anime:
            return "calendar"
        case .search:
            return "magnifyingglass"
        }
    }

    /// 默认保留天数，`0` 表示永久保留。
    var defaultRetentionDays: Int {
        switch self {
        case .feed:
            return 0
        case .anime:
            return 3
        case .search:
            return 1
        }
    }
}

/// 保留策略：按来源设置「多少天后自动清理」，`0` = 永久。
struct CachePolicy: Codable, Equatable {
    var enabled: Bool
    /// key 用 `CacheSource.rawValue`，保证 JSON 能稳定落盘。
    var retention: [String: Int]

    static let storageKey = "cache.policy.v1"

    /// 可选的保留档位。
    static let dayOptions: [Int] = [0, 1, 3, 7, 30]

    init(enabled: Bool = true, retention: [String: Int] = [:]) {
        self.enabled = enabled
        self.retention = retention
    }

    func days(for source: CacheSource) -> Int {
        retention[source.rawValue] ?? source.defaultRetentionDays
    }

    mutating func setDays(_ days: Int, for source: CacheSource) {
        retention[source.rawValue] = days
    }

    static func load() -> CachePolicy {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(CachePolicy.self, from: data) else {
            return CachePolicy()
        }
        return decoded
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    static func daysText(_ days: Int) -> String {
        days <= 0 ? "永久" : "\(days) 天"
    }
}

/// 缓存概览，给管理页和「我的」页展示。
struct CacheStats {
    var count: Int = 0
    var detailCount: Int = 0
    var metaBytes: Int64 = 0
    var imageBytes: Int64 = 0

    var totalBytes: Int64 { metaBytes + imageBytes }

    var sizeText: String { totalBytes.byteText }

    static let empty = CacheStats()
}

extension Int64 {
    /// `1.2 MB` / `860 KB` / `0 KB`。
    var byteText: String {
        if self <= 0 { return "0 KB" }
        let kb = Double(self) / 1024
        if kb < 1024 {
            return String(format: "%.0f KB", kb)
        }
        let mb = kb / 1024
        if mb < 1024 {
            return String(format: "%.1f MB", mb)
        }
        return String(format: "%.2f GB", mb / 1024)
    }
}
