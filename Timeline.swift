import Foundation

struct Meeting {
    let title: String
    let start: Date
    let end: Date
}

struct Slot {
    let title: String
    let start: Date
    let end: Date
    let taskID: Int?
}

struct Timeline {
    private static func roundUp(_ date: Date) -> Date {
        Date(timeIntervalSince1970: ceil(date.timeIntervalSince1970 / 300) * 300)
    }

    static func make(items: [Item], meetings: [Meeting], now: Date, reserved: [Meeting] = []) -> [Slot] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let today = calendar.startOfDay(for: now)
        let horizon = calendar.date(byAdding: .day, value: 7, to: today)!
        let gap: TimeInterval = 300
        // Keep meetings intact, including simultaneous events and meetings spanning midnight.
        let visible = meetings.filter {
            $0.end > $0.start && $0.end > now && $0.start < horizon
        }.sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }
        let busy = (visible + reserved).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var slots = visible.map { Slot(title: $0.title, start: $0.start, end: $0.end, taskID: nil) }
        var seen = Set<Int>()
        let queue = items.filter {
            $0.plan.lane == 0 && (1...300).contains($0.plan.minutes) && seen.insert($0.id).inserted
        }
        var index = 0
        // A meeting that just finished is hidden but its five-minute buffer still applies.
        let lastEnd = meetings.filter { $0.end > $0.start && $0.end <= now }.map(\.end).max()
        let earliest = max(now, lastEnd?.addingTimeInterval(gap) ?? now)
        for offset in 0..<7 {
            guard index < queue.count else { break }
            let day = calendar.date(byAdding: .day, value: offset, to: today)!
            guard (2...6).contains(calendar.component(.weekday, from: day)) else { continue }
            for (open, close) in [(570, 720), (810, 1110)] {
                guard let start = calendar.date(bySettingHour: open / 60, minute: open % 60, second: 0, of: day),
                      let limit = calendar.date(bySettingHour: close / 60, minute: close % 60, second: 0, of: day) else { continue }
                var cursor = roundUp(max(earliest, start))
                // Consume only the head of the ranked queue, even if another task would fit.
                func fill(until stop: Date) {
                    while index < queue.count && cursor < stop {
                        let item = queue[index]
                        let end = cursor.addingTimeInterval(TimeInterval(item.plan.minutes * 60))
                        guard end <= stop else { return }
                        slots.append(Slot(title: item.title, start: cursor, end: end, taskID: item.id))
                        cursor = roundUp(end.addingTimeInterval(gap))
                        index += 1
                    }
                }
                for event in busy {
                    if cursor >= limit || event.start.addingTimeInterval(-gap) >= limit { break }
                    if event.end.addingTimeInterval(gap) <= cursor { continue }
                    fill(until: event.start.addingTimeInterval(-gap))
                    cursor = max(cursor, roundUp(event.end.addingTimeInterval(gap)))
                }
                fill(until: limit)
            }
        }
        return slots.sorted { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }
    }
}
