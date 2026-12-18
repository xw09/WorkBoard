import SwiftUI
import AppKit
import Combine

// MARK: - Date Formatting Helpers

let boardTZ = TimeZone.autoupdatingCurrent
let zhLocale = Locale(identifier: "zh_CN")

func fmt(_ date: Date, _ pattern: String) -> String {
    let f = DateFormatter()
    f.locale = zhLocale
    f.timeZone = boardTZ
    f.dateFormat = pattern
    return f.string(from: date)
}

func iso(_ s: String) -> Date? {
    ISO8601DateFormatter().date(from: s)
}

func boardDay(_ value: String) -> Date? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = boardCalendar()
    f.timeZone = boardTZ
    f.dateFormat = "yyyy-MM-dd"
    return f.date(from: value)
}

func boardCalendar() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = boardTZ
    c.locale = zhLocale
    return c
}

func dueDateDaysOffset(_ due: String, now: Date) -> Int? {
    let trimmed = due.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let target = boardDay(trimmed) else { return nil }
    let cal = boardCalendar()
    return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: target)).day
}

// MARK: - Smart Title & Source Parsing (Display-only, never mutates DB)

enum InboxKind: Equatable {
    case action  // 需要处理
    case reply   // 需要回复
    case read    // 需要看
    case normal

    var badge: String? {
        switch self {
        case .action: return "需处理"
        case .reply: return "需回复"
        case .read: return "需查阅"
        case .normal: return nil
        }
    }

    var color: Color {
        switch self {
        case .action: return Color(red: 0.90, green: 0.45, blue: 0.08)
        case .reply: return Color(red: 0.88, green: 0.28, blue: 0.36)
        case .read: return Color(red: 0.36, green: 0.42, blue: 0.85)
        case .normal: return .secondary
        }
    }
}

struct ParsedTitle {
    let kind: InboxKind
    let sender: String?
    let body: String

    static func parse(_ raw: String) -> ParsedTitle {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes: [(String, InboxKind)] = [
            ("需要处理 · ", .action),
            ("需要处理·", .action),
            ("需要回复 · ", .reply),
            ("需要回复·", .reply),
            ("需要看 · ", .read),
            ("需要看·", .read)
        ]
        for (prefix, kind) in prefixes {
            if s.hasPrefix(prefix) {
                let rest = String(s.dropFirst(prefix.count))
                if let sepRange = rest.range(of: "｜") ?? rest.range(of: "|") {
                    let sender = String(rest[..<sepRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let body = String(rest[sepRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !body.isEmpty {
                        return ParsedTitle(kind: kind, sender: sender.isEmpty ? nil : sender, body: body)
                    }
                }
                return ParsedTitle(kind: kind, sender: nil, body: rest)
            }
        }
        return ParsedTitle(kind: .normal, sender: nil, body: s)
    }
}

func codexThreadURL(_ source: String) -> URL? {
    let prefix = "codex://threads/"
    guard source.hasPrefix(prefix), let id = UUID(uuidString: String(source.dropFirst(prefix.count))),
          source.lowercased() == prefix + id.uuidString.lowercased() else { return nil }
    return URL(string: prefix + id.uuidString.lowercased())
}

enum SourceAction {
    case codex(URL)
    case feishu(URL)
    case localPath(URL, String)
}

func resolveSourceAction(_ source: String) -> SourceAction? {
    if let url = codexThreadURL(source) { return .codex(url) }
    let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let url = URL(string: trimmed), url.scheme == "https", url.host == "applink.feishu.cn" {
        return .feishu(url)
    }
    if trimmed.hasPrefix("reviews/") || trimmed.hasPrefix("/") {
        let base = URL(fileURLWithPath: DB.path).deletingLastPathComponent()
        let url = trimmed.hasPrefix("/") ? URL(fileURLWithPath: trimmed) : base.appendingPathComponent(trimmed)
        if FileManager.default.fileExists(atPath: url.path) {
            return .localPath(url, url.lastPathComponent)
        }
    }
    return nil
}

enum ConfirmSubFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case action = "需处理"
    case reply = "需回复"
    case read = "需查阅"
    var id: String { rawValue }
}

func extractFeishuChatID(_ source: String) -> String? {
    guard let url = URL(string: source), url.host == "applink.feishu.cn",
          let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let items = comps.queryItems else { return nil }
    for q in items {
        let key = q.name.lowercased().replacingOccurrences(of: "_", with: "")
        if key == "openchatid", let val = q.value, val.hasPrefix("oc_") {
            return val
        }
    }
    return nil
}

func extractFeishuThreadID(_ source: String) -> String? {
    guard let url = URL(string: source), url.host == "applink.feishu.cn",
          let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let items = comps.queryItems else { return nil }
    for q in items {
        let key = q.name.lowercased().replacingOccurrences(of: "_", with: "")
        if key == "openthreadid", let val = q.value, val.hasPrefix("omt_") {
            return val
        }
    }
    return nil
}

struct DuplicateSuggestion: Equatable {
    let targetID: Int
    let targetKey: String
    let targetTitle: String
    let sameChat: Bool
    let score: Double
}

private let dedupStopWords = [
    "跟进", "查看", "了解", "核对", "确认", "对齐", "处理", "关注", "回执", "安排", "进展", "情况",
    "提供", "提交", "回复", "邀约", "相关", "事项", "工作", "材料", "需要", "进行", "已经", "一下",
    "以及", "或者", "继续", "推进", "督促", "人员", "飞书", "详情", "请", "的", "与", "和", "及",
    "并", "在", "中", "对", "给", "把", "将", "拟", "随", "了", "吗", "呢"
]
private let dedupGenericBigrams: Set<String> = ["评测", "测进", "进度", "测结", "结果", "模型", "榜单"]

private func subjectFeatures(for rawTitle: String) -> (alnum: Set<String>, bigrams: Set<String>) {
    var core = ParsedTitle.parse(rawTitle).body.lowercased()
    core = core.replacingOccurrences(of: "分榜", with: "子榜")
        .replacingOccurrences(of: "测评", with: "评测")
    for w in dedupStopWords { core = core.replacingOccurrences(of: w, with: " ") }

    var alnum = Set<String>()
    var cur = ""
    for ch in core {
        if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-") {
            cur.append(ch)
        } else {
            let trimmed = cur.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if trimmed.count >= 2 { alnum.insert(trimmed) }
            cur = ""
        }
    }
    let lastTrimmed = cur.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    if lastTrimmed.count >= 2 { alnum.insert(lastTrimmed) }

    var bigrams = Set<String>()
    var hanRun: [Character] = []
    func flushHan() {
        if hanRun.count >= 2 {
            for i in 0..<(hanRun.count - 1) {
                bigrams.insert(String([hanRun[i], hanRun[i + 1]]))
            }
        }
        hanRun.removeAll(keepingCapacity: true)
    }
    for ch in core {
        if let scalar = ch.unicodeScalars.first, scalar.value >= 0x4E00 && scalar.value <= 0x9FFF {
            hanRun.append(ch)
        } else {
            flushHan()
        }
    }
    flushHan()
    return (alnum, bigrams)
}

func taskSimilarity(_ a: String, _ b: String) -> Double {
    let fa = subjectFeatures(for: a)
    let fb = subjectFeatures(for: b)
    let sa = fa.alnum.union(fa.bigrams)
    let sb = fb.alnum.union(fb.bigrams)
    guard !sa.isEmpty, !sb.isEmpty else { return 0 }
    let common = sa.intersection(sb)
    guard !common.isEmpty else { return 0 }
    let specific = common.subtracting(dedupGenericBigrams)
    guard !specific.isEmpty else { return 0 }
    if common.count < 2 && !(fa.alnum.intersection(fb.alnum).count >= 1 && min(sa.count, sb.count) <= 3) {
        return 0
    }
    let overlap = Double(common.count) / Double(min(sa.count, sb.count))
    let jaccard = Double(common.count) / Double(sa.union(sb).count)
    return 0.72 * overlap + 0.28 * jaccard
}

struct AutoMutedChat: Identifiable, Equatable {
    var id: String { chatID }
    let chatID: String
    let ignored: Int
    let accepted: Int
    let sampleTitle: String
}

// MARK: - Appearance & Theme

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "自动"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum AccentTheme: String, CaseIterable, Identifiable {
    case teal = "teal"
    case blue = "blue"
    case indigo = "indigo"
    case amber = "amber"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .teal: return "青碧"
        case .blue: return "海蓝"
        case .indigo: return "靛蓝"
        case .amber: return "琥珀"
        }
    }

