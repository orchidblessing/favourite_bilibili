import SwiftUI
import WebKit

/// 应用内浏览器入口。
///
/// 分两种：
/// - **B 站自家域名**走自建 `WKWebView`，载入前注入当前账号的 Cookie（见 `BilibiliWebSheet`）。
///   系统 Safari 视图的 Cookie 仓归系统管，App 自己的凭证灌不进去 —— 追番的 `ep` / `ss`
///   页面在应用里打开就是未登录态，大会员番剧直接看不了。
/// - **外站**仍然用 `SFSafariViewController`：不需要 App 的凭证，还能多一层隔离。
struct InAppBrowser: View {
    let url: URL

    var body: some View {
        if BilibiliWebDomain.matches(url) {
            BilibiliWebSheet(url: url)
        } else {
            SafariView(url: url)
                .ignoresSafeArea()
        }
    }
}

/// B 站域名判定。
///
/// 只认 `bilibili.com` 及其子域；`b23.tv` 短链由调用方（`AnimeLinkRouter`）先解析成站点地址，
/// 这里不做跳转猜测。
enum BilibiliWebDomain {
    static func matches(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "bilibili.com" || host.hasSuffix(".bilibili.com")
    }
}

/// 带登录态的 B 站网页面板。
///
/// 和播放页同一套路：`nonPersistent` 数据仓 + 载入前显式写 Cookie。区别是这里不限制交互，
/// 番剧页要能滚动、能点分集、能进播放器。凭证同样只活在这个 WebView 的内存仓里，
/// 关掉面板即销毁，不额外落盘；`bili_jct` 不给（浏览页面不做写操作，少一份暴露面）。
struct BilibiliWebSheet: View {
    let url: URL

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = BilibiliWebModel()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.isLoading {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(Theme.accent)
                }

                BilibiliPageView(url: url, model: model)
            }
            .navigationTitle(model.pageTitle.isEmpty ? "B 站" : model.pageTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        model.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("重新加载")
                }
            }
        }
    }
}

/// 面板状态。
///
/// 刻意不标 `@MainActor`：这里和 `AuthStore` 一样，靠 `DispatchQueue.main.async` 收敛写入口，
/// 避免 `UIViewRepresentable` / KVO 回调的并发隔离摩擦。
final class BilibiliWebModel: ObservableObject {
    @Published private(set) var progress: Double = 0
    @Published private(set) var isLoading = true
    @Published private(set) var pageTitle = ""

    /// 工具栏「重新加载」要它。weak：控制器归 SwiftUI 持有。
    weak var webView: WKWebView?

    func reload() {
        webView?.reload()
    }
}

private struct BilibiliPageView: UIViewRepresentable {
    let url: URL
    @ObservedObject var model: BilibiliWebModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        model.webView = webView
        context.coordinator.attach(to: webView)

        // 登录态必须先写进 Cookie 仓再加载：晚一步的话首屏就是匿名态，
        // 番剧页会按未登录渲染（「登录后观看」），页面不会因为之后补了 Cookie 自己刷新。
        BiliCookieBridge.install(
            BiliCookieBridge.browsingPairs(),
            into: configuration.websiteDataStore,
            reset: false
        ) { [weak webView] in
            webView?.load(URLRequest(url: url))
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let model: BilibiliWebModel
        private var observations: [NSKeyValueObservation] = []

        init(model: BilibiliWebModel) {
            self.model = model
        }

        func attach(to webView: WKWebView) {
            observations = [
                webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                    let value = webView.estimatedProgress
                    DispatchQueue.main.async { self?.model.updateProgress(value) }
                },
                webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                    let value = webView.title ?? ""
                    DispatchQueue.main.async { self?.model.updateTitle(value) }
                }
            ]
        }

        func detach() {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async { self.model.beginLoading() }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async { self.model.finishLoading() }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async { self.model.finishLoading() }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            DispatchQueue.main.async { self.model.finishLoading() }
        }

        /// 站内跳转照常放行；`bilibili://` 这类自定义 scheme 一律拦下 ——
        /// 否则点一下「打开 App」就被官方 App 接管，用户回不到这层面板。
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            decisionHandler(["http", "https", "about"].contains(scheme) ? .allow : .cancel)
        }
    }
}

extension BilibiliWebModel {
    func updateProgress(_ value: Double) {
        progress = min(max(value, 0), 1)
    }

