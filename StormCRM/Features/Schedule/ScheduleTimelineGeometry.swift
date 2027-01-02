import Foundation

/// Keep each card inside its actual interval, with a small gap before the next one.
enum ScheduleTimelineGeometry {
    static func block(start: Double, end: Double, visibleMinutes: Double, hourHeight: Double, padding: Double) -> (y: Double, height: Double) {
        let first = min(max(start, 0), visibleMinutes)
        let last = min(max(end, first), visibleMinutes)
        let available = max(0, (last - first) / 60 * hourHeight)
        return (padding + first / 60 * hourHeight, max(0, available - min(3, available)))
    }
}

extension ScheduleTimelineGeometry {
    /// Intervals are sorted by start. Reuse a lane when a job ends, and restore
    /// full width once the entire overlapping group has ended.
    static func slots(_ intervals: [(Date, Date)]) -> [(index: Int, count: Int)] {
        var result: [(index: Int, count: Int)] = []
        var ends: [Date] = []
        var group = 0
        for (start, end) in intervals {
            if ends.allSatisfy({ $0 <= start }) {
                for i in group..<result.count { result[i].count = ends.count }
                group = result.count
                ends.removeAll(keepingCapacity: true)
            }
            let index = ends.firstIndex { $0 <= start } ?? ends.count
            if index == ends.count { ends.append(end) } else { ends[index] = end }
            result.append((index, 1))
        }
        for i in group..<result.count { result[i].count = ends.count }
        return result
    }
}

enum AppointmentTime {
    static func defaultEnd(_ start: Date) -> Date {
        start.addingTimeInterval(3 * 3600)
    }

    static func onDay(_ day: Date, time: Date, calendar: Calendar = .current) -> Date {
        let components = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(bySettingHour: components.hour ?? 0, minute: components.minute ?? 0,
                             second: 0, of: day) ?? day
    }
}