    var color: Color {
        switch self {
        case .teal: return Color(red: 0.05, green: 0.56, blue: 0.51)
        case .blue: return Color(red: 0.04, green: 0.52, blue: 1.0)
        case .indigo: return Color(red: 0.35, green: 0.34, blue: 0.84)
        case .amber: return Color(red: 0.85, green: 0.50, blue: 0.08)
        }
    }
}

enum LaneInfo {
    static let names = ["下一步", "进行与跟进", "待确认", "已归档"]
    static let subtitles = ["优先推进", "正在处理或等待回复", "需确认或忽略", "已完成与已忽略"]
    static let symbols = ["bolt.circle.fill", "clock.arrow.circlepath", "tray.and.arrow.down.fill", "checkmark.seal.fill"]
    static let defaultDropState = ["待办", "等回执", "待确认", "已完成"]

    static func color(for lane: Int, accent: Color) -> Color {
        switch lane {
        case 0: return accent
        case 1: return Color(red: 0.25, green: 0.47, blue: 0.90)
        case 2: return Color(red: 0.86, green: 0.51, blue: 0.08)
        default: return .secondary
        }
    }
}

let presetTags: [(String, Color)] = [
    ("评测", Color(red: 0.05, green: 0.56, blue: 0.51)),
    ("交付", Color(red: 0.25, green: 0.47, blue: 0.90)),
    ("沟通", Color(red: 0.62, green: 0.35, blue: 0.85)),
    ("紧急", Color(red: 0.88, green: 0.26, blue: 0.28)),
    ("复盘", Color(red: 0.86, green: 0.51, blue: 0.08)),
    ("文档", Color(red: 0.42, green: 0.50, blue: 0.58))
]

func colorForTag(_ tag: String) -> Color {
    if let hit = presetTags.first(where: { $0.0 == tag }) { return hit.1 }
    let palette: [Color] = [.teal, .blue, .indigo, .purple, .orange, .pink, .mint]
    let hash = abs(tag.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
    return palette[hash % palette.count]
}

// MARK: - Native macOS Vibrancy Wrapper

struct VisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = state
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

// MARK: - Agenda / Timeline Models

struct Block: Decodable, Identifiable, Hashable {
    let start: Double, end: Double, title: String, taskID: Int
    var id: String { "\(Int(start))-\(Int(end))-\(taskID)-\(title)" }
    var date: Date { Date(timeIntervalSince1970: start) }
    var finish: Date { Date(timeIntervalSince1970: end) }
    var span: String { fmt(date, "HH:mm") + "–" + fmt(finish, "HH:mm") }
    var isMeeting: Bool { taskID == 0 }
    var isOngoing: Bool {
        let now = Date().timeIntervalSince1970
        return start <= now && end > now
    }
    var when: String {
        if isOngoing { return "进行中" }
        let cal = boardCalendar()
        if cal.isDateInToday(date) { return "今天" }
        if cal.isDateInTomorrow(date) { return "明天" }
        return fmt(date, "M/d E")
    }
    var dayKey: String { fmt(date, "yyyy-MM-dd") }
    var dayLabel: String {
        let cal = boardCalendar()
        if cal.isDateInToday(date) { return "今天 · " + fmt(date, "M月d日 EEEE") }
        if cal.isDateInTomorrow(date) { return "明天 · " + fmt(date, "M月d日 EEEE") }
        return fmt(date, "M月d日 EEEE")
    }
}

struct Agenda: Decodable, Equatable {
    let slots: [Block], updated: Double, status: String
    var live: Bool { updated > 0 && Date().timeIntervalSince1970 - updated < 86400 }
    var label: String {
        if updated == 0 { return "本机预排" }
        let date = fmt(Date(timeIntervalSince1970: updated), "MM/dd HH:mm")
        return "日历导入于 " + date + (live ? "" : " · 请刷新")
    }

    private struct Snapshot: Decodable {
        struct Event: Decodable {
            let title: String
            let start: Double, end: Double
        }
        let updated: Double
        let meetings: [Event]
    }

    static func read(fallbackItems: [Item], now: Date, snapshot: String?, pinned: [Block]) -> Agenda {
        let imported = snapshot.flatMap { try? JSONDecoder().decode(Snapshot.self, from: Data($0.utf8)) }
        let meetings = (imported?.meetings ?? []).map {
            Meeting(title: $0.title, start: Date(timeIntervalSince1970: $0.start), end: Date(timeIntervalSince1970: $0.end))
        }
        let ids = Set(pinned.map(\.taskID))
        let items = fallbackItems.filter { !ids.contains($0.id) }
        let blocks = Timeline.make(items: items, meetings: meetings, now: now,
                                   reserved: pinned.map { Meeting(title: $0.title, start: $0.date, end: $0.finish) }).map {
            Block(start: $0.start.timeIntervalSince1970, end: $0.end.timeIntervalSince1970, title: $0.title, taskID: $0.taskID ?? 0)
        }
        return Self(slots: (blocks + pinned).sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) },
                    updated: imported?.updated ?? 0, status: imported == nil ? "本机预排" : "日历快照")
    }
}

// MARK: - Navigation & Filter Types

enum AppSection: String, CaseIterable, Identifiable {
    case board = "board"
    case schedule = "schedule"
    case list = "list"
    case archive = "archive"
    case codexRunning = "codexRunning"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .board: return "工作看板"
        case .schedule: return "日程排程"
        case .list: return "任务清单"
        case .archive: return "已归档"
        case .codexRunning: return "Codex 进行中"
        }
    }
    var symbol: String {
        switch self {
        case .board: return "rectangle.3.group.fill"
        case .schedule: return "calendar.day.timeline.left"
        case .list: return "checklist"
        case .archive: return "archivebox.fill"
        case .codexRunning: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

enum SmartFilter: Hashable {
    case all
    case pinned
    case urgent
    case feishuTasks
    case chatInbox
    case delegated
    case tag(String)
    case person(String)
    case chat(String, String)

    var label: String {
        switch self {
        case .all: return "全部任务"
        case .pinned: return "置顶优先"
        case .urgent: return "临期 / 逾期"
        case .feishuTasks: return "飞书任务"
        case .chatInbox: return "聊天待办"
        case .delegated: return "飞书跟进中"
        case .tag(let t): return "#\(t)"
        case .person(let p): return "@\(p)"
        case .chat(_, let name): return "群·\(name)"
        }
    }
}

enum SortMode: String, CaseIterable, Identifiable {
    case smart = "smart"
    case due = "due"
    case id = "id"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .smart: return "建议顺序"
        case .due: return "截止日期"
        case .id: return "任务编号"
        }
    }
}

