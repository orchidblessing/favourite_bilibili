import UIKit
import ImageIO
import CryptoKit

/// 跨 actor 传图的包装。
///
/// `UIImage` 不是 `Sendable`。解码发生在 `ImageDiskCache` 这个 actor 里（避免占主线程），
/// 结果要交给界面，所以用这个显式标注 `@unchecked Sendable` 的盒子带出来 ——
/// 图片在这里是只读的，不存在并发写同一个实例的路径。
struct SendableImage: @unchecked Sendable {
    let image: UIImage
}

/// 同一张图在同一时刻只下载一次。
///
/// 首页一屏里同一位 UP 常有好几条投稿，头像 URL 完全相同；几张卡同时出现时，
/// 每个 `RemoteImage` 都会发现「内存没有、磁盘也还没落」，于是并发下载同一张图。
/// 这里按 URL 把并发请求合并成一次，其余等结果 —— 既省流量，也少一半图床请求。
actor InflightImageRequests {
    static let shared = InflightImageRequests()

    private var tasks: [String: Task<SendableImage?, Never>] = [:]

    func image(
        for url: URL,
        load: @escaping @Sendable () async -> SendableImage?
    ) async -> SendableImage? {
        let key = url.absoluteString
        if let running = tasks[key] {
            return await running.value
        }

        let task = Task { await load() }
        tasks[key] = task
        let result = await task.value
        tasks[key] = nil
        return result
    }
}

/// 封面 / 头像的磁盘缓存。
///
/// 为什么要自己管一层：
/// 1. **降采样**：一张 800×500 的封面解码后接近 1.6 MB，首页几十张卡片能把内存顶到上百 MB。
///    这里按显示尺寸把最长边缩到 `maxPixel` 再落盘，内存里也只存缩略图。
/// 2. **可精确清理**：文件名取 URL 的 SHA256，所以「删掉某条视频的封面」能精确命中，
///    而不是像 `URLCache` 那样只能整锅端。
actor ImageDiskCache {
    static let shared = ImageDiskCache()

    private let folder: URL?
    private let maxDiskBytes: Int64 = 120 * 1024 * 1024
    private var storeCount = 0

    init() {
        let manager = FileManager.default
        let base = manager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FavouriteBilibili/covers", isDirectory: true)
        if let base {
            try? manager.createDirectory(at: base, withIntermediateDirectories: true)
        }
        folder = base
    }

    // MARK: - 读

    /// 命中磁盘就直接返回（已降采样），不再走网络。
    func image(for url: URL, maxPixel: CGFloat) -> SendableImage? {
        guard let file = fileURL(for: url), let data = try? Data(contentsOf: file) else { return nil }
        guard let image = Self.downsample(data, maxPixel: maxPixel) else { return nil }
        return SendableImage(image: image)
    }

    func contains(_ url: URL) -> Bool {
        guard let file = fileURL(for: url) else { return false }
        return FileManager.default.fileExists(atPath: file.path)
    }

    // MARK: - 写

    /// 收到原始数据：降采样 → 落盘 → 返回可直接显示的图。
    func store(_ data: Data, for url: URL, maxPixel: CGFloat) -> SendableImage? {
        guard let image = Self.downsample(data, maxPixel: maxPixel) else { return nil }
        if let file = fileURL(for: url) {
            // JPEG 不支持透明，封面也不需要；转 JPEG 省空间。
            if let jpeg = image.jpegData(compressionQuality: 0.82) {
                do {
                    try jpeg.write(to: file, options: .atomic)
                } catch {
                    // 落盘失败不影响这次显示，下次还会重新下；只留一条类型日志，别静默。
                    SafeLog.info("封面落盘失败：\(type(of: error))")
                }
            }
        }
        storeCount += 1
        // 每 25 张检查一次总量，避免每张图都全目录 stat 一遍。
        if storeCount % 25 == 0 {
            trimIfNeeded()
        }
        return SendableImage(image: image)
    }

    // MARK: - 清理

    func totalBytes() -> Int64 {
        guard let folder else { return 0 }
        let keys: Set<URLResourceKey> = [.fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        return urls.reduce(Int64(0)) { partial, url in
            let size = (try? url.resourceValues(forKeys: keys).fileSize) ?? 0
            return partial + Int64(size)
        }
    }

    @discardableResult
    func purgeAll() -> Int64 {
        let size = totalBytes()
        guard let folder else { return 0 }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return size
    }

    /// 精确删除若干张图（按视频清理封面时用）。
    @discardableResult
    func purge(urls: [URL]) -> Int {
        var removed = 0
        for url in urls {
            guard let file = fileURL(for: url) else { continue }
            if (try? FileManager.default.removeItem(at: file)) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// 删除最后修改时间早于 `date` 的图。
    @discardableResult
    func purge(olderThan date: Date) -> Int {
        guard let folder else { return 0 }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var removed = 0
        for url in urls {
            let modified = (try? url.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            if modified < date, (try? FileManager.default.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }

    // MARK: - 内部

    private func trimIfNeeded() {
        guard let folder else { return }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var items: [(url: URL, size: Int64, date: Date)] = urls.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url, Int64(values?.fileSize ?? 0), values?.contentModificationDate ?? .distantPast)
        }

        var total = items.reduce(Int64(0)) { $0 + $1.size }
        guard total > maxDiskBytes else { return }

        // 从最旧的开始删，直到回到预算以内。
        items.sort { $0.date < $1.date }
        for item in items where total > maxDiskBytes {
            if (try? FileManager.default.removeItem(at: item.url)) != nil {
                total -= item.size
            }
        }
    }

    private func fileURL(for url: URL) -> URL? {
        guard let folder else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".jpg")
    }

    /// 解码时直接产出缩略图，不把原图整张读进内存。
    nonisolated static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixel, 64)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

extension UIImage {
    /// 解码后占用的字节数，给 `NSCache` 当 cost 用。
    var decodedByteCost: Int {
        guard let cgImage else { return 1 }
        return max(cgImage.bytesPerRow * cgImage.height, 1)
    }
}