    func updateTitle(_ value: String) {
        pageTitle = value
    }

    func beginLoading() {
        isLoading = true
    }

    func finishLoading() {
        isLoading = false
        progress = 1
    }
}

/// 把 App 里的凭证写进某个 WebView 的 Cookie 仓。
///
/// 播放页和「打开 B 站网页」用的是同一份 `CredentialStore.cookiePairs`，只是这里统一了
/// 写入细节：域名一律 `.bilibili.com`（子域共用）、`secure` + 7 天有效期、
/// 需要换账号时先清旧 Cookie 再写。
///
/// 三条防挂死的纪律：
/// 1. 回调一定在主线程；
/// 2. 回调只跑一次（Cookie 仓正常回调和兜底定时器都会调）；
/// 3. 写 Cookie 有 2 秒兜底：仓里没回调也不卡住加载，匿名起播总比一直转圈强。
///
/// 清 Cookie 那一步**刻意不加兜底**：宁可变慢，也不能在旧账号的 Cookie 还没删完时就把新账号写进去。
enum BiliCookieBridge {
    /// 浏览用的 Cookie：与播放页同一份，但不给 `bili_jct`（不做写操作）。
    static func browsingPairs(for mid: Int64? = CredentialStore.shared.activeMid) -> [(name: String, value: String)] {
        guard let mid else { return [] }
        return CredentialStore.shared.cookiePairs(for: mid).filter { $0.name != "bili_jct" }
    }

    static func install(
        _ pairs: [(name: String, value: String)],
        into store: WKWebsiteDataStore,
        reset: Bool,
        completion: @escaping () -> Void
    ) {
        let callback = OnceCallback(completion)
        if reset {
            clear(in: store) {
                write(pairs, into: store, callback: callback)
            }
            return
        }
        write(pairs, into: store, callback: callback)
    }

    /// 只清 `bilibili.com` 的 Cookie，别碰别的站点（这个仓是给 B 站页面专用的）。
    static func clear(in store: WKWebsiteDataStore, completion: @escaping () -> Void) {
        let callback = OnceCallback(completion)
        let cookieStore = store.httpCookieStore

        cookieStore.getAllCookies { cookies in
            let targets = cookies.filter { $0.domain.contains("bilibili.com") }
            guard !targets.isEmpty else {
                DispatchQueue.main.async { callback.fire() }
                return
            }
            let group = DispatchGroup()
            for cookie in targets {
                group.enter()
                // Swift 里这个方法是 `delete(_:completionHandler:)`；
                // `deleteCookie(_:)` 是 ObjC 选择子的旧名字，Swift 3 就废弃了，新 SDK 直接报错。
                cookieStore.delete(cookie) { group.leave() }
            }
            group.notify(queue: .main) { callback.fire() }
        }
    }

    private static func write(
        _ pairs: [(name: String, value: String)],
        into store: WKWebsiteDataStore,
        callback: OnceCallback
    ) {
        guard !pairs.isEmpty else {
            DispatchQueue.main.async { callback.fire() }
            return
        }

        let cookieStore = store.httpCookieStore
        let expires = Date().addingTimeInterval(7 * 24 * 3600)
        let group = DispatchGroup()

        for pair in pairs {
            let properties: [HTTPCookiePropertyKey: Any] = [
                .name: pair.name,
                .value: pair.value,
                .domain: ".bilibili.com",
                .path: "/",
                .secure: "TRUE",
                .expires: expires
            ]
            guard let cookie = HTTPCookie(properties: properties) else {
                // 值里有 HTTPCookie 不认的字符时会走到这里。静默跳过会让人以为「登录了但没生效」，
                // 所以留一条脱敏日志（只记 Cookie 名，不记值）。
                SafeLog.info("B 站页面 Cookie 构造失败：\(pair.name)")
                continue
            }
            group.enter()
            cookieStore.setCookie(cookie) { group.leave() }
        }

        group.notify(queue: .main) { callback.fire() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { callback.fire() }
    }
}

/// 只跑一次的回调包装：Cookie 仓回调和兜底定时器会同时调同一个 completion。
private final class OnceCallback {
    private let lock = NSLock()
    private var didFire = false
    private let body: () -> Void

    init(_ body: @escaping () -> Void) {
        self.body = body
    }

    func fire() {
        lock.lock()
        guard !didFire else {
            lock.unlock()
            return
        }
        didFire = true
        lock.unlock()
        body()
    }
}
