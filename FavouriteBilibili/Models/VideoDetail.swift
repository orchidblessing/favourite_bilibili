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
