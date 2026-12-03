import SwiftUI
import UIKit
import WebKit

/// 官方 iframe 播放器容器。
///
/// 这里刻意不自行解析播放地址（不涉及 dash / 加密流解析），只嵌入 B 站官方提供的
/// `player.bilibili.com` 播放页，版权与播放统计仍归官方，也避免触碰付费内容的接口边界。
///
/// 官方移动播放页（`mbplayer.html`）有三处与原生客户端不一致的行为，这里用注入脚本补齐：
/// 1. 播放器把 `<video>` 的 `onclick` 直接接到 `PAGE_CLICK -> videoToggle()`，也就是
///    「点一下画面就切播放/暂停」，没有单击/双击之分。注入脚本在捕获阶段接管这个点击，
///    还原成原生客户端的语义：单击切控件显隐、双击切播放状态。
/// 2. WebView 拿不到横向滑动手势（滚动被关、事件被播放器接管），无法左右滑动切进度。
///    注入脚本在画面中部左右两侧各浮一个「−10s / +10s」圆钮，不挤占底部控件栏，
///    直接调播放器的 seek 补齐。
/// 3. 全屏只是把播放器容器 `position: fixed` 撑满 iframe，跨不出宿主边界，在 WebView 里
///    等价于没有反应。注入脚本轮询 `player.isFullScreen()`，状态一变就通知原生把 WebView
///    移进横屏全屏容器，退出时再移回来。
struct BilibiliPlayerView: UIViewRepresentable {
    let bvid: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PlayerHostView {
        let host = PlayerHostView(frame: .zero)
        context.coordinator.host = host
        context.coordinator.attachWebView(into: host)
        context.coordinator.load(bvid: bvid)
        return host
    }

