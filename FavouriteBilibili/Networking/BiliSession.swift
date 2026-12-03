import Foundation

/// 全项目唯一的会话与请求头入口。
///
/// 为什么要把这件事收到一处：
/// 之前 `APIClient` 用的是一份「禁用系统 Cookie 存储」的 `URLSession`，
/// 而 `FollowFeedService` / `RemoteImage` 直接用了 `URLSession.shared`（默认配置）。
/// 后果是 README 里「不让系统 Cookie 仓库参与」这条约定被绕过去了 —— 响应里的
/// `Set-Cookie` 会照常写进 `HTTPCookieStorage.shared`，缓存策略也各说各话。
/// 现在所有出站请求都从这里取 session 和 header，改一处就能全局生效。
enum BiliSession {

    /// 接口请求：不吃 URL 缓存（列表要新鲜），也不落 Cookie。
    static let api: URLSession = make(cachePolicy: .reloadIgnoringLocalCacheData)

    /// 图片请求：允许协议层缓存，但真正的落盘由 `ImageDiskCache` 管（按视频可精确清理）。
    static let image: URLSession = make(cachePolicy: .useProtocolCachePolicy)

    private static func make(cachePolicy: URLRequest.CachePolicy) -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = cachePolicy
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    /// 接口请求头。凭证只在内存里拼，不落盘、不写日志。
    static func request(_ url: URL, timeout: TimeInterval = 20) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue(BilibiliEndpoint.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        if let cookie = CredentialStore.shared.cookieHeader {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    /// 图片请求头：图床校验 Referer；不带 Cookie —— 凭证没必要发给 CDN。
    static func imageRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(BilibiliEndpoint.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        return request
    }
}
