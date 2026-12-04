import Foundation

extension Notification.Name {
    /// 任何请求发现「未登录 / 会话失效」时广播。
    ///
    /// 发广播的人只负责「报告症状」，不做判断：一次风控抖动、一个接口要求登录，
    /// 都会被报成未登录，直接清账号太粗暴。到底这份凭证还能不能用，由 `AuthStore`
    /// 拿 `nav` 复核后定论。
    static let sessionExpiredDetected = Notification.Name("FavouriteBilibili.sessionExpiredDetected")
}

/// 「这个错误是不是在说凭证失效」的统一判定。
///
/// 三条链路各有自己的错误类型：`APIError`（-101）、`FeedError.needLogin`、
/// `RelationError.needLogin`。界面文案、账号清理、播放页 Cookie 必须按同一口径处理，
/// 所以判定收在这一处，别在每个 catch 里各写一套。
enum SessionExpiry {
    static func matches(_ error: Error) -> Bool {
        if let apiError = error as? APIError {
            return apiError.indicatesSessionExpired
        }
        if case .needLogin? = (error as? FeedError) {
            return true
        }
        if case .needLogin? = (error as? RelationError) {
            return true
        }
        return false
    }

    /// 命中就广播一次，交给 `AuthStore` 复核。没命中什么都不做。
    ///
    /// 广播放到主队列：调用方多半在 async actor / 后台回调里，而订阅方要改 `@Published`。
    static func note(_ error: Error) {
        guard matches(error) else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .sessionExpiredDetected, object: nil)
        }
    }
}

/// 网络层错误。
/// 注意：`api(message:)` 中的 message 来自服务端返回体，不含本地凭证；
/// 其余分支不携带任何请求细节，避免凭证随日志外泄。
enum APIError: LocalizedError {
    case invalidURL
    case invalidResponse
    /// 设备离线 / 网络不可用。和超时分开，是为了给用户不同的下一步建议。
    case offline
    case timeout
    case httpStatus(Int)
    case api(code: Int, message: String)
    case emptyPayload
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "请求地址无效。"
        case .invalidResponse:
            return "服务器响应异常，请稍后重试。"
        case .offline:
            return "当前网络不可用，连上网络后再试。"
        case .timeout:
            return "请求超时，可能是网络较慢，稍后重试。"
        case .httpStatus(let code):
            return "网络请求失败（HTTP \(code)）。"
        case .api(let code, let message):
            let text = message.isEmpty ? "接口返回错误" : message
            return "\(text)（code \(code)）"
        case .emptyPayload:
            return "接口未返回数据。"
        case .decodingFailed:
            return "数据解析失败。"
        }
    }

    /// 仅用于日志的安全标签：只含错误种类与服务端 code，不含任何请求内容。
    var diagnosticLabel: String {
        switch self {
        case .invalidURL:
            return "invalidURL"
        case .invalidResponse:
            return "invalidResponse"
        case .offline:
            return "offline"
        case .timeout:
            return "timeout"
        case .httpStatus(let code):
            return "httpStatus(\(code))"
        case .api(let code, _):
            return "apiCode(\(code))"
        case .emptyPayload:
            return "emptyPayload"
        case .decodingFailed:
            return "decodingFailed"
        }
    }

    /// -101 未登录 / -400 请求错误，通常意味着需要重新登录。
    var indicatesSessionExpired: Bool {
        if case .api(let code, _) = self {
            return code == -101
        }
        return false
    }

    /// 值得原样重试一次的瞬时故障。
    /// 离线不重试 —— 没网时重试只会让用户多等一轮；超时和畸形响应重试一次通常就能过。
    var isTransient: Bool {
        switch self {
        case .timeout, .invalidResponse:
            return true
        default:
            return false
        }
    }

    /// 把底层 `URLError` 映射成可区分的业务错误。
    ///
    /// 之前 `catch { throw APIError.invalidResponse }` 把所有网络故障都压成一句话，
    /// 离线、超时、DNS 失败在界面上长得一模一样，用户没法判断该做什么。
    static func mapped(_ error: Error) -> APIError {
        if let apiError = error as? APIError {
            return apiError
        }
        guard let urlError = error as? URLError else {
            return .invalidResponse
        }
        switch urlError.code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .dataNotAllowed,
             .internationalRoamingOff,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed:
            return .offline
        case .timedOut:
            return .timeout
        default:
            return .invalidResponse
        }
    }
}
