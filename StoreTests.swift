import Foundation

// Refuse to run on the user's board, even if this executable is launched by hand.
guard let tempHome = ProcessInfo.processInfo.environment["WORKBOARD_HOME"],
      tempHome.hasPrefix("/private/tmp/workboard-check."),
      DB.directory.path == tempHome,
      !FileManager.default.fileExists(atPath: tempHome) else {
    fatalError("Run Check.sh to use an isolated, empty test directory.")
}

func check(_ test: @autoclosure () throws -> Bool, line: UInt = #line) throws {
    let success = try test()
    precondition(success, "Check failed at line \(line)")
}

func expectFailure(_ action: () throws -> Void, line: UInt = #line) {
    do {
        try action()
        fatalError("Expected rejection at line \(line)")
    } catch is Failure {
        // Expected validation or concurrency error.
    } catch {
        fatalError("Unexpected error at line \(line)")
    }
}

let db = try DB()
let second = try DB()
let now = Date()
try check(db.read(now).isEmpty)
try check(db.readCodexActivity(now).isEmpty)
try check(db.run("SELECT k, v FROM meta").isEmpty)
try check(db.readAllMeta().isEmpty)
try check(db.readDelegations().isEmpty)
try check(db.readOriginContexts().isEmpty)
try check(db.readKnownTargets().isEmpty)
try check(db.readInboxRules().isEmpty)
try check(db.readManuallyIgnoredTaskIDs().isEmpty)
try check(db.readLastActivityTimestamps().isEmpty)
try check(db.readReplyAlerts().isEmpty)
try check(db.readHistorySearchIndex().isEmpty)
try check(db.readPinnedSlots().isEmpty)
try check(db.readCompletedSince(0).isEmpty)
try check(db.readTodayCompletedCount() == 0)
try check(db.run("PRAGMA user_version") == [["1"]])
let file = try FileManager.default.attributesOfItem(atPath: DB.path)
let folder = try FileManager.default.attributesOfItem(atPath: tempHome)
precondition(file[.posixPermissions] as? Int == 0o600 && folder[.posixPermissions] as? Int == 0o700)

expectFailure {
    try db.save(nil, title: "  ", state: "待办", due: "", priority: 0, note: "")
}
let id = try db.saveAndReturnID(nil, title: "  写周报  ", state: "待办", due: "2026-12-15", priority: 1, note: "初稿")
let first = try second.read(now).first!
precondition(first.id == id && first.title == "写周报" && first.priority == 1 && first.due == "2026-12-15")
try db.save(first, title: "整理周报", state: "等回执", due: "", priority: 0, note: "请同事确认")
expectFailure {
    try second.save(first, title: "", state: "已完成", due: "", priority: 0, note: "")
}
let updated = try db.read(now).first!
precondition(updated.plan.lane == 1 && updated.title == "整理周报")
try db.save(updated, title: "", state: "已完成", due: "", priority: 0, note: "已提交")
let done = try second.read(now).first!
precondition(done.plan.lane == 3)
try check(db.readTodayCompletedCount() == 1)
try check(db.readHistory(taskID: id).count == 3)

// IDs diverge after one task has multiple history entries.
let nextID = try db.saveAndReturnID(nil, title: "整理需求", state: "待确认", due: "", priority: 0, note: "")
let newTask = try second.read(now).first { $0.id == nextID }!
precondition(newTask.plan.lane == 2 && newTask.id != newTask.version)
let meta = TaskMeta(tags: ["文稿", "设计"])
try db.saveMeta(taskID: nextID, meta: meta)
try check(second.readAllMeta() == [nextID: meta])
try db.savePinnedSlot(PinnedSlot(taskID: nextID, dayKey: "2026-12-14", startMin: 600, endMin: 645))
try check(second.readPinnedSlots().first?.taskID == nextID)
try second.removePinnedSlot(taskID: nextID)
try check(db.readPinnedSlots().isEmpty)
try db.addInboxRule(kind: "mute_keyword", value: "测试")
try check(second.readInboxRules().count == 1)
try db.removeInboxRule(kind: "mute_keyword", value: "测试")
try check(second.readInboxRules().isEmpty)

