import SwiftUI
import UIKit

/// 带内存缓存的图片视图。
///
/// 之所以不用 `AsyncImage`：图片 CDN 对 `Referer` 有校验，需要自定义请求头，
/// 同时避免列表滚动时重复下载。
struct RemoteImage: View {
    let url: URL?
    var aspectRatio: CGFloat = 16.0 / 9.0
    var cornerRadius: CGFloat = 12

    @State private var image: UIImage?
    @State private var isLoading = false

    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 120
        return cache
    }()

    var body: some View {
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: url) {
                await load()
            }
    }

    private var placeholder: some View {
        ZStack {
            Color(uiColor: .secondarySystemFill)
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "play.rectangle")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @MainActor
    private func load() async {
        guard let url else { return }

        if let cached = Self.cache.object(forKey: url as NSURL) {
            image = cached
            return
        }

        isLoading = true
        defer { isLoading = false }

        var request = URLRequest(url: url)
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return
            }
            guard let decoded = UIImage(data: data) else { return }
            Self.cache.setObject(decoded, forKey: url as NSURL)
            image = decoded
        } catch {
            // 封面加载失败不影响主流程，保持占位图即可。
            return
        }
    }
}
