import Foundation

/// 链接健康状态。纯本地记录，不做任何上报。
enum AnimeLinkState: String, Codable, CaseIterable {
    /// 没检测过，或检测时网络失败无法判断。
    case unknown
    /// HTTP 2xx / 3xx。
    case alive
    /// HTTP 404 / 410，基本可以判定页面没了。
    case dead
    /// 401 / 403 / 429 等：站点拒绝了请求（反爬、需要登录），不代表链接真的失效。
    case blocked

    var label: String {
        switch self {
        case .unknown: return "未检测"
        case .alive: return "可访问"
        case .dead: return "链接失效"
        case .blocked: return "站点受限"
        }
    }

    /// 只有 `dead` 才需要在卡片上显式提醒用户换链接。
    var needsAttention: Bool { self == .dead }
}

/// 星期一 = 1 …… 星期日 = 7，与「新番时间表」的 `day` 字段一致。
enum AnimeWeekday: Int, CaseIterable, Identifiable {
    case monday = 1
    case tuesday
    case wednesday
    case thursday
    case friday
    case saturday
    case sunday

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .monday: return "周一"
        case .tuesday: return "周二"
        case .wednesday: return "周三"
        case .thursday: return "周四"
        case .friday: return "周五"
        case .saturday: return "周六"
        case .sunday: return "周日"
        }
    }

    var shortName: String { String(name.suffix(1)) }
}

/// 周相关的日期计算。全部基于本地日历，不依赖服务端。
///
/// 之所以不用 `DateFormatter`：这里只需要 `yyyy-MM-dd`，手写组件拼接更轻，
/// 也避免 formatter 在多线程下被复用的隐患。
enum AnimeWeek {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        return calendar
    }

    static func monday(of date: Date) -> Date {
        let cal = calendar
        let day = cal.startOfDay(for: date)
        // Calendar 里 1 = 周日，换算成「周一 = 0」的偏移。
        let weekday = cal.component(.weekday, from: day)
        let offset = (weekday + 5) % 7
        return cal.date(byAdding: .day, value: -offset, to: day) ?? day
    }

    static func adding(days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    static func date(fromISO iso: String) -> Date? {
        let parts = iso.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return calendar.date(from: components)
    }

    static func isoString(_ date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 1970,
            components.month ?? 1,
            components.day ?? 1
        )
    }

    /// 两个日期相差几个自然周（按周一取整）。
    static func weekDiff(fromISO iso: String, to date: Date) -> Int {
        guard let from = Self.date(fromISO: iso) else { return 0 }
        let cal = calendar
        let days = cal.dateComponents([.day], from: monday(of: from), to: monday(of: date)).day ?? 0
        return Int((Double(days) / 7.0).rounded())
    }

    static var thisMondayISO: String { isoString(monday(of: Date())) }

    /// 周一到周日的序号：周一 = 1 …… 周日 = 7。
    static func weekdayIndex(of date: Date) -> Int {
        ((calendar.component(.weekday, from: date) + 5) % 7) + 1
    }

    static func weekDates(containing date: Date = Date()) -> [Date] {
        let start = monday(of: date)
        return (0..<7).map { adding(days: $0, to: start) }
    }

    static func monthDayText(_ date: Date) -> String {
        let components = calendar.dateComponents([.month, .day], from: date)
        return "\(components.month ?? 1)月\(components.day ?? 1)日"
    }

    static func dateNumberText(_ date: Date) -> String {
        let components = calendar.dateComponents([.day], from: date)
        return "\(components.day ?? 1)"
    }

    static func shortDateText(_ date: Date) -> String {
        let components = calendar.dateComponents([.month, .day], from: date)
        return "\(components.month ?? 1)/\(components.day ?? 1)"
    }

    static func isSameDay(_ lhs: Date, _ rhs: Date) -> Bool {
        calendar.isDate(lhs, inSameDayAs: rhs)
    }

    static func relativeText(fromMilliseconds ms: Int?) -> String {
        guard let ms, ms > 0 else { return "还没检测过" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "刚刚检测" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前检测" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前检测" }
        return "\(AnimeWeek.shortDateText(date)) 检测"
    }
}

