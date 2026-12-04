import Foundation

enum LoginError: Error {
    case missingSession
    case missingUserId
}

/// 多账号凭证仓库。
///
/// 设计：
/// - **每个账号一组独立的 Keychain 项**：`credential.<mid>.session / csrf / uid / buvid3`。
///   切换账号只改「当前用哪一份」，不销毁其他账号，所以来回切不用重新扫码。
/// - 账号元数据（昵称、头像、等级）存 UserDefaults，**不含任何凭证**。
/// - 内存里只缓存拼接好的 Cookie 头字符串，进程结束即消失；不提供任何导出接口。
/// - 所有请求只发往 B 站官方接口，不存在第三方中转。
final class CredentialStore {
    static let shared = CredentialStore()

    private let lock = NSLock()
    private var cookieCache: [Int64: String] = [:]
    private var storedAccounts: [Account] = []
    private var storedActiveMid: Int64?

    private let defaults = UserDefaults.standard
    private enum DefaultsKey {
        static let accounts = "accounts.v1"
        static let activeMid = "accounts.activeMid"
    }

    /// v1.0 的单账号存储：固定 key，只存一份凭证。
    /// v1.1 改成按 mid 分 key 后，这些旧条目必须迁移，否则升级上来会显示未登录。
    private enum LegacyKey {
        static let session = "credential.session"
        static let csrf = "credential.csrf"
        static let userId = "credential.uid"
    }

    private init() {
        load()
    }

    // MARK: - 读取

    var accounts: [Account] {
        lock.lock()
        defer { lock.unlock() }
        return storedAccounts
    }

    var activeMid: Int64? {
        lock.lock()
        defer { lock.unlock() }
        return storedActiveMid
    }

    /// 当前账号的 DedeUserID（部分接口要它当 `vmid`）。
    var activeUserId: Int64? { activeMid }

    /// 当前账号的 Cookie 头；`nil` 表示未登录。
    var cookieHeader: String? {
        guard let mid = activeMid else { return nil }
        return cookieHeader(for: mid)
    }

    /// 当前账号的 csrf（`bili_jct`）。
    ///
    /// 写接口（关注 / 取关）要把它作为**表单字段**提交，光带在 Cookie 里不够。
    /// 早期版本登录时可能没抓到 `bili_jct`，这时返回 nil，由调用方提示「重新登录一次」。
    var csrfToken: String? {
        guard let mid = activeMid else { return nil }
        guard let value = KeychainStore.value(for: key(mid, "csrf")), !value.isEmpty else {
            return nil
        }
        return value
    }

    /// 某个账号的 Cookie 键值对。
    ///
    /// `cookieHeader` 是给 `URLRequest` 用的（拼成一整串）；播放页的 WebView 则要把 Cookie
    /// 一条条写进它自己的 Cookie 仓 —— 那是两套接口，但读的还是同一份凭证。
    /// 没有 `SESSDATA` 就是未登录，返回空数组。
    func cookiePairs(for mid: Int64) -> [(name: String, value: String)] {
        guard mid > 0 else { return [] }
        guard let session = KeychainStore.value(for: key(mid, "session")), !session.isEmpty else {
            return []
        }

        var pairs: [(name: String, value: String)] = [(name: "SESSDATA", value: session)]
        if let csrf = KeychainStore.value(for: key(mid, "csrf")), !csrf.isEmpty {
            pairs.append((name: "bili_jct", value: csrf))
        }
        pairs.append((name: "DedeUserID", value: String(mid)))
        if let buvid3 = KeychainStore.value(for: key(mid, "buvid3")), !buvid3.isEmpty {
            pairs.append((name: "buvid3", value: buvid3))
        }
        return pairs
    }

    func cookieHeader(for mid: Int64) -> String? {
        lock.lock()
        if let cached = cookieCache[mid] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        // 两处读同一份凭证：改成从 `cookiePairs` 拼，避免以后加字段时只改了一边。
        let pairs = cookiePairs(for: mid)
        guard !pairs.isEmpty else { return nil }

        let header = pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        lock.lock()
        cookieCache[mid] = header
        lock.unlock()
        return header
    }

