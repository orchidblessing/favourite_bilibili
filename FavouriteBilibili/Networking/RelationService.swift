import Foundation

/// 一个 UP 主与当前账号的关注关系。
///
/// B 站把「关不关注」和「归到哪个分组」放在同一个接口里：
/// - `attribute`：0 未关注 / 2 已关注 / 6 互相关注（4 是「悄悄关注」，同样算关注）；
/// - `tag`：所属分组的 tagid 列表。产品口径是「一个 UP 只归一个分组」，所以只取第一个。
struct RelationState: Equatable {
    let mid: Int64
    let attribute: Int
    let tagIds: [Int64]

    var isFollowing: Bool {
        attribute == 2 || attribute == 4 || attribute == 6
    }

    /// 互相关注：界面暂时和「已关注」同款，只用于文案判断。
    var isMutual: Bool { attribute == 6 }

    /// 归属分组；nil / 0 表示「默认分组」（不细分）。
    var primaryTagId: Int64? {
        guard let first = tagIds.first, first > 0 else { return nil }
        return first
    }
}

/// 关注关系的错误。写接口失败必须让用户看见并且能重试 —— 静默失败会让人以为关注上了。
enum RelationError: LocalizedError {
    /// 没登录（没账号，或服务端 -101）。
    case needLogin
    /// 登录时没抓到 `bili_jct`：这份凭证做不了写操作，只能重新登录一次。
    case missingCSRF
    case riskControl

    var errorDescription: String? {
        switch self {
        case .needLogin:
            return "关注需要先登录。到「我的」用 B 站账号扫码登录后再试。"
        case .missingCSRF:
            return "这个账号的登录信息不完整（缺 csrf），退出后重新登录一次就能关注了。"
        case .riskControl:
            return "B 站风控拦了一下，等一分钟再点一次。"
        }
    }
}

