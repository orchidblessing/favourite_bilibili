import SwiftUI
import UIKit

/// 从视频详情页把「当前这条视频」变成追番条目。
///
/// 两条分支：
/// - 新建番剧：填更新日、更新时间、当前集数（总集数可选），直接进周历；
/// - 更新已有：选一部已经在追的番，把它的主链接换成这条视频，旧链接自动进备用。
///
/// 如果这部番之前已经用同一个 BV 号记录过，会默认落在「更新已有」并选中它。
struct AnimeQuickAddSheet: View {
    @EnvironmentObject private var store: AnimeStore
    @Environment(\.dismiss) private var dismiss

    /// 当前详情页对应的视频。
    let bvid: String
    let title: String
    let coverURL: URL?
    let ownerName: String
    /// 保存成功后回传给详情页，用来弹一句提示。
    var onFinish: (String) -> Void = { _ in }

    private enum Mode: String, CaseIterable, Identifiable {
        case create
        case update

        var id: String { rawValue }
        var title: String {
            switch self {
            case .create: return "新建番剧"
            case .update: return "更新已有"
            }
        }
    }

    @State private var mode: Mode = .create
    @State private var titleDraft: String
    @State private var day = AnimeWeek.weekdayIndex(of: Date())
    @State private var time = AnimeTime.defaultText
    @State private var episode = 1
    @State private var total = 0
    @State private var selectedItemID: String?
    @State private var didPrepare = false

    private let accent = Color(red: 0.98, green: 0.45, blue: 0.60)

    init(
        bvid: String,
        title: String,
        coverURL: URL?,
        ownerName: String,
        onFinish: @escaping (String) -> Void = { _ in }
    ) {
        self.bvid = bvid
        self.title = title
        self.coverURL = coverURL
        self.ownerName = ownerName
        self.onFinish = onFinish
        _titleDraft = State(initialValue: title)
    }

