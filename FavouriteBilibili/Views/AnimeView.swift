import SwiftUI
import UIKit

/// 追番页：一周七天的更新时间表。
///
/// 数据全部存在本机，不依赖登录态；集数按「基准周 + 整周数」自动推进，
/// 链接失效时可以就地更换，旧地址自动留作备用。
struct AnimeView: View {
    /// 由 `ContentView` 持有并注入，首页 / 搜索进详情页后加入的番才会立刻出现在这里。
    @EnvironmentObject private var store: AnimeStore

    @State private var selectedDay = AnimeWeek.weekdayIndex(of: Date())
    @State private var path = NavigationPath()
    @State private var editorItem: AnimeItem?
    @State private var isEditorPresented = false
    @State private var isManagePresented = false
    @State private var linkItem: AnimeItem?
    @State private var browserTarget: BrowserTarget?
    @State private var pendingDelete: AnimeItem?
    @State private var toastText: String?

    private let accent = Theme.accent

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                header
                weekdayStrip
                statsRow
                content
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: VideoSummary.self) { summary in
                VideoDetailView(video: summary, origin: .anime)
            }
            .task { await store.loadIfNeeded() }
            .sheet(isPresented: $isEditorPresented, onDismiss: { editorItem = nil }) {
                NavigationStack {
                    AnimeEditorView(item: editorItem, autoAdvance: store.autoAdvance)
                        .environmentObject(store)
                }
            }
            .sheet(item: $linkItem) { item in
                NavigationStack {
                    AnimeLinkSheet(itemID: item.id)
                        .environmentObject(store)
                }
            }
            .sheet(isPresented: $isManagePresented) {
                AnimeManageView()
                    .environmentObject(store)
            }
            .sheet(item: $browserTarget) { target in
                SafariView(url: target.url)
                    .ignoresSafeArea()
            }
            .confirmationDialog(
                pendingDelete.map { "删除「\($0.title)」？" } ?? "删除这部番？",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let item = pendingDelete { store.delete(id: item.id) }
                    pendingDelete = nil
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            } message: {
                Text("只删除本机的追番记录，不影响 B 站账号和收藏。")
            }
            .overlay(alignment: .bottom) {
                if let toastText {
                    Text(toastText)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color(uiColor: .darkGray).opacity(0.92), in: Capsule())
                        .padding(.bottom, 26)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("追番")
                    .font(.system(size: 22, weight: .bold))
                Text(weekRangeText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            iconButton(systemName: "list.bullet.rectangle") {
                isManagePresented = true
            }

            iconButton(systemName: "plus") {
                editorItem = nil
                isEditorPresented = true
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func iconButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private var weekRangeText: String {
        let dates = AnimeWeek.weekDates()
        guard let first = dates.first, let last = dates.last else { return "" }
        return "本周 \(AnimeWeek.monthDayText(first)) – \(AnimeWeek.monthDayText(last))"
    }

    // MARK: - 星期选择

    private var weekdayStrip: some View {
        let dates = AnimeWeek.weekDates()
        return HStack(spacing: 5) {
            ForEach(AnimeWeekday.allCases) { weekday in
                dayChip(weekday, date: dates[weekday.rawValue - 1])
            }
        }
        .padding(.horizontal, 12)
    }

    private func dayChip(_ weekday: AnimeWeekday, date: Date) -> some View {
        let isSelected = weekday.rawValue == selectedDay
        let isToday = AnimeWeek.isSameDay(date, Date())
        let count = store.items(on: weekday.rawValue, includeFinished: true, autoAdvance: store.autoAdvance).count

        return Button {
            withAnimation(.easeOut(duration: 0.16)) { selectedDay = weekday.rawValue }
        } label: {
            VStack(spacing: 3) {
                Text(weekday.shortName)
                    .font(.system(size: 10.5, weight: .medium))
                Text(AnimeWeek.dateNumberText(date))
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                Circle()
                    .fill(isSelected ? Color.white.opacity(0.9) : (count > 0 ? accent.opacity(0.75) : Color.clear))
                    .frame(width: 3, height: 3)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundStyle(isSelected ? Color.white : (isToday ? accent : Color.primary))
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? accent : Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isToday && !isSelected ? accent.opacity(0.5) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 统计

    private var statsRow: some View {
        HStack(spacing: 8) {
            Text("共 \(store.items.count) 部 · 连载 \(store.liveCount) · 已完结 \(store.finishedCount)")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 0)

            Button {
                withAnimation(.easeOut(duration: 0.16)) { store.showFinished.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: store.showFinished ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 10))
                    Text("显示完结")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(store.showFinished ? accent : Color.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // MARK: - 列表

    private var content: some View {
        ScrollView {
            LazyVStack(spacing: 9) {
                if let error = store.storageError {
                    storageWarning(error)
                }

                if store.items.isEmpty {
                    firstRunEmpty
                } else {
                    sectionHeader
                    if dayItems.isEmpty {
                        emptyDay
                    } else {
                        ForEach(dayItems) { item in
                            card(for: item)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 34)
        }
    }

    /// 本地数据读不出来 / 写不进去时的提示。数据安全相关的信息不能只藏在管理页里。
    private func storageWarning(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(AnimeLinkState.blocked.tint)
                Text("追番数据异常")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
            }

            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                isManagePresented = true
            } label: {
                Text("去管理页导入备份")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AnimeLinkState.blocked.tint.opacity(0.1),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AnimeLinkState.blocked.tint.opacity(0.35), lineWidth: 0.8)
        )
    }

    private var dayItems: [AnimeItem] {
        store.items(on: selectedDay, includeFinished: store.showFinished, autoAdvance: store.autoAdvance)
    }

    private var sectionHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(AnimeWeekday(rawValue: selectedDay)?.name ?? "周一")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            if !dayItems.isEmpty {
                Text("\(dayItems.count) 部")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            Text(AnimeWeek.shortDateText(AnimeWeek.weekDates()[selectedDay - 1]))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 2)
        .padding(.top, 4)
        .padding(.bottom, 1)
    }

    private func card(for item: AnimeItem) -> some View {
        let now = Date()
        let episode = item.displayEpisode(autoAdvance: store.autoAdvance, now: now)
        let finished = item.isFinished(autoAdvance: store.autoAdvance, now: now)

        return AnimeCardView(
            item: item,
            episode: episode,
            isFinished: finished,
            isAutoAdvanced: item.isAutoAdvanced(autoAdvance: store.autoAdvance, now: now),
            progress: item.progress(autoAdvance: store.autoAdvance, now: now),
            isChecking: store.checkingLinkIDs.contains(item.id),
            onOpen: { open(item) },
            onBump: { bump(item) },
            onEdit: {
                editorItem = item
                isEditorPresented = true
            },
            onReplaceLink: { linkItem = item },
            onCheckLink: { Task { await store.checkLink(id: item.id) } },
            onDelete: { pendingDelete = item }
        )
    }

    private var emptyDay: some View {
        VStack(spacing: 7) {
            Image(systemName: "moon.stars")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text("这天没有番")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text("点右上角 + 添加，或换到有番的日子")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 38)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    Color(uiColor: .separator).opacity(0.7),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                )
        )
        .padding(.top, 4)
    }

    private var firstRunEmpty: some View {
        VStack(spacing: 11) {
            Image(systemName: "calendar.badge.plus")
                .font(.system(size: 34))
                .foregroundStyle(accent.opacity(0.7))

            Text("还没有追的番")
                .font(.system(size: 15, weight: .semibold))

            Text("添加后按周显示在这里。集数会随周自动 +1，链接失效时可以就地换，旧地址自动留作备用。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            HStack(spacing: 9) {
                Button {
                    editorItem = nil
                    isEditorPresented = true
                } label: {
                    Text("添加第一部")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(accent, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    isManagePresented = true
                } label: {
                    Text("导入备份")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 46)
    }

    // MARK: - 动作

    /// B 站视频页（BV / av / b23 短链）走应用内详情页，和首页关注流同一条播放链路；
    /// 只有外站链接才用应用内 Safari。
    private func open(_ item: AnimeItem) {
        guard !item.url.isEmpty else {
            showToast("这条番还没有填链接")
            return
        }

        Task {
            guard let route = await AnimeLinkRouter.route(for: item.url) else {
                showToast("链接格式不对，去「维护链接」里改一下")
                return
            }

            switch route {
            case .video(let bvid):
                path.append(makeSummary(bvid: bvid, item: item))
            case .web(let url):
                browserTarget = BrowserTarget(url: url)
            }
        }
    }

    private func makeSummary(bvid: String, item: AnimeItem) -> VideoSummary {
        VideoSummary(
            bvid: bvid,
            title: item.title,
            coverURL: URL(string: item.cover),
            // UP 主与时长由详情接口补齐，这里只给个占位。
            ownerName: "",
            viewCount: nil,
            durationText: nil
        )
    }

    private func bump(_ item: AnimeItem) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let updated = store.bumpEpisode(id: item.id) else { return }

        if updated.isFinished(autoAdvance: store.autoAdvance) {
            showToast("「\(updated.title)」已完结")
        } else {
            showToast("推进到第 \(updated.ep) 集")
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.18)) { toastText = text }
        let snapshot = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) {
            if toastText == snapshot {
                withAnimation(.easeIn(duration: 0.18)) { toastText = nil }
            }
        }
    }
}

#Preview {
    AnimeView()
        .environmentObject(AnimeStore())
}
