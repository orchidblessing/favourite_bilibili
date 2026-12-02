# 贡献指南

感谢你愿意花时间看这个项目。

先说清楚定位：**这是一个个人非盈利、纯学习性质的项目**，维护者精力有限。

## 关于 Issue

非常欢迎提 Issue，包括：

- 构建失败、安装失败的排查线索（请附 CI 日志链接或报错截图）
- 接口失效、页面白屏等功能问题
- 隐私 / 安全方面的设计建议
- 文档表述不清的地方

提 Issue 时请尽量提供：iOS 版本、机型、复现步骤、期望结果、实际结果。

## 关于 Pull Request

**欢迎提 PR，但不保证合并。** 原因很实际：

- 项目是个人维护，没有 review 排期，也没有 roadmap 承诺；
- 部分改动涉及隐私与合规边界，需要谨慎评估；
- 有时维护者会选择另一种实现方式，可能直接关掉 PR 自己重写。

如果你的 PR 一周内没有回应，不代表被否定，只是还没轮到。可以直接在 PR 里 @ 我催一次。

## 提交前必须确认（重要）

本仓库是**公开仓库**，请在提交前逐条确认：

1. **不要提交任何个人凭证**：Cookie、`SESSDATA`、`bili_jct`、Access Token、Apple ID、密码、邮箱验证码，一律不得出现在代码、注释、日志、截图、测试数据里。
2. **不要提交证书与私钥**：`.p12`、`.mobileprovision`、`.cer`、`.pem`、`.p8` 等。
3. **不要提交构建产物**：`.ipa`、`Payload/`、`DerivedData/`。
4. **不要加入破解逻辑**：任何付费课程、大会员专属内容、充电专属内容的解密 / 绕过接口。
5. **不要加入数据中转**：不允许把用户请求或凭证转发到任何第三方服务器（包括自建后端、统计服务、Crash 平台）。
6. **凭证必须走 Keychain**：新增的登录态字段也必须用 `KeychainStore`，不得写 `UserDefaults`、不得写文件。

CI 里有一个 `Scan for accidentally committed secrets` 步骤，命中疑似凭证会直接让构建失败。这是保护，不是障碍。

## 提交身份与隐私（重要）

本仓库是**公开仓库**。每一条 commit 的作者姓名和邮箱都会**永久公开**：出现在提交历史、GitHub API，以及任何人 fork 出去的副本里。一旦推送，想改就得重写历史 + 强推，非常麻烦。

所以提交前请务必确认：**不要用真实姓名，也不要用公司 / 学校 / 私人邮箱。**

### 唯一允许的写法

使用 GitHub 提供的匿名邮箱，两种形式都可以：

```
# 推荐：会关联到你的 GitHub 账号（头像、贡献计数正常显示）
<数字ID>+<用户名>@users.noreply.github.com

# 旧格式：同样不暴露真实邮箱
<用户名>@users.noreply.github.com
```

数字 ID 和用户名可以在 GitHub → **Settings → Emails** 里看到，那里会直接给出完整的 noreply 地址。

### 换一台电脑开发，第一件事先跑这个

```bash
bash scripts/setup-git-identity.sh
```

脚本会从 `origin` 地址自动推断 GitHub 用户名，并**只给当前仓库**设置匿名身份。

也可以手动设置（**一定要带 `--local`**）：

```bash
git config --local user.name  "你的GitHub用户名"
git config --local user.email "你的GitHub用户名@users.noreply.github.com"
```

> ⚠️ 不带 `--local` 就是改全局配置，会把你公司项目、其它仓库的提交身份一起改掉。
> 反过来说：公司电脑的全局身份通常是工作邮箱，clone 完直接 commit，工作邮箱就进了公开历史。

### 提交前自查（两条命令）

```bash
git config user.email              # 当前仓库生效的身份
git log --format='%an <%ae>' -5    # 最近 5 条提交的实际作者
```

如果输出里出现真实姓名或公司 / 学校域名，说明漏配了。

### 已经用真实邮箱提交了怎么办

**还没推送**（最简单）：

```bash
git config --local user.email "<用户名>@users.noreply.github.com"
git commit --amend --reset-author --no-edit
```

**已经推送**：删文件没用，历史里还在。需要用 `git filter-repo` 重写整段历史并强推；如果仓库刚建、只有几条提交，删库重建更省事。

> CI 里有一项 `Warn on non-anonymous commit identity` 会在推送时给出警告，但它**只是警告、不会阻止推送**——因为外部贡献者可能用别的方式匿名。真正的防线是你自己的 `git config`。

## 如果你不小心提交了凭证

1. 立刻去 B 站 **退出所有设备登录**（会让旧 SESSDATA 失效）。
2. 在本地 `git reset` 重写提交，或使用 `git filter-repo` 清理历史。
3. 注意：**仅删除文件不够**，公开仓库的历史记录仍可被访问。凭证作废才是根本手段。