/// 关注关系服务：读 `/x/relation`，写 `/x/relation/modify`。
///
/// 这是 App 里**第一个写接口**，所以比只读链路多守两条：
/// - 失败一定抛出来，由界面给可重试的提示，不静默吞掉；
/// - 写操作是幂等的（重复关注只是改分组、重复取关仍是未关注），所以瞬时故障照常重试一次。
///
/// 一个 UP 同一时间只归一个分组：换分组走 `act=1` 带新的 `tagid`，和 B 站网页端一致。
actor RelationService {
    static let shared = RelationService()

    /// 关系状态缓存。详情页来回开关、相关推荐连着切同一位 UP 时，没必要每次都打一遍。
    /// 只缓存 2 分钟，且写操作后立刻用服务端返回值覆盖。
    private let cacheTTL: TimeInterval = 120
    private var cache: [Int64: (state: RelationState, at: Date)] = [:]
    /// 缓存是按账号算的：切账号后同一个 UP 的关注态可能完全不同，必须整块作废。
    private var cacheMid: Int64?
    /// 被风控后的静默期。和关注流一样只延不缩：-352 是会升级的，被拦之后接着打，
    /// 处罚时长和范围都会变大 —— 写接口尤其不能靠用户连点来「碰运气」。
    private var blockedUntil = Date.distantPast
    private let riskCooldown: TimeInterval = 60

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    // MARK: - 读

    /// 拉某个 UP 的关注态。`force` 为真时绕过本地缓存（写操作之后要用）。
    func state(mid: Int64, force: Bool = false) async throws -> RelationState {
        guard mid > 0 else { throw APIError.invalidURL }
        guard let active = CredentialStore.shared.activeMid else { throw RelationError.needLogin }
        syncCacheAccount(active)

        if !force, let hit = cache[mid], Date().timeIntervalSince(hit.at) < cacheTTL {
            return hit.state
        }

        guard let url = URL(string: BilibiliEndpoint.apiHost + "/x/relation?fid=\(mid)") else {
            throw APIError.invalidURL
        }
        let payload: RelationPayload = try await get(url, as: RelationPayload.self)
        // 个别情况下 `mid` 会缺字段或返回 0，这时用请求里的 fid，别把 0 当成 UP。
        let reportedMid = payload.mid ?? 0
        let state = RelationState(
            mid: reportedMid > 0 ? reportedMid : mid,
            attribute: payload.attribute ?? 0,
            tagIds: payload.tag ?? []
        )
        cache[mid] = (state: state, at: Date())
        return state
    }

    // MARK: - 写

    /// 关注 / 换分组。`tagId` 为 nil 表示留在「默认分组」。
    func follow(mid: Int64, tagId: Int64?) async throws -> RelationState {
        var form = ["fid": String(mid), "act": "1", "re_src": "11"]
        if let tagId, tagId > 0 {
            form["tagid"] = String(tagId)
        }
        try await modify(form)
        // 写已经成功了（code 0），后面这次读只是把服务端结果同步回来。
        // 读失败不该让用户以为关注失败，所以退回按这次操作推算的状态；下一次读会自我纠正。
        let fallback = RelationState(mid: mid, attribute: 2, tagIds: tagId.map { [$0] } ?? [])
        return (try? await state(mid: mid, force: true)) ?? fallback
    }

    /// 取关。只掉关注，不动分组归属 —— 再关注一次还能回到原来的分组里。
    func unfollow(mid: Int64) async throws -> RelationState {
        let form = ["fid": String(mid), "act": "2", "re_src": "11"]
        try await modify(form)
        let fallback = RelationState(mid: mid, attribute: 0, tagIds: [])
        return (try? await state(mid: mid, force: true)) ?? fallback
    }

    private func modify(_ form: [String: String]) async throws {
        guard let active = CredentialStore.shared.activeMid else { throw RelationError.needLogin }
        guard let csrf = CredentialStore.shared.csrfToken else { throw RelationError.missingCSRF }
        syncCacheAccount(active)

        var fields = form
        fields["csrf"] = csrf

        guard let url = URL(string: BilibiliEndpoint.apiHost + "/x/relation/modify") else {
            throw APIError.invalidURL
        }
        let request = BiliSession.formPost(url, fields: fields)
        let data = try await send(request)

        let envelope: ModifyEnvelope
        do {
            envelope = try decoder.decode(ModifyEnvelope.self, from: data)
        } catch {
            throw APIError.decodingFailed
        }
        guard envelope.code == 0 else {
            throw mapError(code: envelope.code, message: envelope.message)
        }
        // 结构变了就作废本地缓存，下一次读重新问服务端。
        cache.removeAll()
    }

    // MARK: - 网络

    /// 换了账号就把缓存整块丢掉：同一个 UP 在 A 账号关注、在 B 账号没关注，混着用会显示错状态。
    private func syncCacheAccount(_ mid: Int64) {
        guard cacheMid != mid else { return }
        cacheMid = mid
        cache.removeAll()
    }

    private func get<T: Decodable>(_ url: URL, as type: T.Type) async throws -> T {
        let data = try await send(BiliSession.request(url))

        let envelope: RelationEnvelope<T>
        do {
            envelope = try decoder.decode(RelationEnvelope<T>.self, from: data)
        } catch {
            throw APIError.decodingFailed
        }
        guard envelope.code == 0 else {
            throw mapError(code: envelope.code, message: envelope.message)
        }
        guard let payload = envelope.data else {
            throw APIError.emptyPayload
        }
        return payload
    }

    /// 统一出口：限速 → 状态码校验 → 瞬时故障退避重试一次。
    ///
    /// 限速用的是全站同一个 `RequestPacer`：详情页刚打完详情 + 相关推荐，紧接着点关注，
    /// 如果两条链路各跑各的，就会在风控眼里连成一片密集请求。
    private func send(_ request: URLRequest) async throws -> Data {
        var attempt = 0
        while true {
            // 静默期内一个包都不发，连读也先停：这时候继续问只会让风控更严。
            guard Date() >= blockedUntil else { throw RelationError.riskControl }
            await RequestPacer.shared.wait()

            do {
                let (data, response) = try await BiliSession.api.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw APIError.invalidResponse
                }
                // 412 是风控的硬信号，重试只会加重，直接按风控报并进静默期。
                if http.statusCode == 412 {
                    enterRiskCooldown()
                    throw RelationError.riskControl
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw APIError.httpStatus(http.statusCode)
                }
                return data
            } catch {
                let mapped = APIError.mapped(error)
                if mapped.isTransient, attempt < 1 {
                    attempt += 1
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    continue
                }
                if let relationError = error as? RelationError {
                    throw relationError
                }
                throw mapped
            }
        }
    }

    private func mapError(code: Int, message: String?) -> Error {
        switch code {
        case -101:
            // 写接口报未登录：广播出去让 AuthStore 复核，别让用户对着「已关注」的假状态反复点。
            SessionExpiry.note(RelationError.needLogin)
            return RelationError.needLogin
        case -352, -412, -403:
            enterRiskCooldown()
            return RelationError.riskControl
        default:
            return APIError.api(code: code, message: message ?? "")
        }
    }

    /// 进静默期。只延不缩：已经在冷静期里就取更晚的那个。
    private func enterRiskCooldown() {
        let until = Date().addingTimeInterval(riskCooldown)
        if until > blockedUntil {
            blockedUntil = until
        }
    }

    // MARK: - 接口结构

    private struct RelationPayload: Decodable {
        let mid: Int64?
        let attribute: Int?
        /// 分组 id 列表。历史上有时给 `[Int]` 有时给 `null`，缺字段按「默认分组」处理。
        let tag: [Int64]?

        private enum CodingKeys: String, CodingKey {
            case mid, attribute, tag
        }
    }

    /// `/x/relation/modify` 只关心 code / message：`data` 有时是 `{}`，有时是 `null`。
    private struct ModifyEnvelope: Decodable {
        let code: Int
        let message: String?
    }

    private struct RelationEnvelope<T: Decodable>: Decodable {
        let code: Int
        let message: String?
        let data: T?
    }
}