try second.run("UPDATE tasks SET phase='跟进中' WHERE id=?", [String(nextID)])
let locked = try db.read(now).first { $0.id == nextID }!
expectFailure {
    try db.save(locked, title: "", state: "待办", due: "", priority: 0, note: "")
}
try second.run("UPDATE tasks SET phase='' WHERE id=?", [String(nextID)])
print("Fresh database, edits, stale saves, tags, pins and rules passed")

// A running conversation becomes a task only when explicitly retained.
let before = try db.read(now).count
let turn = UUID().uuidString.lowercased()
let thread = UUID().uuidString.lowercased()
let live = CodexActivity(id: turn, thread: thread, title: "研究设计规范", taskID: nil)
let timestamp = String(Date().timeIntervalSince1970)
try db.run("INSERT INTO codex_activity VALUES(?,?,?,?,NULL)", [thread, turn, live.title, timestamp])
try check(db.readCodexActivity(Date()) == [live])
try check(db.readCodexActivity(Date().addingTimeInterval(1900)).isEmpty)
try check(db.read(now).count == before)
let savedID = try db.keepCodexActivity(live)
try check(second.keepCodexActivity(live) == savedID)
try check(second.readCodexActivity(Date()).first?.taskID == savedID)
try check(db.read(now).count == before + 1)
let row = try db.read(now).first { $0.id == savedID }!
precondition(row.state == "待办" && row.source == "codex://threads/" + thread)
let newTurn = UUID().uuidString.lowercased()
try db.run("UPDATE codex_activity SET turn=?,task=NULL WHERE thread=?", [newTurn, thread])
expectFailure {
    _ = try db.keepCodexActivity(live)
}
let replacement = try db.readCodexActivity(Date()).first!
try check(db.keepCodexActivity(replacement) == savedID)
try db.run("DELETE FROM codex_activity")
let readOnly = try DB(DB.path, readOnly: true)
try check(readOnly.read(now).contains { $0.id == savedID })
expectFailure {
    try readOnly.run("DELETE FROM tasks")
}
try check(second.run("PRAGMA quick_check") == [["ok"]])
print("Optional activity isolation and read-only database checks passed")

// No outbound writes are queued until the user has explicitly enabled sync.
try check(db.run("SELECT * FROM feishu_outbox").isEmpty)
try check(db.run("SELECT * FROM feishu_links").isEmpty)

let legacyPath = DB.directory.appendingPathComponent("legacy.sqlite").path
do {
    let legacy = try DB(legacyPath)
    try legacy.save(nil, title: "旧任务", state: "待办", due: "", priority: 0, note: "")
    try legacy.run("DROP TABLE feishu_links")
    try legacy.run("DROP TABLE feishu_outbox")
}
let beforeRead = try Data(contentsOf: URL(fileURLWithPath: legacyPath))
do {
    let legacyReader = try DB(legacyPath, readOnly: true)
    try check(legacyReader.read(now).first?.title == "旧任务")
}
try check(Data(contentsOf: URL(fileURLWithPath: legacyPath)) == beforeRead)
let upgraded = try DB(legacyPath)
try check(upgraded.run("PRAGMA user_version") == [["1"]])
try check(upgraded.run("SELECT * FROM feishu_links").isEmpty)
try check(upgraded.run("SELECT * FROM feishu_outbox").isEmpty)
try check(upgraded.read(now).first?.title == "旧任务")
print("Legacy v1 read-only access and opt-in migration passed")

