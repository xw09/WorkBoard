import Foundation
import SQLite3

struct CodexActivity: Identifiable, Equatable {
    let id: String
    let thread: String
    let title: String
    let taskID: Int?
}

struct Item: Identifiable, Equatable {
    let id: Int, title: String, state: String, source: String, phase: String, due: String, priority: Int, version: Int
    let plan: Plan
    var linkedFeishuGUID: String? = nil
    var pendingFeishu: FeishuOutbox? = nil
    var key: String { "T\(id)" }

    var sourceIsFeishuTask: Bool {
        let base = "https://applink.feishu.cn/client/todo/"
        guard source.hasPrefix(base) else { return false }
        let tail = source.dropFirst(base.count)
        for path in ["detail?guid=", "task?guid="] where tail.hasPrefix(path) {
            let guid = String(tail.dropFirst(path.count))
            return guid.count == 36 && UUID(uuidString: guid) != nil
        }
        return false
    }

    // The original message, conversation or report remains independently accessible.
    var feishuTaskURL: URL? {
        if sourceIsFeishuTask { return URL(string: source) }
        guard let guid = linkedFeishuGUID, guid.count == 36, UUID(uuidString: guid) != nil else { return nil }
        return URL(string: "https://applink.feishu.cn/client/todo/detail?guid=" + guid)
    }

    var isFeishuTask: Bool { feishuTaskURL != nil }
    var inFeishuFilter: Bool { plan.lane != 3 && (isFeishuTask || pendingFeishu != nil) }
}

struct FeishuOutbox: Equatable {
    let revision: Int
    let fields: Int
    let error: String
    let resolution: String
    let retryAt: Double

    enum Decision: String {
        case retry = "", remote = "remote", local = "local"
        var label: String {
            switch self {
            case .retry: return "重试"
            case .remote: return "采用飞书"
            case .local: return "采用本机"
            }
        }
    }

    var isConflict: Bool { error.hasPrefix("冲突") }
    var badge: String {
        if isConflict { return "同步冲突" }
        if !error.isEmpty { return "同步失败" }
        if resolution == "remote" { return "待采用飞书" }
        if resolution == "local" { return "待采用本机" }
        return "待同步"
    }

    var fieldNames: String {
        [(1, "标题"), (2, "截止日"), (4, "完成状态")]
            .compactMap { fields & $0.0 != 0 ? $0.1 : nil }
            .joined(separator: "、")
    }
}

// The app's three-second UI timer drives this schedule. A failed command waits
// for the normal poll. A new revision can run sooner than an old pending write.
struct FeishuSyncSchedule {
    private var nextPoll: TimeInterval = 0
    private var blockedUntil: TimeInterval = 0
    private var attempted = Set<Int>()

    func shouldSync(now: TimeInterval, pending: [FeishuOutbox]) -> Bool {
        guard now >= blockedUntil else { return false }
        if now >= nextPoll { return true }
        return pending.contains {
            !$0.isConflict && $0.retryAt <= now && !attempted.contains($0.revision)
                && ($0.error.isEmpty || $0.retryAt > 0)
        }
    }

    mutating func started(now: TimeInterval, pending: [FeishuOutbox]) {
        // Match the bridge's batch limit so a backlog can drain on the next tick.
        attempted = Set(pending.filter { $0.retryAt <= now }.map(\.revision).sorted().prefix(20))
    }

    mutating func finished(now: TimeInterval, success: Bool) {
        nextPoll = now + 60
        blockedUntil = success ? 0 : nextPoll
    }
}

struct CheckItem: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var text: String
    var done: Bool = false
}

struct TaskMeta: Codable, Equatable {
    var tags: [String] = []
    var checklist: [CheckItem] = []
    var customMinutes: Int = 0

    var doneCount: Int { checklist.filter(\.done).count }
    var isEmpty: Bool { tags.isEmpty && checklist.isEmpty && customMinutes <= 0 }
}

