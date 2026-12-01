import Foundation

/// 仅覆盖 B 站网页端公开接口（无需签名、无需 App 私有 key）。
///
/// 合规红线：不包含任何付费课程 / 大会员专属内容的解密或解析端点，
/// 也不包含任何绕过鉴权的接口。登录态仅用于访问"用户本就有权访问"的内容。
enum BilibiliEndpoint {
    case recommendedFeed(page: Int)
    case videoDetail(bvid: String)
    case relatedVideos(bvid: String)
    case search(keyword: String, page: Int)
    case nav

    private static let apiHost = "https://api.bilibili.com"

    private static let userAgent = """
    Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1
    """

    var path: String {
        switch self {
        case .recommendedFeed:
            return "/x/web-interface/index/top/feed/rcmd"
        case .videoDetail:
            return "/x/web-interface/view"
        case .relatedVideos:
            return "/x/web-interface/archive/related"
        case .search:
            return "/x/web-interface/search/type"
        case .nav:
            return "/x/web-interface/nav"
        }
    }

    var queryItems: [URLQueryItem] {
        switch self {
        case .recommendedFeed(let page):
            return [
                URLQueryItem(name: "fresh_type", value: "3"),
                URLQueryItem(name: "ps", value: "20"),
                URLQueryItem(name: "fresh_idx", value: String(page)),
                URLQueryItem(name: "fresh_idx_1h", value: String(page)),
                URLQueryItem(name: "feed_version", value: "V8"),
                URLQueryItem(name: "homepage_ver", value: "1")
            ]
        case .videoDetail(let bvid), .relatedVideos(let bvid):
            return [URLQueryItem(name: "bvid", value: bvid)]
        case .search(let keyword, let page):
            return [
                URLQueryItem(name: "search_type", value: "video"),
                URLQueryItem(name: "keyword", value: keyword),
                URLQueryItem(name: "page", value: String(page))
            ]
        case .nav:
            return []
        }
    }

    /// 构造请求。`cookieHeader` 由 `CredentialStore` 在内存中提供，不落盘、不写日志。
    func makeRequest(cookieHeader: String?) throws -> URLRequest {
        var components = URLComponents(string: Self.apiHost + path)
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        guard let url = components?.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")

        if let cookieHeader {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        return request
    }
}
