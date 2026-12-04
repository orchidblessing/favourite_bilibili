# FavouriteBilibili

**Your feed, your rules.**

> ## ⚠️ 免责声明（请务必先读）
>
> **本项目是一个个人非盈利、纯学习性质的第三方哔哩哔哩视频浏览客户端。**
>
> - **仅供学习研究**：本项目仅用于学习 iOS / SwiftUI 开发与网络请求技术，不提供任何商业服务，**完全非盈利**，无任何广告、无任何内购、无任何付费点。
> - **版权归属**：应用内展示的全部视频、封面、弹幕、用户资料等内容，**版权均归哔哩哔哩（bilibili）及相应原作者所有**。本项目不存储、不转码、不分发任何视频内容，仅在本地展示官方接口返回的信息，并嵌入官方播放器。
> - **不用于商业用途**：禁止将本项目用于任何商业目的，包括但不限于二次打包分发、上架应用商店、售卖、引流变现。
> - **不提供下载功能**：本项目不实现、也不尝试破解任何付费课程、大会员专属视频的加密解析接口。请尊重内容创作者的劳动成果。
> - **侵权处理**：若权利人认为本项目存在侵权，请通过仓库 Issue 联系，我方将在核实后**立即删除相关内容**。
> - 使用本项目产生的任何后果由使用者自行承担。

---

## 这是什么

一个用 SwiftUI 写的轻量 B 站视频浏览客户端，只做三件事：看推荐、搜视频、登录后看自己的账号状态。

它不是要替代官方客户端，而是一个**学习向的工程模板**：演示如何在完全不购买 Mac、不支付 Apple 开发者年费的前提下，把一个自己写的 iOS App 装到自己的 iPhone 上。

## 零成本方案

| 环节 | 常规做法 | 本方案 |
| --- | --- | --- |
| 编译 | 本地 Mac + Xcode | GitHub Actions 提供的**免费 macOS 运行器** |
| 签名 | Apple 开发者账号（$99/年） | **你自己的免费 Apple ID**，在 Windows 本地用 Sideloadly 签名 |
| 安装 | App Store / TestFlight | 数据线侧载（sideload）到自己设备 |
| 代价 | 年费 + 硬件成本 | 签名 **7 天**需续签；免费 ID 最多同时 **3 个**自签 App |

```mermaid
flowchart LR
    A[push 到公开仓库] --> B[GitHub Actions<br/>macos-15 运行器]
    B --> C[xcodebuild<br/>Release 未签名构建]
    C --> D[.app → Payload/ → .ipa]
    D --> E[Artifacts 下载]
    E --> F[Windows + Sideloadly]
    F --> G[免费 Apple ID<br/>本地签名]
    G --> H[安装到自己的 iPhone]
```

**关键点：仓库里没有任何证书、私钥或 Apple ID。** 签名只发生在你自己的电脑上。

## 编译都在 GitHub Actions 上

**开发机是 Windows，没有 Xcode、也没有 macOS。本地只写代码，不编译、不打包。**
所有编译和 IPA 产物都来自 GitHub Actions 的 `macos-15` 运行器（公开仓库免费额度无限）。

三种触发方式：

| 场景 | 怎么触发 | 结果 |
| --- | --- | --- |
| 日常开发分支（如 `dev`）验证能否编译 | Actions → `Build Unsigned IPA` → **Run workflow** → 分支选 `dev` → Run | 跑一次完整构建，产物同样可下载，但不污染 main |
| 正式出包 | 合并 / 推送到 `main` | 自动构建（改 `**.md`、`LICENSE`、Issue 模板不会触发） |
| 合并前检查 | 向 `main` 开 Pull Request | 自动构建一次，作为编译门槛 |

产物路径固定：

1. 打开该次运行的 **Artifacts**
2. 下载 `FavouriteBilibili-unsigned-ipa`（保留 14 天）
3. 解压得到 `FavouriteBilibili-unsigned.ipa` —— **这是未签名包，不能直接安装**，必须用 Sideloadly + 你自己的免费 Apple ID 在本机签名（步骤见下文「使用方法」第 3 步）

构建失败时 Artifacts 里会多一个 `xcodebuild-log`，把它贴出来就能定位。最常见的两类原因：

- `No such module` / `cannot find type ... in scope`：新加的 `.swift` 没登记进工程
- scheme 找不到：`xcshareddata/xcschemes` 没一起提交