    func updateUIView(_ host: PlayerHostView, context: Context) {
        context.coordinator.host = host
        context.coordinator.attachWebView(into: host)
        context.coordinator.load(bvid: bvid)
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

    /// 在文档开始阶段注入，保证在播放器绑定 `video.onclick` 之前就装好捕获阶段的监听。
    ///
    /// 只认 `event.target` 是 `<video>` 的点击：官方播放器能收到点击的场景我们同样能收到，
    /// 收不到的场景（封面层、控件栏）双方都不受影响，避免误伤进度条、清晰度面板。
    static let bridgeScript = """
    (function () {
      if (window.__fbPlayerBridge) { return; }
      window.__fbPlayerBridge = true;

      var tapWindow = 250;
      var lastTapAt = 0;
      var lastFullscreen = null;

      function post(payload) {
        try {
          window.webkit.messageHandlers.playerBridge.postMessage(payload);
        } catch (error) {}
      }

      function player() {
        var instance = window.player;
        if (!instance || !instance.store || !instance.store.state) { return null; }
        return instance;
      }

      function controlVisible() {
        var instance = player();
        if (!instance) { return true; }
        try { return !instance.store.state.setting.ctrlHide; } catch (error) { return true; }
      }

      function toggleControls() {
        var instance = player();
        if (!instance) { return; }
        var store = instance.store;
        if (!store || typeof store.emit !== 'function') { return; }
        try { store.emit(controlVisible() ? 'ctrl_hide' : 'ctrl_show'); } catch (error) {}
      }

      function togglePlayback() {
        var instance = player();
        if (!instance) { return; }
        if (typeof instance.play !== 'function' || typeof instance.pause !== 'function') { return; }
        var paused = true;
        try { paused = !!instance.isPaused(); } catch (error) {}
        try {
          if (paused) { instance.play(); } else { instance.pause(); }
        } catch (error) { return; }
        if (!paused) {
          try { instance.store.emit('ctrl_show'); } catch (error) {}
        }
      }

      // MARK: - 前进 / 后退 10 秒

      // 播放器自己的控件栏里塞不下东西：底部左簇已经有播放、时间、进度条，再挤两个按钮
      // 会把可拖动的进度条压到只剩几十像素。所以照 iOS 原生播放器的做法，改成画面中部
      // 左右两侧各浮一个半透明圆钮，完全不参与控件栏的布局。
      var seekStepSeconds = 10;

      function seekIconHTML(forward) {
        // 圆弧 300°，缺口留在正上方一侧；箭头画在弧的末端、沿切线方向，
        // 数字 10 落在圆心，观感对齐 iOS 原生的 gobackward.10 / goforward.10。
        var arc = forward ? 'M21.79 10.5 A9 9 0 1 1 14 6' : 'M6.21 10.5 A9 9 0 1 0 14 6';
        var head = forward ? 'M18.4 6 L14 2.9 L14 9.1 Z' : 'M9.6 6 L14 2.9 L14 9.1 Z';
        return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 28" width="100%" height="100%" fill="none">'
          + '<path d="' + arc + '" stroke="currentColor" stroke-width="2.4" stroke-linecap="butt"/>'
          + '<path d="' + head + '" fill="currentColor" stroke="none"/>'
          + '<text x="14" y="18.1" text-anchor="middle" font-size="8.6" font-weight="600"'
          + ' font-family="-apple-system,BlinkMacSystemFont,sans-serif" fill="currentColor">10</text>'
          + '</svg>';
      }

      function injectSeekStyle() {
        if (document.getElementById('__fbSeekStyle')) { return; }
        var style = document.createElement('style');
        style.id = '__fbSeekStyle';
        style.textContent = [
          '.fb-seek-overlay{position:absolute;top:50%;margin-top:-24px;width:48px;height:48px;',
          'border-radius:50%;background:rgba(0,0,0,.38);display:flex;align-items:center;',
          'justify-content:center;color:#fff;z-index:20;cursor:pointer;opacity:.9;',
          '-webkit-tap-highlight-color:transparent;-webkit-touch-callout:none;',
          '-webkit-user-select:none;user-select:none;transition:opacity .18s ease,background .18s ease}',
          '.fb-seek-overlay svg{display:block;width:26px;height:26px}',
          '.fb-seek-overlay:active{opacity:1;background:rgba(0,0,0,.62)}',
          '.fb-seek-rewind{left:12px}',
          '.fb-seek-forward{right:12px}'
        ].join('');
        var parent = document.head || document.documentElement;
        if (parent) { parent.appendChild(style); }
      }

      // 播放器可能是 gsl 皮肤的 .gsl-video，也可能是 bpx 皮肤的 .bpx-player-video-wrap video，
      // 都找不到时退化成页面里第一个有源地址的 video。
      function activeVideo() {
        var video = document.querySelector('.gsl-video');
        if (video) { return video; }
        video = document.querySelector('.bpx-player-video-wrap video');
        if (video) { return video; }
        var list = document.querySelectorAll('video');
        for (var index = 0; index < list.length; index += 1) {
          if (list[index].currentSrc) { return list[index]; }
        }
        return list.length > 0 ? list[0] : null;
      }

      function seekBy(delta) {
        var video = activeVideo();
        var instance = player();

        var current = null;
        if (video && isFinite(video.currentTime)) { current = video.currentTime; }
        if (current === null && instance && typeof instance.getCurrentTime === 'function') {
          try { current = instance.getCurrentTime(); } catch (error) { current = null; }
        }
        if (current === null || isNaN(current)) { return; }

        var duration = null;
        if (video && isFinite(video.duration) && video.duration > 0) { duration = video.duration; }
        if (duration === null && instance && typeof instance.getDuration === 'function') {
          try { duration = instance.getDuration(); } catch (error) { duration = null; }
        }

        var target = current + delta;
        if (target < 0) { target = 0; }
        // 留 0.4 秒余量：直接 seek 到片尾会触发播放结束，倒退也退不回来。
        if (duration !== null && isFinite(duration) && duration > 0 && target > duration - 0.4) {
          target = Math.max(0, duration - 0.4);
        }

        // 优先走播放器自己的 seek：它会同步弹幕、缓冲状态和进度条；失败再直接改 video。
        if (instance && typeof instance.seek === 'function') {
          try {
            var pending = instance.seek(target);
            if (pending && typeof pending.catch === 'function') {
              pending.catch(function () {
                if (video) { try { video.currentTime = target; } catch (error) {} }
              });
            }
            return;
          } catch (error) {}
        }
        if (video) { try { video.currentTime = target; } catch (error) {} }
      }

      function makeSeekButton(forward) {
        var button = document.createElement('div');
        button.className = 'fb-seek-overlay ' + (forward ? 'fb-seek-forward' : 'fb-seek-rewind');
        button.setAttribute('role', 'button');
        button.setAttribute('tabindex', '0');
        button.setAttribute('aria-label', forward ? '前进 10 秒' : '后退 10 秒');
        button.setAttribute('data-fb-seek', forward ? 'forward' : 'rewind');
        button.innerHTML = seekIconHTML(forward);

        button.addEventListener('touchstart', function (event) {
          // 别让这一次触摸被播放器的「点画面切控件显隐」吃掉
          event.stopPropagation();
        }, false);

        button.addEventListener('click', function (event) {
          event.preventDefault();
          event.stopPropagation();
          if (event.stopImmediatePropagation) { event.stopImmediatePropagation(); }
          seekBy(forward ? seekStepSeconds : -seekStepSeconds);
        }, false);

        return button;
      }

      function ensureSeekButtons() {
        if (document.querySelector('.fb-seek-overlay')) { return; }

        // 挂在播放器容器的定位层上：gsl 皮肤是 .gsl-wrap，bpx 皮肤是 .bpx-player-container。
        var stage = document.querySelector('.gsl-wrap');
        if (!stage) { stage = document.querySelector('.bpx-player-container'); }
        if (!stage) { stage = document.querySelector('.bpx-player-video-area'); }
        if (!stage) { return; }

        injectSeekStyle();
        stage.appendChild(makeSeekButton(false));
        stage.appendChild(makeSeekButton(true));
      }

      function injectLayoutFix() {
        if (document.getElementById('__fbLayoutFix')) { return; }
        var style = document.createElement('style');
        style.id = '__fbLayoutFix';
        style.textContent = [
          '.gsl-wrap.gsl-wide,.gsl-wrap.gsl-web-full,.gsl-wrap.gsl-full{width:100vw!important;height:100vh!important;right:0!important;bottom:0!important}',
          '.gsl-wrap.gsl-wide .gsl-area,.gsl-wrap.gsl-web-full .gsl-area,.gsl-wrap.gsl-full .gsl-area{width:100%!important}',
          '.gsl-wrap.gsl-wide video,.gsl-wrap.gsl-web-full video,.gsl-wrap.gsl-full video{width:100%!important;height:100%!important;object-fit:contain!important}'
        ].join('');
        var parent = document.head || document.documentElement;
        if (parent) { parent.appendChild(style); }
      }

      var nudging = false;

      function applyWideFix() {
        var wrap = document.querySelector('.gsl-wrap');
        if (!wrap || !wrap.classList) { return; }
        var isWide = wrap.classList.contains('gsl-wide')
          || wrap.classList.contains('gsl-web-full')
          || wrap.classList.contains('gsl-full');
        if (isWide) {
          wrap.style.setProperty('width', '100vw', 'important');
          wrap.style.setProperty('height', '100vh', 'important');
        } else if (wrap.style.getPropertyValue('width') === '100vw') {
          // 退出宽屏后把强制尺寸撤掉，否则回到小窗时容器还是整屏。
          wrap.style.removeProperty('width');
          wrap.style.removeProperty('height');
        }
      }

      function nudgeLayout() {
        if (nudging) { return; }
        nudging = true;
        applyWideFix();
        try { window.dispatchEvent(new Event('resize')); } catch (error) {}
        window.setTimeout(function () { nudging = false; }, 120);
      }

      if (document.head) {
        injectLayoutFix();
      } else {
        document.addEventListener('DOMContentLoaded', injectLayoutFix, { once: true });
      }

      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', ensureSeekButtons, { once: true });
      } else {
        ensureSeekButtons();
      }

      window.addEventListener('resize', function () {
        window.setTimeout(nudgeLayout, 60);
      });

      document.addEventListener('click', function (event) {
        var target = event.target;
        if (!target || target.tagName !== 'VIDEO') { return; }
        event.preventDefault();
        event.stopImmediatePropagation();

        var now = Date.now();
        if (lastTapAt !== 0 && now - lastTapAt <= tapWindow) {
          lastTapAt = 0;
          togglePlayback();
          return;
        }
        lastTapAt = now;
        window.setTimeout(function () {
          if (lastTapAt !== now) { return; }
          lastTapAt = 0;
          toggleControls();
        }, tapWindow);
      }, true);

      // 800ms 轮询：状态变化（进出全屏）最多迟 0.8 秒被感知，肉眼几乎看不出，
      // 但比 300ms 少跑近三分之一的 JS 定时器 —— 播放全程都在跑的循环，省电优先。
      window.setInterval(function () {
        // 播放器换源 / 切全屏会重建控件栏，按钮跟着丢，这里顺手补回来。
        ensureSeekButtons();
        var instance = player();
        if (!instance || typeof instance.isFullScreen !== 'function') { return; }
        var active = false;
        try { active = !!instance.isFullScreen(); } catch (error) { return; }
        if (active === lastFullscreen) { return; }
        lastFullscreen = active;
        post({ type: 'fullscreen', active: active });
        if (active) {
          // WebView 尺寸变化会晚于这次上报，稍后催两次重排，让宽屏容器按新尺寸重新计算。
          window.setTimeout(nudgeLayout, 320);
          window.setTimeout(nudgeLayout, 760);
        }
      }, 800);
    })();
    """
}

/// 承载 WebView 的容器。全屏时 WebView 会被移走，所以尺寸靠 `layoutSubviews` 兜底，
/// 不依赖 Auto Layout 约束——约束在 `removeFromSuperview` 之后会一并失效。
final class PlayerHostView: UIView {
    private weak var playerWebView: WKWebView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(_ webView: WKWebView) {
        playerWebView = webView
        guard webView.superview !== self else {
            setNeedsLayout()
            return
        }
        webView.removeFromSuperview()
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.frame = bounds
        addSubview(webView)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerWebView?.frame = bounds
    }
}

/// 播放器全屏时临时把方向放开到这个遮罩，其余页面仍固定竖屏。
enum PlayerOrientationGate {
    static var isFullscreenActive = false
}

extension BilibiliPlayerView {
    final class Coordinator: NSObject {
        let webView: WKWebView

