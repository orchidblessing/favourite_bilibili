import SafariServices
import SwiftUI

/// 应用内浏览器（外站专用）。
///
/// 追番链接经常要看「是不是真的挂了」，用应用内 Safari 打开，关掉就回到列表，
/// 不用在 App 之间来回跳。
///
/// 注意：B 站自家页面**不要**走这里 —— 系统 Safari 的 Cookie 仓拿不到 App 的凭证，
/// 打开番剧 `ep` / `ss` 会是未登录态。需要登录态的页面走 `InAppBrowser`（见 `BilibiliWebView.swift`），
/// 它按域名分流，外站仍然会落到这里。
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.preferredControlTintColor = UIColor(named: "AccentColor")
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