/// 链接处理：把用户粘贴的各种写法收敛成可用的 https 字符串。
enum AnimeLink {
    static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        if text.hasPrefix("//") {
            text = "https:" + text
        }
        if text.lowercased().hasPrefix("http://") {
            text = "https://" + String(text.dropFirst("http://".count))
        }
        // 只贴了域名（AGE、蜜柑之类的站点很常见），补上协议。
        if !text.lowercased().hasPrefix("http"),
           text.contains("."),
           !text.contains(" ") {
            text = "https://" + text
        }
        return text
    }

    static func url(from raw: String) -> URL? {
        let text = normalize(raw)
        guard !text.isEmpty, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    /// 从链接里猜站点名，用于展示「来源」。
    static func hostLabel(_ raw: String) -> String {
        guard let host = url(from: raw)?.host?.lowercased() else { return "未知站点" }
        if host.contains("bilibili.com") || host.contains("b23.tv") { return "哔哩哔哩" }
        if host.contains("agedm") { return "AGE 动漫" }
        if host.contains("mgnj") || host.contains("mikan") { return "蜜柑计划" }
        return host.replacingOccurrences(of: "www.", with: "")
    }

    /// 链接里的 BV 号。B 站视频页直接用这个走应用内播放器，不用开网页。
    static func bvid(in raw: String) -> String? {
        guard let range = raw.range(
            of: "BV[0-9A-Za-z]{10}",
            options: [.regularExpression, .caseInsensitive]
        ) else { return nil }

        // 只把前缀规范成大写，后面的字符是区分大小写的，不能整体 upper。
        var token = String(raw[range])
        if token.hasPrefix("bv") {
            token = "BV" + String(token.dropFirst(2))
        }
        return token
    }

    /// 老式 av 号，需要先换成 BV 才能进详情页。
    static func aid(in raw: String) -> Int64? {
        guard let range = raw.range(
            of: "(?:^|[/?&=])av[0-9]{1,12}",
            options: [.regularExpression, .caseInsensitive]
        ) else { return nil }

        let token = String(raw[range])
        guard let digits = token.range(of: "[0-9]+", options: .regularExpression) else { return nil }
        return Int64(token[digits])
    }

    static func isShortLink(_ url: URL) -> Bool {
        url.host?.lowercased().contains("b23.tv") == true
    }
}

/// 时间字段（HH:mm）与 `Date` 的互转，供 DatePicker 使用。
enum AnimeTime {
    static let defaultText = "22:00"

    static func date(from text: String) -> Date {
        let parts = text.split(separator: ":")
        var hour = 22
        var minute = 0
        if parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) {
            hour = min(max(h, 0), 23)
            minute = min(max(m, 0), 59)
        }
        let cal = AnimeWeek.calendar
        var components = cal.dateComponents([.year, .month, .day], from: Date())
        components.hour = hour
        components.minute = minute
        return cal.date(from: components) ?? Date()
    }

    static func text(from date: Date) -> String {
        let components = AnimeWeek.calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    /// 校验并规范化：非法输入返回空串，交给排序逻辑兜底。
    static func normalized(_ raw: String) -> String {
        let parts = raw.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return "" }
        return String(format: "%02d:%02d", hour, minute)
    }
}