> 工程文件是本机手工维护的 `project.pbxproj`。**新增 `.swift` 文件必须同时改四处**：
> `PBXBuildFile`、`PBXFileReference`、所属 `PBXGroup` 的 children、`PBXSourcesBuildPhase` 的 files。
> 漏了任何一处，本机看不出来，CI 才会报错。

## 功能

**v1.0.0 · 首页 = 你关注的 UP 主**

- 首页瀑布流只来自**你自己关注的 UP 主**，不掺平台推荐：登录后按关注分组拉取各 UP 最新投稿，双列错落展示
- 顶部 tab 就是账号里的**关注分组**，可拖动排序；排第一的分组即「打开 App 的默认页」——
  冷启动、换账号后都按它落位（不再固定落在「全部关注」），刷新和切分组不会把你拉回默认页
- 每条卡片显示 NEW 角标（近 24 小时发布）、时长、播放量与 UP 头像
- **多账号并存**：每个账号凭证独立存 Keychain，切换账号不需要重新扫码；退出只清当前账号
- 左上角头像 → 「我的」：切换账号、分组排序、版本号、退出登录
- 关键词搜索视频（保留原能力，作为补充入口）
- 视频详情页（嵌入官方播放器，可跳转官方客户端）
- 深色 / 浅色自适应

> 数据链路参考了同作者 Electron 项目 resource-hub 的已验证方案：WBI 签名 + 关注分组 → 逐 UP 拉取 → 池化打散，
> 单次最多补 6 位 UP、每个 UP 缓存 12 小时、请求间隔 ≥400ms，尽量不把账号送进风控。

**v1.1.0 · 追番**

- 一周七天的更新时间表：顶部按星期切换，「今天」高亮；卡片显示更新时间、第几集 / 共几集与进度
- **点封面或番名直接打开**：卡片主区域整块可点，不另设「打开」按钮；失效卡片点它则进入「换链接」
- **按周自动 +1 集**：只记一次基准集数，之后每过一整周自动前进一集；对不上就手动点「+1 集」重置基准
- 添加时贴播放页链接即可抓标题与封面（B 站走公开接口，其它站点读网页 `og:title`），抓不到也能手填
- **B 站链接直接在应用内播放**：BV 页走和首页关注流同一条详情页 + 官方播放器；`av` 号自动换成 BV，`b23.tv` 短链自动跟一次跳转；只有外站（以及 B 站番剧 `ep/ss` 页）才用应用内 Safari
- **链接维护**：主链接 + 多条备用链接；换主链接时旧地址自动留档，随时切回；支持一键检测链接——
  只把 404 / 410 判为「链接失效」，403 / 429 归为「站点受限」（反爬或需登录，不代表坏了）
- 失效链接会在卡片上标红，点卡片（或「换链接」按钮）直接进入链接维护，不用翻进编辑页
- **从视频页直接加入追番**：搜索或首页关注流点进详情页，右上角「日历 +」即可加入——
  新建番剧（填更新日 / 更新时间 / 当前集数，默认取当前视频标题与链接）或换到已有番剧的主链接（旧地址自动进备用）；
  当前视频的 BV 已在列表里时会默认停在「更新已有」
- 追番数据只存本机（`Application Support/FavouriteBilibili/anime-library.json`），不登录也能用；
  备份为 JSON，与桌面版「新番时间表」格式兼容，可直接导入 `新番数据.json`
- 管理页：连载 / 已完结分组、批量检测链接、备份导入导出（`ShareLink` 分享文件）

**v1.2.0 · 分页与缓存**

- **首页无限往下加载**：每页 12 条，滑到底自动续页；续页先从缓存池切，池子不够才补最多 6 位 UP
- **切分组不再清缓存**：以前每轮拉完只保留「当前分组」的 UP，切一次分组就把别的分组缓存删光，切回去又得重拉——现在按 UP 存、只按总量淘汰，分组只决定「从池子里挑谁的内容」，来回切都是秒开
- **缓存优先出首屏**：缓存池够一页就不发请求，冷启动直接出内容，界面上不做额外提示
- **点进过的视频会留下本地记录**：标题、简介、UP 信息和封面都落在本机，断网再打开详情页仍有内容。**不含视频文件**，播放仍走官方播放器
- **缓存管理（我的 → 缓存管理）**：按来源清（关注流 / 追番 / 搜索）、按日期清（1 / 3 / 7 / 30 天前打开过的）、清空关注流列表、一键全清；还能设保留策略——关注流默认永久保留，追番 3 天、搜索 1 天，进页面时自动清过期条目
- 封面按显示尺寸降采样后落盘（最长边 640），内存与磁盘都设了上限，不会越用越吃内存

