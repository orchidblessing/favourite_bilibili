import Foundation

/// B 站公开接口的统一响应外壳：`{ "code": 0, "message": "0", "data": ... }`
struct APIEnvelope<Payload: Decodable>: Decodable {
    let code: Int
    let message: String?
    let data: Payload?
}

final class APIClient {
    static let shared = APIClient()

    private let session: URLSession
    private let decoder: JSONDecoder

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        // 不使用系统 Cookie 存储：凭证唯一来源是 Keychain，避免被自动写进 URLCache / CookieStorage。
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData

        session = URLSession(configuration: configuration)

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder
    }

    func fetch<T: Decodable>(_ endpoint: BilibiliEndpoint, as type: T.Type) async throws -> T {
        let request = try endpoint.makeRequest(cookieHeader: CredentialStore.shared.cookieHeader)

        let data: Data
        let response: URLResponse
        do {
            let result = try await session.data(for: request)
            data = result.0
            response = result.1
        } catch {
            throw APIError.invalidResponse
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.httpStatus(http.statusCode)
        }

        let envelope: APIEnvelope<T>
        do {
            envelope = try decoder.decode(APIEnvelope<T>.self, from: data)
        } catch {
            // 刻意不打印响应体：可能包含用户相关信息。
            throw APIError.decodingFailed
        }

        guard envelope.code == 0 else {
            throw APIError.api(code: envelope.code, message: envelope.message ?? "")
        }
        guard let payload = envelope.data else {
            throw APIError.emptyPayload
        }
        return payload
    }
}
