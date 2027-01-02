import CryptoKit
import Foundation

/// One protected, non-backed-up directory per account and role. Only explicitly
/// selected GET responses enter this store. A failed page never replaces a snapshot.
actor OfflineLibrary {
    typealias Row = [String: Any]
    private let directory: URL
    private let field: Bool
    private var retired = false
    private var catalog: [Row]?
    private var threads: [String: [Row]]?
    private var refreshing = Set<String>()

    init(owner: String, field: Bool, root: URL = URL.applicationSupportDirectory) {
        directory = root.appendingPathComponent("OfflineReference", isDirectory: true)
            .appendingPathComponent(Self.hash(owner), isDirectory: true)
        self.field = field
    }

    private static func hash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func retire() {
        retired = true
        catalog = nil
        threads = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func dates() -> (catalog: Date?, inbox: Date?, plans: Date?) {
        func date(_ key: String) -> Date? {
            guard let date = try? file(key).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date.timeIntervalSinceNow > -7 * 86400 else { return nil }
            return date
        }
        return (date("catalog"), date("messages"), date(key(APIPath.maintenancePlanTemplates, [])))
    }

    private var inboxVersion = 0

    func discardInbox() {
        inboxVersion += 1
        threads = nil
        try? FileManager.default.removeItem(at: file("messages"))
    }

    private func file(_ key: String) -> URL { directory.appendingPathComponent(Self.hash(key)) }

    private func write(_ data: Data, key: String) throws {
        try Task.checkCancellation()
        guard !retired else { throw CancellationError() }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try data.write(to: file(key), options: [.atomic, .completeFileProtection])
    }

    private func read(_ key: String) throws -> Data {
        guard !retired else { throw CancellationError() }
        let url = file(key)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              date.timeIntervalSinceNow > -7 * 86400 else {
            try? FileManager.default.removeItem(at: url)
            throw APIError.server("No saved data")
        }
        return try Data(contentsOf: url)
    }

    private func key(_ path: String, _ query: [URLQueryItem]) -> String {
        var parts = URLComponents()
        parts.path = path
        parts.queryItems = query.sorted { $0.name < $1.name }
        return parts.string ?? path
    }

    func fetch(_ api: APIClient, path: String, query: [URLQueryItem] = []) async throws -> Data {
        guard !retired else { throw CancellationError() }
        let name = key(path, query)
        do {
            let data = try await api.getData(path: path, query: query)
            guard !retired else { throw CancellationError() }
            try Task.checkCancellation()
            // The template endpoint also returns staff commission reports. Keep only plan fields.
            if path == APIPath.maintenancePlanTemplates,
               let payload = try? JSONSerialization.jsonObject(with: data) as? Row,
               let templates = payload["templates"] as? [Row] {
                let allowed: Set<String> = ["id", "name", "description", "basePrice", "includedZones", "extraZonePrice", "durationYears"]
                let plans = templates.map { $0.filter { allowed.contains($0.key) } }
                try? write(JSONSerialization.data(withJSONObject: ["templates": plans]), key: name)
            } else if path != APIPath.maintenancePlanTemplates {
                try? write(data, key: name)
            }
            return data
        } catch let error as APIError {
            switch error {
            case .unauthorized, .forbidden, .badRequest:
                try? FileManager.default.removeItem(at: file(name))
            default: break
            }
            throw error
        }
    }

    func sync(_ api: APIClient, messages: Bool) async throws {
        let name = messages ? "messages" : "catalog"
        guard !retired, refreshing.insert(name).inserted else { throw CancellationError() }
        defer { refreshing.remove(name) }
        let version = inboxVersion
        var rows = [Row]()
        var after: String?
        repeat {
            try Task.checkCancellation()
            guard !retired else { throw CancellationError() }
            let data = try await api.getData(path: messages ? APIPath.offlineMessages : APIPath.offlinePriceBook,
                query: after.map { [URLQueryItem(name: "after", value: $0)] } ?? [])
            guard let page = try JSONSerialization.jsonObject(with: data) as? Row,
                  let batch = page[messages ? "messages" : "items"] as? [Row],
                  page["next"] != nil else { throw APIError.server("Incomplete download") }
            rows += batch
            let next = page["next"] as? String
            guard next == nil || (next != after && !batch.isEmpty) else { throw APIError.server("Invalid page") }
            after = next
        } while after != nil
        guard !messages || version == inboxVersion else { throw CancellationError() }
        if !messages {
            rows.sort {
                let a = $0["sortOrder"] as? Int ?? 0, b = $1["sortOrder"] as? Int ?? 0
                return a == b ? ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") : a < b
            }
        }
        try write(JSONSerialization.data(withJSONObject: rows), key: name)
        if messages { threads = nil } else { catalog = rows }
    }

    private func rows(_ key: String) throws -> [Row] {
        guard let rows = try JSONSerialization.jsonObject(with: read(key)) as? [Row] else {
            throw APIError.server("Invalid saved data")
        }
        return rows
    }

    private func inbox(_ path: String, _ query: [String: String]) throws -> Any {
        if threads == nil {
            threads = Dictionary(grouping: try rows("messages")) { ($0["conversation"] as? Row)?["id"] as? String ?? "" }
        }
        let list = path == APIPath.smsConversations || path == APIPath.mobileInboxSms
        let folder = field ? "field" : (query["scope"] == "internal" ? "team" : query["folder"] ?? "open")
        let id = path.split(separator: "/").dropLast().last.map(String.init) ?? ""
        let now = Date()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let cutoff = formatter.string(from: now.addingTimeInterval(-7 * 86400))
        var summaries = [Row]()
        for (threadID, entries) in threads ?? [:] where list || threadID == id {
            guard let row = entries.first, var summary = row["conversation"] as? Row,
                  !list || row["folder"] as? String == folder else { continue }
            if field {
                guard row["folder"] as? String == "field", let expiry = row["expiresAt"] as? Double,
                      expiry > now.timeIntervalSince1970 * 1000 else { continue }
            }
            let recent = entries.filter { (($0["message"] as? Row)?["sentAt"] as? String ?? "") >= cutoff }
            let messages = recent.compactMap { $0["message"] as? Row }.sorted {
                ($0["sentAt"] as? String ?? "") < ($1["sentAt"] as? String ?? "")
            }
            guard let latest = messages.last else { continue }
            if !list { return ["conversation": summary, "messages": messages] }
            summary["messages"] = [latest]
            summary["lastMessageAt"] = latest["sentAt"]
            summary["unreadCount"] = recent.filter { $0["unread"] as? Bool == true }.count
            summaries.append(summary)
        }
        guard list else { throw APIError.server("No saved messages") }
        return summaries.sorted { ($0["lastMessageAt"] as? String ?? "") > ($1["lastMessageAt"] as? String ?? "") }
    }

    func cached(path: String, query: [URLQueryItem] = []) throws -> Data {
        guard !retired else { throw CancellationError() }
        let q = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        let result: Any
        if path == APIPath.mobileInboxSms || path.hasPrefix(APIPath.smsConversations) {
            result = try inbox(path, q)
        } else if path == APIPath.priceBookItems {
            if catalog == nil { catalog = try rows("catalog") }
            let search = q["q"] ?? ""
            result = (catalog ?? []).filter { item in
                if let type = q["type"], item["type"] as? String != type { return false }
                if let id = q["categoryId"], item["categoryId"] as? String != id { return false }
                if search.isEmpty { return true }
                let category = (item["category"] as? Row)?["name"] as? String
                return [item["name"] as? String, item["description"] as? String, item["sku"] as? String, category]
                    .contains { $0?.localizedCaseInsensitiveContains(search) == true }
            }
        } else if path.hasPrefix(APIPath.priceBookCategories) {
            var categories = [Row]()
            for type in ["SERVICE", "MATERIAL"] where q["type"] == nil || q["type"] == type {
                let flat = [URLQueryItem(name: "type", value: type), URLQueryItem(name: "flat", value: "true")]
                if let values = try? rows(key(APIPath.priceBookCategories, flat)) {
                    categories += values.map { $0.merging(["type": type]) { _, new in new } }
                }
            }
            if path == APIPath.priceBookCategories {
                result = categories.filter { q["flat"] == "true" || $0["parentId"] as? String == q["parentId"] }
            } else {
                let id = String(path.split(separator: "/").last ?? "")
                guard var category = categories.first(where: { $0["id"] as? String == id }) else { throw APIError.server("Category unavailable") }
                category["children"] = categories.filter { $0["parentId"] as? String == id }
                result = category
            }
        } else {
            let name = key(path, query)
            let data = try read(name)
            if field && (path.hasPrefix(APIPath.maintenancePlanEnrollments) || path.hasSuffix("/maintenance-plan")) {
                guard let payload = try JSONSerialization.jsonObject(with: data) as? Row,
                      let expiry = payload["expiresAt"] as? Double,
                      expiry > Date().timeIntervalSince1970 * 1000 else {
                    try? FileManager.default.removeItem(at: file(name))
                    throw APIError.forbidden("Plan access expired")
                }
            }
            return data
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}