    func account(for mid: Int64) -> Account? {
        accounts.first { $0.mid == mid }
    }

    // MARK: - 写入

    /// 登录成功后落库，并把该账号设为当前账号。
    @discardableResult
    func store(
        session: String,
        csrf: String?,
        userId: String?,
        buvid3: String?,
        name: String?,
        avatar: String?,
        level: Int?
    ) throws -> Int64 {
        guard !session.isEmpty else { throw LoginError.missingSession }
        guard let uidText = userId, let mid = Int64(uidText), mid > 0 else {
            throw LoginError.missingUserId
        }

        try KeychainStore.set(session, for: key(mid, "session"))

        if let csrf, !csrf.isEmpty {
            try KeychainStore.set(csrf, for: key(mid, "csrf"))
        } else {
            KeychainStore.remove(key(mid, "csrf"))
        }

        if let buvid3, !buvid3.isEmpty {
            try KeychainStore.set(buvid3, for: key(mid, "buvid3"))
        }

        lock.lock()
        cookieCache.removeValue(forKey: mid)
        if let index = storedAccounts.firstIndex(where: { $0.mid == mid }) {
            storedAccounts[index].name = name ?? storedAccounts[index].name
            storedAccounts[index].avatar = avatar ?? storedAccounts[index].avatar
            storedAccounts[index].level = level ?? storedAccounts[index].level
        } else {
            storedAccounts.append(
                Account(
                    mid: mid,
                    name: name ?? "B 站账号",
                    avatar: avatar,
                    level: level,
                    addedAt: Date()
                )
            )
        }
        storedActiveMid = mid
        lock.unlock()

        persist()
        return mid
    }

    /// 只更新昵称 / 头像 / 等级，不动凭证。
    func updateMetadata(mid: Int64, name: String?, avatar: String?, level: Int?) {
        lock.lock()
        guard let index = storedAccounts.firstIndex(where: { $0.mid == mid }) else {
            lock.unlock()
            return
        }
        if let name, !name.isEmpty { storedAccounts[index].name = name }
        if let avatar, !avatar.isEmpty { storedAccounts[index].avatar = avatar }
        if let level { storedAccounts[index].level = level }
        lock.unlock()

        persist()
    }

    /// 切换当前账号：只换指针，不碰 Keychain 里的其他账号。
    func setActive(_ mid: Int64) {
        lock.lock()
        guard storedAccounts.contains(where: { $0.mid == mid }) else {
            lock.unlock()
            return
        }
        storedActiveMid = mid
        lock.unlock()
        persist()
    }

    /// 退出「某个」账号：只删该 mid 的凭证；若它是当前账号，自动切到剩下的第一个。
    @discardableResult
    func remove(_ mid: Int64) -> Int64? {
        KeychainStore.remove(key(mid, "session"))
        KeychainStore.remove(key(mid, "csrf"))
        KeychainStore.remove(key(mid, "uid"))
        KeychainStore.remove(key(mid, "buvid3"))

        lock.lock()
        cookieCache.removeValue(forKey: mid)
        storedAccounts.removeAll { $0.mid == mid }
        if storedActiveMid == mid {
            storedActiveMid = storedAccounts.first?.mid
        }
        let next = storedActiveMid
        lock.unlock()

        persist()
        return next
    }

    func clearAll() {
        for account in accounts {
            KeychainStore.remove(key(account.mid, "session"))
            KeychainStore.remove(key(account.mid, "csrf"))
            KeychainStore.remove(key(account.mid, "uid"))
            KeychainStore.remove(key(account.mid, "buvid3"))
        }
        lock.lock()
        cookieCache.removeAll()
        storedAccounts.removeAll()
        storedActiveMid = nil
        lock.unlock()
        persist()
    }

    // MARK: - 持久化（仅元数据）

    private func key(_ mid: Int64, _ field: String) -> String {
        "credential.\(mid).\(field)"
    }

