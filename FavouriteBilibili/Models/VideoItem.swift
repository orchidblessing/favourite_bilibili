import Foundation

/// 首页推荐流条目（`/x/web-interface/index/top/feed/rcmd`）。
/// 该接口会混入直播、番剧等非视频卡片，因此多数字段是可选的。
struct FeedItem: Decodable, Identifiable {
    let bvid: String?
    let aid: Int64?
    let title: String?
    let pic: String?
    let duration: Int?
    let goto: String?
    let owner: Owner?
    let stat: Stat?

    var id: String {
        bvid ?? "aid-\(aid ?? 0)"
    }

    struct Owner: Decodable {
        let mid: Int64?
        let name: String?
    }

    struct Stat: Decodable {
        let view: Int?
        let danmaku: Int?
        let like: Int?
    }
}

struct RecommendedFeed: Decodable {
    let item: [FeedItem]?
}

/// 搜索结果条目（`/x/web-interface/search/type`）。
/// 与推荐流不同，这里的 `duration` 是 "mm:ss" 字符串，`author` 是 UP 主昵称。
struct SearchVideoItem: Decodable {
    let bvid: String?
    let aid: Int64?
    let title: String?
    let pic: String?
    let author: String?
    let play: Int?
    let duration: String?
    let description: String?
}

struct SearchPayload: Decodable {
    let page: Int?
    let numPages: Int?
    let result: [SearchVideoItem]?
}

/// 列表页展示用的统一数据模型，屏蔽不同接口的字段差异。
struct VideoSummary: Identifiable, Hashable {
    let bvid: String
    let title: String
    let coverURL: URL?
    let ownerName: String
    let viewCount: Int?
    let durationText: String?

    var id: String { bvid }
}

extension FeedItem {
    var summary: VideoSummary? {
        // 只保留纯视频卡片
        if let goto, goto != "av" {
            return nil
        }
        guard let bvid, !bvid.isEmpty else { return nil }

        return VideoSummary(
            bvid: bvid,
            title: (title ?? "无标题").strippingHTMLTags,
            coverURL: URL.bilibiliImage(pic),
            ownerName: owner?.name ?? "未知 UP 主",
            viewCount: stat?.view,
            durationText: duration.map(Self.durationText)
        )
    }

    static func durationText(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let remain = seconds % 60
        return String(format: "%d:%02d", minutes, remain)
    }
}

extension SearchVideoItem {
    var summary: VideoSummary? {
        guard let bvid, !bvid.isEmpty else { return nil }

        return VideoSummary(
            bvid: bvid,
            title: (title ?? "无标题").strippingHTMLTags,
            coverURL: URL.bilibiliImage(pic),
            ownerName: author ?? "未知 UP 主",
            viewCount: play,
            durationText: duration
        )
    }
}

extension URL {
    /// 接口返回的图片地址可能是 `//i0.hdslb.com/...` 或 `http://` 形式，统一补成 https。
    static func bilibiliImage(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }

        var text = raw
        if text.hasPrefix("//") {
            text = "https:" + text
        } else if text.hasPrefix("http://") {
            text = "https://" + String(text.dropFirst("http://".count))
        }
        return URL(string: text)
    }
}

extension Int {
    /// 把播放量格式化为 "12.3万" / "1.2亿"。
    var playCountText: String {
        if self >= 100_000_000 {
            return String(format: "%.1f亿", Double(self) / 100_000_000)
        }
        if self >= 10_000 {
            return String(format: "%.1f万", Double(self) / 10_000)
        }
        return String(self)
    }
}

extension String {
    /// 搜索结果的标题会带 `<em class="keyword">` 高亮标签，展示前去掉。
    var strippingHTMLTags: String {
        replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
