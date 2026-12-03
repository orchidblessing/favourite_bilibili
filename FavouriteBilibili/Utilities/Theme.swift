import SwiftUI
import UIKit

/// 全项目共用的颜色。之前同一个 B 站粉散在 6 个文件里各写一遍，
/// 调色得全局搜索，而且很容易改漏一处。
enum Theme {
    /// B 站粉。
    static let accent = Color(red: 0.98, green: 0.45, blue: 0.60)
    static let accentSoft = Color(red: 1.0, green: 0.79, blue: 0.85)
    static let accentInk = Color(red: 0.16, green: 0.04, blue: 0.07)

    /// 等级徽章的金色。
    static let levelGold = Color(red: 0.75, green: 0.55, blue: 0.15)
    static let levelGoldStroke = Color(red: 0.85, green: 0.68, blue: 0.3)

    /// 账号卡渐变右端的冷色，和粉色搭一起不至于太腻。
    static let cool = Color(red: 0.30, green: 0.76, blue: 1.0)

    /// 退出登录：柔和的珊瑚红，只用在文字上，不做实心红底。
    static let signOut = Color(red: 1.0, green: 0.48, blue: 0.54)

    /// 链接检测状态。
    static let linkAlive = Color(red: 0.18, green: 0.71, blue: 0.50)
    static let linkDead = Color(red: 0.88, green: 0.30, blue: 0.32)
    static let linkBlocked = Color(red: 0.92, green: 0.62, blue: 0.16)

    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let fill = Color(uiColor: .tertiarySystemFill)
}