## 代码约定

- 纯 SwiftUI，不引入第三方依赖（保持 Actions 构建零配置）。
- 分层：`Views` 不直接拼 URL / 处理 JSON，统一走 `Networking`。
- 新增接口时在 `BilibiliEndpoint` 里加 case，不要在 View 里手写请求。
- 日志一律走 `SafeLog`，禁止裸 `print` 输出请求或响应内容。
- 新增面向用户的文案请用中文，代码注释中英皆可。
- **新增 `.swift` 文件必须登记到 `project.pbxproj`**：`PBXBuildFile`、`PBXFileReference`、
  所属 group 的 children、`PBXSourcesBuildPhase` 的 files 四处都要补，否则 CI 会报找不到符号。
- **改完推送前跑一次 `bash scripts/preflight.sh`**：本机没有编译器，用它挡掉括号不配平、静态成员裸用、形参遮蔽这类整类笔误，别让一次构建为笔误失败（见下文「推送前必跑」）。

## 编译验证

维护者本机是 Windows，没有 Xcode，**不在本地编译**。编译只发生在 GitHub Actions（`macos-15`）：

- 推送 `main` 或向 `main` 开 PR：自动构建未签名 IPA
- 开发分支（如 `dev`）：Actions → `Build Unsigned IPA` → **Run workflow** → 选该分支，手动跑一次
- 失败时下载 `xcodebuild-log` artifact 定位问题

所以提 PR 前请确认 Actions 是绿的，而不是在自己机器上 `xcodebuild` 过。

### 推送前必跑：静态自查（别白扔一次构建）

编译机会很贵：一轮 Actions 要排队，`xcodebuild` 还要再跑几分钟。而「实例里裸用 static 成员」这类错误纯粹是笔误，编译器看一眼就能指出来，让整轮构建为它失败完全不值得。

所以**推送前先跑一遍**：

```bash
bash scripts/preflight.sh              # 全部 swift
bash scripts/preflight.sh Foo.swift    # 只查指定文件
```

它只报告、不改文件，检查四项：

| 检查项 | 挡住的错误 |
|---|---|
| pbxproj 登记 | 新增文件漏登记某一处，CI 报 `cannot find 'X' in scope` |
| 括号配平 | 花括号 / 圆括号 / 方括号不配对（正确跳过普通字符串、raw string `#"…"#`、多行字符串与注释） |
| 静态成员裸用 | `static member 'allId' cannot be used on instance of type 'FollowGroup'` |
| 形参遮蔽 | `cannot call value of non-function type 'Date'` |

这两类笔误在写的时候就要避开，不要等脚本报：

```swift
// 1. 实例成员里访问 static 成员，一律加 Self.
var isAll: Bool { id == Self.allId }   // 对
var isAll: Bool { id == allId }        // 错：实例上找不到 allId

// 2. 形参别和同类型的 static func 撞名后裸调；要么加 Self.，要么改形参名
static func weekDiff(fromISO iso: String, to date: Date) -> Int {
    guard let from = Self.date(fromISO: iso) else { return 0 }  // 对
    guard let from = date(fromISO: iso) else { return 0 }       // 错：date 形参把方法遮住了
}
```

> 反过来，**`static func` 体内裸用同类型静态成员是合法的**（此时 `self` 就是类型本身），不需要写 `Self.`；只有实例上下文才必须加。

脚本是启发式的：只认「名字看得见」的笔误，管不了类型推断层面的错误（泛型、跨文件 extension、可选绑定、协议一致性），**不能替代编译**。确实需要放过某一行时，在该行加注释 `// preflight-ignore`。

#### 一次装好：pre-commit 钩子（推荐）

不想每次手动跑就挂到钩子上，一条命令，之后每次 `git commit` 自动检查：

```bash
bash scripts/setup-hooks.sh
```

- 只检查**本次暂存**的 `.swift`，平时几乎无感
- 登记检查读的是**暂存区里的** `project.pbxproj`，所以「加了新文件、忘了把 pbxproj 一起 `git add`」也会当场被拦
- 跳过某次：`git commit --no-verify`，或 `PREFLIGHT_SKIP=1 git commit ...`
- `core.hooksPath` 会接管整个 hooks 目录：如果你自己在 `.git/hooks` 里还有别的钩子，先挪到 `scripts/git-hooks/` 下。取消：`git config --local --unset core.hooksPath`

## 安全问题

如果你发现了凭证泄露、越权请求之类的安全问题，**不要**在公开 Issue 里贴出凭证内容或复现用的真实 Cookie。

请只描述问题类型与影响面，维护者会私下联系你确认细节。

## 许可

向本仓库提交代码即表示你同意以 [GPLv3](LICENSE) 协议授权你的贡献。
