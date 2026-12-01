import SwiftUI

struct ProfileView: View {
    @EnvironmentObject private var auth: AuthStore
    @State private var isShowingLogin = false
    @State private var isConfirmingSignOut = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    accountSection
                }

                Section("关于") {
                    LabeledContent("版本", value: Self.appVersion)
                    NavigationLink("开源协议") {
                        LicenseView()
                    }
                    NavigationLink("免责声明") {
                        DisclaimerView()
                    }
                }

                Section {
                    Text("本应用不收集、不上传任何数据。登录凭证仅保存在本机钥匙串（Keychain），所有请求直接发往 B 站官方接口。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("我的")
            .sheet(isPresented: $isShowingLogin) {
                BilibiliLoginSheet()
                    .environmentObject(auth)
            }
            .confirmationDialog("确定要退出登录吗？", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) {
                    auth.signOut()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("退出后将清除本机保存的登录凭证。")
            }
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        if auth.isSignedIn {
            HStack(spacing: 12) {
                RemoteImage(url: auth.avatarURL, aspectRatio: 1, cornerRadius: 27)
                    .frame(width: 54, height: 54)

                VStack(alignment: .leading, spacing: 4) {
                    Text(auth.displayName ?? "已登录")
                        .font(.headline)
                    if let level = auth.level {
                        Text("LV\(level)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if auth.isRefreshing {
                        Text("正在同步账号信息…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)

            Button("退出登录", role: .destructive) {
                isConfirmingSignOut = true
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("未登录")
                    .font(.headline)
                Text("登录后可查看关注内容与更高清晰度。凭证只保存在本机钥匙串，不会上传到任何服务器。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    isShowingLogin = true
                } label: {
                    Text("使用 B 站账号登录")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(.vertical, 6)
        }
    }

    private static var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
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
}
