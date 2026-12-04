import Combine
import SwiftUI
import UIKit
import WebKit

/// 官方 iframe 播放器容器。
///
/// 这里刻意不自行解析播放地址（不涉及 dash / 加密流解析），只嵌入 B 站官方提供的
/// `player.bilibili.com` 播放页，版权与播放统计仍归官方，也避免触碰付费内容的接口边界。
///
/// 官方移动播放页（`mbplayer.html`）有几处与原生客户端不一致的行为，这里用注入脚本补齐：
/// 1. 播放器把 `<video>` 的 `onclick` 直接接到 `PAGE_CLICK -> videoToggle()`，也就是
///    「点一下画面就切播放/暂停」，没有单击/双击之分。注入脚本在捕获阶段接管这个点击，
///    还原成原生客户端的语义：单击切控件显隐、双击切播放状态。播放器还在 `<video>` 上挂了
///    `ontouchstart`（播放中控件栏收起时 `preventDefault` 并自己亮控件栏），那一下
///    `preventDefault` 会把随后的 click 一起取消，所以同一个位置也要在捕获阶段挡掉它。
/// 2. WebView 拿不到横向滑动手势（滚动被关、事件被播放器接管），无法左右滑动切进度。
///    注入脚本在画面中部左右两侧各浮一个「−10s / +10s」圆钮，不挤占底部控件栏，
///    直接调播放器的 seek 补齐；显隐跟随播放器的 `ctrlHide`，点一下才出现、闲置后一起淡出。
/// 3. 全屏只是把播放器容器 `position: fixed` 撑满 iframe，跨不出宿主边界，在 WebView 里
///    等价于没有反应。注入脚本轮询 `player.isFullScreen()`，状态一变就通知原生把 WebView
///    移进横屏全屏容器，退出时再移回来。WebView 换了尺寸后播放页仍会按旧尺寸摆放，
///    所以原生还会给 `<html>` 打上 `fb-native-full`，由注入的样式把容器链钉成视口大小。
/// 4. 播放器没有倍速、也不记进度。这两件事由脚本补：倍速直接改 `video.playbackRate`
///    并在轮询里兜底重设（换源会把它重置回 1），进度按 8 秒一次回传给原生落盘。
/// 5. 清晰度没有对外接口：能播哪些档位是服务端按登录态 / 大会员权限裁好的，前端只能走
///    官方自己的清晰度菜单。原生给一个固定入口并记住选择，脚本负责点菜单、再把「实际在播
///    哪一档」报回来 —— 没权限的档位播放器会自己回落，界面上照实显示落回后的档位。
struct BilibiliPlayerView: UIViewRepresentable {
    let bvid: String
    /// 上次看到的位置（秒）。0 表示从头开始。
    var startAt: Double = 0
    /// 宿主用它下发倍速、收播放进度；不传也能正常播放。
    var controller: PlayerController? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PlayerHostView {
        let host = PlayerHostView(frame: .zero)
        context.coordinator.host = host
        context.coordinator.controller = controller
        controller?.attach(context.coordinator.webView)
        context.coordinator.attachWebView(into: host)
        context.coordinator.load(bvid: bvid, startAt: startAt)
        context.coordinator.applyRate(controller?.rate)
        context.coordinator.applyQuality(controller?.quality)
        return host
    }

    func updateUIView(_ host: PlayerHostView, context: Context) {
        context.coordinator.host = host
        context.coordinator.controller = controller
        controller?.attach(context.coordinator.webView)
        context.coordinator.attachWebView(into: host)
        context.coordinator.load(bvid: bvid, startAt: startAt)
        context.coordinator.applyRate(controller?.rate)
        context.coordinator.applyQuality(controller?.quality)
    }

    static func playerURL(bvid: String, startAt: Double = 0) -> URL? {
        var components = URLComponents(string: "https://player.bilibili.com/player.html")
        var items = [
            URLQueryItem(name: "bvid", value: bvid),
            URLQueryItem(name: "autoplay", value: "0"),
            URLQueryItem(name: "high_quality", value: "1"),
            URLQueryItem(name: "danmaku", value: "1"),
            URLQueryItem(name: "as_wide", value: "1")
        ]
        // `t` 就是播放页自己的「从第几秒开始」。注入脚本还会再兜一次 seek，
        // 万一这个参数被播放器忽略，也能落到上次的位置。
        if startAt.isFinite, startAt >= 5 {
            items.append(URLQueryItem(name: "t", value: String(Int(startAt))))
        }
        components?.queryItems = items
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

      // 双击判定窗口。取 300ms 对齐 iOS 自己的双击间隔：窗口太短时手稍慢一点，
      // 第二下会落到窗口外，又变成「先亮控件栏、再收起」的闪一下。
      var tapWindow = 300;
      var lastTapAt = 0;
      var lastFullscreen = null;

      // 倍速 / 续播 / 进度上报的状态。都由原生通过 window.__fb* 下发。
      var desiredRate = 1;
      var startAt = null;
      var startApplied = false;
      var lastReportAt = 0;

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
        syncSeekVisibility();
        window.setTimeout(syncSeekVisibility, 220);
      }

