import Foundation

struct Plan: Equatable {
    let lane: Int
    let reason: String
    let rank: Int
    let minutes: Int

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .autoupdatingCurrent
        return c
    }()
    private static let full = try! NSRegularExpression(pattern: #"^([0-9]{4})-([0-9]{2})-([0-9]{2})$"#)
    // Do not interpret versions like V4.1 or identifiers like DOC-008 as dates.
    private static let mention = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9./-])(?:([0-9]{4})\s*[年/-]\s*)?([0-9]{1,2})\s*[月/-]\s*([0-9]{1,2})(?:日|号)?(?![0-9./-])"#)

    private static func offset(_ text: String, explicit: Bool, now: Date) -> Int? {
        let cal = calendar
        let today = cal.startOfDay(for: now)
        let year = cal.component(.year, from: today)
        let pattern = explicit ? full : mention
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            func number(_ i: Int) -> Int? {
                guard let r = Range(match.range(at: i), in: text) else { return nil }
                return Int(text[r])
            }
            guard let m = number(2), let d = number(3), (1...12).contains(m), (1...31).contains(d) else { continue }
            let years = number(1).map { [$0] } ?? [year, year + 1, year - 1]
            let distances = years.compactMap { y -> Int? in
                guard y > 0, let target = cal.date(from: DateComponents(year: y, month: m, day: d)),
                      cal.component(.day, from: target) == d else { return nil }
                return cal.dateComponents([.day], from: today, to: target).day
            }
            if let nearest = distances.min(by: { abs($0) < abs($1) }) { return nearest }
        }
        return nil
    }

    static func make(title: String, state: String, due: String, priority: Int, now: Date) -> Plan {
        let lane: Int
        switch state {
        case "已完成", "已忽略": return Plan(lane: 3, reason: state, rank: 9999, minutes: 0)
        case "等回执", "等待回执", "等回复", "等待回复", "进行中": lane = 1
        case "待确认", "待确认授权": lane = 2
        default: lane = 0
        }
        func has(_ words: [String]) -> Bool { words.contains { title.contains($0) } }
        let effort: Int
        if lane == 1 || lane == 2 { effort = 5 }
        else if has(["复盘", "撰写", "方案", "重新审查", "修复", "修改", "报告"]) { effort = 45 }
        else if has(["审查", "评测", "测评", "分析", "整理", "准备", "交付", "开会"]) { effort = 30 }
        else if has(["核对", "验收", "排查", "检查", "核实"]) { effort = 15 }
        else if has(["回复", "入群", "提醒", "确认", "跟进"]) { effort = 5 }
        else { effort = 15 }

        let field = due.trimmingCharacters(in: .whitespacesAndNewlines)
        let specified = !field.isEmpty
        let days = offset(specified ? field : title, explicit: specified, now: now)
        let reason: String
        let rank: Int
        if let n = days, specified && n <= 1 {
            rank = n < 0 ? 10 : 20 + n * 10
            reason = n < 0 ? "逾期\(-n)天" : (n == 0 ? "今天到期" : "明天到期")
        } else if state == "阻塞待处理" || state == "阻塞" {
            rank = 35; reason = "解除阻塞"
        } else if let n = days, !specified && (0...1).contains(n) {
            rank = 40 + n; reason = n == 0 ? "标题提及今天" : "标题提及明天"
        } else if let n = days, specified {
            rank = 45 + min(n, 50); reason = "\(n)天后到期"
        } else if let n = days, (2...7).contains(n) {
            rank = 65 + n; reason = "标题提及\(n)天后"
        } else {
            switch state {
            case "待验收": rank = 55; reason = "等待你验收"
            case "待核实": rank = 56; reason = "需要核实"
            case "待本人处理": rank = 57; reason = "需要你处理"
            case "进行中": rank = 85; reason = "进行中"
            default:
                rank = 90
                reason = lane == 1 ? "等待回执" : (lane == 2 ? "等待你确认" : "按计划处理")
            }
        }
        return Plan(lane: lane, reason: priority == 1 ? "优先处理" : reason,
                    rank: priority == 1 ? 0 : rank, minutes: effort)
    }
}
