import SwiftUI
import UIKit

struct ProfileView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var cache: VideoCache

    @State private var isShowingLogin = false
    @State private var isShowingAccounts = false
    @State private var isShowingGroupOrder = false
    @State private var isConfirmingSignOut = false

    var body: some View {
        NavigationStack {
            List {
                accountSection
                contentSection
                aboutSection
                privacySection
                signOutSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("我的")
            .task {
                await cache.loadIfNeeded()
                await cache.refreshStats()
            }
            .sheet(isPresented: $isShowingLogin) {
                BilibiliLoginSheet()
                    .environmentObject(auth)
            }
            .sheet(isPresented: $isShowingAccounts) {
                AccountSheet()
                    .environmentObject(auth)
            }
            .sheet(isPresented: $isShowingGroupOrder) {
                GroupOrderSheet()
                    .environmentObject(auth)
            }
            .confirmationDialog("确定要退出当前账号吗？", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
                Button("退出", role: .destructive) {
                    auth.signOut()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(signOutMessage)
            }
        }
    }

    // MARK: - 账号卡

    private var accountSection: some View {
        Section {
            accountCard
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Theme.accent.opacity(0.16),
                                    Theme.cool.opacity(0.07),
                                    Color(uiColor: .secondarySystemGroupedBackground)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color(uiColor: .separator).opacity(0.45), lineWidth: 1)
                )
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 10, trailing: 12))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    @ViewBuilder
    private var accountCard: some View {
        if auth.isSignedIn {
            Button {
                isShowingAccounts = true
            } label: {
                HStack(spacing: 13) {
                    avatar

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(auth.displayName ?? "已登录")
                                .font(.system(size: 15.5, weight: .bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let level = auth.level {
                                Text("LV\(level)")
                                    .font(.system(size: 9.5, weight: .heavy))
                                    .foregroundStyle(Theme.levelGold)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .stroke(Theme.levelGoldStroke.opacity(0.45), lineWidth: 0.8)
                                    )
                            }
                        }

                        Text(auth.isRefreshing ? "正在同步账号信息…" : "已登录 · 本机共 \(auth.accounts.count) 个账号")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)

                    Text("切换")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.14), in: Capsule())
                        .overlay(Capsule().stroke(Theme.accent.opacity(0.3), lineWidth: 1))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("未登录")
                    .font(.system(size: 15.5, weight: .bold))
                Text("登录后首页就是你关注 UP 主的最新投稿；登录态还决定视频可用的清晰度。凭证只保存在本机钥匙串。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    isShowingLogin = true
                } label: {
                    Text("使用 B 站账号登录")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            .padding(.vertical, 2)
        }
    }

    private var avatar: some View {
        Group {
            if let url = auth.avatarURL {
                RemoteImage(url: url, aspectRatio: 1, cornerRadius: 26, maxPixel: 200)
            } else {
                ZStack {
                    Circle().fill(Theme.fill)
                    Text(auth.displayName.map { String($0.prefix(1)) } ?? "B")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 52, height: 52)
    }

    // MARK: - 列表

    private var contentSection: some View {
        Section {
            if auth.isSignedIn {
                Button {
                    isShowingAccounts = true
                } label: {
                    SettingsRow(
                        symbol: "arrow.left.arrow.right",
                        title: "切换账号",
                        value: "\(auth.accounts.count) 个"
                    )
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    isShowingLogin = true
                } label: {
                    SettingsRow(symbol: "person.crop.circle.badge.plus", title: "登录 B 站账号")
                }
                .buttonStyle(.plain)
            }

            Button {
                isShowingGroupOrder = true
            } label: {
                SettingsRow(symbol: "list.bullet.indent", title: "分组与排序", value: defaultGroupHint)
            }
            .buttonStyle(.plain)

            SettingsRow(
                symbol: "arrow.clockwise",
                title: "刷新策略",
                value: "每页 12 条 · 12 小时",
                showsChevron: false
            )
        }
    }

    private var aboutSection: some View {
        Section {
            NavigationLink {
                CacheManageView()
            } label: {
                SettingsRow(symbol: "internaldrive", title: "缓存管理", value: cacheSummary, showsChevron: false)
            }

            SettingsRow(symbol: "info.circle", title: "版本", value: Self.versionText, showsChevron: false)

            NavigationLink {
                LicenseView()
            } label: {
                SettingsRow(symbol: "doc.text", title: "开源协议", showsChevron: false)
            }

            NavigationLink {
                DisclaimerView()
            } label: {
                SettingsRow(symbol: "checkmark.shield", title: "免责声明", showsChevron: false)
            }
        }
    }

    private var privacySection: some View {
        Section {
            Text("本应用不收集、不上传任何数据。每个账号的登录凭证单独保存在本机钥匙串（Keychain），所有请求直接发往 B 站官方接口。")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .listRowBackground(Color.clear)
            Text("FavouriteBilibili \(Self.versionText)")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .listRowBackground(Color.clear)
        }
    }

    /// 退出放在页面最底部，做成浅底柔和红字的独立卡片 —— 不是扎眼的实心红按钮。
    private var signOutSection: some View {
        Section {
            if auth.isSignedIn {
                Button {
                    isConfirmingSignOut = true
                } label: {
                    Text("退出当前账号")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Theme.signOut)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text(signOutMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
    }

    // MARK: - 文案

    private var defaultGroupHint: String {
        "默认页与顺序"
    }

    private var cacheSummary: String {
        cache.totalCount == 0 ? "空" : "\(cache.totalCount) 条 · \(cache.stats.sizeText)"
    }

    private var signOutMessage: String {
        if auth.accounts.count > 1 {
            return "只会清除当前账号的凭证，退出后会自动切到本机另一个已登录账号。"
        }
        return "将清除本机保存的登录凭证，下次需要重新扫码。"
    }

    static var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(version) (\(build))"
    }
}

// MARK: - 设置行

/// 与原型一致的设置行：左侧 26pt 圆角方块图标（中性色），中间标题（主文本色），
/// 右侧值（次级色）+ 箭头。
///
/// 之前直接用 `Button` + `Label`，按钮会自动吃 accent 色，整行图标和文字发粉；
/// 这里把颜色显式写死、外层统一 `.buttonStyle(.plain)`，不再受 tint 影响。
private struct SettingsRow: View {
    let symbol: String
    let title: String
    var value: String? = nil
    var showsChevron: Bool = true

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            if let value {
                Text(value)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 1)
    }
}

/// 开源协议说明。
struct LicenseView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("GNU General Public License v3.0")
                    .font(.headline)

                Text("""
                本项目以 GPLv3 协议开源。你可以自由使用、修改和分发本项目的代码，但必须满足以下条件：

                · 分发本项目的修改版本时，必须同样以 GPLv3 协议开源；
                · 必须保留原始版权声明与协议文本；
                · 不得将本项目的代码用于闭源商业产品。

                选择该协议的目的是防止他人将本项目转为闭源商业产品。
                完整协议文本见仓库根目录的 LICENSE 文件。
                """)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
        .navigationTitle("开源协议")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 应用内免责声明。
struct DisclaimerView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("免责声明")
                    .font(.headline)

                Text("""
                1. 本应用为个人非盈利学习项目，仅用于学习 iOS 开发与网络请求技术，不提供任何商业服务。

                2. 应用内的视频、封面、用户信息等内容版权均归哔哩哔哩（bilibili）及相应原作者所有。本应用不存储、不转码、不分发任何视频内容，仅在本地展示官方接口返回的信息，并嵌入官方播放器。

                3. 本应用不提供下载功能，不实现也不尝试破解任何付费课程、大会员专属内容的加密解析。

                4. 本应用不收集任何用户数据，登录凭证仅保存在本机钥匙串，不上传至任何第三方服务器。

                5. 如权利人认为本项目存在侵权，请通过仓库 Issue 联系，将立即处理或删除相关内容。

                6. 使用本应用产生的任何后果由使用者自行承担。
                """)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
        .navigationTitle("免责声明")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    ProfileView()
        .environmentObject(AuthStore())
        .environmentObject(VideoCache.shared)
}