func verifyOutbox() throws {
    let store = try DB(":memory:")
    func read(_ id: Int) throws -> Item { try store.read(now).first { $0.id == id }! }
    func edit(_ item: Item, title: String? = nil, state: String? = nil, due: String? = nil,
              priority: Int? = nil, note: String = "") throws -> Item {
        let result = try store.saveAndReturnID(item, title: title ?? item.title, state: state ?? item.state,
                                              due: due ?? item.due, priority: priority ?? item.priority, note: note)
        try check(result == item.id)
        return try read(result)
    }
    func setError(_ id: Int, _ message: String) throws -> Item {
        try store.run("UPDATE feishu_outbox SET error=?,retry_at=9000 WHERE task=?", [message, String(id)])
        return try read(id)
    }
    func queued(_ item: Item, _ fields: Int) throws {
        try check(item.pendingFeishu?.fields == fields)
        try check(item.pendingFeishu?.revision == item.version)
        try check(item.pendingFeishu?.error == "")
        try check(item.pendingFeishu?.retryAt == 0)
    }
    let old = try store.saveAndReturnID(nil, title: "本机任务", state: "待办", due: "", priority: 0, note: "")
    try store.run("INSERT INTO meta VALUES('feishu_sync_enabled','0')")
    let offline = try edit(read(old), title: "离线修改")
    try check(offline.pendingFeishu == nil)
    try store.run("UPDATE meta SET v='1' WHERE k='feishu_sync_enabled'")
    let pinned = try edit(offline, priority: 1, note: "本机备注")
    try check(pinned.pendingFeishu == nil)
    let renamed = try edit(pinned, title: "改标题")
    try queued(renamed, 1)
    let stale = try setError(old, "冲突 · 标题")
    let rescheduled = try edit(stale, due: "2030-05-19")
    try queued(rescheduled, 3)
    let conflict = try setError(old, "冲突 · 标题")
    expectFailure { try store.resolveFeishu(stale, decision: .remote) }
    try check(read(old).version == conflict.version)
    expectFailure { try store.resolveFeishu(conflict, decision: .retry) }
    try store.resolveFeishu(conflict, decision: .remote)
    let remote = try read(old)
    try queued(remote, 3)
    try check(remote.pendingFeishu?.resolution == "remote" && remote.version > conflict.version)
    try store.resolveFeishu(setError(old, "冲突 · 截止日"), decision: .local)
    try check(read(old).pendingFeishu?.resolution == "local")
    try store.resolveFeishu(setError(old, "网络异常"), decision: .retry)
    try check(read(old).pendingFeishu?.resolution == "")
    let ignored = try edit(read(old), state: "已忽略")
    try check(ignored.pendingFeishu == nil)
    try check(edit(ignored, state: "待办").pendingFeishu == nil)

    let direct = try store.saveAndReturnID(nil, title: "手动创建", state: "待办", due: "", priority: 0, note: "")
    let created = try read(direct)
    try queued(created, 7)
    try check(created.inFeishuFilter && created.version != created.id)
    let candidate = try store.saveAndReturnID(nil, title: "待确认", state: "待确认", due: "", priority: 0, note: "")
    let pending = try edit(read(candidate), title: "编辑候选")
    try check(pending.pendingFeishu == nil)
    let accepted = try edit(pending, state: "待办")
    try queued(accepted, 7)
    try check(edit(accepted, state: "待确认").pendingFeishu == nil)
    let waiting = try edit(read(candidate), state: "等回执")
    try queued(waiting, 7)
    try store.mergeTask(source: waiting, into: created, summary: "")
    try check(read(candidate).pendingFeishu == nil)
    try check(read(direct).pendingFeishu == created.pendingFeishu)

    let guid = UUID().uuidString.lowercased()
    let base = "https://applink.feishu.cn/client/"
    let chat = base + "chat/open?openChatId=example"
    try store.run("UPDATE tasks SET source=? WHERE id=?", [chat, String(direct)])
    try store.run("INSERT INTO feishu_links VALUES(?,?)", [String(direct), guid])
    try store.run("DELETE FROM feishu_outbox")
    let linked = try read(direct)
    try check(linked.source == chat && !linked.sourceIsFeishuTask && linked.isFeishuTask)
    try check(linked.feishuTaskURL?.absoluteString == base + "todo/detail?guid=" + guid)
    let closed = try edit(linked, state: "已完成")
    try queued(closed, 4)
    try check(!closed.inFeishuFilter)
    try store.run("DELETE FROM feishu_outbox")
    let reopened = try edit(read(direct), state: "待办")
    try queued(reopened, 4)
    try check(reopened.inFeishuFilter && reopened.source == chat)

    let activity = CodexActivity(id: UUID().uuidString, thread: UUID().uuidString, title: "保留对话", taskID: nil)
    try store.run("INSERT INTO codex_activity VALUES(?,?,?,?,NULL)",
                  [activity.thread, activity.id, activity.title, String(Date().timeIntervalSince1970)])
    let retained = try store.keepCodexActivity(activity)
    let kept = try read(retained)
    try queued(kept, 7)
    try check(store.keepCodexActivity(activity) == retained)
    try check(read(retained).version == kept.version)
    try store.run("INSERT INTO feishu_links VALUES(?,?)", [String(retained), UUID().uuidString])
    let attached = try read(retained)
    try check(attached.source == "codex://threads/" + activity.thread && attached.isFeishuTask)
    try store.run("CREATE TRIGGER forced_abort BEFORE INSERT ON feishu_outbox BEGIN SELECT RAISE(ABORT,'test'); END")
    expectFailure { _ = try edit(attached, title: "回滚") }
    try check(read(retained).version == attached.version)
    try check(read(retained).title == attached.title)
}
try verifyOutbox()
print("Opt-in queue, concurrent conflicts, linked sources, rollback and stale decisions passed")

