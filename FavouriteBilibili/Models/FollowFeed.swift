import Foundation
import CoreGraphics

// MARK: - 账号

/// 本机保存的一个 B 站账号。
///
/// 这里只有「元数据」（昵称、头像、等级），真正的登录凭证在 Keychain 里按 mid 分开存，
/// 见 `CredentialStore`。列表本身不含任何密文，写入 UserDefaults 是安全的。
struct Account: Codable, Identifiable, Equatable {
    let mid: Int64
    var name: String
    var avatar: String?
    var level: Int?
    var addedAt: Date

    var id: Int64 { mid }

    var avatarURL: URL? { URL.bilibiliImage(avatar) }

    /// 头像加载不出来时的占位字符。
    var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "B" }
        return String(first)
    }
}

// MARK: - 关注分组

/// 一个关注分组。`id == 0` 是虚拟的「全部关注」。
struct FollowGroup: Identifiable, Equatable {
    let id: Int64
    let name: String
    let count: Int?

    static let allId: Int64 = 0
    static let all = FollowGroup(id: allId, name: "全部关注", count: nil)

    var isAll: Bool { id == Self.allId }
}

// MARK: - 分组顺序偏好

/// 分组 tab 顺序的持久化：「排第一位 = 打开 App 的默认页」。
///
/// 顺序本身来自 `GroupOrderSheet` 的拖动，这里只负责存 / 取，
/// 以及冷启动时算出默认落位的分组 id。
///
/// **按账号分开存**（v1.5.0）：`tagid` 是账号级的，而顺序以前是全局一份 ——
/// 切账号后 tab 顺序按上一个账号的 id 排，对不上就退回接口顺序，用户设的默认页也跟着丢。
enum FeedGroupOrder {
    /// v1.4.0 及之前的全局 key。只读不写：升级上来第一次打开还能沿用这份顺序。
    static let legacyKey = "feed.groupOrder.v1"

    static func key(for mid: Int64?) -> String {
        "feed.groupOrder.\(mid.map { String($0) } ?? "guest").v1"
    }

    private static var scopedKey: String {
        key(for: CredentialStore.shared.activeMid)
    }

    /// 保存下来的分组 id 顺序（可能含当前账号已不存在的 id，用之前要过滤）。
    ///
    /// 本账号没存过就退回旧的全局顺序：升级后第一次打开不至于把默认页丢掉；
    /// 一旦保存过，就只认本账号这一份，别的账号的顺序不会再串过来。
    static var savedIds: [Int64] {
        let defaults = UserDefaults.standard
        if let text = defaults.string(forKey: scopedKey) {
            return parse(text)
        }
        return parse(defaults.string(forKey: legacyKey) ?? "")
    }

    /// 冷启动默认进入的分组：排序第一位；没保存过顺序时退回「全部关注」。
    static var defaultGroupId: Int64 {
        savedIds.first ?? FollowGroup.allId
    }

    static func save(_ ids: [Int64]) {
        UserDefaults.standard.set(ids.map(String.init).joined(separator: ","), forKey: scopedKey)
    }

    private static func parse(_ text: String) -> [Int64] {
        text.split(separator: ",").compactMap { Int64($0) }
    }
}

// MARK: - 关注流条目

/// 首页瀑布流的一张卡片。
struct FeedVideo: Identifiable, Codable, Hashable {
    let bvid: String
    let title: String
    let cover: String?
    let durationText: String
    let play: Int
    let pubdate: Int
    let upMid: Int64
    let upName: String
    let upFace: String?

    var id: String { bvid }

    var coverURL: URL? { URL.bilibiliImage(cover) }
    var upAvatarURL: URL? { URL.bilibiliImage(upFace) }

    var publishedAt: Date { Date(timeIntervalSince1970: TimeInterval(pubdate)) }

    /// NEW = 近 24 小时内发布。渲染时实时算，不做持久化。
    var isNew: Bool {
        let age = Date().timeIntervalSince(publishedAt)
        return age >= 0 && age < 24 * 3600
    }

    /// 封面宽高比。`space/arc/search` 不返回封面尺寸，
    /// 这里用 bvid 做一个稳定散列，让双列高低错落但不随滚动变化。
    var coverAspect: CGFloat {
        let seed = bvid.unicodeScalars.reduce(0) { partial, scalar in
            (partial &* 31 &+ Int(scalar.value)) & 0xFFFF
        }
        let options: [CGFloat] = [16.0 / 9.0, 3.0 / 2.0, 4.0 / 3.0, 5.0 / 4.0]
        return options[seed % options.count]
    }

    /// 详情页复用现有的 `VideoSummary`。
    var summary: VideoSummary {
        VideoSummary(
            bvid: bvid,
            title: title,
            coverURL: coverURL,
            ownerName: upName,
            viewCount: play,
            durationText: durationText
        )
    }
}

// MARK: - 接口返回结构

/// `/x/relation/tags`
struct RelationTagPayload: Decodable {
    let tagid: Int64
    let name: String?
    let count: Int?
}

/// `/x/relation/tag?tagid=`
///
/// 历史上有两种形状：对象数组（带 uname/face）和纯 mid 数组，这里都兼容。
struct RelationTagMember: Decodable {
    let mid: Int64
    let uname: String?
    let face: String?

    private enum CodingKeys: String, CodingKey {
        case mid, uname, face
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let id = try? single.decode(Int64.self) {
            mid = id
            uname = nil
            face = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mid = try container.decode(Int64.self, forKey: .mid)
        uname = try container.decodeIfPresent(String.self, forKey: .uname)
        face = try container.decodeIfPresent(String.self, forKey: .face)
    }
}

/// `/x/relation/followings`
struct FollowingPayload: Decodable {
    let list: [FollowingUser]
    let total: Int?

    struct FollowingUser: Decodable {
        let mid: Int64
        let uname: String?
        let face: String?
    }
}

/// `/x/space/wbi/arc/search`
struct SpaceSearchPayload: Decodable {
    let list: SpaceVideoList?

    struct SpaceVideoList: Decodable {
        let vlist: [SpaceVideo]?
    }

    struct SpaceVideo: Decodable {
        let bvid: String?
        let title: String?
        let pic: String?
        let length: String?
        let play: Int?
        let created: Int?
        let author: String?
        let mid: Int64?
    }
}

// MARK: - 关注流错误

enum FeedError: LocalizedError {
    case needLogin
    case emptyGroup
    case blocked
    case noUsableData

    var errorDescription: String? {
        switch self {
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
}

// MARK: - 工具

extension FeedVideo {
    /// 时长统一成 `12:34` / `1:02:03`。
    static func formatDuration(_ raw: String?) -> String {
        let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if text.contains(":") { return text }

        guard let seconds = Int(text), seconds > 0 else { return "" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remain = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remain)
        }
        return String(format: "%d:%02d", minutes, remain)
    }
}