/// 一部在追的番。
///
/// 字段刻意与「新番时间表」的 `新番数据.json` 保持一致（`day` / `ep` / `total` / `epWeek` / `time`），
/// 这样桌面版的备份可以原样导入，不用改一份数据格式。
struct AnimeItem: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    /// 当前主链接。失效时可以直接换掉，旧链接进 `altLinks`。
    var url: String
    var cover: String
    /// 抓取封面时用的播放页地址，桌面版沿用同一字段，留空即可。
    var coverFrom: String
    /// 1 = 周一 …… 7 = 周日。
    var day: Int
    /// 记录时的集数（基准），实际显示集数见 `displayEpisode(autoAdvance:)`。
    var ep: Int
    /// 总集数，0 表示未知（视为连载中）。
    var total: Int
    /// `ep` 这一集对应的周一，格式 `yyyy-MM-dd`，用于按周自动推进。
    var epWeek: String
    /// 更新时间，`HH:mm`。
    var time: String
    var note: String
    /// 备用链接：番剧站换域名时一键切换。
    var altLinks: [String]
    var linkState: AnimeLinkState
    /// 最近一次检测时间（毫秒时间戳）。
    var lastCheckedAt: Int?

    init(
        id: String = UUID().uuidString,
        title: String = "",
        url: String = "",
        cover: String = "",
        coverFrom: String = "",
        day: Int = AnimeWeek.weekdayIndex(of: Date()),
        ep: Int = 1,
        total: Int = 0,
        epWeek: String = AnimeWeek.thisMondayISO,
        time: String = AnimeTime.defaultText,
        note: String = "",
        altLinks: [String] = [],
        linkState: AnimeLinkState = .unknown,
        lastCheckedAt: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.cover = cover
        self.coverFrom = coverFrom
        self.day = day
        self.ep = ep
        self.total = total
        self.epWeek = epWeek
        self.time = time
        self.note = note
        self.altLinks = altLinks
        self.linkState = linkState
        self.lastCheckedAt = lastCheckedAt
    }

    // 桌面版 JSON 没有后面几个字段，缺字段时要能正常读进来。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? "未命名"
        url = (try? container.decodeIfPresent(String.self, forKey: .url)) ?? ""
        cover = (try? container.decodeIfPresent(String.self, forKey: .cover)) ?? ""
        coverFrom = (try? container.decodeIfPresent(String.self, forKey: .coverFrom)) ?? ""
        day = (try? container.decodeIfPresent(Int.self, forKey: .day)) ?? 1
        ep = (try? container.decodeIfPresent(Int.self, forKey: .ep)) ?? 0
        total = (try? container.decodeIfPresent(Int.self, forKey: .total)) ?? 0
        epWeek = (try? container.decodeIfPresent(String.self, forKey: .epWeek)) ?? AnimeWeek.thisMondayISO
        time = (try? container.decodeIfPresent(String.self, forKey: .time)) ?? AnimeTime.defaultText
        note = (try? container.decodeIfPresent(String.self, forKey: .note)) ?? ""
        altLinks = (try? container.decodeIfPresent([String].self, forKey: .altLinks)) ?? []
        let rawState = (try? container.decodeIfPresent(String.self, forKey: .linkState)) ?? ""
        linkState = AnimeLinkState(rawValue: rawState) ?? .unknown
        lastCheckedAt = try? container.decodeIfPresent(Int.self, forKey: .lastCheckedAt)

        id = id.isEmpty ? UUID().uuidString : id
        day = min(max(day, 1), 7)
        ep = max(ep, 0)
        total = max(total, 0)
        time = AnimeTime.normalized(time)
    }

    enum CodingKeys: String, CodingKey {
        case id, title, url, cover, coverFrom, day, ep, total, epWeek, time
        case note, altLinks, linkState, lastCheckedAt
    }

    // MARK: - 派生

    var weekday: AnimeWeekday { AnimeWeekday(rawValue: min(max(day, 1), 7)) ?? .monday }

    var resolvedURL: URL? { AnimeLink.url(from: url) }

    var hasLink: Bool { !url.isEmpty }

    var siteLabel: String { AnimeLink.hostLabel(url) }

    /// 主链接 + 备用链接（去重、去掉空值）。
    var allLinks: [String] {
        var result: [String] = []
        for link in ([url] + altLinks) where !link.isEmpty && !result.contains(link) {
            result.append(link)
        }
        return result
    }

    /// 按「基准集数 + 过去了几个整周」推算当前集数。
    /// 关闭自动推进时直接返回基准集数。
    func displayEpisode(autoAdvance: Bool, now: Date = Date()) -> Int {
        guard autoAdvance else { return ep }
        let diff = AnimeWeek.weekDiff(fromISO: epWeek, to: now)
        return ep + max(0, diff)
    }

    /// 总集数未知（0）时永远不算完结。
    ///
    /// 判定用 `>=`：第 12 集是最后一集时，播完那一集（displayEpisode == 12 == total）
    /// 就该算完结。之前写的是 `>`，等于要多等一整周才标完结；
    /// 关掉自动推进时更糟 —— `displayEpisode` 永远等于 `ep`，而 `ep` 最多到 `total`，
    /// `>` 永不成立，一部番永远完结不了。
    func isFinished(autoAdvance: Bool, now: Date = Date()) -> Bool {
        guard total > 0 else { return false }
        return displayEpisode(autoAdvance: autoAdvance, now: now) >= total
    }

    /// 集数是否由自动推进推出来的（用于卡片上的「自动」角标）。
    func isAutoAdvanced(autoAdvance: Bool, now: Date = Date()) -> Bool {
        autoAdvance && displayEpisode(autoAdvance: autoAdvance, now: now) > ep
    }

    func progress(autoAdvance: Bool, now: Date = Date()) -> Double {
        guard total > 0 else { return 0 }
        let value = Double(displayEpisode(autoAdvance: autoAdvance, now: now)) / Double(total)
        return min(max(value, 0), 1)
    }

    var episodeText: String {
        if total > 0 {
            return "\(ep) / \(total) 集"
        }
        return "第 \(ep) 集 · 连载中"
    }
}