// Display preferences only. Never write a task, its history, or the sync queue.
struct LaneOrder: Codable, Equatable {
    private struct Entry: Codable, Equatable {
        let id: Int
        let priority: Int
    }
    private let entries: [Entry]

    static func key(_ lane: Int) -> String { "desktop_lane_order_v1_\(lane)" }

    static func read(_ meta: [String: String]) -> [Int: LaneOrder] {
        var result: [Int: LaneOrder] = [:]
        for lane in 0..<3 {
            guard let raw = meta[key(lane)],
                  let order = try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)),
                  Set(order.entries.map(\.id)).count == order.entries.count else { continue }
            result[lane] = order
        }
        return result
    }

    // Tasks absent from the saved order and newly pinned cards keep their smart slots.
    func applying(to suggested: [Item]) -> [Item] {
        let current = Dictionary(uniqueKeysWithValues: suggested.map { ($0.id, $0) })
        let known = entries.compactMap { entry -> Item? in
            guard let row = current[entry.id], row.priority == entry.priority else { return nil }
            return row
        }
        return Self.replacingSlots(in: suggested, with: known)
    }

    private static func replacingSlots(in full: [Item], with cards: [Item]) -> [Item] {
        let ids = Set(cards.map(\.id))
        var next = cards.makeIterator()
        return full.map { ids.contains($0.id) ? (next.next() ?? $0) : $0 }
    }

    // The gap is measured in the displayed list before removing the dragged card.
    static func moving(_ id: Int, to gap: Int, visible: [Int], full: [Item]) -> LaneOrder? {
        guard (0...visible.count).contains(gap), let from = visible.firstIndex(of: id),
              gap != from, gap != from + 1 else { return nil }
        let shown = Set(visible)
        var cards = full.filter { shown.contains($0.id) }
        guard cards.map(\.id) == visible else { return nil }
        let moved = cards.remove(at: from)
        cards.insert(moved, at: gap > from ? gap - 1 : gap)
        // With filters active, only the positions of visible cards can change.
        let result = replacingSlots(in: full, with: cards)
        return LaneOrder(entries: result.map { Entry(id: $0.id, priority: $0.priority) })
    }
}

struct HistoryEntry: Identifiable, Equatable {
    let id: Int
    let at: Double
    let note: String
}

struct DelegationInfo: Equatable {
    let phase: String
    let peer: String
    let mode: String
    let ticket: String
    let body: String
    let untilTS: Double
    let rounds: Int

    var peerDisplayName: String {
        peer.isEmpty ? "未指定" : peer
    }
}

struct InboxStats: Decodable, Equatable {
    let until: String?
    let messages: Int?
    let chats: Int?
    let analyzed: Int?
    let added: Int?
    let muted_chats: Int?
    let followed: Int?
}

struct FeishuTaskSync: Equatable {
    struct Stats: Decodable, Equatable {
        let total, added, updated, completed, reopened, unresolved: Int
        let pushed: Int?

        var changes: String {
            "新增 \(added) · 更新 \(updated) · 完成 \(completed) · 重开 \(reopened)" +
                (pushed.map { " · 回写 \($0)" } ?? "")
        }
    }

    let lastSuccess: Date?
    let error: String?
    let stats: Stats?

    init(meta: [String: String]) {
        lastSuccess = meta["feishu_tasks_until"].flatMap { ISO8601DateFormatter().date(from: $0) }
        error = meta["feishu_tasks_error"].flatMap { $0.isEmpty ? nil : $0 }
        stats = meta["feishu_tasks_stats"].flatMap {
            try? JSONDecoder().decode(Stats.self, from: Data($0.utf8))
        }
    }

    var needsAttention: Bool {
        lastSuccess == nil || error != nil || (stats?.unresolved ?? 0) > 0
    }
}

struct InboxRule: Identifiable, Equatable {
    var id: String { "\(kind):\(value)" }
    let kind: String
    let value: String
    let label: String
    let updated: Double
}

struct TaskOriginContext: Equatable {
    let taskID: Int
    let chatID: String
    let chatName: String
    let chatType: String
    let senderID: String
    let senderName: String
}

