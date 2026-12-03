import Foundation

/// 从播放页链接抓到的信息。抓不到就让用户手填，不阻塞添加流程。
struct AnimeMetadata {
    var title: String?
    var cover: String?
    var totalEpisodes: Int?
    var siteName: String?
    /// 给界面看的说明，例如「已从 B 站视频页抓取」。
    var sourceNote: String
}

enum AnimeMetadataError: LocalizedError {
    case invalidURL
    case emptyPage
    case network

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "链接格式不对，检查一下是否少了 https://"
        case .emptyPage:
            return "这个页面没读到标题，手动填一下吧"
        case .network:
            return "请求失败，可能是网络或站点拦截"
        }
    }
}

/// 追番用到的两个网络能力：
/// 1. 从链接抓标题 / 封面（B 站走公开接口，其它站点读 OpenGraph）；
/// 2. 检测链接是否还能打开。
///
/// 全部直连目标站点，没有中间服务器，也不带任何登录凭证。
final class AnimeMetadataService {
    static let shared = AnimeMetadataService()

    private let session: URLSession
    private let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    // MARK: - 抓取信息

    func fetch(from rawLink: String) async throws -> AnimeMetadata {
        let text = AnimeLink.normalize(rawLink)
        guard AnimeLink.url(from: text) != nil else { throw AnimeMetadataError.invalidURL }

        // B 站视频：BV 号直接查公开接口。
        if let bvid = Self.firstMatch(#"(BV[0-9A-Za-z]{10})"#, in: text),
           let metadata = try? await fetchBilibiliVideo(bvid: bvid) {
            return metadata
        }

        // B 站番剧：ep / ss 走 PGC 接口，能顺带拿到总集数。
        if let episodeID = Self.firstMatch(#"/ep(\d+)"#, in: text),
           let metadata = try? await fetchBilibiliSeason(episodeID: episodeID) {
            return metadata
        }
        if let seasonID = Self.firstMatch(#"/ss(\d+)"#, in: text),
           let metadata = try? await fetchBilibiliSeason(seasonID: seasonID) {
            return metadata
        }

        // 其它站点（AGE、蜜柑等）：读网页的 og:title / og:image。
        return try await fetchOpenGraph(text)
    }

    private func fetchBilibiliVideo(bvid: String) async throws -> AnimeMetadata {
        var components = URLComponents(string: "https://api.bilibili.com/x/web-interface/view")
        components?.queryItems = [URLQueryItem(name: "bvid", value: bvid)]
        guard let url = components?.url else { throw AnimeMetadataError.invalidURL }

        let json = try await getJSON(url)
        guard let data = json["data"] as? [String: Any],
              let title = data["title"] as? String,
              !title.isEmpty else {
            throw AnimeMetadataError.emptyPage
        }

        let note: String
        if let parts = data["videos"] as? Int, parts > 1 {
            note = "已从 B 站视频页抓取（\(parts) 个分P，总集数建议手动填）"
        } else {
            note = "已从 B 站视频页抓取"
        }

        return AnimeMetadata(
            title: title.strippingHTMLTags,
            cover: (data["pic"] as? String).map(Self.httpsify) ?? "",
            totalEpisodes: nil,
            siteName: "哔哩哔哩",
            sourceNote: note
        )
    }

    private func fetchBilibiliSeason(episodeID: String? = nil, seasonID: String? = nil) async throws -> AnimeMetadata {
        var components = URLComponents(string: "https://api.bilibili.com/pgc/view/web/season")
        if let episodeID {
            components?.queryItems = [URLQueryItem(name: "ep_id", value: episodeID)]
        } else if let seasonID {
            components?.queryItems = [URLQueryItem(name: "season_id", value: seasonID)]
        }
        guard let url = components?.url else { throw AnimeMetadataError.invalidURL }

        let json = try await getJSON(url)
        guard let result = json["result"] as? [String: Any],
              let title = result["title"] as? String,
              !title.isEmpty else {
            throw AnimeMetadataError.emptyPage
        }

        // `total` 有的季度返回，有的不返回，退回 episodes 数量。
        var total = result["total"] as? Int
        if total == nil, let episodes = result["episodes"] as? [Any] {
            total = episodes.count
        }

        return AnimeMetadata(
            title: title.strippingHTMLTags,
            cover: (result["cover"] as? String).map(Self.httpsify) ?? "",
            totalEpisodes: total,
            siteName: "哔哩哔哩",
            sourceNote: total.map { "已从 B 站番剧页抓取，共 \($0) 集" } ?? "已从 B 站番剧页抓取"
        )
    }

    private func fetchOpenGraph(_ rawLink: String) async throws -> AnimeMetadata {
        guard let url = AnimeLink.url(from: rawLink) else { throw AnimeMetadataError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AnimeMetadataError.network
        }

        guard let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            throw AnimeMetadataError.network
        }

        let html = String(data: Data(data.prefix(800_000)), encoding: .utf8) ?? ""
        guard !html.isEmpty else { throw AnimeMetadataError.emptyPage }

        let title = Self.metaContent(property: "og:title", in: html)
            ?? Self.metaContent(property: "twitter:title", in: html)
            ?? Self.titleTag(in: html)
        let image = Self.metaContent(property: "og:image", in: html)
            ?? Self.metaContent(property: "twitter:image", in: html)

        guard let title else { throw AnimeMetadataError.emptyPage }

        let cleanedTitle = title.decodedHTMLEntities
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTitle.isEmpty else { throw AnimeMetadataError.emptyPage }

        return AnimeMetadata(
            title: cleanedTitle,
            cover: image.map { Self.httpsify($0.decodedHTMLEntities) } ?? "",
            totalEpisodes: nil,
            siteName: AnimeLink.hostLabel(rawLink),
            sourceNote: "已读取网页标题，总集数请手动确认"
        )
    }

    private func getJSON(_ url: URL) async throws -> [String: Any] {
        // 这些也打的是 api.bilibili.com，跟首页 / 详情共用同一个账号，得一起排队。
        await RequestPacer.shared.wait()

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AnimeMetadataError.network
        }

        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AnimeMetadataError.network
        }
        return json
    }

