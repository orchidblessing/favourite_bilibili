import SwiftUI
import UIKit

extension AnimeLinkState {
    var tint: Color {
        switch self {
        case .unknown: return Color.secondary
        case .alive: return Color(red: 0.18, green: 0.71, blue: 0.50)
        case .dead: return Color(red: 0.88, green: 0.30, blue: 0.32)
        case .blocked: return Color(red: 0.92, green: 0.62, blue: 0.16)
        }
    }
}

/// 周历里的一张番剧卡。
struct AnimeCardView: View {
    let item: AnimeItem
    let episode: Int
    let isFinished: Bool
    let isAutoAdvanced: Bool
    let progress: Double
    let isChecking: Bool

    var onOpen: () -> Void
    var onBump: () -> Void
    var onEdit: () -> Void
    var onReplaceLink: () -> Void
    var onCheckLink: () -> Void
    var onDelete: () -> Void

    private let accent = Color(red: 0.98, green: 0.45, blue: 0.60)

    private var isDead: Bool { item.linkState == .dead }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            summaryRow
            actionRow
        }
        .padding(10)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isDead ? AnimeLinkState.dead.tint.opacity(0.35) : Color(uiColor: .separator).opacity(0.4),
                    lineWidth: 0.8
                )
        )
        .opacity(isFinished ? 0.6 : 1)
    }

    // MARK: - 主区域（点击封面 / 番名直接打开）

    /// 点卡片上半区就走这里：链接失效时去换链接，否则直接打开。
    private var primaryAction: () -> Void {
        isDead ? onReplaceLink : onOpen
    }

    private var summaryRow: some View {
        Button(action: primaryAction) {
            HStack(alignment: .top, spacing: 10) {
                cover
                info
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(
            item.title.isEmpty
                ? (isDead ? "未命名番剧，链接失效，点击更换链接" : "未命名番剧")
                : (isDead ? "\(item.title)，链接失效，点击更换链接" : item.title)
        )
    }

    // MARK: - 封面

    private var cover: some View {
        ZStack(alignment: .topLeading) {
            if item.cover.isEmpty {
                coverPlaceholder
            } else {
                RemoteImage(url: URL(string: item.cover), aspectRatio: 16.0 / 10.0, cornerRadius: 9)
            }

            HStack(spacing: 4) {
                if item.total > 0 && !isFinished {
                    badge("EP\(episode)")
                }
                Spacer(minLength: 0)
                if isDead {
                    badge("失效", tint: AnimeLinkState.dead.tint)
                }
            }
            .padding(5)
        }
        .frame(width: 96, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var coverPlaceholder: some View {
        ZStack {
            LinearGradient(
                colors: [accent.opacity(0.35), accent.opacity(0.15)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(String(item.title.prefix(1)))
                .font(.system(size: 22, weight: .heavy))
                .foregroundStyle(.white.opacity(0.9))
        }
        .frame(width: 96, height: 60)
    }

    private func badge(_ text: String, tint: Color = Color.black.opacity(0.55)) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tint, in: Capsule())
    }

    // MARK: - 文字区

    private var info: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title.isEmpty ? "未命名番剧" : item.title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 5) {
                if !item.time.isEmpty {
                    Image(systemName: "clock")
                        .font(.system(size: 9, weight: .semibold))
                    Text(item.time)
                } else {
                    Text("时间未定")
                }

                Text("·")
                    .foregroundStyle(.quaternary)

                Text(episodeText)
                    .monospacedDigit()

                if isAutoAdvanced {
                    Text("自动")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(accent.opacity(0.14), in: Capsule())
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if item.total > 0 {
                progressBar
            } else if !item.note.isEmpty {
                Text(item.note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var episodeText: String {
        if item.total > 0 {
            return isFinished ? "已完结 · \(item.total) 集" : "第 \(episode) / \(item.total) 集"
        }
        return "第 \(episode) 集 · 连载中"
    }

    private var progressBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(uiColor: .quaternarySystemFill))
                Capsule()
                    .fill(accent)
                    .frame(width: max(0, min(proxy.size.width, proxy.size.width * progress)))
            }
        }
        .frame(height: 3)
    }

    // MARK: - 操作

    private var actionRow: some View {
        HStack(spacing: 6) {
            if isDead {
                actionButton(
                    title: "换链接",
                    icon: "link",
                    tint: AnimeLinkState.dead.tint,
                    action: onReplaceLink
                )
            }

            actionButton(title: "+1 集", icon: "plus", tint: .secondary, action: onBump)

            if item.resolvedURL != nil, !isDead {
                Text(AnimeLink.hostLabel(item.url))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.leading, 2)
                    .onTapGesture { onOpen() }
            }

            Spacer(minLength: 0)

            if isChecking {
                ProgressView()
                    .controlSize(.mini)
                    .padding(.trailing, 2)
            }

            menu
        }
    }

    private func actionButton(title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .bold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(tint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var menu: some View {
        Menu {
            Button {
                onEdit()
            } label: {
                Label("编辑信息", systemImage: "square.and.pencil")
            }

            Button {
                onReplaceLink()
            } label: {
                Label("维护链接", systemImage: "link")
            }

            Button {
                onCheckLink()
            } label: {
                Label("检测链接", systemImage: "waveform.path.ecg")
            }

            if let url = item.resolvedURL {
                Divider()
                ShareLink(item: url) {
                    Label("分享链接", systemImage: "square.and.arrow.up")
                }
            }

            Divider()

            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("删除", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 26)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 卡片主区域按下时轻微缩放 + 变淡，替代按钮本身的默认高亮。
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
