import Foundation
import Combine

@MainActor
final class ReferenceSync: ObservableObject {
    @Published private(set) var refreshing = false
    @Published private(set) var catalogDate: Date?
    @Published private(set) var inboxDate: Date?
    @Published private(set) var plansDate: Date?
    static let shared = ReferenceSync()
    private(set) var library: OfflineLibrary?
    private var owner: String?
    private var role = ""
    private var refresh: Task<Void, Never>?
    private var lastCatalogSync: Date?
    private var lastInboxSync: Date?

    func bind(_ user: UserDTO?, api: APIClient) {
        let next = user.map { "\($0.companyId):\($0.id):\($0.role)" }
        guard owner != next else { return }
        refresh?.cancel()
        if let old = library { Task { await old.retire() } }
        refreshing = false
        catalogDate = nil
        inboxDate = nil
        plansDate = nil
        owner = next
        role = user?.role ?? ""
        lastCatalogSync = nil
        lastInboxSync = nil
        library = next.map { OfflineLibrary(owner: $0, field: UserRoles.isFieldRole(role)) }
        Task { await updateDates() }
        resume(api)
    }

    private func updateDates() async {
        guard let library else { return }
        let dates = await library.dates()
        guard self.library === library else { return }
        catalogDate = dates.catalog
        inboxDate = dates.inbox
        plansDate = dates.plans
    }

    func downloadNow(_ api: APIClient) {
        guard !refreshing else { return }
        lastCatalogSync = nil
        lastInboxSync = nil
        resume(api)
    }

    func resume(_ api: APIClient) {
        guard let library, !refreshing, NetworkReachability.shared.isOnline else { return }
        refresh?.cancel()
        refresh = Task(priority: .utility) {
            while !Task.isCancelled && NetworkReachability.shared.isOnline && self.library === library {
                refreshing = true
                async let messages: Void = syncInbox(api)
                if lastCatalogSync?.timeIntervalSinceNow ?? -.infinity < -3600 {
                    var complete = true
                    for type in ["SERVICE", "MATERIAL"] {
                        guard !Task.isCancelled else { return }
                        let query = [URLQueryItem(name: "type", value: type), URLQueryItem(name: "flat", value: "true")]
                        if (try? await library.fetch(api, path: APIPath.priceBookCategories, query: query)) == nil { complete = false }
                        _ = try? await library.fetch(api, path: APIPath.priceBookFrequentItems,
                            query: [query[0], URLQueryItem(name: "limit", value: "20")])
                    }
                    _ = try? await library.fetch(api, path: APIPath.priceBookDiscounts)
                    if UserRoles.canViewMaintenancePlans(role) {
                        _ = try? await library.fetch(api, path: APIPath.maintenancePlanTemplates)
                    }
                    do {
                        try await library.sync(api, messages: false)
                        if complete && !Task.isCancelled && self.library === library { lastCatalogSync = Date() }
                    } catch { /* Keep the previous complete download and retry. */ }
                }
                await messages
                guard self.library === library, !Task.isCancelled else { return }
                await updateDates()
                guard self.library === library, !Task.isCancelled else { return }
                refreshing = false
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    func syncInbox(_ api: APIClient) async {
        guard let library, NetworkReachability.shared.isOnline,
              lastInboxSync?.timeIntervalSinceNow ?? -.infinity < -30 else { return }
        do {
            try await library.sync(api, messages: true)
            if self.library === library && !Task.isCancelled {
                lastInboxSync = Date()
                await updateDates()
            }
        } catch { /* An incomplete page must never replace the saved inbox. */ }
    }

    func prefetchPlans(visitId: String, api: APIClient) async {
        guard let library, UserRoles.canViewMaintenancePlans(role), NetworkReachability.shared.isOnline,
              let data = try? await library.fetch(api, path: APIPath.visitMaintenancePlan(visitId)),
              let context = try? JSONCoding.makeDecoder().decode(VisitMaintenanceContextDTO.self, from: data)
        else { return }
        var ids = Set(context.enrollments?.map(\.id) ?? [])
        if let linked = context.linked?.enrollment?.id { ids.insert(linked) }
        for id in ids {
            _ = try? await library.fetch(api, path: APIPath.maintenancePlanEnrollment(id))
        }
        if let customer = context.customerId {
            _ = try? await library.fetch(api, path: APIPath.maintenancePlanEnrollments,
                query: [URLQueryItem(name: "customerId", value: customer)])
        }
    }
}

extension APIClient {
    @MainActor
    func reference<T: Decodable>(path: String, query: [URLQueryItem] = []) async throws -> T {
        guard let library = ReferenceSync.shared.library else { return try await get(path: path, query: query) }
        let snapshot = path.hasPrefix(APIPath.priceBookCategories) || path == APIPath.priceBookItems ||
            path.hasPrefix(APIPath.smsConversations) || path == APIPath.mobileInboxSms
        if NetworkReachability.shared.isOnline {
            do {
                if snapshot { return try await get(path: path, query: query) }
                let data = try await library.fetch(self, path: path, query: query)
                guard ReferenceSync.shared.library === library else { throw CancellationError() }
                return try JSONCoding.makeDecoder().decode(T.self, from: data)
            } catch APIError.forbidden(let reason) {
                if path.hasPrefix(APIPath.smsConversations) || path == APIPath.mobileInboxSms {
                    await library.discardInbox()
                }
                throw APIError.forbidden(reason)
            } catch APIError.network {
                try Task.checkCancellation()
            }
        }
        let data = try await library.cached(path: path, query: query)
        try Task.checkCancellation()
        guard ReferenceSync.shared.library === library else { throw CancellationError() }
        return try JSONCoding.makeDecoder().decode(T.self, from: data)
    }
}
