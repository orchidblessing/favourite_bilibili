import Foundation

/// 当前登录账号信息（`/x/web-interface/nav`）。
/// 未登录时接口仍返回 code 0，但 `isLogin` 为 false。
struct NavResponse: Decodable {
    let isLogin: Bool
    let mid: Int64?
    let uname: String?
    let face: String?
    let levelInfo: LevelInfo?
    /// WBI 签名素材，未登录时也可能返回。
    let wbiImg: WbiImg?

    struct LevelInfo: Decodable {
        let currentLevel: Int?
    }

    struct WbiImg: Decodable {
        let imgUrl: String?
        let subUrl: String?
    }

    var avatarURL: URL? {
        URL.bilibiliImage(face)
    }

    /// 可用签名素材是否齐全。
    var wbiMixin: String {
        WBI.mixinKey(imgURL: wbiImg?.imgUrl, subURL: wbiImg?.subUrl)
    }
}
