import Foundation

/// 统一日志出口。
///
/// 规则（强制）：只允许输出与凭证无关的内容。
/// - 禁止打印 URL 的查询串、请求头、Cookie、Token、响应体。
/// - 错误只打印类型与错误码，不打印 `localizedDescription`（可能携带请求细节）。
enum SafeLog {
    static func info(_ message: @autoclosure () -> String) {
        #if DEBUG
        print("[FavouriteBilibili] \(message())")
        #endif
    }

    static func error(_ error: Error) {
        #if DEBUG
        if let apiError = error as? APIError {
            print("[FavouriteBilibili] APIError: \(apiError.diagnosticLabel)")
        } else {
            print("[FavouriteBilibili] Error: \(String(describing: type(of: error)))")
        }
        #endif
    }
}
