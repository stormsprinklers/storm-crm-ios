import Foundation

actor APIClient {
    var failSecondPage = false
    func interrupt() { failSecondPage = true }
    func getData(path: String, query: [URLQueryItem]) throws -> Data {
        let first = query.isEmpty
        let object: Any
        switch path {
        case APIPath.visitMaintenancePlan("valid"):
            object = ["expiresAt": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000]
        case APIPath.visitMaintenancePlan("old"):
            object = ["expiresAt": Date().addingTimeInterval(-60).timeIntervalSince1970 * 1000]
        case APIPath.offlinePriceBook:
            if !first && failSecondPage { throw APIError.network(URLError(.networkConnectionLost)) }
            let page: [String: Any] = first ?
                ["items": [["name":"Install","type":"SERVICE","categoryId":"top"]], "next":"one"] :
                ["items": [["name":"Valve","type":"MATERIAL","categoryId":"sub","sku":"AB-1"]], "next":NSNull()]
            object = page
        case APIPath.priceBookCategories:
            object = [["id":"top","name":"Water"],["id":"sub","name":"Valves","parentId":"top"]]
        case APIPath.offlineMessages:
            let now = Date()
            func event(_ id: String, _ days: Int, _ expiry: Double) -> [String: Any] {
                ["folder":"field","conversation":["id":id],"unread":true,
                 "expiresAt": (now.timeIntervalSince1970 + expiry) * 1000,
                 "message":["id":String(days), "sentAt":APIDateFormatting.queryString(from: now.addingTimeInterval(Double(-days)*86400))]]
            }
            let entries = first ? [event("thread",1,3600), event("expired",1,-1)] :
                [event("thread",6,3600), event("thread",8,3600)]
            let page: [String: Any] = ["messages":entries,"next":first ? "cursor" as Any : NSNull()]
            object = page
        default: object = ["templates":[["id":"plan","saleCommission":"private"]],"sales":["private"]]
        }
        return try JSONSerialization.data(withJSONObject: object)
    }
}

@main struct OfflineLibraryChecks {
    static func main() async throws {
        precondition(RecordingTime.format(0) == "0:00" && RecordingTime.format(69.1) == "1:10")
        precondition(RecordingTime.format(3605) == "60:05")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let api = APIClient()
        let library = OfflineLibrary(owner: "a:me:TECH", field: true, root: root)
        precondition(UserRoles.canStartEnrollment("TECH") && !UserRoles.canStartEnrollment("INSTALLER"))
        precondition(!UserRoles.canStartEnrollment("MARKETER") && UserRoles.canStartEnrollment("ADMIN"))
        precondition(UserRoles.canViewMaintenancePlans("TECH") && !UserRoles.canManageEnrollments("TECH"))
        precondition(!UserRoles.canViewMaintenancePlans("INSTALLER") && !UserRoles.canManageEnrollments("INSTALLER"))
        for id in ["valid", "old", "missing"] {
            let path = APIPath.visitMaintenancePlan(id)
            _ = try await library.fetch(api, path: path)
            let saved = try? await library.cached(path: path)
            precondition((saved != nil) == (id == "valid"))
        }
        try await library.sync(api, messages: false)
        try await library.sync(api, messages: true)
        await api.interrupt()
        do { try await library.sync(api, messages: false); fatalError("Expected a failed page") }
        catch APIError.network { }
        _ = try await library.fetch(api, path: APIPath.maintenancePlanTemplates)
        _ = try await library.fetch(api, path: APIPath.priceBookCategories, query: [
            URLQueryItem(name: "type", value: "MATERIAL"), URLQueryItem(name: "flat", value: "true")])
        let reopened = OfflineLibrary(owner: "a:me:TECH", field: true, root: root)
        func json(_ path: String, _ query: [String: String] = [:]) async throws -> Any {
            let data = try await reopened.cached(path: path, query: query.map { URLQueryItem(name: $0.key, value: $0.value) })
            return try JSONSerialization.jsonObject(with: data)
        }
        let items = try await json(APIPath.priceBookItems) as! [[String: String]]
        precondition(items.count == 2)
        let search = try await json(APIPath.priceBookItems, ["q":"ab-1","type":"MATERIAL"]) as! [[String: String]]
        precondition(search.first?["name"] == "Valve")
        let category = try await json(APIPath.priceBookCategory("top")) as! [String: Any]
        precondition((category["children"] as? [[String: String]])?.first?["id"] == "sub")
        let plans = try await json(APIPath.maintenancePlanTemplates) as! [String: Any]
        precondition(plans["sales"] == nil && (plans["templates"] as? [[String:String]]) == [["id":"plan"]])
        let dates = await reopened.dates()
        precondition(dates.catalog != nil && dates.inbox != nil && dates.plans != nil)
        let inbox = try await json(APIPath.mobileInboxSms) as! [[String: Any]]
        precondition(inbox.count == 1 && inbox[0]["unreadCount"] as? Int == 2)
        let thread = try await json(APIPath.smsMessages("thread")) as! [String: Any]
        precondition((thread["messages"] as! [[String: String]]).map { $0["id"] } == ["6","1"])
        for owner in ["a:me:ADMIN","a:other:TECH","b:me:TECH"] {
            let other = OfflineLibrary(owner: owner, field: true, root: root)
            let data = try? await other.cached(path: APIPath.mobileInboxSms)
            precondition(data == nil)
        }
        await reopened.discardInbox()
        let removed = try? await reopened.cached(path: APIPath.mobileInboxSms)
        precondition(removed == nil)
        await reopened.retire()
        let expired = try? await reopened.cached(path: APIPath.smsMessages("thread"))
        precondition(expired == nil)
        print("PASS: recording time, paged catalog, nested categories, search, plans, seven-day inbox, access expiry, failed sync, disk reload, role/user/company isolation and logout")
    }
}