    var body: some View {
        NavigationStack {
            Form {
                videoSection
                modeSection

                switch mode {
                case .create:
                    createSection
                case .update:
                    updateSection
                }
            }
            .navigationTitle("加入追番")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode == .create ? "创建" : "更新链接") {
                        commit()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canCommit)
                }
            }
            .task {
                await store.loadIfNeeded()
                prepareDefaultMode()
            }
        }
    }

    // MARK: - 当前视频

    private var videoSection: some View {
        Section {
            HStack(alignment: .top, spacing: 11) {
                RemoteImage(url: coverURL, aspectRatio: 16.0 / 9.0, cornerRadius: 8)
                    .frame(width: 108)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(2)

                    Text(ownerName.isEmpty ? "哔哩哔哩" : ownerName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(bvid)
                        .font(.system(size: 10.5).monospaced())
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        } header: {
            Text("当前视频")
        }
    }

    // MARK: - 处理方式

    private var modeSection: some View {
        Section {
            Picker("处理方式", selection: $mode) {
                ForEach(Mode.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
        } footer: {
            if let matched = matchedItem, mode == .create {
                Text("这部番已经在追《\(matched.title)》了，切到「更新已有」可以直接改链接。")
            } else if mode == .create {
                Text("周历里会多出一条记录，集数按每周自动 +1 推进。")
            } else {
                Text("旧链接会自动收进备用列表，换错了随时能切回来。")
            }
        }
    }

    // MARK: - 新建

    private var createSection: some View {
        Section {
            TextField("番剧标题", text: $titleDraft)

            Picker("更新日", selection: $day) {
                ForEach(AnimeWeekday.allCases) { weekday in
                    Text(weekday.name).tag(weekday.rawValue)
                }
            }

            HStack {
                Text("更新时间")
                Spacer()
                DatePicker("", selection: timeBinding, displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }

            Stepper("当前集数：\(episode)", value: $episode, in: 0...5000)

            Stepper(total == 0 ? "总集数：未知" : "总集数：\(total)", value: $total, in: 0...5000)
        } header: {
            Text("排期")
        } footer: {
            Text("填「本周这条视频」是第几集，之后每周自动前进一集。总集数留 0 表示未知，会一直按连载中显示。")
        }
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: { AnimeTime.date(from: time) },
            set: { time = AnimeTime.text(from: $0) }
        )
    }

    // MARK: - 更新已有

    @ViewBuilder
    private var updateSection: some View {
        if store.items.isEmpty {
            Section {
                VStack(spacing: 7) {
                    Image(systemName: "calendar.badge.plus")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text("还没有可更新的番剧")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("先切到「新建番剧」把这条加进去")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            }
        } else {
            Section {
                ForEach(sortedItems) { item in
                    Button {
                        selectedItemID = item.id
                    } label: {
                        row(for: item)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("把链接更新到")
            } footer: {
                Text("只换链接，集数和更新日都不动。")
            }
        }
    }

    private func row(for item: AnimeItem) -> some View {
        let isSelected = item.id == selectedItemID
        let usesSameVideo = containsBVID(item)

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text("\(item.weekday.name) \(item.time.isEmpty ? "时间未定" : item.time)")
                    Text("·")
                    Text("第 \(item.displayEpisode(autoAdvance: store.autoAdvance)) 集")
                    if usesSameVideo {
                        Text("已在用此视频")
                            .foregroundStyle(accent)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16))
                .foregroundStyle(isSelected ? accent : Color(uiColor: .tertiaryLabel))
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    // MARK: - 数据

    /// 用同一个 BV 号记录过的番（主链接或备用链接命中）。
    private var matchedItem: AnimeItem? {
        guard let token = AnimeLink.bvid(in: bvid) else { return nil }
        return store.items.first { item in
            AnimeLink.bvid(in: item.url) == token
                || item.altLinks.contains { AnimeLink.bvid(in: $0) == token }
        }
    }

    private var sortedItems: [AnimeItem] {
        store.items.sorted { lhs, rhs in
            if lhs.day != rhs.day { return lhs.day < rhs.day }
            let left = lhs.time.isEmpty ? "99:99" : lhs.time
            let right = rhs.time.isEmpty ? "99:99" : rhs.time
            if left != right { return left < right }
            return lhs.title < rhs.title
        }
    }

    private var selectedItem: AnimeItem? {
        guard let selectedItemID else { return nil }
        return store.items.first { $0.id == selectedItemID }
    }

    private var videoLink: String {
        "https://www.bilibili.com/video/\(bvid)"
    }

    private var canCommit: Bool {
        switch mode {
        case .create:
            return !titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .update:
            return selectedItem != nil
        }
    }

    private func containsBVID(_ item: AnimeItem) -> Bool {
        guard let target = AnimeLink.bvid(in: bvid) else { return false }
        if AnimeLink.bvid(in: item.url) == target { return true }
        return item.altLinks.contains { AnimeLink.bvid(in: $0) == target }
    }

    private func prepareDefaultMode() {
        guard !didPrepare else { return }
        didPrepare = true

        if let matched = matchedItem {
            mode = .update
            selectedItemID = matched.id
        } else if store.items.isEmpty {
            mode = .create
        }
    }

    // MARK: - 保存

    private func commit() {
        switch mode {
        case .create:
            createAnime()
        case .update:
            updateExistingLink()
        }
    }

    private func createAnime() {
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var item = AnimeItem()
        item.title = trimmed
        item.url = videoLink
        item.cover = coverURL?.absoluteString ?? ""
        item.day = min(max(day, 1), 7)
        item.time = AnimeTime.normalized(time)
        item.ep = max(episode, 1)
        item.total = max(total, 0)
        // 表单填的是「本周看到的集数」，基准周就是本周。
        item.epWeek = AnimeWeek.thisMondayISO
        // 这条视频刚在详情页打开过，直接记成可访问，省得进来先标灰。
        item.linkState = .alive
        item.lastCheckedAt = Int(Date().timeIntervalSince1970 * 1000)

        store.upsert(item)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onFinish("已加入追番：《\(trimmed)》")
        dismiss()
    }

    private func updateExistingLink() {
        guard let item = selectedItem else { return }

        if item.url == videoLink {
            onFinish("《\(item.title)》已经在用这条链接")
            dismiss()
            return
        }

        store.setPrimaryLink(id: item.id, url: videoLink)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onFinish("《\(item.title)》的链接已更新")
        dismiss()
    }
}

#Preview {
    AnimeQuickAddSheet(
        bvid: "BV1xx411c7mD",
        title: "示例番剧 第 9 集",
        coverURL: nil,
        ownerName: "示例 UP 主"
    )
    .environmentObject(AnimeStore())
}