func verifyPolling() throws {
    var timer = FeishuSyncSchedule()
    let edits = (1...21).map { FeishuOutbox(revision: $0, fields: 7, error: "", resolution: "", retryAt: 0) }
    try check(timer.shouldSync(now: 100, pending: []))
    timer.started(now: 100, pending: edits)
    timer.finished(now: 101, success: true)
    try check(!timer.shouldSync(now: 104, pending: [edits[0]]))
    try check(timer.shouldSync(now: 104, pending: [edits[20]]))
    timer.finished(now: 106, success: false)
    try check(!timer.shouldSync(now: 109, pending: edits))
    try check(timer.shouldSync(now: 166, pending: []))
    timer.started(now: 166, pending: [])
    timer.finished(now: 167, success: true)
    let retry = FeishuOutbox(revision: 22, fields: 1, error: "稍后重试", resolution: "", retryAt: 180)
    try check(!timer.shouldSync(now: 179, pending: [retry]))
    try check(timer.shouldSync(now: 180, pending: [retry]))
}
try verifyPolling()
let syncStatus = FeishuTaskSync(meta: [
    "feishu_tasks_until": "2030-05-19T06:30:10-07:00",
    "feishu_tasks_stats": #"{"total":8,"added":4,"updated":2,"completed":1,"reopened":0,"unresolved":0,"pushed":2}"#
])
try check(syncStatus.lastSuccess == ISO8601DateFormatter().date(from: "2030-05-19T13:30:10Z"))
try check(syncStatus.stats?.pushed == 2 && !syncStatus.needsAttention)
print("Sync polling, batched outbox and failure backoff passed")

