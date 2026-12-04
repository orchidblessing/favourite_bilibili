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

    /// 写接口（表单 POST）。头与前两个保持一字不差：UA / Referer / Cookie 只有这一处定义，
    /// 别再为某个接口单独拼一份 —— 之前 Origin 那类差异就是这么漏出去的。
    ///
    /// 注意：**不要**补 `Origin`。项目里已实测带 Origin 会被判成非浏览器请求
    /// （`nav` 直接 -101），写接口同样不该冒这个险。
    static func formPost(_ url: URL, fields: [String: String], timeout: TimeInterval = 20) -> URLRequest {
        // 显式写 `Self.`：下面这个局部变量也叫 request，裸写会撞上「用它自己的初始值」。
        var request = Self.request(url, timeout: timeout)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded; charset=UTF-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = formEncoded(fields).data(using: .utf8)
        return request
    }

    /// 表单编码：key 排序后拼接，只保留 RFC 3986 的 unreserved 字符。
    /// 用固定的字符集而不是 `.urlQueryAllowed`：后者不转义 `&` 与 `=`，值里带一个就串字段。
    static func formEncoded(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields
            .sorted { $0.key < $1.key }
            .map { key, value in
                let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(encodedKey)=\(encodedValue)"
            }
            .joined(separator: "&")
    }
}

/// 全局 API 限速闸门。
///
/// 为什么要有这一层：之前只有 `FollowFeedService` 内部维护了一份节流状态，
/// 而 `APIClient`（nav / 视频详情 / 相关推荐）直接走 `BiliSession.api`，完全绕过它。
/// 于是一进详情页可能同时飞出去「详情 + 相关推荐」，再叠上首页正在补的 6 个 space 请求，
/// 短时间内打出一串密集请求 —— 这正是 B 站 -352 / -412 最容易触发的情形。
///
/// 现在所有发往 `api.bilibili.com` 的请求都先过这里：任意两次请求的**发起时刻**至少间隔
/// `minInterval`，全局限流而不是按调用方各自限流。图片走图床 CDN，不经过这里。
actor RequestPacer {
    static let shared = RequestPacer()

    private let minInterval: TimeInterval = 0.4
    private var lastRequestAt = Date.distantPast

    /// 预约一个发送档位并等待到点。
    ///
    /// 先「占位」再睡：actor 是可重入的，若等睡醒才写 `lastRequestAt`，
    /// 两个并发调用会算出同一个间隔、同时睡、同时发出去，等于没限速。
    func wait() async {
        let now = Date()
        let earliest = lastRequestAt.addingTimeInterval(minInterval)
        let fireAt = max(now, earliest)
        lastRequestAt = fireAt

        let delay = fireAt.timeIntervalSince(now)
        if delay > 0 {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }
}
