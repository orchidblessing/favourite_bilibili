import Foundation

/// 当前登录账号信息（`/x/web-interface/nav`）。
/// 未登录时接口仍返回 code 0，但 `isLogin` 为 false。
struct NavResponse: Decodable {
    let isLogin: Bool
    let mid: Int64?
    let uname: String?
    let face: String?
    let levelInfo: LevelInfo?

    struct LevelInfo: Decodable {
        let currentLevel: Int?
    }

    var avatarURL: URL? {
        URL.bilibiliImage(face)
    }
}