struct KnownTarget: Identifiable, Equatable, Hashable {
    let id: String       // ou_... or oc_...
    let type: String     // "user" or "chat"
    let name: String
    let updated: Double
}

struct ReplyAlert: Equatable {
    let taskID: Int
    let at: Double
    let sender: String
    let preview: String
    let seen: Bool
}

struct PinnedSlot: Identifiable, Equatable {
    var id: Int { taskID }
    let taskID: Int
    let dayKey: String   // yyyy-MM-dd
    let startMin: Int    // local minutes from midnight
    let endMin: Int
}

struct Failure: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

final class DB {
    private var db: OpaquePointer?
    static let directory: URL = {
        if let custom = ProcessInfo.processInfo.environment["WORKBOARD_HOME"], custom.hasPrefix("/") {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WorkBoard", isDirectory: true)
    }()
    static let path = directory.appendingPathComponent("tasks.sqlite").path

    init(_ path: String = DB.path, readOnly: Bool = false) throws {
        let fm = FileManager.default
        let newFile = !readOnly && path != ":memory:" && !fm.fileExists(atPath: path)
        if newFile {
            try fm.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                   withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            throw Failure("无法打开本机任务库，请检查存放目录和访问权限")
        }
        if newFile {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }
        sqlite3_busy_timeout(db, 1000)
        if readOnly { return }
        let version = try run("PRAGMA user_version").first?.first
        if version == "1", try hasSyncTables() { return }
        guard version == "0" || version == "1" else { throw Failure("任务库来自较新的版本，请更新工作看板") }
        try run("BEGIN IMMEDIATE")
        do {
            if version == "0" {
                try createSchema()
                try run("PRAGMA user_version = 1")
            }
            try run("CREATE TABLE IF NOT EXISTS feishu_outbox(task INTEGER PRIMARY KEY, rev INTEGER NOT NULL, fields INTEGER NOT NULL, error TEXT NOT NULL DEFAULT '', retry_at REAL NOT NULL DEFAULT 0, resolution TEXT NOT NULL DEFAULT '')")
            try run("CREATE TABLE IF NOT EXISTS feishu_links(task INTEGER PRIMARY KEY, guid TEXT NOT NULL UNIQUE)")
            try run("COMMIT")
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    // A new installation starts with an empty board, independent of optional integrations.
    private func createSchema() throws {
        try run("""
            CREATE TABLE IF NOT EXISTS tasks(
                id INTEGER PRIMARY KEY, origin TEXT UNIQUE, title TEXT NOT NULL,
                source TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT '待办',
                phase TEXT NOT NULL DEFAULT '', peer TEXT, body TEXT, mode TEXT, ticket TEXT,
                until_ts REAL, rounds INTEGER DEFAULT 0
            )
            """)
        try run("CREATE TABLE IF NOT EXISTS history(id INTEGER PRIMARY KEY, task INTEGER NOT NULL, at REAL NOT NULL, note TEXT NOT NULL)")
        try run("CREATE INDEX IF NOT EXISTS history_by_task ON history(task, id)")
        try run("CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS codex_activity(thread TEXT PRIMARY KEY, turn TEXT UNIQUE NOT NULL, title TEXT NOT NULL, updated REAL NOT NULL, task INTEGER)")
        try run("CREATE TABLE IF NOT EXISTS desktop_plan(task INTEGER PRIMARY KEY, due TEXT NOT NULL, priority INTEGER NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS desktop_meta(task INTEGER PRIMARY KEY, tags TEXT NOT NULL, checklist TEXT NOT NULL, custom_minutes INTEGER NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS inbox_rules(kind TEXT NOT NULL, value TEXT NOT NULL, label TEXT NOT NULL DEFAULT '', updated REAL NOT NULL, PRIMARY KEY(kind, value))")
        try run("CREATE TABLE IF NOT EXISTS task_origin_context(task INTEGER PRIMARY KEY, chat_id TEXT NOT NULL DEFAULT '', chat_name TEXT NOT NULL DEFAULT '', chat_type TEXT NOT NULL DEFAULT '', sender_id TEXT NOT NULL DEFAULT '', sender_name TEXT NOT NULL DEFAULT '')")
        try run("CREATE TABLE IF NOT EXISTS known_targets(target_id TEXT PRIMARY KEY, target_type TEXT NOT NULL, name TEXT NOT NULL, updated REAL NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS task_reply_alerts(task INTEGER PRIMARY KEY, at REAL NOT NULL, sender TEXT NOT NULL DEFAULT '', preview TEXT NOT NULL DEFAULT '', seen INTEGER NOT NULL DEFAULT 0)")
        try run("CREATE TABLE IF NOT EXISTS pinned_slots(task INTEGER PRIMARY KEY, day_key TEXT NOT NULL, start_min INTEGER NOT NULL, end_min INTEGER NOT NULL)")
    }

    deinit { sqlite3_close(db) }

    @discardableResult func run(_ query: String, _ args: [String] = []) throws -> [[String]] {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else {
            throw Failure("任务库暂不可用")
        }
        defer { sqlite3_finalize(s) }
        for (i, arg) in args.enumerated() {
            guard sqlite3_bind_text(s, Int32(i + 1), arg, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                throw Failure("无法保存输入")
            }
        }
        var result = [[String]]()
        while true {
            switch sqlite3_step(s) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(s)).map {
                    sqlite3_column_text(s, $0).map { String(cString: $0) } ?? ""
                })
            default: throw Failure("任务库忙，请稍后重试")
            }
        }
    }

