import Combine
import Foundation

/// 登录态 / 多账号的唯一来源。
///
/// 注意：这里刻意不使用 `@MainActor` 修饰整个类型，避免在 `App` 的
/// 属性初始化上下文里产生并发隔离冲突；所有 UI 属性的写入都显式切回主线程。
final class AuthStore: ObservableObject {
    @Published private(set) var isSignedIn: Bool = false
    @Published private(set) var displayName: String?
    @Published private(set) var avatarURL: URL?
    @Published private(set) var level: Int?
    @Published private(set) var isRefreshing: Bool = false

    /// 本机所有已登录账号（当前账号排在最前，其余按加入时间）。
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var activeMid: Int64?

    /// 账号变化（登录 / 切换 / 退出）后自增，首页监听它决定是否重新拉取。
    @Published private(set) var accountVersion: Int = 0

    private let store = CredentialStore.shared

    /// 请求侧报「未登录 / -101」的订阅。只做复核，不直接改状态。
    private var sessionExpiryObserver: AnyCancellable?
    /// 上一次复核 nav 的时间。并发请求会同时报 -101，没有这道闸门就会连着打好几个 nav。
    private var lastSessionCheckAt = Date.distantPast
    private let sessionCheckCooldown: TimeInterval = 8

    init() {
        syncFromStore()
        observeSessionExpiry()
        if isSignedIn {
            Task { await refreshProfile() }
        }
    }

    var activeAccount: Account? {
        guard let mid = activeMid else { return nil }
        return accounts.first { $0.mid == mid }
    }

    /// 当前正在使用的 Cookie 头，供 ApiClient 使用。
    var cookieHeader: String? {
        store.cookieHeader
    }

    // MARK: - 登录

    /// 从登录 WebView 拿到的 Cookie 中提取凭证并落到该账号独立的 Keychain 项。
    ///
    /// 只提取四项必要字段：`SESSDATA`（凭证）、`bili_jct`（CSRF）、
    /// `DedeUserID`（mid）、`buvid3`（设备标识，能降低 space 接口被风控的概率）。
    func apply(cookies: [HTTPCookie]) throws {
        func value(_ name: String) -> String? {
            cookies.first(where: { $0.name == name })?.value
        }

        guard let session = value("SESSDATA"), !session.isEmpty else {
            throw LoginError.missingSession
        }

        _ = try store.store(
            session: session,
            csrf: value("bili_jct"),
            userId: value("DedeUserID"),
            buvid3: value("buvid3"),
            name: nil,
            avatar: nil,
            level: nil
        )

        reloadFromStore()
        bumpVersion()
        Task { await refreshProfile() }
    }

    // MARK: - 账号切换

    /// 切到另一个已保存的账号，原账号的登录态保留。
    func switchAccount(to mid: Int64) {
        guard mid != activeMid, accounts.contains(where: { $0.mid == mid }) else { return }
        store.setActive(mid)
        reloadFromStore()
        bumpVersion()
        Task { await refreshProfile() }
    }

    /// 退出某个账号；若它是当前账号，自动切到下一个已登录账号。
    func removeAccount(_ mid: Int64) {
        store.remove(mid)
        reloadFromStore()
        bumpVersion()
        if isSignedIn {
            Task { await refreshProfile() }
        }
    }

    /// 退出当前账号。
    func signOut() {
        guard let mid = activeMid else { return }
        removeAccount(mid)
    }

    func signOutAll() {
        store.clearAll()
        reloadFromStore()
        bumpVersion()
    }

    // MARK: - 会话失效

    /// 会话中途失效的出口。
    ///
    /// 背景：cookie 过期后首页只会报一句「登录状态已失效」，而 `isSignedIn` 还是 true ——
    /// 「我的」页仍是已登录、不出现登录按钮，用户只能绕「切换账号 → 添加账号」才能重新登录。
    ///
    /// 现在的链路：请求侧（`SessionExpiry.note`）广播 → 这里去复核一次 `nav` → nav 说未登录
    /// 就清掉**这一个**账号，`accountVersion` 一变，首页自动回到未登录引导。
    private func observeSessionExpiry() {
        sessionExpiryObserver = NotificationCenter.default
            .publisher(for: .sessionExpiredDetected)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.revalidateSessionIfNeeded()
            }
    }

    private func revalidateSessionIfNeeded() {
        guard isSignedIn, activeMid != nil else { return }
        guard Date().timeIntervalSince(lastSessionCheckAt) >= sessionCheckCooldown else { return }
        lastSessionCheckAt = Date()
        Task { await refreshProfile() }
    }

    // MARK: - 账号信息

    /// 拉一次 `nav`，确认当前凭证仍然有效并同步昵称 / 头像 / 等级。
    func refreshProfile() async {
        guard let mid = activeMid, store.cookieHeader(for: mid) != nil else {
            await MainActor.run { self.syncFromStore() }
            return
        }

        await MainActor.run { self.isRefreshing = true }

        do {
            let nav = try await APIClient.shared.fetch(.nav, as: NavResponse.self)

            if nav.isLogin {
                store.updateMetadata(
                    mid: mid,
                    name: nav.uname,
                    avatar: nav.face,
                    level: nav.levelInfo?.currentLevel
                )
                await MainActor.run {
                    self.syncFromStore()
                    self.isRefreshing = false
                }
            } else {
                // nav 明确说未登录：这份凭证已经失效，只清这一个账号。
                invalidate(mid)
            }
        } catch {
            SafeLog.error(error)
            // nav 自己就报 -101 / 未登录：结论和 `isLogin == false` 一样，不能当网络失败放过 ——
            // 否则账号会一直卡在「本地算登录、服务端不认」的状态里，永远没有出口。
            if SessionExpiry.matches(error) {
                invalidate(mid)
                return
            }
            // 网络失败不代表凭证失效，保留本地状态。
            await MainActor.run { self.isRefreshing = false }
        }
    }

    /// 清掉一个已经失效的账号：凭证、元数据、界面状态一起走，必要时自动切到下一个账号。
    private func invalidate(_ mid: Int64) {
        store.remove(mid)
        DispatchQueue.main.async {
            self.syncFromStore()
            self.isRefreshing = false
            self.accountVersion &+= 1
        }
    }

    /// 校验除当前账号外的其他账号是否还有效（切换前调用，成本可控）。
    // MARK: - 内部

    private func bumpVersion() {
        DispatchQueue.main.async {
            self.accountVersion &+= 1
        }
    }

    private func reloadFromStore() {
        let snapshot = store.accounts
        let active = store.activeMid
        let current = snapshot.first { $0.mid == active }

        DispatchQueue.main.async {
            self.accounts = snapshot
            self.activeMid = active
            self.isSignedIn = (active != nil)
            self.displayName = current?.name
            self.avatarURL = current?.avatarURL
            self.level = current?.level
        }
    }

    private func syncFromStore() {
        let snapshot = store.accounts
        let active = store.activeMid
        let current = snapshot.first { $0.mid == active }

        accounts = snapshot
        activeMid = active
        isSignedIn = (active != nil)
        displayName = current?.name
        avatarURL = current?.avatarURL
        level = current?.level
    }
}
