import SwiftUI

/// 账号列表：在本机已登录的多个账号之间切换。
///
/// 关键点：切换**不会**销毁原账号的登录态，Keychain 里每个账号各存一份，
/// 所以来回切不需要重新扫码；只有主动「移除」或「退出」才清该账号。
struct AccountSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.dismiss) private var dismiss

    @State private var isShowingLogin = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if auth.accounts.isEmpty {
                        Text("还没有登录任何账号。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(auth.accounts) { account in
                            row(for: account)
                        }
                    }
                } footer: {
                    Text("每个账号的登录凭证单独保存在本机钥匙串，切换只是换一份 Cookie，不需要重新扫码。")
                }

                Section {
                    Button {
                        isShowingLogin = true
                    } label: {
                        Label("添加账号", systemImage: "plus.circle")
                    }
                }
            }
            .navigationTitle("切换账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $isShowingLogin) {
                BilibiliLoginSheet()
                    .environmentObject(auth)
            }
        }
    }

    private func row(for account: Account) -> some View {
        let isActive = account.mid == auth.activeMid

        return Button {
            auth.switchAccount(to: account.mid)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                avatar(for: account)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(account.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let level = account.level {
                            Text("LV\(level)")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .stroke(Color.orange.opacity(0.45), lineWidth: 0.8)
                                )
                        }
                    }
                    Text(isActive ? "正在使用" : "点击切换")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color("AccentColor"))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            if !isActive {
                Button("移除", role: .destructive) {
                    auth.removeAccount(account.mid)
                }
            }
        }
    }

    private func avatar(for account: Account) -> some View {
        Group {
            if let url = account.avatarURL {
                RemoteImage(url: url, aspectRatio: 1, cornerRadius: 16)
            } else {
                ZStack {
                    Circle().fill(Color(uiColor: .tertiarySystemFill))
                    Text(account.initial)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 34, height: 34)
    }
}

#Preview {
    AccountSheet()
        .environmentObject(AuthStore())
}
