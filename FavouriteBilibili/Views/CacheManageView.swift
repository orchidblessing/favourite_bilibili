import SwiftUI
import UIKit

/// 缓存管理：看占用、按来源清、按日期清、设保留策略。
///
/// 这里能清的是两类数据：
/// 1. **视频信息缓存**（`video-cache.<mid>.json` + 封面图）—— 你打开过的视频，按来源 / 时间清；
///    按账号分文件（v1.5.0），这一页看到和清的只是当前账号那一份；
/// 2. **关注流列表缓存**（`feed-cache.json`）—— 每位 UP 的投稿列表，清空后下次进首页会重新拉。
struct CacheManageView: View {
    @EnvironmentObject private var cache: VideoCache

    @State private var pendingAction: PurgeAction?
    @State private var message: String?
    @State private var feedCacheUps = 0

    var body: some View {
        List {
            overviewSection
            sourceSection
            dateSection
            policySection
            feedListSection
            Section {
                Button(role: .destructive) {
                    pendingAction = .all
                } label: {
                    Label("清空全部缓存", systemImage: "trash")
                }
            } footer: {
                Text("清空后不影响登录态，也不影响追番列表本身。")
            }
        }
        .navigationTitle("缓存管理")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await cache.loadIfNeeded()
            await cache.refreshStats()
            _ = await cache.applyPolicyIfNeeded()
            feedCacheUps = await FollowFeedService.shared.cachedUpCount()
        }
        .confirmationDialog(
            pendingAction?.title ?? "确认清理",
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingAction
        ) { action in
            Button("清理", role: .destructive) {
                Task { await perform(action) }
            }
            Button("取消", role: .cancel) {
                pendingAction = nil
            }
        } message: { action in
            Text(action.message)
        }
        .overlay(alignment: .bottom) {
            if let message {
                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(uiColor: .darkGray).opacity(0.92), in: Capsule())
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - 概览

    private var overviewSection: some View {
        Section {
            LabeledContent("已缓存视频", value: "\(cache.totalCount) 条")
            LabeledContent("含详情", value: "\(cache.stats.detailCount) 条")
            LabeledContent("信息占用", value: cache.stats.metaBytes.byteText)
            LabeledContent("封面占用", value: cache.stats.imageBytes.byteText)
            LabeledContent("合计", value: cache.stats.totalBytes.byteText)
        } header: {
            Text("概览")
        } footer: {
            Text("缓存的是卡片信息、简介和封面，不含视频文件 —— 播放仍走官方播放器，需要联网。")
        }
    }

    // MARK: - 按来源

    private var sourceSection: some View {
        Section {
            ForEach(CacheSource.allCases) { source in
                Button(role: .destructive) {
                    pendingAction = .source(source)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: source.systemImage)
                            .frame(width: 22)
                            .foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.title)
                                .foregroundStyle(.primary)
                            Text(source.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text("\(cache.count(for: source)) 条")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(cache.count(for: source) == 0)
            }
        } header: {
            Text("按来源清理")
        } footer: {
            Text("一条视频若同时属于多个来源（先刷到又在追番里打开），只摘掉这个来源标记，不会被整条删掉。")
        }
    }

    // MARK: - 按日期

    private var dateSection: some View {
        Section {
            ForEach([1, 3, 7, 30], id: \.self) { days in
                Button {
                    pendingAction = .olderThan(days)
                } label: {
                    HStack {
                        Text("清理 \(days) 天前打开过的")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(cache.countOpenedBefore(days: days)) 条")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(cache.countOpenedBefore(days: days) == 0)
            }
        } header: {
            Text("按日期清理")
        } footer: {
            Text("按「最后一次打开这条视频」的时间算，不是按发布时间。")
        }
    }

    // MARK: - 策略

    private var policySection: some View {
        Section {
            Toggle("自动清理", isOn: Binding(
                get: { cache.policy.enabled },
                set: { cache.setPolicyEnabled($0) }
            ))

            ForEach(CacheSource.allCases) { source in
                Picker(selection: Binding(
                    get: { cache.policy.days(for: source) },
                    set: { cache.setRetention(days: $0, for: source) }
                )) {
                    ForEach(CachePolicy.dayOptions, id: \.self) { days in
                        Text(CachePolicy.daysText(days)).tag(days)
                    }
                } label: {
                    Text("\(source.title)保留")
                }
                .disabled(!cache.policy.enabled)
            }
        } header: {
            Text("保留策略")
        } footer: {
            Text("开启后每次进入本页会按上面的天数自动清掉过期条目。关注流默认永久保留；追番默认 3 天、搜索 1 天 —— 这两类大多看过一次就不再翻。")
        }
    }

    // MARK: - 列表缓存

    private var feedListSection: some View {
        Section {
            HStack {
                Text("关注流列表")
                Spacer()
                Text(feedCacheUps > 0 ? "\(feedCacheUps) 位 UP" : "空")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button(role: .destructive) {
                pendingAction = .feedList
            } label: {
                Text("清空关注流列表缓存")
            }
        } header: {
            Text("列表缓存")
        } footer: {
            Text("列表缓存和上面的「已缓存视频」是两套数据。清空后下次进首页要重新逐位拉取，首屏会慢一次。")
        }
    }

    // MARK: - 执行

    @MainActor
    private func perform(_ action: PurgeAction) async {
        let result: String
        switch action {
        case .source(let source):
            let count = await cache.purge(source: source)
            result = "已清理 \(count) 条\(source.title)缓存"
        case .olderThan(let days):
            let count = await cache.purge(olderThanDays: days)
            result = "已清理 \(count) 条 \(days) 天前的内容"
        case .feedList:
            let count = await FollowFeedService.shared.clearCache()
            feedCacheUps = 0
            result = "已清空关注流列表缓存（\(count) 位 UP）"
        case .all:
            let count = await cache.purgeAll()
            _ = await FollowFeedService.shared.clearCache()
            feedCacheUps = 0
            result = "已清空全部缓存（\(count) 条视频）"
        }

        pendingAction = nil
        withAnimation(.easeOut(duration: 0.18)) { message = result }
        let snapshot = result
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            if message == snapshot {
                withAnimation(.easeIn(duration: 0.18)) { message = nil }
            }
        }
    }
}

// MARK: - 清理动作

private enum PurgeAction: Identifiable {
    case source(CacheSource)
    case olderThan(Int)
    case feedList
    case all

    var id: String {
        switch self {
        case .source(let source):
            return "source-\(source.rawValue)"
        case .olderThan(let days):
            return "days-\(days)"
        case .feedList:
            return "feed-list"
        case .all:
            return "all"
        }
    }

    var title: String {
        switch self {
        case .source(let source):
            return "清理\(source.title)缓存？"
        case .olderThan(let days):
            return "清理 \(days) 天前的内容？"
        case .feedList:
            return "清空关注流列表缓存？"
        case .all:
            return "清空全部缓存？"
        }
    }

    var message: String {
        switch self {
        case .source(let source):
            return "只会删掉「仅属于\(source.title)」的条目；同时归属别的来源的视频会保留。"
        case .olderThan(let days):
            return "会删掉最后打开时间早于 \(days) 天前的视频信息与封面。"
        case .feedList:
            return "下次进首页会重新逐位拉取，首屏会慢一次。登录态和追番数据不受影响。"
        case .all:
            return "会删掉所有已缓存视频信息、封面图和关注流列表缓存。此操作不可撤销。"
        }
    }
}

#Preview {
    NavigationStack {
        CacheManageView()
    }
    .environmentObject(VideoCache.shared)
}