        weak var host: PlayerHostView?
        private let bridge = BridgeHandler()
        private var loadedBVID: String?
        private var isFullscreen = false
        private var isLeavingFullscreen = false
        private var fullscreenController: FullscreenPlayerViewController?

        override init() {
            let configuration = WKWebViewConfiguration()
            configuration.allowsInlineMediaPlayback = true
            configuration.mediaTypesRequiringUserActionForPlayback = .all
            configuration.websiteDataStore = .nonPersistent()

            let contentController = WKUserContentController()
            contentController.addUserScript(
                WKUserScript(
                    source: BilibiliPlayerView.bridgeScript,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true
                )
            )
            configuration.userContentController = contentController

            webView = WKWebView(frame: .zero, configuration: configuration)
            super.init()

            bridge.owner = self
            contentController.add(bridge, name: BridgeHandler.messageName)

            webView.isOpaque = false
            webView.backgroundColor = .black
            webView.scrollView.backgroundColor = .black
            webView.scrollView.isScrollEnabled = false
            webView.scrollView.bounces = false
            webView.scrollView.pinchGestureRecognizer?.isEnabled = false
            webView.allowsLinkPreview = false
        }

        /// 只在 bvid 变化时重新请求，避免 SwiftUI 反复刷新导致播放中断。
        func load(bvid: String) {
            guard loadedBVID != bvid else { return }
            guard let url = BilibiliPlayerView.playerURL(bvid: bvid) else { return }
            loadedBVID = bvid
            webView.load(URLRequest(url: url))
        }

