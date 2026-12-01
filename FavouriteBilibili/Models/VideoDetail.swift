import Foundation

/// 视频详情（`/x/web-interface/view`）。
struct VideoDetail: Decodable {
    let bvid: String
    let aid: Int64
    let title: String
    let pic: String?
    let desc: String?
    let duration: Int?
    let pubdate: Int?
    let owner: Owner
    let stat: Stat

    struct Owner: Decodable {
        let mid: Int64
        let name: String
        let face: String?
    }

    struct Stat: Decodable {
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