      // 前进/后退钮不能常驻：跟着底部控件栏一起显隐，点一下才出现，闲置后一起淡出。
      // 显隐状态不自己维护，直接读播放器的 ctrlHide——它是唯一真相，
      // 用户在控件栏上点播放/拖动进度导致控件亮起时，按钮也会跟着回来。
      function syncSeekVisibility() {
        var list = document.querySelectorAll('.fb-seek-overlay');
        if (!list.length) { return; }
        var visible = controlVisible();
        for (var index = 0; index < list.length; index += 1) {
          if (visible) { list[index].classList.remove('fb-seek-hidden'); }
          else { list[index].classList.add('fb-seek-hidden'); }
        }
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
        // 播放器在暂停/播放时会自己亮一次控件，按钮跟着走。
        syncSeekVisibility();
        window.setTimeout(syncSeekVisibility, 220);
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
          // 跟随底部控件栏一起显隐：隐藏时连触摸都不接，免得点空了还意外 seek。
          '.fb-seek-overlay.fb-seek-hidden{opacity:0;pointer-events:none}',
          '.fb-seek-rewind{left:12px}',
          '.fb-seek-forward{right:12px}',
          // 原生全屏时整页重新钉成视口大小，按钮相对位置也要跟着改成视口定位，
          // 否则它仍然按「旧容器」的左右边缘摆放，会跟着画面缩到屏幕中间去。
          'html.fb-native-full .fb-seek-overlay{position:fixed;top:50%;z-index:2147483000}',
          'html.fb-native-full .fb-seek-rewind{left:18px}',
          'html.fb-native-full .fb-seek-forward{right:18px}'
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

      // 播放器进入 / 退出全屏会重建控件容器，旧的一对按钮留在已脱离或被遮住的旧节点上。
      // 所以判重不能只看「页面上有没有 .fb-seek-overlay」，必须是「挂在当前舞台里的那一对」，
      // 否则会一直认为按钮已经存在，再也不往新容器挂 —— 全屏后按钮凭空消失就是这么来的。
      function seekStage() {
        // 挂在播放器容器的定位层上：gsl 皮肤是 .gsl-wrap，bpx 皮肤是 .bpx-player-container。
        var stage = document.querySelector('.gsl-wrap');
        if (!stage) { stage = document.querySelector('.bpx-player-container'); }
        if (!stage) { stage = document.querySelector('.bpx-player-video-area'); }
        return stage;
      }

      function ensureSeekButtons(force) {
        var stage = seekStage();
        if (!stage) { return; }

        var existing = document.querySelectorAll('.fb-seek-overlay');
        var mounted = 0;
        var index;
        for (index = 0; index < existing.length; index += 1) {
          if (existing[index].parentNode === stage) { mounted += 1; }
        }
        if (!force && mounted === 2 && existing.length === 2) { return; }

        // 残留的那一对（不管是脱了树还是挂错容器）一并清掉，避免越积越多。
        for (index = existing.length - 1; index >= 0; index -= 1) {
          if (existing[index].parentNode) { existing[index].parentNode.removeChild(existing[index]); }
        }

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

      // MARK: - 原生全屏的布局兜底

      // 原生把 WebView 挪进横屏全屏容器后，播放页自己的宽屏样式仍按「挪之前」的尺寸摆着：
      // 画面缩成屏幕中间一小块、控件栏贴着旧容器走。只 dispatch 一次 resize 救不回来，
      // 因为播放器的画面尺寸是 JS 算好写进 style 的，不跟 vw / vh 联动。
      // 所以改成由原生显式通知「现在处于原生全屏」，用独立 class 把整条容器链钉成视口大小；
      // 退出时只摘 class，小窗布局完全不受影响。
      var nativeFull = false;

      function injectFullscreenFix() {
        if (document.getElementById('__fbFullFix')) { return; }
        var style = document.createElement('style');
        style.id = '__fbFullFix';
        style.textContent = [
          // 整页铺满、去滚动条、底色纯黑（letterbox 交给 object-fit:contain）
          'html.fb-native-full,html.fb-native-full body{margin:0!important;padding:0!important;',
          'width:100%!important;height:100%!important;overflow:hidden!important;background:#000!important}',
          // 最外层容器钉成视口：覆盖播放器写死的宽高、位移与缩放
          'html.fb-native-full .gsl-wrap,html.fb-native-full .gsl-container,',
          'html.fb-native-full .bpx-player-container,html.fb-native-full #bilibili-player,',
          'html.fb-native-full #bilibiliPlayer{position:fixed!important;top:0!important;left:0!important;',
          'width:100vw!important;height:100vh!important;max-width:none!important;max-height:none!important;',
          'margin:0!important;transform:none!important;z-index:1!important}',
          // 画面层跟着铺满，否则它继续按旧尺寸裁剪 video
          'html.fb-native-full .gsl-area,html.fb-native-full .bpx-player-video-area,',
          'html.fb-native-full .bpx-player-video-wrap{position:absolute!important;top:0!important;left:0!important;',
          'width:100%!important;height:100%!important;max-width:none!important;max-height:none!important;',
          'transform:none!important}',
          // 视频按视口等比缩放：contain 不拉伸，留黑边与片源比例一致
          'html.fb-native-full video{position:absolute!important;top:0!important;left:0!important;',
          'width:100vw!important;height:100vh!important;max-width:none!important;max-height:none!important;',
          'object-fit:contain!important}'
        ].join('');
        var parent = document.head || document.documentElement;
        if (parent) { parent.appendChild(style); }
      }

      function applyNativeFullscreen() {
        var root = document.documentElement;
        if (!root || !root.classList) { return; }
        if (nativeFull) {
          injectFullscreenFix();
          root.classList.add('fb-native-full');
        } else {
          root.classList.remove('fb-native-full');
        }
        // 播放器有一部分尺寸是监听 resize 后再写进 style 的，顺带催一次。
        try { window.dispatchEvent(new Event('resize')); } catch (error) {}
      }

      // 原生在 present / dismiss 时显式调用。WebView 尺寸变化晚于这次调用（转场动画、旋转），
      // 所以按几个时间点重复应用；class 与样式都是幂等的，重复执行没有副作用。
      window.__fbNativeFullscreen = function (active) {
        nativeFull = !!active;
        var delays = [0, 120, 400, 900];
        for (var index = 0; index < delays.length; index += 1) {
          (function (delay) {
            window.setTimeout(function () {
              applyNativeFullscreen();
              ensureSeekButtons(true);
              syncSeekVisibility();
            }, delay);
          })(delays[index]);
        }
      };

      // MARK: - 暂停遮罩

      // 播放页暂停时会盖一层 `.gsl-poster`：整面黑底 + 模糊封面，正中是 54px 的
      // `.icon-preview`（就是那块「小电视」）。另外播放器在 `waiting` 时会挂出
      // `.gsl-buffer`（居中 40px 的电视加载图），暂停打断了 `waiting` 却等不到 `playing`，
      // 这层会一直留在画面上。两种都是「暂停时盖住内容」的装饰层，一起藏掉。
      //
      // 只隐藏、不拆节点：这些元素上挂着官方自己的事件（点海报恢复播放），拆了容易把播放弄坏。
      // 另外必须等「真的播过一次」才隐藏 —— 页面是 autoplay=0 打开的，起播前那张海报
      // 是唯一的播放入口，提前藏掉就没法起播了。
      var pauseArtHidden = false;
      var hasPlayed = false;

      function injectPauseArtStyle() {
        if (document.getElementById('__fbPauseArtFix')) { return; }
        var style = document.createElement('style');
        style.id = '__fbPauseArtFix';
        var selectors = [
          '.gsl-poster', '.gsl-pause', '.gsl-cover', '.gsl-state-wrap', '.gsl-buffer',
          '.bpx-player-state-wrap', '.bpx-player-state-pause',
          '.bpx-player-cover', '.bpx-player-poster',
          '.bilibili-player-video-btn-start', '.bilibili-player-video-pause-wrap',
          '.bilibili-player-video-state', '.bilibili-player-video-poster',
          '#poster-area', '.nano-poster-view',
          '[class*="video-btn-start"]', '[class*="state-pause"]'
        ];
        style.textContent = selectors.map(function (item) {
          return 'html.fb-pause-art-hidden ' + item;
        }).join(',') + '{display:none!important}';
        var parent = document.head || document.documentElement;
        if (parent) { parent.appendChild(style); }
      }

      function updatePauseArt() {
        var video = activeVideo();
        var hide = false;
        if (video) {
          var paused = false;
          try { paused = !!video.paused; } catch (error) {}
          var ended = false;
          try { ended = !!video.ended; } catch (error) {}
          if (!paused) { hasPlayed = true; }
          hide = hasPlayed && paused && !ended;
        }
        if (hide === pauseArtHidden) { return; }
        pauseArtHidden = hide;
        var root = document.documentElement;
        if (!root || !root.classList) { return; }
        if (hide) { root.classList.add('fb-pause-art-hidden'); }
        else { root.classList.remove('fb-pause-art-hidden'); }
      }

      // MARK: - 清晰度

      // 官方 embed 播放器没有对外暴露「切清晰度」的稳定接口：能播哪些档位是服务端按
      // 登录态 / 大会员权限裁好的，前端只能走它自己的清晰度菜单。所以这里两条路都留着：
      // ① 少数版本挂了 player.setQuality 之类的内部方法，能调通就先用，省一次点菜单；
      // ② 调不通就点开控件栏里的清晰度入口、再点目标档 —— 和用户手点菜单是同一条路径，
      //    不碰播放地址、不解析流，版权与播放统计仍归官方。
      // 没有权限的档位播放器会自己回落到可用最高档；这里只负责把「实际在用哪一档」报回去，
      // 原生据此把按钮文案换成真实档位，而不是死守用户选的那个。
      var QUALITY_LIST = [
        { qn: 112, name: '1080P 高码率', short: '1080P+' },
        { qn: 80, name: '1080P', short: '1080P' },
        { qn: 64, name: '720P', short: '720P' },
        { qn: 32, name: '480P', short: '480P' },
        { qn: 16, name: '360P', short: '360P' }
      ];

      var desiredQuality = 0;       // 原生下发的目标档位，0 = 不干预
      var qualityTriedFor = 0;      // 这一页已经试过的档位，避免反复弹菜单
      var qualityAttempts = 0;
      var qualityBusy = false;
      var qualityTarget = 0;        // 本轮正在尝试的档位
      var qualityBefore = 0;        // 本轮开始前的实际档位，用来看「到底变没变」
      var qualityClickRow = false;  // 重试时改成点「行」而不是行里的文字
      var qualityVerifyToken = 0;   // 回读校验的序号，换目标后旧循环自动作废
      var lastQualityQn = 0;
      var qualityAfterPlay = false;

      function later(fn, ms) { return window.setTimeout(fn, ms); }

      // 控件栏闲置 3 秒会自己收起来，收起状态下点上面的按钮不生效。
      function showControls() {
        var instance = player();
        if (!instance || !instance.store || typeof instance.store.emit !== 'function') { return; }
        try { instance.store.emit('ctrl_show'); } catch (error) {}
      }

      function tap(node) {
        if (!node) { return false; }
        try { node.click(); return true; } catch (error) { return false; }
      }

      // 面板里的节点可能是「存在但藏着」的模板副本，点这种节点等于没点。
      function isShown(node) {
        if (!node) { return false; }
        if (node.offsetParent !== null) { return true; }
        // position:fixed 的元素 offsetParent 也是 null，用尺寸兜底。
        var rect = node.getBoundingClientRect ? node.getBoundingClientRect() : null;
        return !!rect && rect.width > 1 && rect.height > 1;
      }

      // 把控件上的文字（"720P" / "1080P+" / "1080P 高码率"）折算成 qn。
      // 刻意不用正则：这段代码在 Swift 多行字符串里，反斜杠会被 Swift 先吃掉一层。
      function qualityFromText(text) {
        var value = String(text || '');
        if (!value || value.length > 24) { return 0; }
        if (value.indexOf('1080P+') >= 0) { return 112; }
        if (value.indexOf('高码率') >= 0) { return 112; }
        if (value.indexOf('1080') >= 0) { return 80; }
        if (value.indexOf('720') >= 0) { return 64; }
        if (value.indexOf('480') >= 0) { return 32; }
        if (value.indexOf('360') >= 0) { return 16; }
        return 0;
      }

      // 控件栏里的清晰度入口。优先认皮肤自带类名；认不到再按「文字像 720P / 1080P / 自动 / 清晰度」兜底，
      // 只在小范围（控件栏）里找，不去全页乱点。
      // 只返回「看得见」的那个：控件栏收起 / 播放器重建时，页面里常常留着几个藏起来的旧节点，
      // 点它们不会触发任何事 —— 之前「偶尔切不动」有一半是点在这种节点上。
      var qualityTriggerSelectors = [
        '.bpx-player-ctrl-quality', '.gsl-quality', '.bilibili-player-video-quality',
        '[class*="ctrl-quality"]', '[class*="quality-btn"]'
      ];

      function qualityTrigger() {
        for (var s = 0; s < qualityTriggerSelectors.length; s += 1) {
          var found = document.querySelectorAll(qualityTriggerSelectors[s]);
          for (var f = 0; f < found.length; f += 1) {
            var node = found[f];
            if (!isShown(node)) { continue; }
            // 面板容器也带 "ctrl-quality" 字样，别把它当成入口。
            if (node.querySelector && node.querySelector('[class*="menu"], [class*="panel"], li[data-value]')) { continue; }
            return node;
          }
        }

        var scopes = document.querySelectorAll('.gsl-control, .bpx-player-control-bottom, .bpx-player-control-wrap, [class*="control-bar"], [class*="control-bottom"]');
        for (var s2 = 0; s2 < scopes.length; s2 += 1) {
          if (!isShown(scopes[s2])) { continue; }
          var nodes = scopes[s2].querySelectorAll('div, span, li, button');
          for (var i = 0; i < nodes.length; i += 1) {
            if (!isShown(nodes[i])) { continue; }
            var value = String(nodes[i].textContent || '');
            if (value.length > 8) { continue; }
            if (qualityFromText(value) > 0 || value.indexOf('自动') >= 0 || value.indexOf('清晰度') >= 0) { return nodes[i]; }
          }
        }
        return null;
      }

      // 展开着的清晰度面板。找不到 = 面板没开（或被关掉了）。
      function qualityPanel() {
        var list = document.querySelectorAll('[class*="quality-panel"], [class*="quality-list"], [class*="quality-menu"], [class*="ctrl-quality-menu"]');
        for (var i = 0; i < list.length; i += 1) {
          if (isShown(list[i])) { return list[i]; }
        }
        return null;
      }

      // 节点的档位：先看数据属性（最可靠），再退回文案。
      function qnOf(node) {
        if (!node || !node.getAttribute) { return 0; }
        var attrs = ['data-value', 'data-qn', 'data-quality'];
        for (var i = 0; i < attrs.length; i += 1) {
          var raw = node.getAttribute(attrs[i]);
          var parsed = Number(raw);
          if (raw !== null && raw !== '' && isFinite(parsed) && parsed > 0) { return parsed; }
        }
        return qualityFromText(node.textContent);
      }

      // 面板里目标档的那一行。同一档位往往有多个节点命中（行、行里的文字、包了一层的容器），
      // 取**层级最深**的那个：容器上点一下等于没选，而末级节点点下去事件会冒泡到行的处理函数。
      function qualityOption(target, trigger) {
        var scopes = [];
        var panel = qualityPanel();
        if (panel) { scopes.push(panel); }
        if (!scopes.length) {
          var guessed = document.querySelectorAll('[class*="quality-panel"], [class*="quality-list"], [class*="quality-menu"], [class*="ctrl-quality-menu"]');
          for (var g = 0; g < guessed.length; g += 1) { scopes.push(guessed[g]); }
        }
        if (!scopes.length) { scopes.push(document.body); }

        var best = null;
        var bestDepth = -1;
        for (var s = 0; s < scopes.length; s += 1) {
          var nodes = scopes[s].querySelectorAll('li, div, span, button, a');
          for (var i = 0; i < nodes.length; i += 1) {
            var node = nodes[i];
            if (node === trigger) { continue; }
            if (!isShown(node)) { continue; }
            var value = String(node.textContent || '');
            if (value.length > 20) { continue; }
            if (qnOf(node) !== target) { continue; }
            var depth = 0;
            var walker = node;
            while (walker.parentNode) { depth += 1; walker = walker.parentNode; }
            if (depth > bestDepth) { best = node; bestDepth = depth; }
          }
        }
        return best;
      }

      // 从命中节点往上找「行」：有的皮肤把选中逻辑挂在 li / [data-value] 上，
      // 点行里的文字反而不触发。
      function qualityRowFor(node) {
        var walker = node;
        while (walker && walker !== document.body) {
          if (walker.tagName === 'LI' || walker.hasAttribute('data-value') || walker.hasAttribute('data-qn')) { return walker; }
          walker = walker.parentElement;
        }
        return node;
      }

      // 面板是异步插进来的：与其固定等一个 340ms，不如轮询到目标行出现为止。
      function waitForOption(target, trigger, timeout, done) {
        var deadline = Date.now() + timeout;
        (function poll() {
          var option = qualityOption(target, trigger);
          if (option) { done(option); return; }
          if (Date.now() >= deadline) { done(null); return; }
          later(poll, 160);
        })();
      }

      function qualityInternal(target) {
        var instance = player();
        if (!instance) { return false; }
        var methods = ['setQuality', 'switchQuality', 'changeQuality'];
        for (var i = 0; i < methods.length; i += 1) {
          if (typeof instance[methods[i]] !== 'function') { continue; }
          try { instance[methods[i]](target); return true; } catch (error) {}
        }
        return false;
      }

      // 当前实际在播的档位。拿不到就返回 0，原生那边继续显示用户选的值。
      function readQuality() {
        var instance = player();
        if (instance) {
          var getters = ['getQuality', 'getPlayerQuality'];
          for (var i = 0; i < getters.length; i += 1) {
            if (typeof instance[getters[i]] !== 'function') { continue; }
            try {
              var value = Number(instance[getters[i]]());
              if (isFinite(value) && value > 0) { return value; }
            } catch (error) {}
          }
        }
        var trigger = qualityTrigger();
        if (trigger) { return qnOf(trigger); }
        return 0;
      }

      function reportQuality(force) {
        var qn = readQuality();
        if (!qn) { return; }
        if (!force && qn === lastQualityQn) { return; }
        lastQualityQn = qn;
        post({ type: 'quality', qn: qn });
      }

      function retryQuality() {
        if (desiredQuality <= 0) { return; }
        // 三轮都点不到目标档就停手。但「停手」不等于「宣布失败」：
        // 只有确实读到了另一个档位，才敢说没切成；读不到（页面结构变了）就不吭声，
        // 让用户自己去官方菜单核对 —— 误报一次失败比不报更让人困惑。
        if (qualityAttempts >= 3) {
          var actual = readQuality();
          if (actual > 0 && actual !== desiredQuality) {
            post({ type: 'qualityFailed', qn: desiredQuality });
          }
          return;
        }
        qualityAttempts += 1;
        // 从第二轮起改成点「行」：有的皮肤选中逻辑挂在 li / [data-value] 上。
        qualityClickRow = qualityAttempts >= 2;
        later(attemptQuality, 500 + qualityAttempts * 350);
      }

      // 点完不等于切成功，所以「点」和「验」分成两步：
      //   attemptQuality 只负责把目标档点下去；verifyQuality 轮询回读实际档位来收尾。
      function attemptQuality() {
        if (desiredQuality <= 0 || qualityBusy) { return; }
        if (!activeVideo()) { return; }

        qualityBusy = true;
        qualityVerifyToken += 1;   // 让上一轮还没跑完的回读循环作废
        qualityTarget = desiredQuality;
        qualityBefore = readQuality();

        // ① 少数版本挂了 player.setQuality 之类的内部方法，能调通就不用点菜单。
        if (qualityInternal(qualityTarget)) {
          qualityBusy = false;
          verifyQuality(900);
          return;
        }

        // ② 先让控件栏亮起来。收起状态下这个按钮不吃点击，之前是喊完立刻点，
        //    控件栏还在动画里，点击落在不可点的元素上 —— 表现就是「偶尔切不动」。
        showControls();
        later(function () {
          // 面板已经开着（上一次没关干净）：直接选，别再点一下把它关掉。
          if (qualityPanel()) { pickQuality(qualityTrigger()); return; }

          var trigger = qualityTrigger();
          if (!trigger) { qualityBusy = false; retryQuality(); return; }
          tap(trigger);

          // 等一拍确认面板开没开；没开说明这次点击被动画或遮罩吃掉了，再点一次。
          later(function () {
            if (qualityPanel()) { pickQuality(trigger); return; }
            var again = qualityTrigger() || trigger;
            tap(again);
            later(function () {
              if (!qualityPanel()) { qualityBusy = false; retryQuality(); return; }
              pickQuality(again);
            }, 300);
          }, 240);
        }, 260);
      }

      function pickQuality(trigger) {
        var target = qualityTarget;
        waitForOption(target, trigger, 1400, function (option) {
          if (!option) {
            // 没找到目标行：把面板收回去，否则播放器会停在一个打开的空面板上。
            if (trigger && qualityPanel()) { tap(trigger); }
            qualityBusy = false;
            retryQuality();
            return;
          }
          tap(qualityClickRow ? qualityRowFor(option) : option);
          qualityBusy = false;
          verifyQuality(700);
        });
      }

      // 回读校验。三种结局分开处理，别把「权限回落」误报成「切换失败」：
      //   · 读到目标档            → 成功
      //   · 读到别的档（和点之前不同）→ 官方按权限回落，照实上报，不算失败
      //   · 还是原档 / 读不到     → 重试；读不到时不作断言
      function verifyQuality(delay) {
        qualityVerifyToken += 1;
        var token = qualityVerifyToken;
        var target = qualityTarget;
        var before = qualityBefore;
        var startAt = Date.now() + (delay || 0);
        var deadline = startAt + 4000;

        function finish(qn) {
          if (token !== qualityVerifyToken) { return; }
          qualityAttempts = 0;
          qualityClickRow = false;
          lastQualityQn = qn;
          post({ type: 'quality', qn: qn });
        }

        (function tick() {
          if (token !== qualityVerifyToken) { return; }
          if (desiredQuality !== target) { return; }
          var now = Date.now();
          if (now < startAt) { later(tick, 200); return; }

          var current = readQuality();
          if (current === target) { finish(current); return; }
          if (current > 0 && before > 0 && current !== before) { finish(current); return; }

          if (now >= deadline) {
            // 读不到实际档位：不弹失败，按钮上仍显示用户选的档。
            if (current <= 0) { return; }
            // 暂停状态下换源要等下一次起播才生效，这时候不能判失败。
            var video = activeVideo();
            var paused = false;
            try { paused = !!(video && video.paused); } catch (error) {}
            if (paused) { return; }
            retryQuality();
            return;
          }
          later(tick, 220);
        })();
      }

      function applyQuality() {
        if (desiredQuality <= 0 || qualityBusy) { return; }
        if (qualityTriedFor === desiredQuality) { return; }
        if (!activeVideo()) { return; }   // 播放器还没起，等下一轮

        // 已经在目标档了就别去点菜单：既省一次误触，也避免「本来就在 720P」却报切档失败。
        var current = readQuality();
        if (current === desiredQuality) {
          qualityTriedFor = desiredQuality;
          lastQualityQn = current;
          post({ type: 'quality', qn: current });
          return;
        }

        qualityTriedFor = desiredQuality;
        qualityAttempts = 0;
        qualityClickRow = false;
        attemptQuality();
      }

      window.__fbSetQuality = function (qn) {
        var value = Number(qn);
        if (!isFinite(value) || value <= 0) { return; }
        // 同一个档位重复下发（SwiftUI 刷新会顺带带一次）不再重来一遍：
        // 否则刚关掉的菜单会被重新点开，用户会看到面板闪两下。
        if (value === desiredQuality) { return; }
        desiredQuality = value;
        qualityTriedFor = 0;
        qualityAttempts = 0;
        qualityClickRow = false;
        applyQuality();
      };

      // 「再选一次」用：同档重复下发会被上面的判重挡掉，这里显式重来一轮
      // （用户看到档位被回落 / 手动在官方控件里改过之后，需要一个能重新应用的入口）。
      window.__fbRetryQuality = function () {
        if (desiredQuality <= 0) { return; }
        qualityTriedFor = 0;
        qualityAttempts = 0;
        qualityClickRow = false;
        applyQuality();
      };

      // 页面是 autoplay=0 打开的：播放器还没开始播时控件栏可能没建好，早点去点菜单点不动。
      // 所以等到真的开播时补一次；只补一次，而且只在「之前一个档位都没读到」时才补 ——
      // 能读到档位说明那条路子是通的，再点一次只会多闪一下菜单。
      function applyQualityAfterPlay() {
        if (qualityAfterPlay || desiredQuality <= 0) { return; }
        qualityAfterPlay = true;
        if (lastQualityQn !== 0) { return; }
        qualityTriedFor = 0;
        qualityAttempts = 0;
        qualityClickRow = false;
        applyQuality();
      }

      // MARK: - 倍速 / 续播 / 进度

      // 倍速不直接改一次就算完：换清晰度、切 P、播放器重建 video 元素都会把它重置回 1，
      // 所以由轮询持续校正到 desiredRate。
      function applyRate() {
        var video = activeVideo();
        if (!video) { return; }
        if (Math.abs(video.playbackRate - desiredRate) <= 0.01) { return; }
        try { video.playbackRate = desiredRate; } catch (error) {}
      }

      // 续播只在拿到 duration 之后做一次：太早 seek 会被播放器丢掉，
      // 太晚会把用户已经拖动过的进度又拉回去。
      function applyStart() {
        if (startApplied || startAt === null) { return; }
        var video = activeVideo();
        if (!video || !isFinite(video.duration) || video.duration <= 0) { return; }
        // 已经落在附近（t= 参数生效了）就不动它
        if (Math.abs(video.currentTime - startAt) <= 3) { startApplied = true; return; }
        // 距离片尾太近就别往回跳了，当作看完了
        if (startAt > video.duration - 10) { startApplied = true; return; }
        try { video.currentTime = startAt; } catch (error) {}
        startApplied = true;
      }

      function reportProgress(force) {
        var video = activeVideo();
        if (!video || !isFinite(video.currentTime)) { return; }
        var now = Date.now();
        if (!force && now - lastReportAt < 8000) { return; }
        lastReportAt = now;
        var duration = (isFinite(video.duration) && video.duration > 0) ? video.duration : 0;
        post({ type: 'progress', t: video.currentTime, duration: duration });
      }

      window.__fbSetRate = function (rate) {
        var value = Number(rate);
        desiredRate = (isFinite(value) && value > 0) ? value : 1;
        applyRate();
      };

      window.__fbSeekTo = function (seconds) {
        var value = Number(seconds);
        if (!isFinite(value) || value <= 0) { return; }
        startAt = value;
        startApplied = false;
        applyStart();
      };

      window.__fbReportProgress = function () { reportProgress(true); };

      // 非冒泡事件（pause / ended / playing）在捕获阶段一样能收到，挂在 document 上就够了。
      document.addEventListener('playing', applyQualityAfterPlay, true);
      document.addEventListener('pause', function () { reportProgress(true); }, true);
      document.addEventListener('ended', function () { reportProgress(true); }, true);

      // 暂停时那块居中的「小电视」：状态一变就跟着收 / 放（轮询里还有一次兜底）。
      document.addEventListener('play', updatePauseArt, true);
      document.addEventListener('playing', updatePauseArt, true);
      document.addEventListener('pause', updatePauseArt, true);
      document.addEventListener('ended', updatePauseArt, true);
      document.addEventListener('visibilitychange', function () {
        if (document.visibilityState === 'hidden') { reportProgress(true); }
      }, false);
      window.addEventListener('pagehide', function () { reportProgress(true); });

      if (document.head) {
        injectLayoutFix();
        injectPauseArtStyle();
      } else {
        document.addEventListener('DOMContentLoaded', function () {
          injectLayoutFix();
          injectPauseArtStyle();
        }, { once: true });
      }

      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', ensureSeekButtons, { once: true });
      } else {
        ensureSeekButtons();
      }

      window.addEventListener('resize', function () {
        window.setTimeout(nudgeLayout, 60);
      });

      // 播放页给 `<video>` 挂了 ontouchstart：播放中且控件栏收着时它会 preventDefault（顺手
      // 自己把控件栏点亮）。这一下 preventDefault 会连带取消随后合成的 click —— 于是双击的
      // 第一下变成「亮控件栏」，第二下才被我们收到、按单击处理成「再收起」，用户看到的就是
      // 控件栏闪一下而没有暂停。这里在捕获阶段先一步拦住它：不 preventDefault（保住 click），
      // 只挡掉播放器自己的那个处理函数，让两下点击都完整落到下面的单击/双击判定里。
      document.addEventListener('touchstart', function (event) {
        var target = event.target;
        if (!target || target.tagName !== 'VIDEO') { return; }
        event.stopImmediatePropagation();
      }, true);

      var tapTimer = 0;

      document.addEventListener('click', function (event) {
        var target = event.target;
        if (!target || target.tagName !== 'VIDEO') { return; }
        event.preventDefault();
        event.stopImmediatePropagation();

        var now = Date.now();
        if (lastTapAt !== 0 && now - lastTapAt <= tapWindow) {
          // 确认是双击：把第一下挂着的「切控件栏」取消掉，直接切播放状态。
          lastTapAt = 0;
          if (tapTimer) { window.clearTimeout(tapTimer); tapTimer = 0; }
          togglePlayback();
          return;
        }
        lastTapAt = now;
        tapTimer = window.setTimeout(function () {
          tapTimer = 0;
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
        // 刚补上的按钮默认是可见的，立刻按控件栏当前状态摆正，避免闪一下。
        // 播放器自己 3 秒闲置后自动隐藏控件，也靠这一行跟上。
        syncSeekVisibility();
        // 倍速可能被播放器重置，续播要等 metadata，进度按节流上报。
        applyRate();
        applyStart();
        // 暂停遮罩的显隐（事件兜不住的情况，例如播放器自己重建了 video）。
        updatePauseArt();
        // 清晰度只在「换了目标档 / 换了视频」时试一次，成功或放弃都不再重复弹菜单；
        // 实际档位每轮读一次，权限不够被回落时界面能跟上。
        applyQuality();
        reportQuality(false);
        reportProgress(false);
        var instance = player();
        if (!instance || typeof instance.isFullScreen !== 'function') { return; }
        var active = false;
        try { active = !!instance.isFullScreen(); } catch (error) { return; }
        if (active === lastFullscreen) { return; }
        lastFullscreen = active;
        post({ type: 'fullscreen', active: active });
        // 兜底：万一原生的显式通知没打过来（present 被打断、宿主没上屏），
        // 这里按网页自己的全屏状态再切一次，保证布局 class 与真实状态一致。
        nativeFull = active;
        applyNativeFullscreen();
        ensureSeekButtons(true);
        if (active) {
          // WebView 尺寸变化会晚于这次上报，稍后催两次重排，让宽屏容器按新尺寸重新计算。
          window.setTimeout(nudgeLayout, 320);
          window.setTimeout(nudgeLayout, 760);
        }
      }, 800);
    })();
    """
}

// MARK: - 清晰度档位

/// 官方播放器支持的五档清晰度，`qn` 与 web 端一致。
///
/// 档位不是「想给多少给多少」：112 要大会员、80 要登录，64 及以下是登录态下都能拿到的。
/// App 的首页关注流本来就必须登录，所以 720P 一定有；再往上才可能有权限不足的回落。
struct PlayerQuality: Identifiable, Hashable {
    let qn: Int
    let name: String
    /// 按钮上的短标签，放得下才不挤播放器右上角。
    let short: String
    let note: String
    let badge: String?
    let requiresVip: Bool

    var id: Int { qn }

    static let all: [PlayerQuality] = [
        PlayerQuality(qn: 112, name: "1080P 高码率", short: "1080P+", note: "需大会员", badge: "大会员", requiresVip: true),
        PlayerQuality(qn: 80, name: "1080P", short: "1080P", note: "需登录", badge: nil, requiresVip: false),
        PlayerQuality(qn: 64, name: "720P", short: "720P", note: "免大会员", badge: "默认", requiresVip: false),
        PlayerQuality(qn: 32, name: "480P", short: "480P", note: "省流量", badge: nil, requiresVip: false),
        PlayerQuality(qn: 16, name: "360P", short: "360P", note: "弱网兜底", badge: nil, requiresVip: false)
    ]

    /// 默认档：画质与流量的折中，登录态下稳定可用。
    /// 按 qn 取而不是按下标取 —— 以后往列表里加档位时不会悄悄把默认档换掉。
    static var standard: PlayerQuality {
        all.first { $0.qn == 64 } ?? all[0]
    }

    static func matching(_ qn: Int) -> PlayerQuality? {
        all.first { $0.qn == qn }
    }
}

/// 清晰度选择的持久化。和倍速同一套策略：跨视频记住，换视频不回到默认档。
enum PlayerQualityPreference {
    private static let key = "player.quality.qn"

    static var current: PlayerQuality {
        let qn = UserDefaults.standard.integer(forKey: key)
        return PlayerQuality.matching(qn) ?? PlayerQuality.standard
    }

    static func save(_ quality: PlayerQuality) {
        UserDefaults.standard.set(quality.qn, forKey: key)
    }
}

// MARK: - 原生 → 播放页的控制通道

/// 从原生向播放页下发控制指令（倍速 / 清晰度 / 续播），并接收播放进度与实际档位。
///
/// 只是一层薄封装：真正干活的是注入脚本里的 `window.__fb*` 函数。
/// WebView 用 `weak` 持有：全屏时它会被挪到另一个容器上，引用本身不用跟着换。
final class PlayerController: ObservableObject {
    weak var webView: WKWebView?
    /// 目标倍速。播放器换源 / 切清晰度会把它重置回 1，注入脚本按这个值持续校正。
    private(set) var rate: Double = 1.0

    /// 用户选的清晰度（跨视频记住）。网页那边据此去点官方清晰度菜单。
    @Published private(set) var quality: PlayerQuality = PlayerQualityPreference.current
    /// 当前视频实际在播的档位。读不到时为 nil，界面退回显示选择值。
    @Published private(set) var actualQuality: PlayerQuality?
    /// 目标档没切成（视频源没有这一档）时给一句提示，界面弹一次就清掉。
    @Published private(set) var qualityFailure: String?

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    /// 设置倍速。取值收在 0.25~4 之间，避免误传把播放器搞坏。
    func setRate(_ rate: Double) {
        let value = min(max(rate, 0.25), 4)
        self.rate = value
        evaluate("window.__fbSetRate && window.__fbSetRate(\(value))")
    }

    /// 设置清晰度并落盘。同档重复选不做任何事，免得白弹一次菜单。
    func setQuality(_ value: PlayerQuality) {
        guard value.qn != quality.qn else { return }
        quality = value
        actualQuality = nil
        qualityFailure = nil
        Self.didReportQualityFailure = false
        PlayerQualityPreference.save(value)
        evaluate("window.__fbSetQuality && window.__fbSetQuality(\(value.qn))")
    }

    /// 把当前选择的档位重新应用一遍。
    ///
    /// 用户选了同一档、或看到档位被回落之后，需要一个「再试一次」的入口：
    /// 注入脚本对同档下发是判重的，所以这里走单独的 retry 通道。
    func retryQuality() {
        qualityFailure = nil
        Self.didReportQualityFailure = false
        evaluate("window.__fbRetryQuality && window.__fbRetryQuality()")
    }

    /// 网页报回来的实际档位。可能比用户选的低 —— 那是官方播放器的权限回落，不是错误。
    func noteActualQuality(_ reported: PlayerQuality) {
        actualQuality = reported
        if reported.qn == quality.qn {
            qualityFailure = nil
        }
    }

    /// 脚本试了两轮都没切到目标档：多半是播放页的清晰度菜单换了结构。
    ///
    /// 每次启动只提示一次 —— 如果这条路子整条不通（比如移动版 embed 页压根没这菜单），
    /// 每换一条视频弹一遍就成了骚扰；提示一次足够让人知道「这档没生效」。
    func noteQualityFailure(qn: Int) {
        guard qn == quality.qn else { return }
        guard !Self.didReportQualityFailure else { return }
        Self.didReportQualityFailure = true
        qualityFailure = "这个档位没切成，播放器保持在 \(actualQuality?.name ?? "当前档位")"
    }

    /// 本次启动是否已经提示过切档失败。
    private static var didReportQualityFailure = false

    func clearQualityFailure() {
        qualityFailure = nil
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        evaluate("window.__fbSeekTo && window.__fbSeekTo(\(seconds))")
    }


    /// 让网页立刻回报一次进度（离开页面前兜底用）。
    func flushProgress() {
        evaluate("window.__fbReportProgress && window.__fbReportProgress()")
    }

    private func evaluate(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }
}

// MARK: - 播放进度

/// 本机记录「看到哪了」。
///
/// 只存 bvid → 秒数，不存任何账号或内容信息；上限几百条，超量直接重置，
/// 这点数据不值得做一套 LRU。看完（距片尾 3 秒内）就删掉，下次从头播。
///
/// **按账号分开存**（v1.5.0）：以前是一份设备级记录，切到另一个账号会从上一个账号的
/// 进度续播 —— 同一个 bvid 在两个人身上完全是两段观看，进度不该互相抄。
enum PlaybackProgress {
    /// v1.4.0 及之前的设备级 key，只在升级后第一次读取时被「认领」一次，然后就删掉。
    private static let legacyKey = "playback.progress.v1"
    private static let maxEntries = 300
    /// 小于这个秒数不值得记，从头播反而更合理。
    private static let minSeconds: Double = 5
    private static var didMigrateLegacy = false

    /// 当前账号的存储 key；未登录时用 `guest`，登录后自然落到另一个 key。
    private static var scopedKey: String {
        let scope = CredentialStore.shared.activeMid.map { String($0) } ?? "guest"
        return "playback.progress.\(scope).v1"
    }

    static func position(for bvid: String) -> Double {
        guard !bvid.isEmpty, let value = load()[bvid], value.isFinite, value >= minSeconds else {
            return 0
        }
        return value
    }

    static func record(bvid: String, seconds: Double, duration: Double) {
        guard !bvid.isEmpty, seconds.isFinite, seconds >= minSeconds else { return }
        var map = load()

        if duration > 0, seconds >= duration - 3 {
            // 看完了：删掉记录，下次从头播。本来就没记录就不用写盘了。
            guard map.removeValue(forKey: bvid) != nil else { return }
        } else {
            map[bvid] = seconds
            if map.count > maxEntries {
                map = [bvid: seconds]
            }
        }
        UserDefaults.standard.set(map, forKey: scopedKey)
    }

    private static func load() -> [String: Double] {
        migrateLegacyIfNeeded()
        guard let raw = UserDefaults.standard.dictionary(forKey: scopedKey) else { return [:] }
        var map: [String: Double] = [:]
        for (bvid, value) in raw {
            if let seconds = value as? Double, seconds.isFinite {
                map[bvid] = seconds
            }
        }
        return map
    }

    /// 升级迁移：旧的设备级进度按「当前登录的账号」认领一次。
    ///
    /// 认领完就删旧 key —— 留着的话下一个账号登录时又会把它抄一遍，
    /// 等于把「跨账号串进度」这个 bug 换成延迟发作的版本。
    private static func migrateLegacyIfNeeded() {
        guard !didMigrateLegacy else { return }
        didMigrateLegacy = true

        let defaults = UserDefaults.standard
        guard let legacy = defaults.dictionary(forKey: legacyKey) else { return }
        if defaults.dictionary(forKey: scopedKey) == nil {
            defaults.set(legacy, forKey: scopedKey)
        }
        defaults.removeObject(forKey: legacyKey)
    }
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
    final class Coordinator: NSObject, WKNavigationDelegate {
        let webView: WKWebView

        weak var host: PlayerHostView?
        /// 宿主下发的控制通道（倍速 / 续播）。weak：控制器归 SwiftUI 持有。
        weak var controller: PlayerController?
        private let bridge = BridgeHandler()
        private var loadedBVID: String?
        /// 已经下发给网页的倍速。页面重新加载会清零，所以换 bvid 时要一起重置。
        private var appliedRate: Double?
        /// 已经下发给网页的清晰度 qn。页面重新加载后脚本状态归零，同样要重发。
        private var appliedQuality: Int?
        /// 续播位置。页面加载完成后补一次 seek，防止 `t=` 参数被播放器忽略。
        private var startPosition: Double = 0
        /// 续播只补一次：页面内部再跳转（换清晰度、广告位）时不该把用户拽回起点。
        private var startApplied = false
        private var isFullscreen = false
        private var isLeavingFullscreen = false
        private var fullscreenController: FullscreenPlayerViewController?
        /// 登录态是否已经写进 Cookie 仓。没写完之前先攒着 URL，别急着加载。
        private var isCredentialReady = false
        private var pendingURL: URL?
        /// 当前 Cookie 仓里写的是哪个账号。切换 / 退出账号后要重写，否则这一页会沿用上一个身份。
        private var installedMid: Int64?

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

            webView.navigationDelegate = self
            bridge.owner = self
            contentController.add(bridge, name: BridgeHandler.messageName)

            webView.isOpaque = false
            webView.backgroundColor = .black
            webView.scrollView.backgroundColor = .black
            webView.scrollView.isScrollEnabled = false
            webView.scrollView.bounces = false
            webView.scrollView.pinchGestureRecognizer?.isEnabled = false
            webView.allowsLinkPreview = false

            installCredentials()
        }

        /// 把当前账号的 Cookie 写进播放页自己的 Cookie 仓。
        ///
        /// 为什么必须有这一步：播放页是官方 https 页面，但**能拿到哪些清晰度档位是服务端按
        /// 登录态裁的** —— 匿名态最高只到 480P 左右，720P / 1080P 要登录、1080P+ 要大会员。
        /// WebView 的 `websiteDataStore` 是 `.nonPersistent()`，不会自动继承登录页的 Cookie，
        /// 所以不灌一遍的话，清晰度功能整个是空转（用户选了 720P 也会被回落）。
        ///
        /// 账号变了（切换账号 / 退出登录）会先把旧 Cookie 清掉再写：否则退出登录之后，
        /// 这个还活着的播放器仍能用上一个账号的身份继续请求。
        ///
        /// 用的是内存态 Cookie 仓：进程内有效、退出即销毁，不额外落盘。
        private func installCredentials() {
            let activeMid = CredentialStore.shared.activeMid
            let needsReset = installedMid != nil && installedMid != activeMid
            installedMid = activeMid

            let store = webView.configuration.websiteDataStore

            guard let mid = activeMid else {
                // 退出登录：清干净，按匿名加载（清空是幂等的，没登录过也安全）。
                BiliCookieBridge.install([], into: store, reset: true) { [weak self] in
                    self?.flushPendingLoad()
                }
                return
            }

            // 播放页不做写操作，用不到 CSRF —— 少给一条就少一份暴露面。
            let pairs = CredentialStore.shared.cookiePairs(for: mid).filter { $0.name != "bili_jct" }

            BiliCookieBridge.install(pairs, into: store, reset: needsReset) { [weak self] in
                self?.flushPendingLoad()
            }
        }

        /// 登录态就绪（或兜底超时）后，把攒着的地址真正加载出去。重复调用是安全的。
        private func flushPendingLoad() {
            isCredentialReady = true
            guard let url = pendingURL else { return }
            pendingURL = nil
            webView.load(URLRequest(url: url))
        }

        /// 只在 bvid 变化时重新请求，避免 SwiftUI 反复刷新导致播放中断。
        func load(bvid: String, startAt: Double = 0) {
            guard loadedBVID != bvid else { return }
            guard let url = BilibiliPlayerView.playerURL(bvid: bvid, startAt: startAt) else { return }
            loadedBVID = bvid
            appliedRate = nil
            appliedQuality = nil
            startPosition = startAt
            startApplied = false

            // Cookie 还没写完就先记下地址，写完再加载 —— 否则第一个请求就是匿名态，
            // 播放器会按 480P 起播，之后再切清晰度也上不去。
            if isCredentialReady, installedMid == CredentialStore.shared.activeMid {
                webView.load(URLRequest(url: url))
            } else {
                pendingURL = url
                // 已经就绪但账号变了（切换 / 退出）：重写 Cookie 再加载这一页。
                if isCredentialReady {
                    isCredentialReady = false
                    installCredentials()
                }
            }
        }

        /// 把宿主当前选中的倍速同步进网页。同一档位只下发一次，别跟着 SwiftUI 刷新反复 eval。
        func applyRate(_ rate: Double?) {
            guard let rate, appliedRate != rate else { return }
            appliedRate = rate
            webView.evaluateJavaScript(
                "window.__fbSetRate && window.__fbSetRate(\(rate))",
                completionHandler: nil
            )
        }

        /// 把宿主持久化的清晰度同步进网页。同样只在档位变化（或页面重载）时下发，
        /// 否则每次 SwiftUI 刷新都让脚本重走一遍「点菜单」，播放器会不停闪面板。
        func applyQuality(_ quality: PlayerQuality?) {
            guard let quality, appliedQuality != quality.qn else { return }
            appliedQuality = quality.qn
            webView.evaluateJavaScript(
                "window.__fbSetQuality && window.__fbSetQuality(\(quality.qn))",
                completionHandler: nil
            )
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
            case "progress":
                // 网页按 8 秒节流回传，这里只做落盘，不触发任何 UI 刷新。
                guard let bvid = loadedBVID else { return }
                let seconds = (payload["t"] as? NSNumber)?.doubleValue ?? 0
                let duration = (payload["duration"] as? NSNumber)?.doubleValue ?? 0
                PlaybackProgress.record(bvid: bvid, seconds: seconds, duration: duration)
            case "quality":
                // 实际在播的档位。权限不足时官方播放器会自己回落，界面跟着换文案。
                let qn = (payload["qn"] as? NSNumber)?.intValue ?? 0
                if let reported = PlayerQuality.matching(qn), let controller {
                    DispatchQueue.main.async {
                        controller.noteActualQuality(reported)
                    }
                }
            case "qualityFailed":
                let qn = (payload["qn"] as? NSNumber)?.intValue ?? 0
                if let controller {
                    DispatchQueue.main.async {
                        controller.noteQualityFailure(qn: qn)
                    }
                }
            default:
                break
            }
        }

        /// 页面加载完成：之前在 about:blank 上下发的倍速 / seek 等于没生效，这里补一次。
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            appliedRate = nil
            appliedQuality = nil
            if let controller {
                applyRate(controller.rate)
                applyQuality(controller.quality)
                // 只补一次 seek，之后由用户自己控制；脚本内部还会等 metadata 就绪。
                if !startApplied, startPosition >= 5 {
                    startApplied = true
                    controller.seek(to: startPosition)
                }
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

            let fullscreen = FullscreenPlayerViewController(webView: webView, player: controller)
            fullscreen.modalPresentationStyle = .fullScreen
            fullscreen.modalTransitionStyle = .crossDissolve
            fullscreen.onClose = { [weak self] in
                self?.leaveFullscreen()
            }

            isFullscreen = true
            PlayerOrientationGate.isFullscreenActive = true
            // 先把 WebView 挂到全屏容器上再 present，避免 present 动画期间出现一段黑屏。
            fullscreen.loadViewIfNeeded()
            fullscreenController = fullscreen

            // 已经 present 了别的页面时，从最上层继续 present，避免 "whose view is not in the window hierarchy"。
            let presenter = root.presentedViewController ?? root
            // 先喊一次：转场动画期间网页就已经拿到新尺寸了，早一点钉住能少一帧错位。
            // present 完成后再补一次，覆盖「动画结束才真正布局」的情况。
            syncNativeFullscreen(true)
            presenter.present(fullscreen, animated: true) { [weak self] in
                self?.syncNativeFullscreen(true)
            }
        }

        /// 把「原生是否处于全屏」同步给注入脚本。
        ///
        /// 脚本据此给 `<html>` 加 / 摘 `fb-native-full`：这个 class 负责把播放器的整条容器链
        /// 钉成视口大小。不这么做的话，WebView 虽然被挪进了横屏容器，播放页内部仍按挪之前的
        /// 尺寸摆放，表现为「画面缩在屏幕中间、控件栏位置错乱」。
        private func syncNativeFullscreen(_ active: Bool) {
            webView.evaluateJavaScript(
                "window.__fbNativeFullscreen && window.__fbNativeFullscreen(\(active))",
                completionHandler: nil
            )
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

            // 先摘掉全屏布局 class，再挂回小窗，否则回到竖屏卡片时容器还是整屏。
            syncNativeFullscreen(false)
            host?.attach(webView)

            if let scene = host?.window?.windowScene {
                host?.window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            }
        }
    }
}

/// 全屏播放容器：横屏呈现，把同一个 WebView 实例移进来，播放进度不中断。
///
/// 清晰度入口原先只挂在详情页的 SwiftUI 叠层上，进了全屏就整块被盖住 —— 想改档位得先退出全屏。
/// 这里给全屏补一份原生入口（右上角胶囊 + 深色档位菜单），读写的仍是同一个 `PlayerController`：
/// 两处选择一致，档位照旧跨视频记住，切档失败的提示也改由这一层弹。
final class FullscreenPlayerViewController: UIViewController {
    private let webView: WKWebView
    /// 清晰度通道。weak：控制器归详情页的 `@StateObject` 持有，全屏只是借用。
    private weak var player: PlayerController?
    var onClose: (() -> Void)?

    private let closeButton = UIButton(type: .system)
    private let qualityButton = FullscreenQualityButton()
    private let qualityPanel = UIView()
    private let qualityStack = UIStackView()
    private let toastContainer = UIView()
    private let toastLabel = UILabel()

    private var dismissLayer: UIControl?
    private var toastWorkItem: DispatchWorkItem?
    private var cancellables: Set<AnyCancellable> = []

    init(webView: WKWebView, player: PlayerController?) {
        self.webView = webView
        self.player = player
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

        installWebView()
        installCloseButton()
        installQualityButton()
        installQualityPanel()
        installToast()
        bindPlayer()
        refreshQuality()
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

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hideQualityPanel()
    }

    // MARK: - 搭界面

    private func installWebView() {
        webView.removeFromSuperview()
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.frame = view.bounds
        view.addSubview(webView)
    }

    private func installCloseButton() {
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

    private func installQualityButton() {
        qualityButton.translatesAutoresizingMaskIntoConstraints = false
        qualityButton.addTarget(self, action: #selector(toggleQualityPanel), for: .touchUpInside)
        view.addSubview(qualityButton)

        NSLayoutConstraint.activate([
            qualityButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            qualityButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16)
        ])
    }

    private func installQualityPanel() {
        qualityPanel.backgroundColor = UIColor(white: 0.11, alpha: 0.97)
        qualityPanel.layer.cornerRadius = 14
        qualityPanel.layer.borderWidth = 1
        qualityPanel.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        qualityPanel.clipsToBounds = true
        qualityPanel.alpha = 0
        qualityPanel.isHidden = true
        qualityPanel.translatesAutoresizingMaskIntoConstraints = false

        qualityStack.axis = .vertical
        qualityStack.spacing = 0
        qualityStack.translatesAutoresizingMaskIntoConstraints = false
        qualityPanel.addSubview(qualityStack)
        view.addSubview(qualityPanel)

        let bottom = qualityPanel.bottomAnchor.constraint(
            lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12
        )
        bottom.priority = .defaultHigh

        NSLayoutConstraint.activate([
            qualityPanel.trailingAnchor.constraint(equalTo: qualityButton.trailingAnchor),
            qualityPanel.topAnchor.constraint(equalTo: qualityButton.bottomAnchor, constant: 8),
            qualityPanel.widthAnchor.constraint(equalToConstant: 224),
            bottom,
            qualityStack.topAnchor.constraint(equalTo: qualityPanel.topAnchor, constant: 6),
            qualityStack.leadingAnchor.constraint(equalTo: qualityPanel.leadingAnchor, constant: 6),
            qualityStack.trailingAnchor.constraint(equalTo: qualityPanel.trailingAnchor, constant: -6),
            qualityStack.bottomAnchor.constraint(equalTo: qualityPanel.bottomAnchor, constant: -6)
        ])
    }

    private func installToast() {
        toastContainer.backgroundColor = UIColor(white: 0.2, alpha: 0.92)
        toastContainer.layer.cornerRadius = 13
        toastContainer.alpha = 0
        toastContainer.isHidden = true
        toastContainer.isUserInteractionEnabled = false
        toastContainer.translatesAutoresizingMaskIntoConstraints = false

        toastLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        toastLabel.textColor = .white
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 0
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastContainer.addSubview(toastLabel)
        view.addSubview(toastContainer)

        NSLayoutConstraint.activate([
            toastContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -22),
            toastContainer.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.8),
            toastLabel.leadingAnchor.constraint(equalTo: toastContainer.leadingAnchor, constant: 14),
            toastLabel.trailingAnchor.constraint(equalTo: toastContainer.trailingAnchor, constant: -14),
            toastLabel.topAnchor.constraint(equalTo: toastContainer.topAnchor, constant: 8),
            toastLabel.bottomAnchor.constraint(equalTo: toastContainer.bottomAnchor, constant: -8)
        ])
    }

    // MARK: - 和控制器同步

    private func bindPlayer() {
        guard let player else { return }

        // @Published 在 willSet 阶段发事件，所以要等一帧再读最新值（receive(on:) 就是干这个的）。
        player.$quality
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshQuality() }
            .store(in: &cancellables)

        player.$actualQuality
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshQuality() }
            .store(in: &cancellables)

        // 切档失败的提示由这一层弹：详情页被全屏盖着，那边弹了也看不见，还会把通知清掉。
        player.$qualityFailure
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notice in
                guard let self, let notice else { return }
                self.showToast(notice)
                self.player?.clearQualityFailure()
            }
            .store(in: &cancellables)
    }

    private func refreshQuality() {
        // 没有控制器也把持久化的档位写上去：按钮上不能留个空白。
        let shown = player?.actualQuality ?? player?.quality ?? PlayerQualityPreference.current
        qualityButton.setTitle(shown.short)
        qualityButton.accessibilityLabel = "播放清晰度，当前 \(shown.short)，点开可切换"
        // 只有面板开着才重建行，省得每次档位刷新都白建一遍视图。
        if dismissLayer != nil { rebuildQualityRows() }
    }

    private func rebuildQualityRows() {
        for subview in qualityStack.arrangedSubviews {
            qualityStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        guard let player else { return }

        for item in PlayerQuality.all {
            let row = QualityRow(quality: item)
            row.apply(
                selected: item.qn == player.quality.qn,
                playing: player.actualQuality?.qn == item.qn
            )
            row.addTarget(self, action: #selector(handleQualityRowTap(_:)), for: .touchUpInside)
            qualityStack.addArrangedSubview(row)
        }
    }

    // MARK: - 档位菜单

    @objc private func toggleQualityPanel() {
        if dismissLayer != nil { hideQualityPanel() } else { showQualityPanel() }
    }

    private func showQualityPanel() {
        rebuildQualityRows()
        guard dismissLayer == nil else { return }

        // 面板外面铺一层透明的点击层：点空白处收起菜单，同时挡住误触画面。
        let catcher = UIControl()
        catcher.translatesAutoresizingMaskIntoConstraints = false
        catcher.addTarget(self, action: #selector(hideQualityPanel), for: .touchUpInside)
        view.insertSubview(catcher, belowSubview: qualityPanel)
        NSLayoutConstraint.activate([
            catcher.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            catcher.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            catcher.topAnchor.constraint(equalTo: view.topAnchor),
            catcher.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        dismissLayer = catcher

        qualityPanel.isHidden = false
        qualityPanel.transform = CGAffineTransform(translationX: 0, y: -6)
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut]) {
            self.qualityPanel.alpha = 1
            self.qualityPanel.transform = .identity
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @objc private func hideQualityPanel() {
        guard dismissLayer != nil else { return }
        dismissLayer?.removeFromSuperview()
        dismissLayer = nil
        UIView.animate(withDuration: 0.14, animations: {
            self.qualityPanel.alpha = 0
        }, completion: { _ in
            self.qualityPanel.isHidden = true
        })
    }

    @objc private func handleQualityRowTap(_ sender: UIControl) {
        guard let row = sender as? QualityRow else { return }
        let item = row.quality
        hideQualityPanel()
        guard let player else { return }

        if item.qn == player.quality.qn {
            // 同一档再点一次 = 重新应用：档位被回落、或在官方控件里手动改过之后，
            // 「再选一次」是最自然的纠正动作。
            guard player.actualQuality?.qn != item.qn else { return }
            player.retryQuality()
            showToast("正在重新应用 \(item.name)")
            return
        }

        player.setQuality(item)
        showToast("正在切到 \(item.name)…")
    }

    // MARK: - 提示

    private func showToast(_ text: String) {
        toastLabel.text = text
        toastContainer.isHidden = false
        toastWorkItem?.cancel()
        view.bringSubviewToFront(toastContainer)
        UIView.animate(withDuration: 0.16) { self.toastContainer.alpha = 1 }

        let item = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.2, animations: {
                self?.toastContainer.alpha = 0
            }, completion: { _ in
                self?.toastContainer.isHidden = true
            })
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    @objc private func handleClose() {
        onClose?()
    }
}

/// 全屏右上角的清晰度胶囊：和播放器里的角标同款（深色半透明底 + 白字 + 小箭头）。
private final class FullscreenQualityButton: UIControl {
    private let label = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.down"))

    init() {
        super.init(frame: .zero)
        backgroundColor = UIColor.black.withAlphaComponent(0.45)
        layer.cornerRadius = 14
        isAccessibilityElement = true
        accessibilityTraits = .button

        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white

        chevron.tintColor = UIColor.white.withAlphaComponent(0.7)
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 8, weight: .bold)
        chevron.contentMode = .scaleAspectFit
        chevron.setContentHuggingPriority(.required, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [label, chevron])
        stack.axis = .horizontal
        stack.spacing = 4
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTitle(_ text: String) {
        label.text = text
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.65 : 1 }
    }
}

/// 档位菜单的一行。用 `UIControl` 而不是 `UIButton`：这里要的是「行」的点击区，不是按钮样式。
private final class QualityRow: UIControl {
    let quality: PlayerQuality

    private let nameLabel = UILabel()
    private let noteLabel = UILabel()
    private let checkView = UIImageView(image: UIImage(systemName: "checkmark"))

    init(quality: PlayerQuality) {
        self.quality = quality
        super.init(frame: .zero)

        nameLabel.text = quality.name
        nameLabel.textColor = .white
        nameLabel.font = .systemFont(ofSize: 13.5, weight: .medium)

        noteLabel.text = quality.note
        noteLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        noteLabel.font = .systemFont(ofSize: 10.5)

        checkView.tintColor = UIColor(Theme.accent)
        checkView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        checkView.contentMode = .scaleAspectFit
        checkView.setContentHuggingPriority(.required, for: .horizontal)

        let text = UIStackView(arrangedSubviews: [nameLabel, noteLabel])
        text.axis = .vertical
        text.spacing = 1

        let row = UIStackView(arrangedSubviews: [text, checkView])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            checkView.widthAnchor.constraint(equalToConstant: 15)
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(selected: Bool, playing: Bool) {
        nameLabel.font = .systemFont(ofSize: 13.5, weight: selected ? .semibold : .medium)
        checkView.isHidden = !selected
        noteLabel.textColor = playing ? UIColor(Theme.accent) : UIColor.white.withAlphaComponent(0.55)
        noteLabel.text = playing ? "\(quality.note) · 当前在播" : quality.note
        accessibilityLabel = "\(quality.name)，\(quality.note)"
        accessibilityValue = selected ? "已选" : nil
    }

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? UIColor.white.withAlphaComponent(0.08) : .clear
        }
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
