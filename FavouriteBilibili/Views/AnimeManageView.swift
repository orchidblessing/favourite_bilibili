import SwiftUI
import UniformTypeIdentifiers

/// 追番管理：全局开关、全部番剧、链接批量检测、备份导入导出。
struct AnimeManageView: View {
    @EnvironmentObject private var store: AnimeStore
    @Environment(\.dismiss) private var dismiss

    @State private var isImporting = false
    @State private var pendingImport: Data?
    @State private var pendingImportCount = 0
    @State private var isConfirmingImport = false
    @State private var alertMessage: String?
    @State private var exportURL: URL?

    private let accent = Theme.accent

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("每周自动 +1 集", isOn: $store.autoAdvance)
                    Toggle("显示已完结", isOn: $store.showFinished)
                } header: {
                    Text("显示")
                } footer: {
                    Text("开启自动推进后，每过一整周集数自动前进一集，不用手动点；关掉就只认你手填的集数。")
                }

                if store.items.isEmpty {
                    Section {
                        Text("还没有添加番剧")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }

                if !liveItems.isEmpty {
                    Section("连载中 \(liveItems.count)") {
                        ForEach(liveItems) { item in
                            row(item)
                        }
                    }
                }

                if !finishedItems.isEmpty {
                    Section("已完结 \(finishedItems.count)") {
                        ForEach(finishedItems) { item in
                            row(item)
                        }
                    }
                }

                Section {
                    if let progress = store.checkProgress {
                        HStack {
                            Label("检测全部链接", systemImage: "waveform.path.ecg")
                            Spacer()
                            Text(progress)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Button(role: .cancel) {
                            store.cancelCheckAllLinks()
                        } label: {
                            Label("停止检测", systemImage: "stop.circle")
                        }
                    } else {
                        Button {
                            Task { await store.checkAllLinks() }
                        } label: {
                            Label("检测全部链接", systemImage: "waveform.path.ecg")
                        }
                        .disabled(store.items.isEmpty)
                    }
                } header: {
                    Text("链接")
                } footer: {
                    Text("只发一次轻量请求看能不能打开。「站点受限」通常是反爬或需要登录，不代表链接坏了；「链接失效」（404）才建议换。")
                }

                Section {
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("分享备份文件", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Button {
                            exportURL = store.makeBackupFile()
                        } label: {
                            Label("生成备份文件", systemImage: "doc.badge.plus")
                        }
                    }

                    Button {
                        isImporting = true
                    } label: {
                        Label("导入备份（JSON）", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("备份")
                } footer: {
                    Text("备份格式和桌面的「新番时间表」一致，可以直接把 新番数据.json 导进来。导入会覆盖当前数据，建议先导出一份。")
                }

                if let error = store.storageError {
                    Section {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(AnimeLinkState.dead.tint)
                    }
                }
            }
            .navigationTitle("追番管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .fileImporter(
                isPresented: $isImporting,
                allowedContentTypes: [.json]
            ) { result in
                handleImport(result)
            }
            .confirmationDialog(
                "导入 \(pendingImportCount) 部番剧？",
                isPresented: $isConfirmingImport,
                titleVisibility: .visible
            ) {
                Button("覆盖导入", role: .destructive) { performImport() }
                Button("取消", role: .cancel) { pendingImport = nil }
            } message: {
                Text("会覆盖当前 \(store.items.count) 部番剧，导错了只能靠之前的备份恢复。")
            }
            .alert(
                "提示",
                isPresented: Binding(
                    get: { alertMessage != nil },
                    set: { if !$0 { alertMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .onChange(of: store.items) { _ in
                // 数据一变，之前生成的备份文件就过期了。
                exportURL = nil
            }
        }
    }

    // MARK: - 列表

    private var liveItems: [AnimeItem] {
        sorted(store.items.filter { !$0.isFinished(autoAdvance: store.autoAdvance) })
    }

    private var finishedItems: [AnimeItem] {
        sorted(store.items.filter { $0.isFinished(autoAdvance: store.autoAdvance) })
    }

    /// 按星期 → 时间排序，方便一眼看出整周排期。
    private func sorted(_ source: [AnimeItem]) -> [AnimeItem] {
        let autoAdvance = store.autoAdvance
        return source.sorted { lhs, rhs in
            if lhs.day != rhs.day { return lhs.day < rhs.day }
            let left = lhs.time.isEmpty ? "99:99" : lhs.time
            let right = rhs.time.isEmpty ? "99:99" : rhs.time
            if left != right { return left < right }
            return lhs.displayEpisode(autoAdvance: autoAdvance) > rhs.displayEpisode(autoAdvance: autoAdvance)
        }
    }

    private func row(_ item: AnimeItem) -> some View {
        NavigationLink {
            AnimeEditorView(item: item, autoAdvance: store.autoAdvance)
                .environmentObject(store)
        } label: {
            HStack(spacing: 10) {
                thumb(item)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Text("\(item.weekday.name) \(item.time.isEmpty ? "时间未定" : item.time)")
                        Text("·")
                        Text(episodeLine(item))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Circle()
                    .fill(item.linkState.tint)
                    .frame(width: 6, height: 6)
            }
            .padding(.vertical, 2)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                store.delete(id: item.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func thumb(_ item: AnimeItem) -> some View {
        Group {
            if let url = URL(string: item.cover), !item.cover.isEmpty {
                RemoteImage(url: url, aspectRatio: 16.0 / 10.0, cornerRadius: 6)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [accent.opacity(0.3), accent.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Text(String(item.title.prefix(1)))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .frame(width: 54, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func episodeLine(_ item: AnimeItem) -> String {
        let episode = item.displayEpisode(autoAdvance: store.autoAdvance)
        if item.isFinished(autoAdvance: store.autoAdvance) {
            return "已完结 · 共 \(item.total) 集"
        }
        if item.total > 0 {
            return "第 \(episode) / \(item.total) 集"
        }
        return "第 \(episode) 集"
    }

    // MARK: - 导入导出

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            do {
                let data = try Data(contentsOf: url)
                guard let count = store.previewImportCount(data) else {
                    alertMessage = "这个文件不是追番备份，或者格式对不上。"
                    return
                }
                pendingImport = data
                pendingImportCount = count
                isConfirmingImport = true
            } catch {
                alertMessage = "读取文件失败：\(error.localizedDescription)"
            }

        case .failure(let error):
            alertMessage = "没有选到文件：\(error.localizedDescription)"
        }
    }

    private func performImport() {
        guard let data = pendingImport else { return }
        do {
            let count = try store.importData(data)
            pendingImport = nil
            alertMessage = "已导入 \(count) 部番剧。"
        } catch {
            pendingImport = nil
            alertMessage = "导入失败：\(error.localizedDescription)"
        }
    }
}

#Preview {
    AnimeManageView()
        .environmentObject(AnimeStore())
}
