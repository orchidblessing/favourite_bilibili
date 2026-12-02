import SwiftUI
import UIKit

/// 链接维护面板。
///
/// 番剧站的播放页经常整站换域名，所以这里把「换主链接 / 备用链接 / 标记失效」放在一个地方，
/// 换下来的旧地址不会丢，随时能切回去。
struct AnimeLinkSheet: View {
    @EnvironmentObject private var store: AnimeStore
    @Environment(\.dismiss) private var dismiss

    let itemID: String

    @State private var newLink = ""
    @State private var altDraft = ""
    @State private var isChecking = false
    @State private var feedback: String?
    @State private var browserTarget: BrowserTarget?
    @State private var videoTarget: VideoTarget?

    private let accent = Color(red: 0.98, green: 0.45, blue: 0.60)

    var body: some View {
        Group {
            if let item = store.item(id: itemID) {
                form(for: item)
            } else {
                EmptyStateView(
                    title: "这条番已经不在了",
                    systemImage: "questionmark.folder",
                    message: "可能在其它页面被删除了。"
                )
            }
        }
        .navigationTitle("维护链接")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
                    .fontWeight(.semibold)
            }
        }
        .sheet(item: $browserTarget) { target in
            SafariView(url: target.url)
                .ignoresSafeArea()
        }
        .sheet(item: $videoTarget) { target in
            NavigationStack {
                VideoDetailView(video: target.summary)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { videoTarget = nil }
                        }
                    }
            }
        }
    }

    private func form(for item: AnimeItem) -> some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))

                    Text(item.url.isEmpty ? "还没有填链接" : item.url)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)

                    HStack(spacing: 8) {
                        stateBadge(item.linkState)
                        if item.linkState != .unknown {
                            Text(AnimeWeek.relativeText(fromMilliseconds: item.lastCheckedAt))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(.vertical, 2)

                HStack(spacing: 10) {
                    Button("打开") {
                        open(item)
                    }
                    Button("复制") {
                        UIPasteboard.general.string = item.url
                        feedback = "已复制到剪贴板"
                    }
                    Button(isChecking ? "检测中…" : "检测链接") {
                        Task { await check(item) }
                    }
                    .disabled(isChecking || item.url.isEmpty)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } header: {
                Text("当前主链接")
            } footer: {
                if let feedback {
                    Text(feedback)
                } else {
                    Text("「站点受限」多半是反爬或需要登录，不代表链接失效；只有「链接失效」才建议换。")
                }
            }

            Section {
                TextField("新的播放页地址", text: $newLink)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    Button("粘贴") {
                        if let text = UIPasteboard.general.string {
                            newLink = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .buttonStyle(.borderless)

                    Spacer()

                    Button("替换主链接") {
                        store.setPrimaryLink(id: itemID, url: newLink)
                        newLink = ""
                        feedback = "主链接已更新，旧地址已存入备用"
                    }
                    .buttonStyle(.borderless)
                    .fontWeight(.semibold)
                    .foregroundStyle(accent)
                    .disabled(AnimeLink.normalize(newLink).isEmpty)
                }
            } header: {
                Text("更换链接")
            } footer: {
                Text("换下来的旧地址会自动放进下面的备用列表，换错了还能切回来。")
            }

            Section {
                if item.altLinks.isEmpty {
                    Text("还没有备用链接")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(item.altLinks, id: \.self) { alt in
                        altRow(alt)
                    }
                }

                HStack {
                    TextField("添加备用链接", text: $altDraft)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button("添加") {
                        store.addAltLink(id: itemID, url: altDraft)
                        altDraft = ""
                    }
                    .buttonStyle(.borderless)
                    .disabled(AnimeLink.normalize(altDraft).isEmpty)
                }
            } header: {
                Text("备用链接 \(item.altLinks.count)")
            } footer: {
                Text("把常看的几个站在这里都存一份。主链接挂了，点「设为主链接」直接切过去。")
            }

            Section {
                if item.linkState == .dead {
                    Button("标记为可用") {
                        store.setLinkState(id: itemID, state: .unknown)
                        feedback = "已恢复为未检测"
                    }
                } else {
                    Button("标记为失效", role: .destructive) {
                        store.setLinkState(id: itemID, state: .dead)
                        feedback = "已标记失效，卡片上会提示换链接"
                    }
                }
            } footer: {
                Text("标记只影响本机显示，用来提醒自己这条链接该换了。")
            }
        }
    }

    private func altRow(_ alt: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(alt)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)

            HStack(spacing: 14) {
                Button("设为主链接") {
                    store.promoteAltLink(id: itemID, url: alt)
                    feedback = "已切换主链接"
                }
                .buttonStyle(.borderless)

                Button("删除", role: .destructive) {
                    store.removeAltLink(id: itemID, url: alt)
                }
                .buttonStyle(.borderless)

                Spacer()

                Text(AnimeLink.hostLabel(alt))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .font(.system(size: 12))
        }
        .padding(.vertical, 2)
    }

    private func stateBadge(_ state: AnimeLinkState) -> some View {
        HStack(spacing: 4) {
            Circle().fill(state.tint).frame(width: 6, height: 6)
            Text(state.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(state.tint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(state.tint.opacity(0.12), in: Capsule())
    }

    // MARK: - 动作

    /// B 站视频页在弹层里直接进站内详情页，外站才用 Safari。
    private func open(_ item: AnimeItem) {
        guard !item.url.isEmpty else {
            feedback = "还没有填链接"
            return
        }

        Task {
            guard let route = await AnimeLinkRouter.route(for: item.url) else {
                feedback = "链接格式不对"
                return
            }

            switch route {
            case .video(let bvid):
                videoTarget = VideoTarget(
                    summary: VideoSummary(
                        bvid: bvid,
                        title: item.title,
                        coverURL: URL(string: item.cover),
                        ownerName: "",
                        viewCount: nil,
                        durationText: nil
                    )
                )
            case .web(let url):
                browserTarget = BrowserTarget(url: url)
            }
        }
    }

    private func check(_ item: AnimeItem) async {
        isChecking = true
        await store.checkLink(id: item.id)
        isChecking = false
        if let updated = store.item(id: item.id) {
            feedback = "检测结果：\(updated.linkState.label)"
        }
    }
}