**v1.2.1 · 打磨**

- **搜索能翻页了**：以前只显示第一页 20 条，翻不到后面的；现在滑到底自动续页，底部有「加载中 / 没有更多了 / 重试」
- **冷启动更快**：首屏补 UP 从「一位一位排队等」改成 2 路并发拉取。请求间隔仍然保持 ≥400ms（风控口径不变），空缓存时首屏大约快一半
- **缓存读写不再卡界面**：关注流缓存的编码与写盘挪到后台队列，刷新时不会被「写缓存」憋一下；缓存文件带上了版本号，以后结构变更不会静默变成空缓存
- **自动淘汰不再误删图片**：条目超过上限时只淘汰记录，封面图交给图片缓存自己的 120MB 上限收敛——同一条视频的封面很可能还在首页瀑布流里用着，按条目删会让首页重新下载一遍。手动清理（按来源 / 按天数 / 全清）仍然连图一起删
- **批量检测链接可中途停止**：「追番 → 管理 → 检测全部链接」跑起来后多了「停止检测」，已经测完的结果照常保存
- **旁白更顺**：卡片合成一条朗读，图标按钮（刷新、分组排序、退出全屏）补了无障碍标签；播放器全屏轮询从 300ms 降到 800ms，播放更省电

**v1.3.0 · 打磨与播放体验**

- **下拉刷新不再退回第一页**：以前刷一下就把已经翻出来的几十条全丢了，现在保留已加载的内容，只把新投稿插在最前面；「继续下滑」还从原来的位置往下翻
- **首页卡片带「已看」角标**：点进去过的视频封面右上角标「已看」，刷到哪儿一眼能看出来（只是浏览记录，跟「能不能离线看」无关）
- **播放器支持倍速**：详情页右上角切 0.5x–2x，换清晰度、切 P 也不会被重置；选的档位会记住，下一条视频继续用
- **记住上次看到哪儿**：退出后再进来，从上次的位置接着播；看完（距片尾 3 秒内）就清掉记录，下次从头开始
- **详情页补上「相关推荐」**：没有全屏时的详情页不再空荡荡，点一条直接接着看
- **关注流取数更均匀**：以前固定从名单头部挑 6 位 UP 刷，靠后的很难轮到；现在从「最久没刷的 18 位」里随机挑，缓存上限也改成跟着实际关注数走 —— 关注超过 90 位时，剩下的 UP 不会再永远刷不到
- **「更新于」不再说谎**：缓存首屏时显示的是上次真正抓到内容的时间，不是「刚刚」
- 修了几处会咬人的问题：追番数据读不出来时不再被空列表覆盖（原文件先隔离留档）；「完结」判定修正为最后一集当周即完结（关掉自动推进时也不会永远完结不了）；编辑封面地址不再残留上一张图；编辑番剧不会把「时间未定」悄悄改成 22:00

## 目录结构

```
FavouriteBilibili/
├── .github/
│   ├── workflows/build-unsigned.yml   # 编译 + 打包未签名 IPA
│   ├── ISSUE_TEMPLATE/                # Issue 模板
│   └── PULL_REQUEST_TEMPLATE.md       # PR 模板（含凭证检查提醒）
├── scripts/                           # 本机脚本：提交身份、推送前静态自查（preflight）
├── FavouriteBilibili.xcodeproj/       # Xcode 工程（含共享 scheme）
└── FavouriteBilibili/
    ├── App/                           # 应用入口、Tab 骨架
    ├── Anime/                         # 追番：数据模型、周计算、本地仓库、抓取与链接检测
    ├── Cache/                         # 视频信息缓存、封面磁盘缓存、按来源/日期的清理策略
    ├── Models/                        # 接口数据模型（含关注流 FeedVideo / Account）
    ├── Networking/                    # 接口定义、请求客户端、WBI 签名、关注流服务
    ├── Security/                      # Keychain、多账号凭证仓库、登录态
    ├── Utilities/                     # 日志脱敏、加载状态
    ├── Views/                         # 页面（首页 / 追番 / 搜索 / 我的 / 详情）
    │   └── Components/                # 瀑布流卡片、番剧卡片、图片、播放器、应用内浏览器
    ├── Assets.xcassets/
    └── Info.plist

prototype/                             # 交互原型（当前 v0.7；旧版本存档在 prototype/dist/）
doc/PROGRESS.md                        # 进度口径：需求 × 原型 × App 三栏对照
```

## 使用方法

### 1. 把代码放到自己的公开仓库

