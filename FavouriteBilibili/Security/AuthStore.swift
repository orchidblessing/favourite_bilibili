import Foundation

enum LoginError: Error {
    case missingSession
}

/// 登录态的唯一来源。
///
/// 注意：这里刻意不使用 `@MainActor` 修饰整个类型，避免在 `App` 的
/// 属性初始化上下文里产生并发隔离冲突；所有 UI 属性的写入都显式切回主线程。
final class AuthStore: ObservableObject {
    @Published private(set) var isSignedIn: Bool = false
    @Published private(set) var displayName: String?
    @Published private(set) var avatarURL: URL?
    @Published private(set) var level: Int?
    @Published private(set) var isRefreshing: Bool = false

    init() {
        isSignedIn = CredentialStore.shared.hasCredentials
        if isSignedIn {
            Task { await refreshProfile() }
        }
    }

    /// 从登录 WebView 拿到的 Cookie 中提取凭证并落 Keychain。
    /// 只提取三项必要字段，其余 Cookie 一律丢弃。
    func apply(cookies: [HTTPCookie]) throws {
        func cookieValue(_ name: String) -> String? {
            cookies.first(where: { $0.name == name })?.value
        }

        guard let session = cookieValue("SESSDATA"), !session.isEmpty else {
            throw LoginError.missingSession
        }

        try CredentialStore.shared.store(
            session: session,
            csrf: cookieValue("bili_jct"),
            userId: cookieValue("DedeUserID")
        )

        isSignedIn = true
        Task { await refreshProfile() }
    }

    func signOut() {
        CredentialStore.shared.clear()
        isSignedIn = false
        displayName = nil
        avatarURL = nil
        level = nil
    }

    /// 拉取一次账号信息，用于确认凭证仍然有效（B 站登录态会过期）。
    func refreshProfile() async {
        guard CredentialStore.shared.hasCredentials else {
            await MainActor.run { self.isSignedIn = false }
            return
        }

        await MainActor.run { self.isRefreshing = true }

        do {
            let nav = try await APIClient.shared.fetch(.nav, as: NavResponse.self)
            let name = nav.uname
            let avatar = URL.bilibiliImage(nav.face)
            let level = nav.levelInfo?.currentLevel
            let signedIn = nav.isLogin

            await MainActor.run {
                self.isSignedIn = signedIn
                self.displayName = name
                self.avatarURL = avatar
                self.level = level
                self.isRefreshing = false
            }

            if !signedIn {
                CredentialStore.shared.clear()
            }
        } catch {
            SafeLog.error(error)
            // 网络失败不代表登录失效，保留本地状态，避免误清凭证。
            await MainActor.run { self.isRefreshing = false }
        }
    }
}