struct ToastBanner: Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
    let undoTaskID: Int?
    let previousState: String?
    let previousDue: String?
    let previousPriority: Int?
}

// MARK: - Shared AppState

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var rows: [Item] = []
    @Published private(set) var laneOrders: [Int: LaneOrder] = [:]
    @Published private(set) var codexActivity: [CodexActivity]?
    @Published var metaMap: [Int: TaskMeta] = [:]
    @Published var delegations: [Int: DelegationInfo] = [:]
    @Published var originContexts: [Int: TaskOriginContext] = [:]
    @Published var knownTargets: [KnownTarget] = []
    @Published private(set) var chatInbox = ChatInboxSettings(meta: [:])
    @Published private(set) var scanningChats = false
    @Published private(set) var changingChatSettings = false
    @Published private var chatBridgeError: String?
    private var nextChatScan = Date.distantPast
    var chatError: String? { chatBridgeError ?? (chatInbox.enabled ? chatInbox.error : nil) }
    @Published var inboxRules: [InboxRule] = []
    @Published var manuallyIgnoredIDs: Set<Int> = []
    @Published var lastActivity: [Int: Double] = [:]
    @Published var replyAlerts: [Int: ReplyAlert] = [:]
    @Published var historyIndex: [Int: String] = [:]
    @Published var pinnedSlots: [PinnedSlot] = []
    @Published var weeklyCompletedMap: [Int: Double] = [:]
    @Published var todayCompleted: Int = 0
    @Published private(set) var isSyncingFeishu = false
    @Published private(set) var feishuSyncEnabled = false
    @Published private(set) var feishuTaskSync = FeishuTaskSync(meta: [:])
    @Published private(set) var feishuFailure: String?
    private var schedule = FeishuSyncSchedule()
    @Published var agenda: Agenda = Agenda(slots: [], updated: 0, status: "尚未读取")
    @Published var syncText: String = "正在读取任务库"
    @Published var syncWarn: Bool = false
    private(set) var now = Date()

    // Navigation & Filtering
    @Published var section: AppSection = .board {
        didSet {
            guard section != oldValue else { return }
            if section == .codexRunning || oldValue == .codexRunning { search = "" }
            if section == .codexRunning {
                filter = .all
                inspectorVisible = false
                selectedTaskID = nil
            }
        }
    }
    @Published var filter: SmartFilter = .all
    @Published var confirmSubFilter: ConfirmSubFilter = .all
    @Published var search: String = ""
    @Published var sortMode: SortMode = .smart
    @Published var selectedTaskID: Int? = nil
    @Published var inspectorVisible: Bool = false
    @Published var showNewTaskSheet: Bool = false
    @Published var showCommandPalette: Bool = false
    @Published var showDigestSheet: Bool = false
    @Published var showCompanionSettings = false
    @Published var importMessage = ""
    @Published var showFilterSheet: Bool = false
    @Published var showTriageSheet: Bool = false
    @Published var nudgeTargetTaskID: Int? = nil
    @Published var celebrateCounter: Int = 0
    @Published var newTaskDefaultLane: Int = 0
    @Published var showBanner: Bool = true
    @Published var bannerTab: Int = 0 // 0: 建议顺序, 1: 未来7天

    // Appearance & Preferences (persisted via UserDefaults)
    @Published var appearanceMode: AppearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: "wb_appearance")
            applyAppearance()
        }
    }
    @Published var accentTheme: AccentTheme {
        didSet {
            UserDefaults.standard.set(accentTheme.rawValue, forKey: "wb_accent")
        }
    }
    @Published var notificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "wb_notif") }
    }
    @Published var celebrationSoundEnabled: Bool {
        didSet { UserDefaults.standard.set(celebrationSoundEnabled, forKey: "wb_sound") }
    }
    @Published var showBackgroundSlogan: Bool {
        didSet { UserDefaults.standard.set(showBackgroundSlogan, forKey: "wb_slogan") }
    }

    // Toast & Feedback
    @Published var toast: ToastBanner? = nil
    private var toastDismissTask: Task<Void, Never>?

    private var refreshCancellable: AnyCancellable?

    var accentColor: Color { accentTheme.color }

    private init() {
        let savedMode = UserDefaults.standard.string(forKey: "wb_appearance") ?? AppearanceMode.system.rawValue
        self.appearanceMode = AppearanceMode(rawValue: savedMode) ?? .system
        let savedAccent = UserDefaults.standard.string(forKey: "wb_accent") ?? AccentTheme.teal.rawValue
        self.accentTheme = AccentTheme(rawValue: savedAccent) ?? .teal
        self.notificationsEnabled = UserDefaults.standard.object(forKey: "wb_notif") as? Bool ?? false
        self.celebrationSoundEnabled = UserDefaults.standard.object(forKey: "wb_sound") as? Bool ?? true
        self.showBackgroundSlogan = UserDefaults.standard.object(forKey: "wb_slogan") as? Bool ?? false

        reload()
        refreshCancellable = Timer.publish(every: 3, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.reload(fromTimer: true) }
    }

    func applyAppearance() {
        NSApp.appearance = appearanceMode.nsAppearance
        Floating.shared.refreshAppearance()
    }

    // A poll with identical data should not invalidate the entire SwiftUI tree.
    private func publishIfChanged<Value: Equatable>(_ field: ReferenceWritableKeyPath<AppState, Value>, _ value: Value) {
        if self[keyPath: field] != value { self[keyPath: field] = value }
    }

    func reload(fromTimer: Bool = false) {
        do {
            // Sync and reminders need the exact time. Visible timers only show minutes.
            let tick = Date()
            if Int(tick.timeIntervalSince1970 / 60) != Int(now.timeIntervalSince1970 / 60) {
                objectWillChange.send()
            }
            now = tick
            let db = try DB()
            let loaded = try db.read(now)
            publishIfChanged(\.rows, loaded)
            // Live activity is separate from task rows, metrics and scheduling.
            let activity = try? db.readCodexActivity(now)
            publishIfChanged(\.codexActivity, activity)
            publishIfChanged(\.metaMap, (try? db.readAllMeta()) ?? [:])
            publishIfChanged(\.delegations, (try? db.readDelegations()) ?? [:])
            publishIfChanged(\.originContexts, (try? db.readOriginContexts()) ?? [:])
            publishIfChanged(\.knownTargets, (try? db.readKnownTargets()) ?? [])
            publishIfChanged(\.inboxRules, (try? db.readInboxRules()) ?? [])
            publishIfChanged(\.manuallyIgnoredIDs, (try? db.readManuallyIgnoredTaskIDs()) ?? [])
            publishIfChanged(\.lastActivity, (try? db.readLastActivityTimestamps()) ?? [:])
            publishIfChanged(\.replyAlerts, (try? db.readReplyAlerts()) ?? [:])
            publishIfChanged(\.historyIndex, (try? db.readHistorySearchIndex()) ?? [:])
            publishIfChanged(\.pinnedSlots, (try? db.readPinnedSlots()) ?? [])
            let weekStart = boardCalendar().date(byAdding: .day, value: -6, to: boardCalendar().startOfDay(for: now))?.timeIntervalSince1970 ?? (now.timeIntervalSince1970 - 604800)
            publishIfChanged(\.weeklyCompletedMap, (try? db.readCompletedSince(weekStart)) ?? [:])
            publishIfChanged(\.todayCompleted, (try? db.readTodayCompletedCount(now: now)) ?? 0)
            let meta = Dictionary(uniqueKeysWithValues: try db.run("SELECT k,v FROM meta").map { ($0[0], $0[1]) })
            publishIfChanged(\.chatInbox, ChatInboxSettings(meta: meta))
            if fromTimer && chatInbox.enabled && now >= nextChatScan {
                runChatInbox(.scan)
            }
            let savedOrders = LaneOrder.read(meta)
            publishIfChanged(\.laneOrders, savedOrders)
            publishIfChanged(\.agenda, Agenda.read(fallbackItems: loaded, now: now, snapshot: meta["calendar_snapshot"], pinned: fixedSlots))
            let last = max(Double(meta["tasks_imported_at"] ?? "") ?? 0, agenda.updated)
            publishIfChanged(\.feishuSyncEnabled, meta["feishu_sync_enabled"] == "1")
            publishIfChanged(\.feishuTaskSync, FeishuTaskSync(meta: meta))
            if feishuSyncEnabled {
                publishIfChanged(\.syncWarn, feishuTaskSync.needsAttention || feishuErrorCount > 0 || feishuFailure != nil)
                let label = feishuTaskSync.error != nil || feishuFailure != nil ? "同步异常 · " : "双向同步 "
                publishIfChanged(\.syncText, label + (feishuTaskSync.lastSuccess.map { fmt($0, "MM/dd HH:mm") } ?? "等待首次同步"))
                if fromTimer && !isSyncingFeishu && schedule.shouldSync(now: now.timeIntervalSince1970, pending: rows.compactMap(\.pendingFeishu)) {
                    runFeishu(.sync, automatic: true)
                }
            } else {
                publishIfChanged(\.syncWarn, false)
                publishIfChanged(\.syncText, last > 0 ? "最近导入 " + fmt(Date(timeIntervalSince1970: last), "MM/dd HH:mm") : "本机模式 · 自动保存")
            }
            SystemNotificationManager.shared.evaluate(app: self)
        } catch {
            publishIfChanged(\.codexActivity, nil)
            publishIfChanged(\.syncWarn, true)
            publishIfChanged(\.syncText, error.localizedDescription + " · 重试中")
        }
    }

    // MARK: - Computed Metrics & Filtering

    func meta(for id: Int) -> TaskMeta {
        metaMap[id] ?? TaskMeta()
    }

    var allTags: [String] {
        var counts = [String: Int]()
        for m in metaMap.values {
            for t in m.tags { counts[t, default: 0] += 1 }
        }
        return counts.keys.sorted { (counts[$0] ?? 0, $1) > (counts[$1] ?? 0, $0) }
    }

    var activeItems: [Item] { rows.filter { $0.plan.lane != 3 } }
    var archivedItems: [Item] { rows.filter { $0.plan.lane == 3 } }
    var pinnedCount: Int { activeItems.filter { $0.priority == 1 }.count }
    var urgentCount: Int {
        activeItems.filter {
            if let d = dueDateDaysOffset($0.due, now: now), d <= 2 { return true }
            return $0.plan.reason.contains("逾期") || $0.plan.reason.contains("今天") || $0.plan.reason.contains("明天")
        }.count
    }
    var delegatedCount: Int { activeItems.filter { !$0.phase.isEmpty }.count }
    var feishuTaskCount: Int { rows.filter(\.inFeishuFilter).count }
    var chatTaskCount: Int { activeItems.filter { originContexts[$0.id] != nil }.count }
    // Completion can put a task into the archive before the write reaches Feishu.
    var pendingFeishuTasks: [Item] { rows.filter { $0.pendingFeishu != nil } }
    var feishuErrorCount: Int { pendingFeishuTasks.filter { $0.pendingFeishu?.error.isEmpty == false }.count }
    var nextStepFocus: [Item] { Array(orderedLane(0).prefix(3)) }
    var completionRate: Double {
        guard !rows.isEmpty else { return 0 }
        let completed = rows.filter { $0.state == "已完成" }.count
        return Double(completed) / Double(rows.count)
    }

    var selectedItem: Item? {
        guard let id = selectedTaskID else { return nil }
        return rows.first(where: { $0.id == id })
    }

    func select(_ item: Item?) {
        withAnimation(.snappy(duration: 0.22)) {
            if section == .codexRunning, let item {
                section = item.plan.lane == 3 ? .archive : .board
            }
            selectedTaskID = item?.id
            inspectorVisible = item != nil
        }
    }

    func keepCodexActivity(_ activity: CodexActivity) {
        guard let current = codexActivity?.first(where: { $0.id == activity.id }), current.taskID == nil else { return }
        do {
            let id = try DB().keepCodexActivity(current)
            reload()
            showToast("已关联待办 T\(id)")
        } catch {
            reload()
            showToast(error.localizedDescription, isError: true)
        }
    }

    func matchesFilter(_ item: Item) -> Bool {
        if !search.isEmpty {
            let m = meta(for: item.id)
            let haystack = item.key + " " + item.title + " " + item.state + " " + item.source + " " + m.tags.joined(separator: " ")
            if !haystack.localizedCaseInsensitiveContains(search) { return false }
        }
        switch filter {
        case .all: return true
        case .pinned: return item.priority == 1
        case .urgent:
            if let d = dueDateDaysOffset(item.due, now: now), d <= 2 { return true }
            return item.plan.reason.contains("逾期") || item.plan.reason.contains("今天") || item.plan.reason.contains("明天")
        case .feishuTasks: return item.inFeishuFilter
        case .chatInbox: return item.plan.lane != 3 && originContexts[item.id] != nil
        case .delegated: return !item.phase.isEmpty
        case .tag(let tag): return meta(for: item.id).tags.contains(tag)
        case .person(let person): return collaboratorName(for: item) == person
        case .chat(let chatID, _): return sourceGroupChat(for: item)?.id == chatID
        }
    }

    // MARK: - Waiting SLA Aging, Reply Alerts, Collaborators, Pinned Slots & Weekly Review

    func waitingAge(for item: Item) -> (label: String, hours: Double, color: Color)? {
        guard item.plan.lane == 1, item.state != "进行中", let ts = lastActivity[item.id], ts > 0 else { return nil }
        let hours = max(0, now.timeIntervalSince1970 - ts) / 3600.0
        let label: String
        if hours < 1 { label = "刚刚更新" }
        else if hours < 24 { label = "已等 \(Int(hours))h" }
        else { label = "已等 \(Int(hours / 24))天" }
        let color: Color = hours >= 24 ? .red : (hours >= 4 ? .orange : .secondary)
        return (label, hours, color)
    }

    func unseenReplyAlert(for item: Item) -> ReplyAlert? {
        guard item.plan.lane != 3, let alert = replyAlerts[item.id], !alert.seen else { return nil }
        return alert
    }

    var unseenReplyCount: Int {
        rows.filter { unseenReplyAlert(for: $0) != nil }.count
    }

    func dismissReplyAlert(for taskID: Int) {
        try? DB().markReplyAlertSeen(taskID: taskID)
        if let old = replyAlerts[taskID] {
            replyAlerts[taskID] = ReplyAlert(taskID: old.taskID, at: old.at, sender: old.sender, preview: old.preview, seen: true)
        }
    }

    func startNudge(for item: Item) {
        nudgeTargetTaskID = item.id
        select(item)
    }

    func collaboratorName(for item: Item) -> String? {
        if let ctx = originContexts[item.id] {
            if !ctx.senderName.isEmpty && !["本人", "我发起"].contains(ctx.senderName) { return ctx.senderName }
            if ctx.chatType == "p2p" && !ctx.chatName.isEmpty && ctx.chatName != "私聊" { return ctx.chatName }
        }
        if let sender = ParsedTitle.parse(item.title).sender,
           !sender.isEmpty, sender != "我发起", sender != "私聊", sender != "群消息", sender != "自定义机器人" {
            return sender
        }
        return nil
    }

    var topCollaborators: [(name: String, count: Int)] {
        var counts = [String: Int]()
        for item in activeItems {
            if let name = collaboratorName(for: item) {
                counts[name, default: 0] += 1
            }
        }
        return counts.map { ($0.key, $0.value) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }.prefix(8).map { $0 }
    }

    func sourceGroupChat(for item: Item) -> (id: String, name: String)? {
        if let ctx = originContexts[item.id] {
            if ctx.chatType == "p2p" { return nil }
            if !ctx.chatID.isEmpty {
                let name = !ctx.chatName.isEmpty ? ctx.chatName : displayName(for: ctx.chatID)
                return (ctx.chatID, name == ctx.chatID ? "群聊 \(String(ctx.chatID.suffix(6)))" : name)
            }
        }
        if let cid = extractFeishuChatID(item.source) {
            if let known = knownTargets.first(where: { $0.id == cid && $0.type == "chat" }) {
                return (cid, known.name)
            }
        }
        return nil
    }

    var topSourceChats: [(id: String, name: String, count: Int)] {
        var counts = [String: (name: String, count: Int)]()
        for item in activeItems {
            if let grp = sourceGroupChat(for: item) {
                let prev = counts[grp.id]
                counts[grp.id] = (grp.name, (prev?.count ?? 0) + 1)
            }
        }
        return counts.map { ($0.key, $0.value.name, $0.value.count) }
            .sorted { ($0.2, $1.1) > ($1.2, $0.1) }
            .prefix(8)
            .map { $0 }
    }

    var combinedAgendaSlots: [Block] { agenda.slots }

    private var fixedSlots: [Block] {
        var result = [Block]()
        let cal = boardCalendar()
        let activeIDs = Set(activeItems.map(\.id))
        for pin in pinnedSlots {
            guard activeIDs.contains(pin.taskID),
                  let item = rows.first(where: { $0.id == pin.taskID }),
                  let dayBase = boardDay(pin.dayKey) else { continue }
            let start = cal.startOfDay(for: dayBase).addingTimeInterval(TimeInterval(pin.startMin * 60))
            let end = cal.startOfDay(for: dayBase).addingTimeInterval(TimeInterval(pin.endMin * 60))
            if end > now {
                result.append(Block(start: start.timeIntervalSince1970, end: end.timeIntervalSince1970, title: ParsedTitle.parse(item.title).body, taskID: item.id))
            }
        }
        return result.sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }
    }

    func isSlotPinned(taskID: Int) -> Bool {
        pinnedSlots.contains(where: { $0.taskID == taskID })
    }

    func pinTaskToSchedule(taskID: Int, dayKey: String, startMin: Int, durationMin: Int) {
        let slot = PinnedSlot(taskID: taskID, dayKey: dayKey, startMin: startMin, endMin: startMin + max(15, durationMin))
        do {
            try DB().savePinnedSlot(slot)
            reload()
            showToast("已锁定 T\(taskID) 到 \(dayKey) \(String(format: "%02d:%02d", startMin / 60, startMin % 60))")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func unpinTaskFromSchedule(taskID: Int) {
        do {
            try DB().removePinnedSlot(taskID: taskID)
            reload()
            showToast("已解除 T\(taskID) 的固定时段锁定")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func parseNaturalQuickTask(_ raw: String) -> (title: String, due: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "") }
        let cal = boardCalendar()
        if trimmed.contains("今天") {
            return (trimmed, fmt(now, "yyyy-MM-dd"))
        }
        if trimmed.contains("明天") {
            if let d = cal.date(byAdding: .day, value: 1, to: now) { return (trimmed, fmt(d, "yyyy-MM-dd")) }
        }
        if trimmed.contains("后天") {
            if let d = cal.date(byAdding: .day, value: 2, to: now) { return (trimmed, fmt(d, "yyyy-MM-dd")) }
        }
        if let regex = try? NSRegularExpression(pattern: #"([0-9]{1,2})\s*[月/-]\s*([0-9]{1,2})(?:日|号)?"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let mr = Range(m.range(at: 1), in: trimmed), let dr = Range(m.range(at: 2), in: trimmed),
           let mo = Int(trimmed[mr]), let da = Int(trimmed[dr]), (1...12).contains(mo), (1...31).contains(da) {
            let yr = cal.component(.year, from: now)
            if let target = cal.date(from: DateComponents(year: yr, month: mo, day: da)) {
                return (trimmed, fmt(target, "yyyy-MM-dd"))
            }
        }
        return (trimmed, "")
    }

    func generateWeeklyReviewMarkdown() -> String {
        let cal = boardCalendar()
        let startDate = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: now)) ?? now
        var lines: [String] = []
        lines.append("## 本周工作复盘 · \(fmt(startDate, "M/d")) – \(fmt(now, "M/d"))")
        lines.append("")

        let weekDone = rows.filter { $0.state == "已完成" && weeklyCompletedMap[$0.id] != nil }
        let next = rows.filter { $0.plan.lane == 0 }
        let waiting = rows.filter { $0.plan.lane == 1 }
        lines.append("> 本周已完成 **\(weekDone.count)** 项 · 当前下一步 **\(next.count)** 项 · 进行中及等待回复 **\(waiting.count)** 项")
        lines.append("")

        lines.append("### 一、本周已完成事项（\(weekDone.count) 项）")
        if weekDone.isEmpty {
            lines.append("- 本周暂无已结项记录")
        } else {
            // Group by first tag or "常规推进"
            var buckets = [String: [Item]]()
            for item in weekDone {
                let tag = meta(for: item.id).tags.first ?? "常规推进"
                buckets[tag, default: []].append(item)
            }
            for key in buckets.keys.sorted() {
                lines.append("#### \(key)")
                for item in buckets[key] ?? [] {
                    let body = ParsedTitle.parse(item.title).body
                    lines.append("- [x] **\(item.key)** \(body)")
                }
            }
        }
        lines.append("")

        lines.append("### 二、进行中与下阶段重点（\(next.count + waiting.count) 项）")
        for item in next {
            let duePart = item.due.isEmpty ? "" : "（截止 \(item.due)）"
            lines.append("- [ ] **\(item.key)** [下一步] \(ParsedTitle.parse(item.title).body)\(duePart)")
        }
        for item in waiting {
            let age = waitingAge(for: item).map { " · \($0.label)" } ?? ""
            lines.append("- [ ] **\(item.key)** [\(item.state)\(age)] \(ParsedTitle.parse(item.title).body)")
        }

        if !topCollaborators.isEmpty {
            lines.append("")
            lines.append("### 三、高频协作人")
            let summary = topCollaborators.prefix(6).map { "\($0.name)（\($0.count) 项）" }.joined(separator: "、")
            lines.append("- \(summary)")
        }
        return lines.joined(separator: "\n")
    }

    func sorted(_ items: [Item]) -> [Item] {
        switch sortMode {
        case .smart:
            return items.sorted { ($0.plan.rank, $0.id) < ($1.plan.rank, $1.id) }
        case .due:
            return items.sorted { a, b in
                let da = a.due.isEmpty ? "9999-99-99" : a.due
                let db = b.due.isEmpty ? "9999-99-99" : b.due
                return (da, a.plan.rank, a.id) < (db, b.plan.rank, b.id)
            }
        case .id:
            return items.sorted { $0.id > $1.id }
        }
    }

    private func orderedLane(_ lane: Int) -> [Item] {
        let suggested = rows.filter { $0.plan.lane == lane }
        return laneOrders[lane]?.applying(to: suggested) ?? suggested
    }

    // The task-list picker and calendar keep their own sorting rules.
    func boardCards(in lane: Int) -> [Item] {
        filteredLane(orderedLane(lane), lane: lane)
    }

    func items(inLane lane: Int) -> [Item] {
        sorted(filteredLane(rows.filter { $0.plan.lane == lane }, lane: lane))
    }

    private func filteredLane(_ cards: [Item], lane: Int) -> [Item] {
        let base = cards.filter { matchesFilter($0) }
        guard lane == 2 else { return base }
        switch confirmSubFilter {
        case .all: return base
        case .action: return base.filter { ParsedTitle.parse($0.title).kind == .action }
        case .reply: return base.filter { ParsedTitle.parse($0.title).kind == .reply }
        case .read: return base.filter { ParsedTitle.parse($0.title).kind == .read }
        }
    }

    func moveCard(_ id: Int, in lane: Int, to gap: Int, visible: [Int]) {
        guard boardCards(in: lane).map(\.id) == visible,
              let order = LaneOrder.moving(id, to: gap, visible: visible, full: orderedLane(lane)) else { return }
        setLaneOrder(order, lane: lane)
    }

    func setLaneOrder(_ order: LaneOrder?, lane: Int) {
        do {
            try DB().saveLaneOrder(order, lane: lane)
            withAnimation(.snappy(duration: 0.2)) { laneOrders[lane] = order }
            if order == nil { showToast("「\(LaneInfo.names[lane])」已恢复建议顺序") }
        } catch {
            showToast("栏内排序未保存，请重试", isError: true)
        }
    }

    func batchTransition(_ targets: [Item], to newState: String, note: String = "批量分拣") {
        let eligible = targets.filter { $0.phase.isEmpty && $0.state != newState }
        guard !eligible.isEmpty else { return }
        var changed = 0
        for item in eligible {
            if (try? DB().save(item, title: item.title, state: newState, due: item.due, priority: item.priority, note: note)) != nil {
                changed += 1
            }
        }
        reload()
        showToast("已批量将 \(changed) 项任务设为「\(newState)」", isError: false)
    }

    // MARK: - Duplicate Detection & Merging

    func duplicateSuggestion(for item: Item) -> DuplicateSuggestion? {
        guard item.plan.lane != 3 else { return nil }
        let body = ParsedTitle.parse(item.title).body
        let isGeneric = body.hasPrefix("查看进度材料") || body.hasPrefix("请在飞书核对敏感事项")
        let chatA = extractFeishuChatID(item.source)
        let threadA = extractFeishuThreadID(item.source)

        var best: (prio: Int, rankScore: Double, target: Item, sameChat: Bool, score: Double)? = nil
        for other in activeItems where other.id != item.id {
            // For 待确认 cards, merge into active (lane 0/1) OR an earlier 待确认 card
            if item.plan.lane == 2 {
                if other.plan.lane == 2 && other.id > item.id { continue }
            } else {
                // For active cards, only suggest merging into another active card with smaller ID
                if other.plan.lane == 2 || other.id > item.id { continue }
            }
            let chatB = extractFeishuChatID(other.source)
            let threadB = extractFeishuThreadID(other.source)
            let sameThread = (threadA != nil && threadA == threadB)
            let sameChat = (chatA != nil && chatA == chatB)
            if isGeneric && !sameChat { continue }

            let score = taskSimilarity(item.title, other.title)
            let matched = (sameThread && score >= 0.24)
                || (sameChat && score >= 0.28)
                || (score >= 0.34)
            guard matched else { continue }

            let prio = other.plan.lane != 2 ? 1 : 0
            let rankScore = score + (sameThread ? 0.18 : (sameChat ? 0.10 : 0))
            if best == nil || (prio, rankScore) > (best!.prio, best!.rankScore) {
                best = (prio, rankScore, other, sameChat, score)
            }
        }
        guard let b = best else { return nil }
        return DuplicateSuggestion(
            targetID: b.target.id,
            targetKey: b.target.key,
            targetTitle: ParsedTitle.parse(b.target.title).body,
            sameChat: b.sameChat,
            score: b.score
        )
    }

    var pendingDuplicatePairs: [(source: Item, suggestion: DuplicateSuggestion)] {
        rows.filter { $0.plan.lane == 2 && $0.phase.isEmpty }.compactMap { item in
            guard let sug = duplicateSuggestion(for: item) else { return nil }
            return (item, sug)
        }
    }

    func mergeTask(_ source: Item, into target: Item) {
        let body = ParsedTitle.parse(source.title).body
        let prevState = source.state
        let prevDue = source.due
        let prevPrio = source.priority
        do {
            let db = try DB()
            try db.mergeTask(source: source, into: target, summary: body)
            // Merge local tags & checklist if any
            let srcMeta = meta(for: source.id)
            if !srcMeta.tags.isEmpty || !srcMeta.checklist.isEmpty {
                var dstMeta = meta(for: target.id)
                for tag in srcMeta.tags where !dstMeta.tags.contains(tag) { dstMeta.tags.append(tag) }
                dstMeta.checklist.append(contentsOf: srcMeta.checklist)
                try? db.saveMeta(taskID: target.id, meta: dstMeta)
            }
            if selectedTaskID == source.id { selectedTaskID = target.id }
            reload()
            showToast("已将 \(source.key) 合并到 \(target.key) 进度时间线", isError: false, undoTaskID: source.id, prevState: prevState, prevDue: prevDue, prevPriority: prevPrio)
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func batchMergePendingDuplicates() {
        let pairs = pendingDuplicatePairs
        guard !pairs.isEmpty else { return }
        var count = 0
        for pair in pairs {
            guard let freshSrc = rows.first(where: { $0.id == pair.source.id }),
                  let freshDst = rows.first(where: { $0.id == pair.suggestion.targetID }),
                  freshSrc.state == "待确认" else { continue }
            let body = ParsedTitle.parse(freshSrc.title).body
            if (try? DB().mergeTask(source: freshSrc, into: freshDst, summary: body)) != nil {
                count += 1
            }
        }
        reload()
        showToast("已一键合并 \(count) 项重复待确认至对应主任务进度")
    }

    // MARK: - Inbox Feedback & Noise Filtering

    func displayName(for targetID: String) -> String {
        if let hit = knownTargets.first(where: { $0.id == targetID }), !hit.name.isEmpty {
            return hit.name
        }
        return targetID
    }

    func originSummary(for item: Item) -> String? {
        if let ctx = originContexts[item.id] {
            if ctx.chatType == "p2p" {
                let who = collaboratorName(for: item)
                let label = who.map { "来自私聊 · \($0)" } ?? "来自私聊"
                return ctx.senderName == "本人" ? label + "（我发起）" : label
            } else if ctx.chatType == "group" {
                let grp = sourceGroupChat(for: item)?.name ?? ""
                if !ctx.senderName.isEmpty { return "来自群聊 · \(grp)（\(ctx.senderName)）" }
                if !grp.isEmpty { return "来自群聊 · \(grp)" }
            } else if !ctx.senderName.isEmpty {
                return "来自 · \(ctx.senderName)"
            }
        }
        if let cid = extractFeishuChatID(item.source) {
            let name = displayName(for: cid)
            if name != cid { return "来自对话 · \(name)" }
        }
        return nil
    }

    var manualMutedChats: [InboxRule] { inboxRules.filter { $0.kind == "mute_chat" } }
    var mutedKeywords: [InboxRule] { inboxRules.filter { $0.kind == "mute_keyword" } }

    var autoMutedChats: [AutoMutedChat] {
        let manualSet = Set(inboxRules.filter { $0.kind == "mute_chat" }.map(\.value))
        let allowSet = Set(inboxRules.filter { $0.kind == "allow_chat" }.map(\.value))
        var stats = [String: (ign: Int, acc: Int, sample: String)]()
        for item in rows {
            guard let cid = originContexts[item.id]?.chatID, !cid.isEmpty else { continue }
            var cur = stats[cid] ?? (0, 0, "")
            if item.state == "已忽略" && manuallyIgnoredIDs.contains(item.id) {
                cur.ign += 1
                if cur.sample.isEmpty { cur.sample = ParsedTitle.parse(item.title).body }
            } else if ["待办", "进行中", "等回执", "已完成"].contains(item.state) {
                cur.acc += 1
            }
            stats[cid] = cur
        }
        return stats.compactMap { cid, s in
            guard !manualSet.contains(cid), !allowSet.contains(cid) else { return nil }
            let total = s.ign + s.acc
            guard (s.ign >= 2 && s.acc == 0) || (s.ign >= 3 && Double(s.ign) / Double(max(1, total)) >= 0.75) else { return nil }
            return AutoMutedChat(chatID: cid, ignored: s.ign, accepted: s.acc, sampleTitle: s.sample)
        }.sorted { ($0.ignored, $0.chatID) > ($1.ignored, $1.chatID) }
    }

    var learnedIgnoredSamples: [String] {
        var out: [String] = []
        for item in rows.sorted(by: { $0.id > $1.id }) {
            guard item.state == "已忽略", manuallyIgnoredIDs.contains(item.id) else { continue }
            let body = ParsedTitle.parse(item.title).body
            if !body.isEmpty && !out.contains(body) { out.append(body) }
            if out.count >= 12 { break }
        }
        return out
    }

    var learnedAcceptedSamples: [String] {
        var out: [String] = []
        for item in rows.sorted(by: { $0.id > $1.id }) {
            guard ["待办", "进行中", "等回执", "已完成"].contains(item.state) else { continue }
            let body = ParsedTitle.parse(item.title).body
            if !body.isEmpty && !out.contains(body) { out.append(body) }
            if out.count >= 10 { break }
        }
        return out
    }

    func muteSourceChat(for item: Item) {
        guard let cid = extractFeishuChatID(item.source) else {
            showToast("该任务没有关联飞书会话", isError: true)
            return
        }
        let label = originSummary(for: item) ?? String(ParsedTitle.parse(item.title).body.prefix(20))
        do {
            let db = try DB()
            try db.removeInboxRule(kind: "allow_chat", value: cid)
            try db.addInboxRule(kind: "mute_chat", value: cid, label: label)
            // Muting a source must not discard accepted tasks or pending remote writes.
            let sameChatPending = rows.filter {
                $0.phase.isEmpty && $0.plan.lane == 2 && !$0.isFeishuTask && $0.pendingFeishu == nil &&
                    extractFeishuChatID($0.source) == cid
            }
            var ignoredCount = 0
            for t in sameChatPending where t.state != "已忽略" {
                try db.save(t, title: t.title, state: "已忽略", due: t.due, priority: t.priority, note: "屏蔽来源会话")
                ignoredCount += 1
            }
            reload()
            showToast("已屏蔽此会话，并忽略 \(ignoredCount) 项待确认")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func unmuteChat(_ chatID: String, isAuto: Bool) {
        do {
            let db = try DB()
            if !isAuto { try db.removeInboxRule(kind: "mute_chat", value: chatID) }
            try db.addInboxRule(kind: "allow_chat", value: chatID, label: "手动恢复")
            reload()
            showToast("已恢复该会话的识别")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func addMuteKeyword(_ raw: String) {
        let kw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        do {
            try DB().addInboxRule(kind: "mute_keyword", value: String(kw.prefix(32)), label: String(kw.prefix(32)))
            reload()
            showToast("已添加屏蔽词「\(kw)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func removeMuteKeyword(_ kw: String) {
        do {
            try DB().removeInboxRule(kind: "mute_keyword", value: kw)
            reload()
            showToast("已移除屏蔽词「\(kw)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // Scans run independently of task sync. Stop is allowed while Codex is
    // processing a batch. The bridge checks the opt-in again before committing.
    func runChatInbox(_ command: ChatInboxCommand) {
        guard !changingChatSettings, !scanningChats || command == .disable else { return }
        let wasEnabled = chatInbox.enabled
        if command == .scan {
            guard wasEnabled else { return }
            scanningChats = true
        } else {
            changingChatSettings = true
        }
        let home = DB.directory.path
        DispatchQueue.global(qos: .utility).async {
            let failure = FeishuBridge.chatError(command, home: home)
            DispatchQueue.main.async {
                self.finishChatInbox(command, wasEnabled: wasEnabled, failure: failure)
            }
        }
    }

    private func finishChatInbox(_ command: ChatInboxCommand, wasEnabled: Bool, failure: String?) {
        if command == .scan {
            scanningChats = false
            nextChatScan = Date().addingTimeInterval(180)
            if chatInbox.enabled && !changingChatSettings { chatBridgeError = failure }
        } else {
            changingChatSettings = false
            chatBridgeError = failure
        }
        reload()
        if !wasEnabled && chatInbox.enabled && failure == nil {
            runChatInbox(.scan)
        }
    }

    func resolveFeishu(_ item: Item, decision: FeishuOutbox.Decision) {
        guard feishuSyncEnabled else { return }
        do {
            try DB().resolveFeishu(item, decision: decision)
            reload()
            showToast("\(item.key) 已提交「\(decision.label)」，等待同步")
        } catch {
            reload()
            showToast(error.localizedDescription, isError: true)
        }
    }

    enum FeishuCommand: String {
        case tasks, calendar, enable, disable, sync
        var isImport: Bool { self == .tasks || self == .calendar }
    }

    func runFeishu(_ command: FeishuCommand, automatic: Bool = false) {
        guard !isSyncingFeishu else {
            if !automatic { importMessage = "飞书请求尚未结束，请稍后重试。" }
            return
        }
        switch command {
        case .disable, .sync: guard feishuSyncEnabled else { return }
        case .enable, .tasks: guard !feishuSyncEnabled else { return }
        case .calendar: break
        }
        let resource = command.isImport ? "feishu_import" : "feishu_sync"
        guard let script = Bundle.main.url(forResource: resource, withExtension: "py") else {
            finishFeishu(command, success: false, message: "缺少飞书组件，请重新构建 WorkBoard。", automatic: automatic)
            return
        }
        if command == .sync {
            schedule.started(now: Date().timeIntervalSince1970, pending: rows.compactMap(\.pendingFeishu))
        }
        isSyncingFeishu = true
        if !automatic { importMessage = "正在处理飞书请求…" }
        let home = DB.directory.path
        DispatchQueue.global(qos: .userInitiated).async {
            var success = false
            var message = "操作失败，请检查 Python 3 和 lark-cli 的安装与登录状态。"
            do {
                let (status, result) = try FeishuBridge.invoke(script: script, mode: command.rawValue, home: home)
                if status == 0, command.isImport, let count = result?["count"] as? Int {
                    success = true
                    message = command == .tasks ? "新增 \(count) 条待确认，已有任务保持不变。" : "已导入未来 7 天的 \(count) 段日历占用。"
                } else if status == 0, !command.isImport,
                          let text = result?["message"] as? String,
                          let enabled = result?["enabled"] as? Bool, enabled == (command != .disable) {
                    success = true
                    message = text
                } else if let error = result?["error"] as? String {
                    message = error
                }
            } catch { /* Never display raw CLI output or account details. */ }
            let outcome = (success, message)
            DispatchQueue.main.async {
                AppState.shared.finishFeishu(command, success: outcome.0, message: outcome.1, automatic: automatic)
            }
        }
    }

    private func finishFeishu(_ command: FeishuCommand, success: Bool, message: String, automatic: Bool) {
        isSyncingFeishu = false
        if !command.isImport {
            feishuFailure = success ? nil : message
            if success && command == .disable {
                schedule = FeishuSyncSchedule()
            } else {
                schedule.finished(now: Date().timeIntervalSince1970, success: success)
            }
        }
        if !automatic {
            // Sync status and errors are already displayed in the live panel.
            importMessage = command == .sync ? "" : message
            showToast(message, isError: !success)
        }
        reload()
    }

    func generateDailyDigestMarkdown(includeConfirm: Bool = true, includeArchive: Bool = true) -> String {
        var lines: [String] = []
        lines.append("## 工作任务简报 · \(fmt(now, "yyyy-MM-dd EEEE HH:mm"))")
        lines.append("")

        let next = rows.filter { $0.plan.lane == 0 }
        lines.append("### 1. 今日优先推进（\(next.count) 项）")
        if next.isEmpty {
            lines.append("- 暂无待推进事项")
        } else {
            for item in next {
                let duePart = item.due.isEmpty ? "" : "（截止 \(item.due)）"
                let pinPart = item.priority == 1 ? "[置顶] " : ""
                lines.append("- [ ] **\(item.key)** \(pinPart)\(item.title)\(duePart) — \(item.plan.reason)")
            }
        }
        lines.append("")

        let waiting = rows.filter { $0.plan.lane == 1 }
        lines.append("### 2. 进行中与等待回复（\(waiting.count) 项）")
        if waiting.isEmpty {
            lines.append("- 暂无进行中或等待回执事项")
        } else {
            for item in waiting {
                let del = delegations[item.id].map { " · 飞书\($0.phase)(\($0.peerDisplayName))" } ?? ""
                lines.append("- **\(item.key)** [\(item.state)] \(item.title)\(del)")
            }
        }

        if includeConfirm {
            let confirm = rows.filter { $0.plan.lane == 2 }
            let replyCnt = confirm.filter { ParsedTitle.parse($0.title).kind == .reply }.count
            lines.append("")
            lines.append("### 3. 待确认收件箱（\(confirm.count) 项，其中需回复 \(replyCnt) 项）")
            if confirm.isEmpty {
                lines.append("- 已清空")
            } else {
                for item in confirm {
                    let parsed = ParsedTitle.parse(item.title)
                    let prefix = parsed.kind.badge.map { "[\($0)\(parsed.sender.map { " · \($0)" } ?? "")] " } ?? ""
                    lines.append("- **\(item.key)** \(prefix)\(parsed.body)")
                }
            }
        }

        if includeArchive {
            let done = rows.filter { $0.state == "已完成" }
            if !done.isEmpty {
                lines.append("")
                lines.append("### 4. 已完成事项（累计 \(done.count) 项，今日结项 \(todayCompleted) 项）")
                for item in done.prefix(8) {
                    lines.append("- [x] **\(item.key)** \(item.title)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Quick Mutations

    func transition(_ item: Item, to newState: String, note: String = "", allowUndo: Bool = true) {
        if !item.phase.isEmpty && newState != item.state {
            showToast("「\(item.key)」飞书\(item.phase)，暂不可直接更改状态", isError: true)
            return
        }
        let prevState = item.state
        let prevDue = item.due
        let prevPrio = item.priority
        do {
            try DB().save(item, title: item.title, state: newState, due: item.due, priority: item.priority, note: note)
            if newState == "已完成" && prevState != "已完成" {
                try? DB().markReplyAlertSeen(taskID: item.id)
                try? DB().removePinnedSlot(taskID: item.id)
                celebrateCounter += 1
                if celebrationSoundEnabled { NSSound(named: "Pop")?.play() }
            }
            reload()
            if allowUndo {
                showToast("已将 \(item.key) 设为「\(newState)」", isError: false, undoTaskID: item.id, prevState: prevState, prevDue: prevDue, prevPriority: prevPrio)
            } else {
                showToast("已更新 \(item.key)", isError: false)
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func togglePin(_ item: Item) {
        let nextPrio = item.priority == 1 ? 0 : 1
        do {
            try DB().save(item, title: item.title, state: item.state, due: item.due, priority: nextPrio, note: "")
            reload()
            showToast(nextPrio == 1 ? "已置顶 \(item.key)" : "已取消置顶 \(item.key)", isError: false)
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func setDue(_ item: Item, due: String) {
        do {
            try DB().save(item, title: item.title, state: item.state, due: due, priority: item.priority, note: "")
            reload()
            showToast(due.isEmpty ? "已清除 \(item.key) 截止日期" : "已设置 \(item.key) 截止 \(due)", isError: false)
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func updateMeta(taskID: Int, _ transform: (inout TaskMeta) -> Void) {
        var current = meta(for: taskID)
        transform(&current)
        do {
            try DB().saveMeta(taskID: taskID, meta: current)
            metaMap[taskID] = current
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func performUndo() {
        guard let t = toast, let id = t.undoTaskID, let prevState = t.previousState,
              let item = rows.first(where: { $0.id == id }) else { return }
        do {
            try DB().save(
                item,
                title: item.title,
                state: prevState,
                due: t.previousDue ?? item.due,
                priority: t.previousPriority ?? item.priority,
                note: "撤销桌面操作"
            )
            withAnimation { toast = nil }
            reload()
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func showToast(_ message: String, isError: Bool = false, undoTaskID: Int? = nil, prevState: String? = nil, prevDue: String? = nil, prevPriority: Int? = nil) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            toast = ToastBanner(message: message, isError: isError, undoTaskID: undoTaskID, previousState: prevState, previousDue: prevDue, previousPriority: prevPriority)
        }
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.toast = nil
            }
        }
    }
}
