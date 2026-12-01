import SwiftUI
import WebKit

/// 官方 iframe 播放器容器。
///
/// 这里刻意不自行解析播放地址（不涉及 dash / 加密流解析），只嵌入 B 站官方提供的
/// `player.bilibili.com` 播放页，版权与播放统计仍归官方，也避免触碰付费内容的接口边界。
struct BilibiliPlayerView: UIViewRepresentable {
    let bvid: String

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = UIColor.black
        webView.scrollView.backgroundColor = UIColor.black
        webView.scrollView.isScrollEnabled = false
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // 只在首次加载时请求，避免 SwiftUI 反复刷新导致播放中断。
        guard webView.url == nil else { return }
        guard let url = Self.playerURL(bvid: bvid) else { return }
        webView.load(URLRequest(url: url))
    }

    static func playerURL(bvid: String) -> URL? {
        var components = URLComponents(string: "https://player.bilibili.com/player.html")
        components?.queryItems = [
            URLQueryItem(name: "bvid", value: bvid),
            URLQueryItem(name: "autoplay", value: "0"),
            URLQueryItem(name: "high_quality", value: "1"),
            URLQueryItem(name: "danmaku", value: "1"),
            URLQueryItem(name: "as_wide", value: "1")
        ]
        return components?.url
    }
}