    // MARK: - 链接检测

    /// 只看响应状态码，不解析内容。
    /// 403 / 429 这类多半是站点反爬，不能直接判死，返回 `.blocked` 让用户自己判断。
    func checkLinkState(_ rawLink: String) async -> AnimeLinkState {
        guard let url = AnimeLink.url(from: rawLink) else { return .unknown }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("bytes=0-2048", forHTTPHeaderField: "Range")
        request.timeoutInterval = 12

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .unknown }
            switch http.statusCode {
            case 200...399:
                return .alive
            case 404, 410:
                return .dead
            case 401, 403, 429, 451:
                return .blocked
            case 500...599:
                return .blocked
            default:
                return .unknown
            }
        } catch {
            return .unknown
        }
    }

    // MARK: - 站内播放路由

    /// av 号换 BV：详情页只认 bvid。
    func bvid(forAid aid: Int64) async throws -> String? {
        var components = URLComponents(string: "https://api.bilibili.com/x/web-interface/view")
        components?.queryItems = [URLQueryItem(name: "aid", value: String(aid))]
        guard let url = components?.url else { return nil }

        let json = try await getJSON(url)
        guard let data = json["data"] as? [String: Any] else { return nil }
        return data["bvid"] as? String
    }

    /// 跟一次跳转，用于 b23.tv 短链。
    func resolvedURL(_ url: URL) async -> URL? {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10

        guard let (_, response) = try? await session.data(for: request) else { return nil }
        return response.url
    }

    // MARK: - 小工具

    private static func httpsify(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("//") {
            text = "https:" + text
        } else if text.lowercased().hasPrefix("http://") {
            text = "https://" + String(text.dropFirst("http://".count))
        }
        return text
    }

    private static func firstMatch(_ pattern: String, in text: String, group: Int = 1) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > group,
              let resultRange = Range(match.range(at: group), in: text) else {
            return nil
        }
        return String(text[resultRange])
    }

    /// 从 `<meta property="og:title" content="...">` 这类标签里取 content。
    /// 属性顺序不固定，所以先匹配整段标签再取 content。
    private static func metaContent(property: String, in html: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: property)
        let pattern = #"<meta[^>]+(?:property|name)\s*=\s*["']\#(escaped)["'][^>]*>"#
        guard let tag = firstMatch(pattern, in: html, group: 0) else { return nil }
        return firstMatch(#"content\s*=\s*["']([^"']*)["']"#, in: tag)
    }

    private static func titleTag(in html: String) -> String? {
        firstMatch(#"<title[^>]*>([^<]*)</title>"#, in: html)
    }
}

/// 追番链接点开之后去哪。
enum AnimeOpenRoute {
    /// B 站视频页：走应用内的详情页 + 官方播放器，和首页关注流一致。
    case video(bvid: String)
    /// 其它站点（以及 B 站番剧 ep / ss 页）：应用内 Safari。
    case web(URL)
}

/// 把追番链接分成「站内能播」和「只能开网页」两类。
///
/// 番剧链接绝大多数是 B 站 BV 页，没必要绕去 Safari；只有外站才用应用内浏览器。
enum AnimeLinkRouter {
    static func route(for rawLink: String) async -> AnimeOpenRoute? {
        guard let url = AnimeLink.url(from: rawLink) else { return nil }

        if let bvid = AnimeLink.bvid(in: rawLink) {
            return .video(bvid: bvid)
        }

        if let aid = AnimeLink.aid(in: rawLink), let bvid = await resolvedBvid(forAid: aid) {
            return .video(bvid: bvid)
        }

        // b23.tv 短链：跟一次跳转再判断。
        if AnimeLink.isShortLink(url), let resolved = await AnimeMetadataService.shared.resolvedURL(url) {
            if let bvid = AnimeLink.bvid(in: resolved.absoluteString) {
                return .video(bvid: bvid)
            }
            if let aid = AnimeLink.aid(in: resolved.absoluteString), let bvid = await resolvedBvid(forAid: aid) {
                return .video(bvid: bvid)
            }
            return .web(resolved)
        }

        return .web(url)
    }

    private static func resolvedBvid(forAid aid: Int64) async -> String? {
        try? await AnimeMetadataService.shared.bvid(forAid: aid)
    }
}

extension String {
    /// 只处理最常见的实体，够抓标题用。
    var decodedHTMLEntities: String {
        var text = self
        let map = [
            "&amp;": "&",
            "&quot;": "\"",
            "&#39;": "'",
            "&apos;": "'",
            "&lt;": "<",
            "&gt;": ">",
            "&nbsp;": " "
        ]
        for (key, value) in map {
            text = text.replacingOccurrences(of: key, with: value)
        }
        return text
    }
}
