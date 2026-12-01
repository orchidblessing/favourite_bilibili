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

    func cookieHeader(for mid: Int64) -> String? {
        lock.lock()
        if let cached = cookieCache[mid] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let session = KeychainStore.value(for: key(mid, "session")), !session.isEmpty else {
            return nil
        }

        var parts = ["SESSDATA=\(session)"]
        if let csrf = KeychainStore.value(for: key(mid, "csrf")), !csrf.isEmpty {
            parts.append("bili_jct=\(csrf)")
        }
        parts.append("DedeUserID=\(mid)")
        if let buvid3 = KeychainStore.value(for: key(mid, "buvid3")), !buvid3.isEmpty {
            parts.append("buvid3=\(buvid3)")
        }

        let header = parts.joined(separator: "; ")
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

        // 账户列表还在但 Keychain 被清（重装 App 等）：剔掉失效项。
        storedAccounts = storedAccounts.filter { account in
            guard let session = KeychainStore.value(for: key(account.mid, "session")) else { return false }
            return !session.isEmpty
        }
        if let active = storedActiveMid, !storedAccounts.contains(where: { $0.mid == active }) {
            storedActiveMid = storedAccounts.first?.mid
        }
    }
}
