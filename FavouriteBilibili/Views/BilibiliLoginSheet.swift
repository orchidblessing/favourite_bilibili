import SwiftUI
import WebKit

/// 登录面板：在应用内打开 B 站官方登录页，登录成功后立刻把凭证写入 Keychain。
struct BilibiliLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore

    @State private var failureMessage: String?

    var body: some View {
        NavigationStack {
            LoginWebView { cookies in
                handleLogin(cookies)
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("登录 B 站账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
            }
            .alert(
                "登录未完成",
                isPresented: Binding(
                    get: { failureMessage != nil },
                    set: { newValue in
                        if !newValue { failureMessage = nil }
                    }
                )
            ) {
                Button("知道了", role: .cancel) {
                    failureMessage = nil
                }
            } message: {
                Text(failureMessage ?? "")
            }
        }
    }

    /// 返回 `true` 表示凭证已被接受（面板会关闭）；`false` 表示失败，登录页继续可用。
    @discardableResult
    private func handleLogin(_ cookies: [HTTPCookie]) -> Bool {
        do {
            try auth.apply(cookies: cookies)
            dismiss()
            return true
        } catch {
            SafeLog.error(error)
            failureMessage = "未能读取到有效的登录凭证，请重新登录一次。"
            return false
        }
    }
}

/// 登录用 WebView。
///
/// 三点关键设计：
/// 1. 使用 `nonPersistent` 数据存储，登录成功后立即由 `BilibiliLoginSheet` 写入 Keychain，
///    并随视图销毁丢弃 WebView 内的 cookie，避免凭证留在沙盒明文文件里。
/// 2. 所有导航都只在 WebView 内完成：登录成功时 passport 页会回跳 `www.bilibili.com`，
///    该域名被 B 站官方 App 注册为 Universal Link，系统会直接切走 App。这里显式告诉
///    WebKit「不要尝试拉起关联 App」，把用户留在登录面板内。
/// 3. 不依赖页面加载完成来交付凭证：`WKHTTPCookieStoreObserver` 一旦看到 `SESSDATA`
///    就立刻交付，避免登录成功那一跳被系统接管后 `didFinish` 不再触发、需要重登一次。
struct LoginWebView: UIViewRepresentable {
    /// 返回 `true` 表示凭证已被接受；返回 `false` 时允许继续在登录页重试。
    let onSessionAvailable: ([HTTPCookie]) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(onSessionAvailable: onSessionAvailable)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.attach(to: webView)

        if let url = URL(string: "https://passport.bilibili.com/login") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.detach(from: uiView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        private let onSessionAvailable: ([HTTPCookie]) -> Bool
        /// 只在主线程读写：cookie 回调与导航决策都收敛到主队列。
        private var hasDelivered = false

        init(onSessionAvailable: @escaping ([HTTPCookie]) -> Bool) {
            self.onSessionAvailable = onSessionAvailable
        }

        func attach(to webView: WKWebView) {
            webView.configuration.websiteDataStore.httpCookieStore.add(self)
        }

        func detach(from webView: WKWebView) {
            webView.configuration.websiteDataStore.httpCookieStore.remove(self)
        }

        // MARK: - WKHTTPCookieStoreObserver

        /// 登录页写入 `SESSDATA` 的瞬间就交付，不等页面跳转完成。
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            cookieStore.getAllCookies { [weak self] cookies in
                self?.deliverIfReady(cookies)
            }
        }

        // MARK: - WKNavigationDelegate

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                self?.deliverIfReady(cookies)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            // 凭证已经拿到，页面再往哪跳都与本 App 无关，直接停在这里。
            if hasDelivered {
                decisionHandler(.cancel)
                return
            }

            // 自定义 scheme（bilibili:// 等）一律拦下，不交给系统去唤起官方 App。
            // 只放行网页实际需要的 http / https / about。
            let scheme = url.scheme?.lowercased() ?? ""
            if !["http", "https", "about"].contains(scheme) {
                decisionHandler(.cancel)
                return
            }

            // `WKNavigationActionPolicy.allow` 的原始值是 1，加 2 得到 3，对应 WebKit 内部
            // 未公开的 `_WKNavigationActionPolicyAllowWithoutTryingAppLink`：导航照常进行，
            // 但跳过「尝试打开关联 App」这一步，于是官方 App 的 Universal Link 不会被触发。
            // 说明：从 ObjC 导入的 NS_ENUM 其 rawValue 初始化器不会返回 nil，这里保留 `?? .allow`
            // 只是为了写法上的兜底；真正失效的表现是重新出现跳转，不会影响凭证提取 ——
            // 凭证走的是下面的 cookie 观察者，与导航策略无关。
            let stayInside = WKNavigationActionPolicy(
                rawValue: WKNavigationActionPolicy.allow.rawValue + 2
            )
            decisionHandler(stayInside ?? .allow)
        }

        // MARK: - 内部

        private func deliverIfReady(_ cookies: [HTTPCookie]) {
            let deliver = { [weak self] in
                guard let self, !self.hasDelivered else { return }
                guard cookies.contains(where: { $0.name == "SESSDATA" && !$0.value.isEmpty }) else {
                    return
                }

                // 先置位，避免 cookie 连续变更时重复交付。
                self.hasDelivered = true
                let accepted = self.onSessionAvailable(cookies)
                if !accepted {
                    // 凭证不合格（例如缺少 DedeUserID）：放开导航，让用户能在原页面重试。
                    self.hasDelivered = false
                }
            }

            if Thread.isMainThread {
                deliver()
            } else {
                DispatchQueue.main.async { deliver() }
            }
        }
    }
}

#Preview {
    BilibiliLoginSheet()
        .environmentObject(AuthStore())
}
