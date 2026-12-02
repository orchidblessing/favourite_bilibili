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
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        if PlayerOrientationGate.isFullscreenActive {
            return .landscape
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    }
}
