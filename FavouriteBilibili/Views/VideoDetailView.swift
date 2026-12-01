import SwiftUI
import UIKit

struct VideoDetailView: View {
    let video: VideoSummary

    @Environment(\.openURL) private var openURL
    @State private var detail: VideoDetail?
    @State private var loadError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BilibiliPlayerView(bvid: video.bvid)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .background(Color.black)

                VStack(alignment: .leading, spacing: 14) {
                    Text(detail?.title ?? video.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)

                    statsRow

                    Divider()

                    ownerRow

                    if let desc = detail?.desc, !desc.isEmpty {
                        Text(desc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }

                    if let loadError {
                        Text(loadError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text("视频内容版权归哔哩哔哩及原作者所有。本应用仅用于个人学习研究，不提供下载与二次分发。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("视频")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    openInBilibiliApp()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .accessibilityLabel("在哔哩哔哩客户端中打开")
            }
        }
        .task {
            await loadDetail()
        }
    }

    private var statsRow: some View {
        HStack(spacing: 14) {
            if let views = detail?.stat.view ?? video.viewCount {
                label("play.circle", views.playCountText)
            }
            if let danmaku = detail?.stat.danmaku {
                label("text.bubble", danmaku.playCountText)
            }
            if let like = detail?.stat.like {
                label("hand.thumbsup", like.playCountText)
            }
            if let durationText = detail?.durationText ?? video.durationText {
                label("clock", durationText)
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func label(_ systemImage: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.caption2)
            Text(text)
                .monospacedDigit()
        }
    }

    private var ownerRow: some View {
        HStack(spacing: 10) {
            RemoteImage(url: URL.bilibiliImage(detail?.owner.face), aspectRatio: 1, cornerRadius: 22)
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(detail?.owner.name ?? video.ownerName)
                    .font(.subheadline.weight(.medium))
                if let date = detail?.publishDateText {
                    Text(date)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
    }

    @MainActor
    private func loadDetail() async {
        guard detail == nil else { return }
        do {
            detail = try await APIClient.shared.fetch(.videoDetail(bvid: video.bvid), as: VideoDetail.self)
            loadError = nil
        } catch {
            SafeLog.error(error)
            loadError = error.localizedDescription
        }
    }

    private func openInBilibiliApp() {
        guard let appURL = URL(string: "bilibili://video/\(video.bvid)") else { return }
        let webURL = URL(string: "https://www.bilibili.com/video/\(video.bvid)")

        openURL(appURL) { accepted in
            guard !accepted, let webURL else { return }
            _ = openURL(webURL)
        }
    }
}

#Preview {
    NavigationStack {
        VideoDetailView(
            video: VideoSummary(
                bvid: "BV1xx411c7mD",
                title: "示例视频标题",
                coverURL: nil,
                ownerName: "示例 UP 主",
                viewCount: 123_456,
                durationText: "3:20"
            )
        )
    }
}