    private func hasSyncTables() throws -> Bool {
        try run("SELECT name FROM sqlite_master WHERE type='table' AND name IN ('feishu_links','feishu_outbox')").count == 2
    }

    func read(_ now: Date) throws -> [Item] {
        // DayPlanner can open a v1 database before the app has migrated it.
        let linked = try hasSyncTables()
        let rows = try run("""
        SELECT t.id,title,state,source,phase,due,priority,coalesce(h.v,0),
               \(linked ? "l.guid,q.rev,q.fields,q.error,q.resolution,q.retry_at" : "NULL,NULL,NULL,NULL,NULL,NULL")
        FROM tasks t LEFT JOIN desktop_plan p ON p.task=t.id
        LEFT JOIN (SELECT task,max(id) v FROM history GROUP BY task) h ON h.task=t.id
        \(linked ? "LEFT JOIN feishu_links l ON l.task=t.id LEFT JOIN feishu_outbox q ON q.task=t.id" : "")
        """)
        return rows.map { a in
            let p = Int(a[6]) ?? 0
            return Item(
                id: Int(a[0])!, title: a[1], state: a[2], source: a[3],
                phase: a[4], due: a[5], priority: p, version: Int(a[7])!,
                plan: Plan.make(title: a[1], state: a[2], due: a[5], priority: p, now: now),
                linkedFeishuGUID: a[8].isEmpty ? nil : a[8],
                pendingFeishu: Int(a[9]).map {
                    FeishuOutbox(revision: $0, fields: Int(a[10]) ?? 0, error: a[11], resolution: a[12], retryAt: Double(a[13]) ?? 0)
                }
            )
        }.sorted { ($0.plan.rank, $0.id) < ($1.plan.rank, $1.id) }
    }

    // The feed replaces this projection on each scan. Do not manufacture
    // Items for it: task counts, daily plans and alerts all read Items.
    func readCodexActivity(_ now: Date) throws -> [CodexActivity] {
        let rows = try run("""
            SELECT a.turn,a.thread,a.title,t.id FROM codex_activity a
            LEFT JOIN tasks t ON t.id=a.task
            WHERE a.updated BETWEEN ? AND ? AND (t.id IS NULL OR t.state NOT IN ('已完成','已忽略'))
            ORDER BY a.updated DESC, a.thread
            """, [String(now.timeIntervalSince1970 - 1800), String(now.timeIntervalSince1970 + 5)])
        return rows.compactMap { r in
            guard UUID(uuidString: r[0]) != nil, UUID(uuidString: r[1]) != nil,
                  !r[2].isEmpty, r[2].count <= 140 else { return nil }
            return CodexActivity(id: r[0], thread: r[1], title: r[2], taskID: Int(r[3]))
        }
    }

