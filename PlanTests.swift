import Foundation

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = .autoupdatingCurrent
let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 21, minute: 15))!
func plan(_ title: String = "", _ state: String = "待办", _ due: String = "", _ priority: Int = 0, at t: Date = now) -> Plan {
    Plan.make(title: title, state: state, due: due, priority: priority, now: t)
}
let meeting = plan("12月15日 项目复盘")
precondition(meeting.reason == "标题提及明天" && meeting.minutes == 45)
precondition(plan("任务","待办","2026-12-15").reason == "明天到期")
precondition(plan("","待办","2026-12-13").rank < plan("","待办","2026-12-14").rank)
precondition(plan("", "待核实", "", 1).rank < plan("", "待办", "2026-12-01").rank)
precondition(plan("12月14日", "待办", "2026-12-21").reason == "7天后到期")
precondition(plan("2026-02-30").reason == "按计划处理")
precondition(plan("DOC-008 Release-V4.1-Flash-1214").reason == "按计划处理")
precondition(plan("12月14日", "待办", "2026-02-30").reason == "按计划处理")
precondition(plan("任务", "等回执").lane == 1 && plan("", "进行中").lane == 1)
precondition(plan("", "待确认").lane == 2 && plan("", "待验收").lane == 0)
precondition(plan("", "已忽略", "", 1).lane == 3 && plan("", "已完成").minutes == 0)
let end = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59))!
precondition(plan("1月1日发版", at: end).reason == "标题提及明天")
precondition(plan("12月31日发版", at: end.addingTimeInterval(120)).reason == "按计划处理")
precondition(plan("1/1", at: end.addingTimeInterval(120)).reason == "标题提及今天")
print("Plan: 14 checks passed")