```bash
git clone <this-repo> favourite-bilibili
cd favourite-bilibili
git remote set-url origin https://github.com/<你的用户名>/<仓库名>.git
git push -u origin main
```

> 仓库必须是 **Public**：GitHub Actions 的免费 macOS 运行器只对公开仓库无限免费。

### 2. 等 CI 产出 IPA

推送后打开仓库的 **Actions** 页 → `Build Unsigned IPA` → 等绿色勾。

构建成功后，在该次运行的 **Artifacts** 区域下载 `FavouriteBilibili-unsigned-ipa`，解压得到 `FavouriteBilibili-unsigned.ipa`。

> Artifacts 默认保留 14 天，过期重新跑一次工作流即可（Actions 页面 → Run workflow）。

### 3. 在 Windows 上用 Sideloadly 签名安装

1. 装好 **iTunes**（或 iCloud），确保 Windows 能识别 iPhone（提供 USB 驱动）。
2. 下载 [Sideloadly](https://sideloadly.io/)。
3. iPhone 用数据线连电脑，手机上点「信任此电脑」。
4. 打开 Sideloadly，把 `FavouriteBilibili-unsigned.ipa` 拖进去。
5. 填入**你自己的 Apple ID**（只在本机发给 Apple 验证，不经过本仓库）。
6. 点 **Start**，等待完成。
7. 首次安装后手机上需要信任证书：
   **设置 → 通用 → VPN 与设备管理 → 开发者 App → 信任**。
8. iOS 16 及以上还需要开启开发者模式：
   **设置 → 隐私与安全性 → 开发者模式 → 打开 → 重启手机**。

### 4. 7 天后续签

免费 Apple ID 的签名有效期是 7 天，过期后 App 打不开（图标还在）。重新执行第 3 步覆盖安装即可，**数据不会丢**。

> 想省事可以用 Sideloadly 的自动续签（保持电脑和手机在同一 Wi-Fi），但需要电脑常开。

## 安全设计

这是本项目最在意的部分，因为仓库是公开的。

| 风险 | 处理方式 |
| --- | --- |
| 凭证泄露到仓库 | 仓库内**不存在**任何 Apple ID、密码、Cookie、SESSDATA、Token、证书、私钥。CI 里有一步会扫描疑似凭证并在发现时**直接让构建失败**。 |
| 凭证落盘明文 | 登录凭证（SESSDATA / bili_jct / DedeUserID / buvid3）只写入 iOS **Keychain**，`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`（仅本机、不同步 iCloud）。 |
| 凭证被日志带出 | 统一日志出口 `SafeLog` 只输出错误类型与错误码；**不打印** URL 查询串、请求头、Cookie、响应体。 |
| 凭证被第三方收集 | 所有请求**直连** `api.bilibili.com` / `player.bilibili.com`，没有中间服务器，没有自建后端，没有埋点上报。 |
| 请求被系统缓存 | 所有出站请求统一走 `BiliSession`：`httpCookieStorage = nil`、`httpShouldSetCookies = false`、`urlCache = nil`，不让系统 Cookie 仓库与 URL 缓存参与。（之前 `FollowFeedService` / `RemoteImage` 各自用了 `URLSession.shared`，等于绕过了这条约定，v1.2.0 已收口。） |
| 登录页 cookie 残留 | 登录 WebView 使用 `nonPersistent` 数据存储，拿到凭证后立刻写入 Keychain 并随视图销毁。 |
| 登录过程跳出 App | 登录页拦截 `bilibili://` 等自定义 scheme，并让 WebKit 跳过「尝试拉起关联 App」，登录全程留在登录面板内。 |
| 登录交付依赖时序 | 用 `WKHTTPCookieStoreObserver` 监听 cookie 变化，`SESSDATA` 一出现立即交付，不依赖页面加载完成回调。 |
| 升级后登录态丢失 | 凭证只存 Keychain（不随 App 包体替换而清空）。v1.0.0 的固定 key（`credential.session`）在 v1.1.0 启动时**一次性迁移**到按 mid 分组的 key；若账号元数据丢失但 Keychain 还在，会按 Keychain 条目名重建账号列表。 |

## 合规边界

本项目**只做**以下事情：

- 使用 B 站网页端公开接口（推荐流、视频详情、搜索、账号信息、官方 iframe 播放器）。
- 登录仅用于访问「用户本就有权访问」的内容（如自己的账号信息、关注动态）。

本项目**明确不做**以下事情：

- ❌ 不实现任何付费课程、大会员专属视频、充电专属内容的加密解析或绕过。
- ❌ 不请求 App 私有签名接口，不伪造设备指纹，不绕过风控。
- ❌ 不提供视频 / 音频下载、不提供去水印、不提供弹幕池批量抓取。
- ❌ 不上传任何用户数据到第三方服务器。

如果你 fork 后加入上述功能，请自行承担法律与账号风险，并且**不要**以本项目名义分发。

## 常见问题

**Q：构建失败提示 `No such module` / scheme 找不到？**
A：确认推送的是完整仓库（含 `FavouriteBilibili.xcodeproj/xcshareddata/xcschemes/FavouriteBilibili.xcscheme`）。Actions 日志里 `xcodebuild -list` 一步能看到 scheme 列表。

**Q：装到手机上提示「无法安装此 App」？**
A：通常是没签名（直接用 CI 的 IPA 装）或证书没信任。CI 产物**必须**经过 Sideloadly 签名才能装。

**Q：接口返回 `-352` 或 `-412`？**
A：B 站对非浏览器请求有风控。本项目已带 `User-Agent` / `Referer` 头，但仍可能因网络环境被拦。这不是代码 bug，重试或换个网络通常能过。

**Q：首页推荐空白？**
A：推荐接口对未登录用户返回的内容不稳定，登录后再看会更完整。

**Q：缓存会越攒越多吗？**
A：不会。缓存的是打开过的视频的卡片信息、简介和封面（`Application Support/FavouriteBilibili/video-cache.json` + 封面文件夹），**不含视频文件**。默认策略是关注流永久、追番 3 天、搜索 1 天，进「我的 → 缓存管理」时会自动清过期条目；也可以按来源或日期手动清。

**Q：能不能改成自己的 Bundle Identifier？**
A：可以。改 `project.pbxproj` 里的 `PRODUCT_BUNDLE_IDENTIFIER`，或在 Sideloadly 里直接改 Bundle ID。免费账号下多个 App 的 Bundle ID 不能重复。

**Q：最多能装几个？**
A：免费 Apple ID 最多同时 **3 个**自签 App（含本项目），超出需要删掉一个。

## 开发说明

- 最低系统版本：iOS 16.0；**只支持 iPhone**（iPad 上以兼容模式运行，锁竖屏）
- 语言 / UI：Swift 5 + SwiftUI（`NavigationStack`、`async/await`）
- 无第三方依赖，不需要 CocoaPods / SPM
- **本机不编译**：开发机是 Windows，没有 Xcode / macOS。代码只在这里写，编译、打包、产物全部由 GitHub Actions 完成（见上文「编译都在 GitHub Actions 上」）。本机唯一参与的环节是最后一公里的签名安装：Sideloadly + 免费 Apple ID
- **推送前跑一次 `bash scripts/preflight.sh`**：本机没有编译器，用它挡掉括号不配平、静态成员裸用（`id == allId` 少了 `Self.`）、形参遮蔽同名静态方法这几类笔误，别让一次构建只为笔误失败。也可以用 `bash scripts/setup-hooks.sh` 挂到 pre-commit 自动跑；CI 里也跑同一步（`Static preflight`），双保险。规则见 [CONTRIBUTING.md](CONTRIBUTING.md#推送前必跑静态自查别白扔一次构建)
- 如果你本机有 macOS + Xcode 15+，也可以直接 `xcodebuild` 本地编译，但**不是必需路径**，日常以 CI 为准
- **提交身份（重要）**：本仓库为公开仓库，commit 的作者姓名与邮箱会**永久公开**。请勿使用真实姓名或公司/学校邮箱，一律使用 GitHub 匿名邮箱 `<用户名>@users.noreply.github.com`。**换一台电脑开发前，先跑 `bash scripts/setup-git-identity.sh`**，细节见 [CONTRIBUTING.md](CONTRIBUTING.md#提交身份与隐私重要)。

## 贡献

欢迎提 Issue 反馈问题。由于这是个人非盈利学习项目，**PR 不保证合并**，请先看 [CONTRIBUTING.md](CONTRIBUTING.md)。

提交任何代码前请确认：**代码里不包含你个人的 Cookie、Token、SESSDATA、证书或私钥。**

## 许可证

[GNU General Public License v3.0](LICENSE)。选择 GPLv3 是为了防止本项目被他人转为闭源商业产品。

---

再次强调：本项目与哔哩哔哩官方**没有任何关联**，未获官方授权或认可。所有内容版权归哔哩哔哩及原作者所有。
