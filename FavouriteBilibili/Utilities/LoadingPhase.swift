import Foundation

/// 列表页的加载状态。
enum LoadingPhase: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)

    var isLoading: Bool {
        self == .loading
    }
}
