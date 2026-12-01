import SwiftUI

/// 首页推荐流卡片。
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
    }
}