    func keepCodexActivity(_ activity: CodexActivity) throws -> Int {
        try run("BEGIN IMMEDIATE")
        do {
            let now = Date()
            guard let live = try readCodexActivity(now).first(where: {
                $0.id == activity.id && $0.thread == activity.thread && $0.title == activity.title
            }) else { throw Failure("这轮活动已经结束或更新，请查看原对话") }
            let origin = "codex-kept/" + live.id
            let source = "codex://threads/" + live.thread
            let match = try run("""
                SELECT id FROM tasks WHERE origin=? OR
                (state NOT IN ('已完成','已忽略') AND (title=? OR title=?))
                ORDER BY (origin=?) DESC,id LIMIT 1
                """, [origin, live.title, "Codex · " + live.title, origin])
            let id: Int
            if let found = live.taskID ?? match.first.flatMap({ Int($0[0]) }) {
                id = found
            } else {
                try run("INSERT INTO tasks(origin,title,source,state) VALUES(?,?,?,'待办')",
                        [origin, live.title, source])
                id = Int(sqlite3_last_insert_rowid(db))
                try run("INSERT INTO history(task,at,note) VALUES(?,?,?)",
                        [String(id), String(now.timeIntervalSince1970), "桌面新增 · 本人从 Codex 进行中加入待办"])
                try enqueueFeishu(id: id, revision: sqlite3_last_insert_rowid(db), fields: 7)
            }
            try run("UPDATE codex_activity SET task=? WHERE turn=?", [String(id), live.id])
            try run("COMMIT")
            return id
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    func saveLaneOrder(_ order: LaneOrder?, lane: Int) throws {
        guard (0..<3).contains(lane) else { throw Failure("这栏不支持排序") }
        let key = LaneOrder.key(lane)
        if let order {
            let data = try JSONEncoder().encode(order)
            try run("INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)", [key, String(decoding: data, as: UTF8.self)])
        } else {
            try run("DELETE FROM meta WHERE k=?", [key])
        }
    }

    func readAllMeta() throws -> [Int: TaskMeta] {
        let rows = try run("SELECT task, tags, checklist, custom_minutes FROM desktop_meta")
        let decoder = JSONDecoder()
        var out = [Int: TaskMeta]()
        for r in rows {
            guard let id = Int(r[0]) else { continue }
            let tags = (try? decoder.decode([String].self, from: Data(r[1].utf8))) ?? []
            let checklist = (try? decoder.decode([CheckItem].self, from: Data(r[2].utf8))) ?? []
            let mins = Int(r[3]) ?? 0
            out[id] = TaskMeta(tags: tags, checklist: checklist, customMinutes: mins)
        }
        return out
    }

    func saveMeta(taskID: Int, meta: TaskMeta) throws {
        let encoder = JSONEncoder()
        let tagsJSON = String(data: (try? encoder.encode(meta.tags)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        let listJSON = String(data: (try? encoder.encode(meta.checklist)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        try run(
            "INSERT OR REPLACE INTO desktop_meta(task, tags, checklist, custom_minutes) VALUES(?,?,?,?)",
            [String(taskID), tagsJSON, listJSON, String(max(0, meta.customMinutes))]
        )
    }

    func readHistory(taskID: Int, limit: Int = 20) throws -> [HistoryEntry] {
        let rows = try run(
            "SELECT id, at, note FROM history WHERE task=? ORDER BY id DESC LIMIT ?",
            [String(taskID), String(limit)]
        )
        return rows.compactMap { r in
            guard let id = Int(r[0]) else { return nil }
            return HistoryEntry(id: id, at: Double(r[1]) ?? 0, note: r[2])
        }
    }

    func readDelegations() throws -> [Int: DelegationInfo] {
        let rows = try run("""
        SELECT id, coalesce(phase,''), coalesce(peer,''), coalesce(mode,''),
               coalesce(ticket,''), coalesce(body,''), coalesce(until_ts,0), coalesce(rounds,0)
        FROM tasks WHERE coalesce(phase,'') != ''
        """)
        var out = [Int: DelegationInfo]()
        for r in rows {
            guard let id = Int(r[0]) else { continue }
            out[id] = DelegationInfo(
                phase: r[1], peer: r[2], mode: r[3], ticket: r[4],
                body: r[5], untilTS: Double(r[6]) ?? 0, rounds: Int(r[7]) ?? 0
            )
        }
        return out
    }

    func readTodayCompletedCount(now: Date = Date()) throws -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .autoupdatingCurrent
        let startOfDay = cal.startOfDay(for: now).timeIntervalSince1970
        let rows = try run(
            "SELECT count(DISTINCT task) FROM history WHERE at >= ? AND note NOT LIKE '飞书跟进 · %' AND (note LIKE '%已完成%' OR note LIKE '%本人完成%')",
            [String(startOfDay)]
        )
        return Int(rows.first?.first ?? "0") ?? 0
    }

    func readInboxRules() throws -> [InboxRule] {
        let rows = try run("SELECT kind, value, label, updated FROM inbox_rules ORDER BY updated DESC")
        return rows.map { InboxRule(kind: $0[0], value: $0[1], label: $0[2], updated: Double($0[3]) ?? 0) }
    }

    func readManuallyIgnoredTaskIDs() throws -> Set<Int> {
        let rows = try run("SELECT DISTINCT task FROM history WHERE note LIKE '桌面更新%已忽略%' OR note LIKE '本人忽略%'")
        return Set(rows.compactMap { Int($0[0]) })
    }

    func addInboxRule(kind: String, value: String, label: String = "") throws {
        try run(
            "INSERT OR REPLACE INTO inbox_rules(kind, value, label, updated) VALUES(?,?,?,?)",
            [kind, value, label, String(Date().timeIntervalSince1970)]
        )
    }

    func removeInboxRule(kind: String, value: String) throws {
        try run("DELETE FROM inbox_rules WHERE kind=? AND value=?", [kind, value])
    }

    func readOriginContexts() throws -> [Int: TaskOriginContext] {
        let rows = try run("SELECT task, chat_id, chat_name, chat_type, sender_id, sender_name FROM task_origin_context")
        var out = [Int: TaskOriginContext]()
        for r in rows {
            guard let id = Int(r[0]) else { continue }
            out[id] = TaskOriginContext(taskID: id, chatID: r[1], chatName: r[2], chatType: r[3], senderID: r[4], senderName: r[5])
        }
        return out
    }

    func readKnownTargets() throws -> [KnownTarget] {
        let rows = try run("SELECT target_id, target_type, name, updated FROM known_targets ORDER BY updated DESC")
        return rows.map { KnownTarget(id: $0[0], type: $0[1], name: $0[2], updated: Double($0[3]) ?? 0) }
    }

    func readLastActivityTimestamps() throws -> [Int: Double] {
        let rows = try run("SELECT task, max(at) FROM history GROUP BY task")
        var out = [Int: Double]()
        for r in rows {
            if let id = Int(r[0]), let ts = Double(r[1]) { out[id] = ts }
        }
        return out
    }

    func readReplyAlerts() throws -> [Int: ReplyAlert] {
        let rows = try run("SELECT task, at, sender, preview, seen FROM task_reply_alerts")
        var out = [Int: ReplyAlert]()
        for r in rows {
            guard let id = Int(r[0]) else { continue }
            out[id] = ReplyAlert(taskID: id, at: Double(r[1]) ?? 0, sender: r[2], preview: r[3], seen: (Int(r[4]) ?? 0) != 0)
        }
        return out
    }

    func markReplyAlertSeen(taskID: Int) throws {
        try run("UPDATE task_reply_alerts SET seen=1 WHERE task=?", [String(taskID)])
    }

    func readHistorySearchIndex() throws -> [Int: String] {
        let rows = try run("SELECT task, group_concat(note, ' · ') FROM (SELECT task, note FROM history ORDER BY id DESC LIMIT 400) GROUP BY task")
        var out = [Int: String]()
        for r in rows {
            if let id = Int(r[0]) { out[id] = r[1] }
        }
        return out
    }

    func readCompletedSince(_ sinceTS: Double) throws -> [Int: Double] {
        let rows = try run(
            "SELECT task, max(at) FROM history WHERE at >= ? AND note NOT LIKE '飞书跟进 · %' AND (note LIKE '%已完成%' OR note LIKE '%本人完成%') GROUP BY task",
            [String(sinceTS)]
        )
        var out = [Int: Double]()
        for r in rows {
            if let id = Int(r[0]), let ts = Double(r[1]) { out[id] = ts }
        }
        return out
    }

    func readPinnedSlots() throws -> [PinnedSlot] {
        let rows = try run("SELECT task, day_key, start_min, end_min FROM pinned_slots ORDER BY day_key, start_min")
        return rows.compactMap { r in
            guard let id = Int(r[0]), let s = Int(r[2]), let e = Int(r[3]), e > s else { return nil }
            return PinnedSlot(taskID: id, dayKey: r[1], startMin: s, endMin: e)
        }
    }

    func savePinnedSlot(_ slot: PinnedSlot) throws {
        try run(
            "INSERT OR REPLACE INTO pinned_slots(task, day_key, start_min, end_min) VALUES(?,?,?,?)",
            [String(slot.taskID), slot.dayKey, String(slot.startMin), String(slot.endMin)]
        )
    }

    func removePinnedSlot(taskID: Int) throws {
        try run("DELETE FROM pinned_slots WHERE task=?", [String(taskID)])
    }

    // Called in the transaction that wrote the task and its history entry.
    private func enqueueFeishu(id: Int, revision: Int64, fields: Int) throws {
        guard fields != 0,
              try !run("SELECT 1 FROM meta WHERE k='feishu_sync_enabled' AND v='1'").isEmpty else { return }
        try run("""
            INSERT INTO feishu_outbox(task,rev,fields) VALUES(?,?,?)
            ON CONFLICT(task) DO UPDATE SET rev=excluded.rev,
                fields=feishu_outbox.fields | excluded.fields, error='',retry_at=0,resolution=''
            """, [String(id), String(revision), String(fields)])
    }

    func resolveFeishu(_ item: Item, decision: FeishuOutbox.Decision) throws {
        guard let pending = item.pendingFeishu, !pending.error.isEmpty,
              pending.isConflict == (decision != .retry) else {
            throw Failure("当前同步状态不适用此操作")
        }
        let id = String(item.id)
        try run("BEGIN IMMEDIATE")
        do {
            try run("INSERT INTO history(task,at,note) VALUES(?,?,?)",
                    [id, String(Date().timeIntervalSince1970), "飞书任务同步 · " + decision.label])
            let rev = sqlite3_last_insert_rowid(db)
            try run("""
                UPDATE feishu_outbox SET rev=?, resolution=?, retry_at=0, error=''
                 WHERE task=? AND rev=? AND error=?
                   AND EXISTS (SELECT 1 FROM meta WHERE k='feishu_sync_enabled' AND v='1')
                """, [String(rev), decision.rawValue, id, String(pending.revision), pending.error])
            guard sqlite3_changes(db) == 1 else { throw Failure("同步状态已变更，请刷新后重试") }
            try run("COMMIT")
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    func save(_ item: Item?, title: String, state: String, due: String, priority: Int, note: String) throws {
        _ = try saveAndReturnID(item, title: title, state: state, due: due, priority: priority, note: note)
    }

    func saveAndReturnID(_ item: Item?, title: String, state: String, due: String, priority: Int, note: String) throws -> Int {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (item != nil || !trimmed.isEmpty) && trimmed.count <= 140 else {
            throw Failure("标题需为 1 至 140 字")
        }
        try run("BEGIN IMMEDIATE")
        do {
            let taskID: Int
            var fields = 0
            var entry = "桌面新增"
            if let t = item {
                taskID = t.id
                let id = String(taskID)
                let row = try run("SELECT state,phase,coalesce((SELECT max(id) FROM history WHERE task=tasks.id),0) FROM tasks WHERE id=?", [id])
                guard row.first == [t.state, t.phase, String(t.version)] else {
                    throw Failure("任务已更新，请刷新后重试")
                }
                guard state == t.state || t.phase.isEmpty else {
                    throw Failure("请先在飞书撤销当前委托")
                }
                entry = "桌面更新"
                if title != t.title && !trimmed.isEmpty && trimmed != t.title && trimmed.count <= 140 {
                    try run("UPDATE tasks SET title=? WHERE id=?", [trimmed, id])
                    fields |= 1
                }
                if due != t.due { fields |= 2 }
                if state != t.state {
                    try run("UPDATE tasks SET state=? WHERE id=?", [state, id])
                    entry += " · " + state
                    if t.state == "已完成" || state == "已完成" { fields |= 4 }
                }
                // Ignoring and merging are local. Undoing an acceptance before
                // the first upload must also cancel the unsent create.
                if state == "已忽略" || (!t.isFeishuTask && ["待确认", "待确认授权"].contains(state)) {
                    try run("DELETE FROM feishu_outbox WHERE task=?", [id])
                    fields = 0
                } else if t.state == "已忽略" {
                    fields = 0
                } else if t.plan.lane == 2 && !t.isFeishuTask {
                    fields = ["待办", "进行中", "等回执", "等待回执", "等回复", "等待回复"].contains(state) ? 7 : 0
                }
            } else {
                try run("INSERT INTO tasks(origin,title,source,state) VALUES(?,?,'桌面看板',?)",
                        ["desktop-" + UUID().uuidString, trimmed, state])
                // Subsequent plan and history inserts also change last_insert_rowid.
                taskID = Int(sqlite3_last_insert_rowid(db))
                if !["已忽略", "待确认", "待确认授权"].contains(state) { fields = 7 }
                if state != "待办" { entry += " · " + state }
            }
            let id = String(taskID)
            try run("INSERT OR REPLACE INTO desktop_plan VALUES(?,?,?)", [id, due, String(priority)])
            if !due.isEmpty { entry += " · 截止 " + due }
            if priority == 1 { entry += " · 置顶" }
            if !note.isEmpty { entry += " · " + String(note.prefix(200)) }
            try run("INSERT INTO history(task,at,note) VALUES(?,?,?)", [id, String(Date().timeIntervalSince1970), entry])
            try enqueueFeishu(id: taskID, revision: sqlite3_last_insert_rowid(db), fields: fields)
            try run("COMMIT")
            return taskID
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    func mergeTask(source: Item, into target: Item, summary: String) throws {
        guard source.id != target.id else { throw Failure("不能将任务合并到自身") }
        guard source.phase.isEmpty else { throw Failure("请先在飞书撤销 \(source.key) 的当前委托") }
        try run("BEGIN IMMEDIATE")
        do {
            let now = String(Date().timeIntervalSince1970)
            let srcID = String(source.id)
            let dstID = String(target.id)
            let row = try run("SELECT state,phase FROM tasks WHERE id=?", [srcID])
            guard row.first == [source.state, source.phase] else {
                throw Failure("任务状态已变更，请刷新后重试")
            }
            let cleaned = String(summary.prefix(150))
            let targetNote = "合并自 \(source.key)：\(cleaned)"
            try run("INSERT INTO history(task,at,note) VALUES(?,?,?)", [dstID, now, String(targetNote.prefix(200))])
            try run("UPDATE tasks SET state='已忽略' WHERE id=?", [srcID])
            try run("DELETE FROM feishu_outbox WHERE task=?", [srcID])
            try run("INSERT INTO history(task,at,note) VALUES(?,?,?)", [srcID, now, "桌面合并 · 已并入 \(target.key)"])
            try run("COMMIT")
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }
}
