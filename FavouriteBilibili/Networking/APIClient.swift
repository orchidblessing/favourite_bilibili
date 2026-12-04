import Foundation

/// B 站公开接口的统一响应外壳：`{ "code": 0, "message": "0", "data": ... }`
struct APIEnvelope<Payload: Decodable>: Decodable {
    let code: Int
    let message: String?
    let data: Payload?
}

final class APIClient {
    static let shared = APIClient()

    private let decoder: JSONDecoder

    private init() {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder
    }

    /// 发请求并解出 `data`。瞬时故障（超时 / 响应异常）会自动重试一次。
    func fetch<T: Decodable>(_ endpoint: BilibiliEndpoint, as type: T.Type) async throws -> T {
        let request = try endpoint.makeRequest(cookieHeader: CredentialStore.shared.cookieHeader)
        let data = try await send(request, retries: 1)

        let envelope: APIEnvelope<T>
        do {
            envelope = try decoder.decode(APIEnvelope<T>.self, from: data)
        } catch {
            // 刻意不打印响应体：可能包含用户相关信息。
            throw APIError.decodingFailed
        }

        guard envelope.code == 0 else {
            let error = APIError.api(code: envelope.code, message: envelope.message ?? "")
            // -101：本地还以为登录着，服务端已经不认了。广播出去让 AuthStore 复核 nav，
            // 否则用户会卡在「界面说已登录、请求全失败、又找不到登录按钮」的死角里。
            SessionExpiry.note(error)
            throw error
        }
        guard let payload = envelope.data else {
            throw APIError.emptyPayload
        }
        return payload
    }

    /// 统一出口：状态码校验 + 错误映射 + 退避重试。
    ///
    /// 每次尝试（含重试）都先过全局限速闸门：这里和 `FollowFeedService` 打的是同一个域名、
    /// 同一份 Cookie，必须共用一个速率，否则两条路径各跑各的，叠起来就是一串密集请求。
    private func send(_ request: URLRequest, retries: Int) async throws -> Data {
        var attempt = 0
        while true {
            await RequestPacer.shared.wait()

            do {
                let (data, response) = try await BiliSession.api.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw APIError.invalidResponse
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw APIError.httpStatus(http.statusCode)
                }
                return data
            } catch {
                let mapped = APIError.mapped(error)
                if mapped.isTransient, attempt < retries {
                    attempt += 1
                    // 退避 0.7s：给网络一次恢复机会，也不至于把风控惹得更凶。
                    try? await Task.sleep(nanoseconds: UInt64(0.7 * Double(attempt) * 1_000_000_000))
                    continue
                }
                throw mapped
            }
        }
    }
}
