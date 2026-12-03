import Foundation

/// 视频详情（`/x/web-interface/view`）。
///
/// `Codable` 是为了能整条落进 `VideoCache`：再次打开时先用本地详情渲染，
/// 网络回来再覆盖，断网也能看到标题、简介和 UP 信息。
struct VideoDetail: Codable {
    let bvid: String
    let aid: Int64
    let title: String
    let pic: String?
    let desc: String?
    let duration: Int?
    let pubdate: Int?
    let owner: Owner
    let stat: Stat

    struct Owner: Codable {
        let mid: Int64
        let name: String
        let face: String?
    }

    struct Stat: Codable {
        let view: Int?
        let danmaku: Int?
        let reply: Int?
        let favorite: Int?
        let coin: Int?
        let share: Int?
        let like: Int?
    }

    var coverURL: URL? {
        URL.bilibiliImage(pic)
    }

    var publishDateText: String? {
        guard let pubdate else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(pubdate)))
    }

    var durationText: String? {
        guard let duration else { return nil }
        let minutes = duration / 60
        let seconds = duration % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

/// 详情页「相关推荐」的条目（`/x/web-interface/archive/related`）。
///
/// 字段一律可选：这个接口偶尔会混进直播 / 番剧卡片，个别缺字段不该让整块推荐都解不出来。
struct RelatedVideo: Decodable {
    let bvid: String?
    let title: String?
    let pic: String?
    let duration: Int?
    let owner: Owner?
    let stat: Stat?

    struct Owner: Decodable {
        let name: String?
    }

    struct Stat: Decodable {
        let view: Int?
    }

    var summary: VideoSummary? {
        guard let bvid, !bvid.isEmpty else { return nil }
        return VideoSummary(
            bvid: bvid,
            title: (title ?? "无标题").strippingHTMLTags,
            coverURL: URL.bilibiliImage(pic),
            ownerName: owner?.name ?? "",
            viewCount: stat?.view,
            durationText: duration.map { String(format: "%d:%02d", $0 / 60, $0 % 60) }
        )
    }
}
