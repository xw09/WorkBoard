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
