import Foundation
import CryptoKit

/// B 站 WBI 签名（`/x/space/wbi/arc/search` 等接口从 2023 年起必须带签名）。
///
/// 流程：`nav` 里 `wbi_img` 的两张图名按固定 64 位表重排，取前 32 位当 mixinKey；
/// 参数按 key 排序、去掉 `!'()*`、拼 `wts` 后追加 mixinKey 求 md5，得到 `w_rid`。
///
/// 这里只放纯函数，mixinKey 的缓存交给 `FollowFeedService`（actor 隔离，避免并发写）。
enum WBI {
    /// 固定的 64 位置换表。
    static let table: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41,
        13, 37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34,
        44, 52
    ]

    /// 从 `img_url` / `sub_url` 推导 mixinKey。
    static func mixinKey(imgURL: String?, subURL: String?) -> String {
        let origin = fileName(imgURL) + fileName(subURL)
        let characters = Array(origin)
        guard characters.count >= 64 else { return "" }

        let picked = table.compactMap { index -> Character? in
            index < characters.count ? characters[index] : nil
        }
        return String(picked.prefix(32))
    }

    /// 生成已编码好的查询串（含 `wts` / `w_rid`）。
    static func signedQuery(_ params: [String: String], mixin: String?) -> String {
        var all = params
        all["wts"] = String(Int(Date().timeIntervalSince1970))

        let query = all.keys.sorted().map { key -> String in
            let value = (all[key] ?? "").filter { !"!'()*".contains($0) }
            return escape(key) + "=" + escape(value)
        }.joined(separator: "&")

        guard let mixin, !mixin.isEmpty else { return query }
        return query + "&w_rid=" + md5Hex(query + mixin)
    }

    /// 等价于 JS 的 `encodeURIComponent`（已剔除 `!'()*`）。
    static func escape(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private static func fileName(_ url: String?) -> String {
        guard var name = url, !name.isEmpty else { return "" }
        if let slash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: slash)...])
        }
        if let dot = name.lastIndex(of: ".") {
            name = String(name[..<dot])
        }
        return name
    }

    private static func md5Hex(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
