import SwiftUI

/// 搜索 / 详情页用的竖版卡片。
struct VideoCardView: View {
    let video: VideoSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                RemoteImage(url: video.coverURL)

                if let duration = video.durationText {
                    Text(duration)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(6)
                }
            }

            Text(video.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle")
                    .font(.caption2)
                Text(video.ownerName)
                    .font(.caption)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if let views = video.viewCount {
                    Text("\(views.playCountText) 播放")
                        .font(.caption)
                        .monospacedDigit()
                }
            }
            .foregroundStyle(.secondary)
        }
        // 旁白把「标题 + UP + 播放量」读成一整条，而不是拆成三段零散文字。
        .accessibilityElement(children: .combine)
    }
}

/// 首页瀑布流卡片。
///
/// 和 `VideoCardView` 的区别：封面高度按条目自带的比例走（错落），
/// 额外带 NEW 角标与 UP 头像。
struct FeedCardView: View {
    let video: FeedVideo
    /// 打开过详情页（不一定看完）。和「已缓存」无关，只是提醒刷到哪了。
    var isWatched: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(url: video.coverURL, aspectRatio: video.coverAspect, cornerRadius: 10)

                HStack(alignment: .bottom, spacing: 6) {
                    if video.isNew {
                        Text("NEW")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(Theme.accentInk)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                LinearGradient(
                                    colors: [Theme.accentSoft, Theme.accent],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                    }

                    Spacer(minLength: 0)

                    if !video.durationText.isEmpty {
                        Text(video.durationText)
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
            .overlay(alignment: .topTrailing) {
                if isWatched {
                    Text("已看")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.5), in: Capsule())
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }

            Text(video.title)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 7)

            HStack(spacing: 5) {
                avatar

                Text(video.upName)
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                Image(systemName: "play.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                Text(video.play.playCountText)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .padding(.top, 6)
        }
        .padding(6)
        .background(
            Theme.card,
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        // 一张卡片对旁白只算一个元素，读的时候是「标题，UP 名，播放量」。
        .accessibilityElement(children: .combine)
    }

    private var avatar: some View {
        Group {
            if let url = video.upAvatarURL {
                RemoteImage(url: url, aspectRatio: 1, cornerRadius: 8, maxPixel: 120)
            } else {
                Circle().fill(Theme.fill)
            }
        }
        .frame(width: 16, height: 16)
    }
}
