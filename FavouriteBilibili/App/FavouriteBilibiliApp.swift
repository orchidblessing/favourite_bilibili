import SwiftUI
import UIKit

@main
struct FavouriteBilibiliApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var authStore = AuthStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(authStore)
                .tint(Color("AccentColor"))
        }
    }
}

/// 方向闸门：Info.plist 为播放器全屏放开了横屏，这里把平时的方向重新锁回竖屏，
/// 只有播放器全屏容器存在时才放开横屏，避免首页、列表页跟着设备旋转。
///
/// 只支持 iPhone（`TARGETED_DEVICE_FAMILY = 1`）；iPad 上以兼容模式运行，同样锁竖屏。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        PlayerOrientationGate.isFullscreenActive ? .landscape : .portrait
    }
}
