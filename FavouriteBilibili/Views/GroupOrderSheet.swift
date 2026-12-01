import SwiftUI

extension Notification.Name {
    /// 分组顺序保存后广播，首页据此重排 tab。
    static let feedGroupOrderChanged = Notification.Name("FavouriteBilibili.feedGroupOrderChanged")
}

/// 分组与排序。
///
/// 顶部 tab 就是当前账号的关注分组，这里的顺序既是 tab 顺序，
/// 也决定「打开 App 默认进哪个分组」—— 排第一位的那个。
struct GroupOrderSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.dismiss) private var dismiss

    @State private var groups: [FollowGroup] = []
    @State private var phase: LoadingPhase = .idle

    private let orderKey = "feed.groupOrder.v1"

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("分组与排序")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save() }
                            .disabled(groups.isEmpty)
                    }
                }
                .task { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !auth.isSignedIn {
            EmptyStateView(
                title: "还没有登录",
                systemImage: "person.crop.circle.badge.questionmark",
                message: "登录后才能读取账号里的关注分组。"
            )
        } else if groups.isEmpty {
            if case .failed(let message) = phase {
                ErrorStateView(message: message) {
                    Task { await load() }
                }
            } else {
                ProgressView("正在读取分组…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            List {
                Section {
                    ForEach(groups) { group in
                        row(for: group)
                    }
                    .onMove(perform: move)
                } footer: {
                    Text("拖动调整顺序。排第一位的分组会作为打开 App 的默认页 —— 可以是某个分组，也可以是「全部关注」。")
                }
            }
            .environment(\.editMode, .constant(.active))
        }
    }

    private func row(for group: FollowGroup) -> some View {
        let isDefault = groups.first?.id == group.id

        return HStack(spacing: 10) {
            Text(group.isAll ? "全部关注" : group.name)
                .font(.subheadline)
                .lineLimit(1)

            if isDefault {
                Text("默认首页")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }

            Spacer(minLength: 0)

            if let count = group.count {
                Text("\(count) 位")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        groups.move(fromOffsets: source, toOffset: destination)
    }

    private func save() {
        let ids = groups.map { String($0.id) }.joined(separator: ",")
        UserDefaults.standard.set(ids, forKey: orderKey)
        NotificationCenter.default.post(name: .feedGroupOrderChanged, object: nil)
        dismiss()
    }

    private func load() async {
        guard auth.isSignedIn else { return }
        phase = .loading
        do {
            let fetched = try await FollowFeedService.shared.groups()
            groups = ordered(fetched)
            phase = .loaded
        } catch {
            SafeLog.error(error)
            phase = .failed(FollowFeedViewModel.message(for: error))
        }
    }

    private func ordered(_ fetched: [FollowGroup]) -> [FollowGroup] {
        let saved = (UserDefaults.standard.string(forKey: orderKey) ?? "")
            .split(separator: ",")
            .compactMap { Int64($0) }

        var result: [FollowGroup] = []
        for id in saved {
            if let group = fetched.first(where: { $0.id == id }),
               !result.contains(where: { $0.id == id }) {
                result.append(group)
            }
        }
        for group in fetched where !result.contains(where: { $0.id == group.id }) {
            result.append(group)
        }
        return result
    }
}

#Preview {
    GroupOrderSheet()
        .environmentObject(AuthStore())
}