        func attachWebView(into host: PlayerHostView) {
            // 全屏期间 WebView 挂在全屏容器上，不能被 SwiftUI 的刷新抢回来。
            guard !isFullscreen else { return }
            host.attach(webView)
        }

        func handleBridgeMessage(_ body: Any) {
            guard let payload = body as? [String: Any],
                  let type = payload["type"] as? String else { return }

            switch type {
            case "fullscreen":
                let active = (payload["active"] as? Bool)
                    ?? (payload["active"] as? NSNumber)?.boolValue
                    ?? false
                setFullscreen(active)
            default:
                break
            }
        }

        private func setFullscreen(_ active: Bool) {
            guard active != isFullscreen else { return }
            if active {
                enterFullscreen()
            } else {
                leaveFullscreen()
            }
        }

        private func enterFullscreen() {
            guard let host,
                  let root = host.window?.rootViewController else {
                // 宿主还没上屏（例如页面正在转场），把网页的全屏状态退回去，
                // 否则注入脚本记住的上一状态是 true，之后点全屏不会再上报。
                webView.evaluateJavaScript(
                    "window.player && window.player.exitFullScreen && window.player.exitFullScreen()",
                    completionHandler: nil
                )
                return
            }

            let controller = FullscreenPlayerViewController(webView: webView)
            controller.modalPresentationStyle = .fullScreen
            controller.modalTransitionStyle = .crossDissolve
            controller.onClose = { [weak self] in
                self?.leaveFullscreen()
            }

            isFullscreen = true
            PlayerOrientationGate.isFullscreenActive = true
            // 先把 WebView 挂到全屏容器上再 present，避免 present 动画期间出现一段黑屏。
            controller.loadViewIfNeeded()
            fullscreenController = controller

            // 已经 present 了别的页面时，从最上层继续 present，避免 "whose view is not in the window hierarchy"。
            let presenter = root.presentedViewController ?? root
            presenter.present(controller, animated: true)
        }

