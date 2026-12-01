import Foundation

/// 凭证的内存缓存 + Keychain 持久化。
///
/// 说明：
/// - 内存中只缓存拼接好的请求头字符串，进程结束即消失。
/// - 不提供任何形如 `dumpCredentials()` / `debugDescription` 的出口。
/// - 凭证只发往 B 站官方接口（见 `BilibiliEndpoint`），不存在任何第三方中转域名。
final class CredentialStore {
    static let shared = CredentialStore()

    enum Field: String, CaseIterable {
        case session = "credential.session"
        case csrf = "credential.csrf"
        case userId = "credential.uid"
    }

    private let lock = NSLock()
    private var cachedCookieHeader: String?
    private var isCacheLoaded = false

    private init() {}

    var hasCredentials: Bool {
        cookieHeader != nil
    }

    /// 用于 `Cookie` 请求头的拼接结果；`nil` 表示当前未登录。
    var cookieHeader: String? {
        lock.lock()
        defer { lock.unlock() }
        if !isCacheLoaded {
            cachedCookieHeader = Self.readCookieHeader()
            isCacheLoaded = true
        }
        return cachedCookieHeader
    }

    func store(session: String, csrf: String?, userId: String?) throws {
        try KeychainStore.set(session, for: Field.session.rawValue)

        if let csrf, !csrf.isEmpty {
            try KeychainStore.set(csrf, for: Field.csrf.rawValue)
        } else {
            KeychainStore.remove(Field.csrf.rawValue)
        }

        if let userId, !userId.isEmpty {
            try KeychainStore.set(userId, for: Field.userId.rawValue)
        } else {
            KeychainStore.remove(Field.userId.rawValue)
        }

        invalidateCache()
    }

    func clear() {
        Field.allCases.forEach { KeychainStore.remove($0.rawValue) }
        invalidateCache()
    }

    private func invalidateCache() {
        lock.lock()
        cachedCookieHeader = nil
        isCacheLoaded = false
        lock.unlock()
    }

    private static func readCookieHeader() -> String? {
        guard let session = KeychainStore.value(for: Field.session.rawValue), !session.isEmpty else {
            return nil
        }

        var parts = ["SESSDATA=\(session)"]
        if let csrf = KeychainStore.value(for: Field.csrf.rawValue), !csrf.isEmpty {
            parts.append("bili_jct=\(csrf)")
        }
        if let userId = KeychainStore.value(for: Field.userId.rawValue), !userId.isEmpty {
            parts.append("DedeUserID=\(userId)")
        }
        return parts.joined(separator: "; ")
    }
}
