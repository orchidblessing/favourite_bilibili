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

    private func handleLogin(_ cookies: [HTTPCookie]) {
        do {
            try auth.apply(cookies: cookies)
            dismiss()
        } catch {
            SafeLog.error(error)
            failureMessage = "未能读取到有效的登录凭证，请重新登录一次。"
        }
    }
}

/// 登录用 WebView。
///
/// 关键点：使用 `nonPersistent` 数据存储，登录成功后立即由 `BilibiliLoginSheet`
/// 写入 Keychain，并随视图销毁丢弃 WebView 内的 cookie，避免凭证留在沙盒明文文件里。
struct LoginWebView: UIViewRepresentable {
    let onSessionAvailable: ([HTTPCookie]) -> Void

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

        if let url = URL(string: "https://passport.bilibili.com/login") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onSessionAvailable: ([HTTPCookie]) -> Void
        private var hasDelivered = false

        init(onSessionAvailable: @escaping ([HTTPCookie]) -> Void) {
            self.onSessionAvailable = onSessionAvailable
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !hasDelivered else { return }

            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.hasDelivered else { return }
                guard cookies.contains(where: { $0.name == "SESSDATA" && !$0.value.isEmpty }) else {
                    return
                }
                self.hasDelivered = true
                DispatchQueue.main.async {
                    self.onSessionAvailable(cookies)
                }
            }
        }
    }
}

#Preview {
    BilibiliLoginSheet()
        .environmentObject(AuthStore())
}
