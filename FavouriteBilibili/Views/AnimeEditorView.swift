import SwiftUI
import UIKit

/// 添加 / 编辑一部番。
///
/// 既可当 sheet 弹，也可从管理页 push 进来（保存后 `dismiss` 会自动回到上一页）。
struct AnimeEditorView: View {
    @EnvironmentObject private var store: AnimeStore
    @Environment(\.dismiss) private var dismiss

    private let item: AnimeItem?

    @State private var title: String
    @State private var link: String
    @State private var cover: String
    @State private var day: Int
    @State private var time: String
    @State private var episode: Int
    @State private var total: Int
    @State private var note: String
    @State private var fetchState: FetchState = .idle
    @State private var isConfirmingDelete = false

    private let accent = Theme.accent

    init(item: AnimeItem? = nil, autoAdvance: Bool = true) {
        self.item = item
        _title = State(initialValue: item?.title ?? "")
        _link = State(initialValue: item?.url ?? "")
        _cover = State(initialValue: item?.cover ?? "")
        _day = State(initialValue: item?.day ?? AnimeWeek.weekdayIndex(of: Date()))
        // 空时间要保持「时间未定」，不能兜底成 22:00 —— 否则编辑一次没填时间的番，
        // 保存后就凭空多出一个 22:00 的更新时刻。
        _time = State(initialValue: item?.time ?? AnimeTime.defaultText)
        _episode = State(initialValue: item?.displayEpisode(autoAdvance: autoAdvance) ?? 1)
        _total = State(initialValue: item?.total ?? 0)
        _note = State(initialValue: item?.note ?? "")
    }

    var body: some View {
        Form {
            linkSection
            infoSection
            scheduleSection
            noteSection

            if item != nil {
                Section {
                    Button("删除这部番", role: .destructive) {
                        isConfirmingDelete = true
                    }
                }
            }
        }
        .navigationTitle(item == nil ? "添加番剧" : "编辑番剧")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .fontWeight(.semibold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .confirmationDialog(
            "删除「\(item?.title ?? "这部番")」？",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let item { store.delete(id: item.id) }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除本机的追番记录，不影响 B 站账号和收藏。")
        }
    }

    // MARK: - 链接

    private var linkSection: some View {
        Section {
            TextField("粘贴播放页链接", text: $link)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            HStack(spacing: 14) {
                Button {
                    Task { await fetchMetadata() }
                } label: {
                    HStack(spacing: 6) {
                        if fetchState == .loading {
                            ProgressView().controlSize(.mini)
                        }
                        Text(fetchState == .loading ? "抓取中…" : "从链接抓取")
                            .font(.system(size: 14, weight: .medium))
                    }
                }
                .buttonStyle(.borderless)
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || fetchState == .loading)

                Button("粘贴") {
                    // 只在用户点按时读剪贴板，避免 iOS 16 一进页面就弹粘贴提示。
                    if let text = UIPasteboard.general.string {
                        link = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(.borderless)

                Spacer()
            }

            fetchStatusRow
        } header: {
            Text("播放链接")
        } footer: {
            Text("支持 B 站视频（BV 号）与番剧页（ep / ss），其它站点会读取网页标题和封面。抓完记得核对一下标题。")
        }
    }

    @ViewBuilder
    private var fetchStatusRow: some View {
        switch fetchState {
        case .idle:
            HStack(spacing: 6) {
                Circle().fill(Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
                Text("等待链接")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        case .loading:
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 6, height: 6)
                Text("正在读取页面信息…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        case .done(let message):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(AnimeLinkState.alive.tint)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        case .failure(let message):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(AnimeLinkState.blocked.tint)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 信息

    private var infoSection: some View {
        Section("番剧信息") {
            TextField("番剧标题", text: $title)

            TextField("封面图片地址（可留空）", text: $cover)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if let coverURL = AnimeLink.url(from: cover) {
                HStack(spacing: 10) {
                    RemoteImage(url: coverURL, aspectRatio: 16.0 / 9.0, cornerRadius: 8)
                        .frame(width: 104)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("封面预览")
                            .font(.system(size: 12, weight: .medium))
                        Text(AnimeLink.hostLabel(cover))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - 排期

    private var scheduleSection: some View {
        Section {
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
            Text("总集数填 0 表示未知，会一直按连载中显示。这里填的是「本周」的集数，开启每周自动 +1 后，之后每周自动前进一集。")
        }
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: { AnimeTime.date(from: time) },
            set: { time = AnimeTime.text(from: $0) }
        )
    }

    // MARK: - 备注

    private var noteSection: some View {
        Section {
            TextField("比如：备用站、更新时间不稳定、第 12 集完结", text: $note, axis: .vertical)
                .lineLimit(2...4)
        } header: {
            Text("备注")
        }
    }

    // MARK: - 动作

    private func fetchMetadata() async {
        fetchState = .loading
        do {
            let metadata = try await AnimeMetadataService.shared.fetch(from: link)
            link = AnimeLink.normalize(link)

            if let fetched = metadata.title, !fetched.isEmpty {
                title = fetched
            }
            if let fetchedCover = metadata.cover, !fetchedCover.isEmpty {
                cover = fetchedCover
            }
            if let fetchedTotal = metadata.totalEpisodes, fetchedTotal > 0, total == 0 {
                total = fetchedTotal
            }
            fetchState = .done(metadata.sourceNote)
        } catch {
            fetchState = .failure(error.localizedDescription)
        }
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        var value = item ?? AnimeItem()

        value.title = trimmedTitle
        value.url = AnimeLink.normalize(link)
        value.cover = AnimeLink.normalize(cover)
        value.day = min(max(day, 1), 7)
        value.time = AnimeTime.normalized(time)
        value.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        value.ep = max(episode, 0)
        value.total = max(total, 0)
        // 表单里的集数是「本周看到的集数」，所以基准周一律重置到本周，
        // 避免自动推进过的番再叠加一次周差。
        value.epWeek = AnimeWeek.thisMondayISO

        store.upsert(value)
        dismiss()
    }
}

private enum FetchState: Equatable {
    case idle
    case loading
    case done(String)
    case failure(String)

    static func == (lhs: FetchState, rhs: FetchState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.loading, .loading):
            return true
        case (.done(let left), .done(let right)), (.failure(let left), .failure(let right)):
            return left == right
        default:
            return false
        }
    }
}

#Preview {
    NavigationStack {
        AnimeEditorView()
            .environmentObject(AnimeStore())
    }
}
