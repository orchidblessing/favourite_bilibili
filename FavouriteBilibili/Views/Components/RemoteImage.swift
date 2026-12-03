import SwiftUI
import UIKit

/// 带「内存 + 磁盘」两级缓存的图片视图。
///
/// 为什么不用 `AsyncImage`：
/// 1. 图床对 `Referer` 有校验，需要自定义请求头；
/// 2. `AsyncImage` 会把原图整张解码进内存（一张 800×500 封面 ≈ 1.6 MB），
///    瀑布流滚两屏就能把内存顶到上百 MB；
/// 3. 重新进页面会重复下载。
///
/// 现在：网络数据交给 `ImageDiskCache` 降采样成最长边 `maxPixel` 的 JPEG 落盘，
/// 内存里只留缩略图（带 cost，按字节淘汰），第二次打开直接读本地。
struct RemoteImage: View {
    let url: URL?
    var aspectRatio: CGFloat = 16.0 / 9.0
    var cornerRadius: CGFloat = 12
    /// 最长边像素。卡片宽度约 180pt，按 @3x 算 540 够；整幅封面留到 640 以免发虚。
    var maxPixel: CGFloat = 640

    @State private var image: UIImage?
    @State private var isLoading = false

    private static let memoryCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 48 * 1024 * 1024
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

        if let cached = Self.memoryCache.object(forKey: url as NSURL) {
            image = cached
            return
        }

        isLoading = true
        defer { isLoading = false }

        // 1. 先看磁盘：命中就完全不出网。
        if let disk = await ImageDiskCache.shared.image(for: url, maxPixel: maxPixel) {
            store(disk.image, for: url)
            return
        }

        // 2. 再走网络：下载后立刻降采样 + 落盘。
        guard let result = try? await BiliSession.image.data(for: BiliSession.imageRequest(url)),
              let http = result.1 as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return
        }

        if let stored = await ImageDiskCache.shared.store(result.0, for: url, maxPixel: maxPixel) {
            store(stored.image, for: url)
        }
    }

    private func store(_ image: UIImage, for url: URL) {
        Self.memoryCache.setObject(image, forKey: url as NSURL, cost: image.decodedByteCost)
        self.image = image
    }
}