    private func persist() {
        lock.lock()
        let snapshot = storedAccounts
        let active = storedActiveMid
        lock.unlock()

        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: DefaultsKey.accounts)
        }
        if let active {
            defaults.set(String(active), forKey: DefaultsKey.activeMid)
        } else {
            defaults.removeObject(forKey: DefaultsKey.activeMid)
        }
    }

    private func load() {
        if let data = defaults.data(forKey: DefaultsKey.accounts),
           let decoded = try? JSONDecoder().decode([Account].self, from: data) {
            storedAccounts = decoded
        }

        if let text = defaults.string(forKey: DefaultsKey.activeMid), let mid = Int64(text) {
            storedActiveMid = mid
        }

        // ① 从 v1.0 升级：把固定 key 上的凭证搬到 credential.<mid>.xxx
        migrateLegacySingleAccountIfNeeded()

        // ② 元数据丢了但 Keychain 还在：用条目名反推账号，避免「重装 / 数据被清」就掉登录
        recoverAccountsFromKeychainIfNeeded()

        // ③ 账户列表还在但 Keychain 被清（重装 App 等）：剔掉失效项。
        storedAccounts = storedAccounts.filter { account in
            guard let session = KeychainStore.value(for: key(account.mid, "session")) else { return false }
            return !session.isEmpty
        }
        if let active = storedActiveMid, !storedAccounts.contains(where: { $0.mid == active }) {
            storedActiveMid = storedAccounts.first?.mid
        }
    }

    /// v1.0 → v1.1 的一次性迁移。
    ///
    /// 旧版只存一个账号，且 key 是固定的 `credential.session`；新版按 mid 分 key。
    /// 迁移成功后删掉旧 key —— 否则用户在新版「退出登录」后，下次启动又会被旧凭证登回来。
    private func migrateLegacySingleAccountIfNeeded() {
        guard let session = KeychainStore.value(for: LegacyKey.session), !session.isEmpty else { return }

        // 新版已经有账号了（用户在 v1.1 上重新登录过）：旧凭证是多余的一份，直接清掉。
        guard storedAccounts.isEmpty else {
            removeLegacyCredential()
            return
        }

        // 旧版登录时没拿到 DedeUserID，无法归到具体账号；保留旧条目，不做破坏性处理。
        guard let uidText = KeychainStore.value(for: LegacyKey.userId),
              let mid = Int64(uidText), mid > 0 else {
            return
        }

        try? KeychainStore.set(session, for: key(mid, "session"))
        if let csrf = KeychainStore.value(for: LegacyKey.csrf), !csrf.isEmpty {
            try? KeychainStore.set(csrf, for: key(mid, "csrf"))
        }

        // 昵称 / 头像 / 等级留空，启动后 refreshProfile 会用 nav 接口补齐。
        storedAccounts = [
            Account(mid: mid, name: "B 站账号", avatar: nil, level: nil, addedAt: Date())
        ]
        storedActiveMid = mid
        removeLegacyCredential()
        persist()
    }

    private func removeLegacyCredential() {
        KeychainStore.remove(LegacyKey.session)
        KeychainStore.remove(LegacyKey.csrf)
        KeychainStore.remove(LegacyKey.userId)
    }

    /// 账号元数据（UserDefaults）没了，但 Keychain 里还留着 `credential.<mid>.session` 时，
    /// 据此把账号列表重建出来。Keychain 条目不会随 App 删除而清空，所以「卸载重装」也能恢复。
    private func recoverAccountsFromKeychainIfNeeded() {
        guard storedAccounts.isEmpty else { return }

        var mids: [Int64] = []
        for name in KeychainStore.accountNames() {
            let parts = name.split(separator: ".")
            guard parts.count == 3, parts[2] == "session",
                  let mid = Int64(parts[1]), mid > 0 else { continue }
            if !mids.contains(mid) { mids.append(mid) }
        }
        guard !mids.isEmpty else { return }

        storedAccounts = mids.sorted().map {
            Account(mid: $0, name: "B 站账号", avatar: nil, level: nil, addedAt: Date())
        }
        storedActiveMid = storedAccounts.first?.mid
        persist()
    }
}
