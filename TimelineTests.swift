import Foundation

let parser = DateFormatter()
parser.locale = Locale(identifier: "en_US_POSIX")
parser.calendar = Calendar(identifier: .gregorian)
parser.timeZone = .autoupdatingCurrent
parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
func date(_ stamp: String) -> Date {
    parser.date(from: "2026-12-" + stamp)!
}
func item(_ id: Int, _ minutes: Int = 30, lane: Int = 0) -> Item {
    Item(id: id, title: "任务\(id)", state: "待办", source: "", phase: "", due: "",
         priority: 0, version: 0, plan: Plan(lane: lane, reason: "", rank: 0, minutes: minutes))
}
func event(_ start: String, _ end: String) -> Meeting {
    Meeting(title: "会议", start: date(start), end: date(end))
}
let now = date("14T09:41:01")
let mixed = Timeline.make(items: [item(8),item(3),item(8),item(1,lane:1),item(4,lane:2),item(9,lane:3)],
                          meetings: [], now: now)
precondition(mixed.compactMap(\.taskID) == [8,3])
precondition(mixed[0].start == date("14T09:45:00"))
precondition(mixed[1].start == date("14T10:20:00"))
let busy = [
    event("14T10:30:00","14T11:02:00"), event("14T09:00:00","14T10:00:00"),
    event("14T10:00:00","14T10:42:00"), event("14T08:15:00","14T09:12:00"),
    event("19T16:00:00","19T16:30:00"), event("21T00:00:00","21T02:00:00")
]
let filled = Timeline.make(items: [item(2,45),item(1,15)], meetings: busy, now: now)
precondition(filled.filter { $0.taskID == nil }.count == 4)
precondition(filled.first?.start == date("14T09:00:00"))
precondition(filled.filter { $0.taskID != nil }.map(\.start) == [date("14T11:10:00"),date("14T13:30:00")])
let pre = Timeline.make(items:[item(1),item(2)],meetings:[event("14T10:05:00","14T11:00:00")],now:date("14T08:00:00"))
precondition(pre[0].end == date("14T10:00:00") && pre[2].start == date("14T11:05:00"))
let after = Timeline.make(items:[item(1)],meetings:[event("14T09:00:00","14T09:40:00")],now:now)
precondition(after.count == 1 && after[0].start == date("14T09:45:00"))
let weekend = Timeline.make(items:[item(1)], meetings:[], now:date("18T18:02:01"))
precondition(weekend[0].start == date("21T09:30:00"))
let long = Timeline.make(items:(0..<400).map {item($0)},meetings:busy,now:now)
let tasks = long.filter {$0.taskID != nil}
precondition(tasks.last!.end <= date("18T18:30:00"))
precondition(Set(tasks.compactMap(\.taskID)).count == tasks.count)
precondition(zip(long,long.dropFirst()).allSatisfy { $0.start <= $1.start })
precondition(zip(tasks,tasks.dropFirst()).allSatisfy { $1.start.timeIntervalSince($0.end) >= 300 })
precondition(tasks.allSatisfy { t in busy.allSatisfy { m in t.end.addingTimeInterval(300) <= m.start || t.start >= m.end.addingTimeInterval(300) } })
print("Timeline: 14 checks passed")
let reserved = Timeline.make(items:[item(1)], meetings:[], now:now,
                             reserved:[event("14T09:30:00","14T10:30:00")])
precondition(reserved.count == 1 && reserved[0].start == date("14T10:35:00"))
print("Fixed appointments: no overlap or duplicated meeting")