func verifyLaneReordering() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    func load(_ db: DB) throws -> [Int: LaneOrder] {
        LaneOrder.read(Dictionary(uniqueKeysWithValues: try db.run("SELECT k,v FROM meta").map { ($0[0],$0[1]) }))
    }
    let initial: [Item]
    do {
        let db = try DB(url.path)
        try db.run("INSERT INTO meta VALUES('other','preserve')")
        for i in 1...6 {
            try db.run("INSERT INTO tasks(id,origin,title,state) VALUES(?,?,?,?)",
                       [String(i), "test-\(i)", "卡片 \(i)", i > 4 ? "等回执" : "待办"])
        }
        initial = try db.read(Date())
        let first = initial.filter { $0.plan.lane == 0 }
        let ids = first.map(\.id)
        precondition(ids == [1,2,3,4])
        let up = LaneOrder.moving(4, to: 0, visible: ids, full: first)!
        precondition(up.applying(to: first).map(\.id) == [4,1,2,3])
        let down = LaneOrder.moving(1, to: 4, visible: ids, full: first)!
        precondition(down.applying(to: first).map(\.id) == [2,3,4,1])
        let filtered = LaneOrder.moving(1, to: 3, visible: [1,3,4], full: first)!
        precondition(filtered.applying(to: first).map(\.id) == [3,2,4,1])
        for gap in [-1,0,1,5] { precondition(LaneOrder.moving(1, to: gap, visible: ids, full: first) == nil) }
        precondition(LaneOrder.moving(4, to: 0, visible: [1,4,3], full: first) == nil)
        precondition(LaneOrder.moving(6, to: 0, visible: ids, full: first) == nil)
        let other = initial.filter { $0.plan.lane == 1 }
        try db.saveLaneOrder(filtered, lane: 0)
        try db.saveLaneOrder(LaneOrder.moving(6, to: 0, visible: [5,6], full: other), lane: 1)
        precondition(up.applying(to: Array(first.dropFirst())).map(\.id) == [4,2,3])
        precondition(up.applying(to: [other[0]] + first).map(\.id) == [5,4,1,2,3])
    }
    let reopened = try DB(url.path)
    let stored = try load(reopened)
    let fresh = try reopened.read(Date())
    precondition(stored[0]?.applying(to: fresh.filter { $0.plan.lane == 0 }).map(\.id) == [3,2,4,1])
    precondition(stored[1]?.applying(to: fresh.filter { $0.plan.lane == 1 }).map(\.id) == [6,5])
    precondition(fresh.map(\.state) == initial.map(\.state))
    for table in ["history","feishu_outbox","desktop_plan","pinned_slots"] {
        let rows = try reopened.run("SELECT * FROM \(table)")
        precondition(rows.isEmpty)
    }
    try reopened.saveLaneOrder(nil, lane: 0)
    let reset = try load(reopened)
    precondition(reset[0] == nil && reset[1] == stored[1])
    let unrelated = try reopened.run("SELECT v FROM meta WHERE k='other'")
    precondition(unrelated == [["preserve"]])
    precondition(LaneOrder.read([LaneOrder.key(1): "broken"]).isEmpty)
}
try verifyLaneReordering()
print("Card order: up/down, filters, stale targets, new cards, independent lanes, reopen, reset, no sync OK")

// A follow-up is evidence for the user, not an automatic completion.
func verifyChatFollowUp() throws {
    let db = try DB(DB.directory.appendingPathComponent("conversation.sqlite").path)
    try db.run("INSERT INTO meta VALUES('feishu_sync_enabled','1')")
    try db.run("INSERT INTO tasks(id,origin,title,state) VALUES(1,'chat/mock','需要处理 · 核对清单','待确认')")
    let stamp = Date().timeIntervalSince1970
    try db.run("INSERT INTO history(task,at,note) VALUES(1,?,'飞书跟进 · 完成待核实 · 材料已完成')", [String(stamp)])
    try db.run("INSERT INTO task_reply_alerts(task,at,sender,preview) VALUES(1,?,'对方','请核对交付')", [String(stamp)])
    try check(db.readTodayCompletedCount() == 0)
    try check(db.readCompletedSince(stamp-10).isEmpty)
    try check(db.readReplyAlerts()[1]?.seen == false)
    try check(db.run("SELECT task FROM feishu_outbox").isEmpty)
    guard let card = try db.read(Date()).first else { fatalError("missing chat task") }
    try db.save(card, title: card.title, state: "待办", due: "", priority: 0, note: "")
    try check(db.run("SELECT task FROM feishu_outbox") == [["1"]])
}
try verifyChatFollowUp()
print("Chat follow-ups and explicit task acceptance OK")
