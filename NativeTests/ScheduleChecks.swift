import Foundation

enum APIPath {
    static let customers = "/customers"
    static let mobileSchedule = "/schedule"
}
enum OfflineVisitWindow {
    static func range() -> (start: Date, end: Date) { (.distantPast, .distantFuture) }
}
struct OfflineSyncManager {
    let isOnline = true
    func cacheVisits(_ visits: [VisitDTO]) {}
    func cachedVisits(from: Date, to: Date) -> [VisitDTO] { [] }
    func prefetchNearbyVisitDetails(from: [VisitDTO], api: APIClient) {}
}

@MainActor final class APIClient {
    var requests = 0
    func get<T: Decodable>(path: String, query: [URLQueryItem]) async throws -> T {
        func value(_ key: String) -> String { query.first { $0.name == key }?.value ?? "" }
        if path == APIPath.customers {
            precondition(value("pageSize") == "20")
            let start = (Int(value("page"))! - 1) * 20
            let count = value("search").isEmpty ? 43 : 1
            precondition(start < count)
            let rows = (start..<min(start + 20, count)).map { ["id": String($0), "name": "Example"] }
            let data = try JSONSerialization.data(withJSONObject: ["customers": rows, "total": count])
            return try JSONDecoder().decode(T.self, from: data)
        }
        requests += 1
        let request = requests
        let start = APIDateFormatting.parse(value("start"))!
        let end = APIDateFormatting.parse(value("end"))!
        precondition(Calendar.current.dateComponents([.day], from: start, to: end).day == 7)
        // Simulate a server that finishes obsolete requests after the latest one.
        if request < 40 { try? await Task.sleep(for: .milliseconds(60)) }
        var rows: [[String: Any]] = []
        for index in 0..<200 {
            let time = start.addingTimeInterval(24000 + Double(index) * 120)
            let person = ["color": "#123456", "id": String(index % 10), "name": "Tech \(index % 10)"]
            let row: [String: Any] = ["id": "\(request)-\(index)", "title": "Job", "division": "SERVICE",
                "status": "SCHEDULED", "assignedUser": person, "assignedUsers": [person],
                "startAt": APIDateFormatting.queryString(from: time),
                "endAt": APIDateFormatting.queryString(from: time.addingTimeInterval(3600))]
            rows.append(row)
            if request < 40 { break }
        }
        rows.append(rows[0])
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: rows))
    }
}

@main struct ScheduleChecks {
    @MainActor static func main() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 22, minute: 45))!
        let end = AppointmentTime.defaultEnd(start)
        precondition(calendar.component(.day, from: end) == 2)
        precondition(calendar.component(.hour, from: end) == 1)
        let moved = AppointmentTime.onDay(start, time: end, calendar: calendar)
        precondition(calendar.isDate(moved, inSameDayAs: start))
        precondition(calendar.component(.hour, from: moved) == 1 && calendar.component(.minute, from: moved) == 45)
        let api = APIClient()
        let list = CustomersListViewModel()
        for page in 1...3 {
            await list.load(api: api, search: "", page: page)
            precondition(list.customers.count == min(page * 20, 43))
        }
        precondition(list.nextPage == nil)
        await list.load(api: api, search: "Example")
        precondition(list.customers.count == 1 && list.nextPage == nil)
        let model = ScheduleViewModel()
        let tasks = (0..<40).map { i in
            Task { await model.load(api: api, around: Date().addingTimeInterval(Double(i) * 604800)) }
        }
        for task in tasks { await task.value }
        let jobs = model.days.values.flatMap { $0 }
        precondition(jobs.count == 200 && jobs.allSatisfy { $0.id.hasPrefix("40-") })
        let columns = ScheduleColumn.make(jobs, filter: "", split: true)
        precondition(columns.count == 10)
        for column in columns {
            precondition(column.color == "#123456")
            precondition(column.items.count == 20)
            precondition(column.items.allSatisfy { $0.count == 3 && $0.job.assignedUser?.id == column.id })
        }
        let t = Date()
        let slots = ScheduleTimelineGeometry.slots([(t,t+60),(t+30,t+100),(t+100,t+200)])
        precondition(slots.map(\.count) == [2,2,1] && slots.map(\.index) == [0,1,0])
        print("PASS: overnight timing, date changes, technician colors, pagination, search reset, 40 racing weeks, 200 appointments, 10 technicians and overlaps")
    }
}