        private func leaveFullscreen() {
            guard isFullscreen, !isLeavingFullscreen else { return }
            isLeavingFullscreen = true

            // 让网页自己的全屏状态也退回去，否则下次进入时 isFullScreen() 一直是 true，轮询不会再触发。
            webView.evaluateJavaScript(
                "window.player && window.player.exitFullScreen && window.player.exitFullScreen()",
                completionHandler: nil
            )

            guard let controller = fullscreenController else {
                finishLeavingFullscreen()
                return
            }
            guard let presenter = controller.presentingViewController else {
                finishLeavingFullscreen()
                return
            }
            presenter.dismiss(animated: true) { [weak self] in
                self?.finishLeavingFullscreen()
            }
        }

        private func finishLeavingFullscreen() {
            isFullscreen = false
            isLeavingFullscreen = false
            fullscreenController = nil
            PlayerOrientationGate.isFullscreenActive = false

            host?.attach(webView)

            if let scene = host?.window?.windowScene {
                host?.window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            }
        }
    }
}

/// 全屏播放容器：横屏呈现，把同一个 WebView 实例移进来，播放进度不中断。
final class FullscreenPlayerViewController: UIViewController {
    private let webView: WKWebView
    var onClose: (() -> Void)?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        webView.removeFromSuperview()
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.frame = view.bounds
        view.addSubview(webView)

        let closeButton = UIButton(type: .system)
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor = .white
        closeButton.accessibilityLabel = "退出全屏"
        closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        closeButton.layer.cornerRadius = 16
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        view.addSubview(closeButton)

        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 32),
            closeButton.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        webView.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfSupportedInterfaceOrientations()
        guard let scene = view.window?.windowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
    }

    @objc private func handleClose() {
        onClose?()
    }
}

/// 弱引用转发，避免 `WKUserContentController` 强持有 handler 造成 WebView 不被释放。
final class BridgeHandler: NSObject, WKScriptMessageHandler {
    static let messageName = "playerBridge"

    weak var owner: BilibiliPlayerView.Coordinator?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        owner?.handleBridgeMessage(message.body)
    }
}
