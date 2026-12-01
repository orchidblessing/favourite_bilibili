import Foundation

/// 网络层错误。
/// 注意：`api(message:)` 中的 message 来自服务端返回体，不含本地凭证；
/// 其余分支不携带任何请求细节，避免凭证随日志外泄。
enum APIError: LocalizedError {
    case invalidURL
    case invalidResponse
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
}
