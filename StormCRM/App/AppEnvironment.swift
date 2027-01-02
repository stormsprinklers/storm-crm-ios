import Foundation

import SwiftData

import SwiftUI



enum MainTab: String, Hashable, CaseIterable, Identifiable {
    case dashboard
    case schedule
    case customers
    case messages
    case more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .schedule: return "Schedule"
        case .customers: return "Customers"
        case .messages: return "Messages"
        case .more: return "More"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: return "house"
        case .schedule: return "calendar"
        case .customers: return "person.2"
        case .messages: return "message"
        case .more: return "ellipsis.circle"
        }
    }
}



struct InboxCustomerNavigation: Hashable, Identifiable {

    let customerId: String

    let name: String

    let phone: String?



    var id: String { customerId }

}



enum DeepLinkNavigation: Hashable {

    case visit(String)

    case customer(String)

    case estimate(String)

}



@MainActor

final class AppEnvironment: ObservableObject {

    let tokenStore: TokenStore

    let apiClient: APIClient

    let auth: AuthManager

    let branding: CompanyBranding

    let location = LocationManager()

    let enRouteLocation = EnRouteLocationPublisher()

    let deviceLocation = DeviceLocationPublisher()

    let voice: VoiceManager

    let priceBookPins = PriceBookPinStore()

    let offlineSync: OfflineSyncManager

    let appearance = AppearanceSettings()



    @Published var selectedTab: MainTab = .dashboard

    @Published var paymentReturn: PaymentReturn?

    /// Visit currently showing Collect payment — swallows the global return sheet so success can animate in-place.
    @Published var collectingPaymentVisitId: String?

    @Published var pendingInboxConversationId: String?

    @Published var pendingInboxCustomer: InboxCustomerNavigation?

    @Published var pendingVisitId: String?

    @Published var pendingCustomerId: String?

    @Published var pendingEstimateId: String?

    @Published var pendingDeepLink: String?

    @Published var deepLinkNavigation: DeepLinkNavigation?



    init(modelContainer: ModelContainer) {

        let tokenStore = TokenStore()

        let apiClient = APIClient(tokenStore: tokenStore)

        self.tokenStore = tokenStore

        self.apiClient = apiClient

        let auth = AuthManager(tokenStore: tokenStore, apiClient: apiClient)

        self.auth = auth
        if auth.isAuthenticated { ReferenceSync.shared.bind(auth.user, api: apiClient) }

        apiClient.onSessionInvalidated = { [weak auth] in
            auth?.handleSessionInvalidated()
        }

        apiClient.onSessionRefreshed = { [weak auth] user in
            auth?.applyRefreshedUser(user)
        }

        self.branding = CompanyBranding()

        self.voice = VoiceManager(apiClient: apiClient, auth: auth)

        self.offlineSync = OfflineSyncManager(modelContainer: modelContainer)

        // Bind cached data and queued writes to one account, including logout/login.
        let ownerKey = "stormcrm.offline.accountOwner"
        if UserDefaults.standard.string(forKey: ownerKey) == nil, let existing = auth.user {
            UserDefaults.standard.set("\(existing.companyId):\(existing.id)", forKey: ownerKey)
        }
        auth.prepareSession = { [weak self] user in
            guard let self else { return }
            let owner = "\(user.companyId):\(user.id)"
            if UserDefaults.standard.string(forKey: ownerKey) != owner {
                try self.offlineSync.clearCachesForCompanySwitch()
                self.branding.reset()
                self.selectedTab = .dashboard
                UserDefaults.standard.set(owner, forKey: ownerKey)
            }
        }

        enRouteLocation.configure(api: apiClient, location: location)
        deviceLocation.configure(api: apiClient, location: location)

    }



    func bootstrapAfterLogin() {

        offlineSync.configure(apiClient: apiClient)
        deviceLocation.start()

    }

    func switchCompany(userId: String) async throws {
        #if canImport(TwilioVoice) && canImport(PushKit) && canImport(CallKit)
        guard !IncomingCallCoordinator.shared.hasActiveCall else {
            throw APIError.badRequest("Finish or decline your current call before switching companies.")
        }
        #endif
        guard !voice.isInCall else {
            throw APIError.badRequest("End your current call before switching companies.")
        }
        guard offlineSync.pendingCount == 0, !offlineSync.isSyncing,
              MediaUploadQueue.shared.pendingCount() == 0, !MediaUploadQueue.shared.isProcessing else {
            throw APIError.badRequest("Sync your pending changes and uploads before switching companies.")
        }
        try await auth.switchCompany(userId: userId) {
            self.deviceLocation.stop()
            self.enRouteLocation.stop()
            await self.voice.resetForCompanySwitch()
            _ = try? await self.apiClient.patch(path: APIPath.voicePresence,
                body: ["status": "OFFLINE"]) as EmptyResponse
            await PushNotificationManager.shared.unregister(api: self.apiClient)
            try self.offlineSync.clearCachesForCompanySwitch()
            self.branding.reset()
            self.selectedTab = .dashboard
            self.pendingInboxConversationId = nil
            self.pendingInboxCustomer = nil
            self.pendingVisitId = nil
            self.pendingCustomerId = nil
            self.pendingEstimateId = nil
            self.pendingDeepLink = nil
            self.deepLinkNavigation = nil
            self.paymentReturn = nil
            self.collectingPaymentVisitId = nil
            PushNotificationManager.shared.clearPendingNavigation()
        }
    }



    func applyPushNavigation(from push: PushNotificationManager) {

        if let conversationId = push.pendingConversationId {

            pendingInboxConversationId = conversationId

            selectedTab = .messages

        }

        if let visitId = push.pendingVisitId {

            pendingVisitId = visitId

            deepLinkNavigation = .visit(visitId)

            selectedTab = .schedule

        }

        if let customerId = push.pendingCustomerId {

            pendingCustomerId = customerId

            deepLinkNavigation = .customer(customerId)

            selectedTab = .customers

        }

        if let estimateId = push.pendingEstimateId {

            pendingEstimateId = estimateId

            deepLinkNavigation = .estimate(estimateId)

            selectedTab = .schedule

        }

        if let deepLink = push.pendingDeepLink {

            pendingDeepLink = deepLink

            if let url = URL(string: deepLink) {

                handleDeepLink(url)

            }

        }

        push.clearPendingNavigation()

    }



    func handleDeepLink(_ url: URL) {

        guard url.scheme == "stormcrm" else { return }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        if url.host == "payment-return" {

            let visitId = components?.queryItems?.first(where: { $0.name == "visitId" })?.value

            let sessionId = components?.queryItems?.first(where: { $0.name == "session_id" })?.value

            let cancelled = components?.queryItems?.contains(where: { $0.name == "payment" && $0.value == "cancelled" }) == true

            if let visitId {

                paymentReturn = PaymentReturn(visitId: visitId, sessionId: sessionId, cancelled: cancelled)

            }

        } else if url.host == "card-setup-return" {
            let customerId = components?.queryItems?.first(where: { $0.name == "customerId" })?.value
            if let customerId {
                pendingCustomerId = customerId
                deepLinkNavigation = .customer(customerId)
                selectedTab = .customers
            }

        } else if url.host == "inbox" {

            selectedTab = .messages

            if let conversationId = components?.queryItems?.first(where: { $0.name == "conversationId" })?.value {

                pendingInboxConversationId = conversationId

            }

        } else if url.host == "visit" {
            let pathId = url.path.split(separator: "/").map(String.init).first(where: { !$0.isEmpty })
            if let visitId = components?.queryItems?.first(where: { $0.name == "id" })?.value
                ?? pathId
            {
                pendingVisitId = visitId
                deepLinkNavigation = .visit(visitId)
                selectedTab = .schedule
            }
        } else if url.host == "customer" {
            let pathId = url.path.split(separator: "/").map(String.init).first(where: { !$0.isEmpty })
            if let customerId = components?.queryItems?.first(where: { $0.name == "id" })?.value
                ?? pathId
            {
                pendingCustomerId = customerId
                deepLinkNavigation = .customer(customerId)
                selectedTab = .customers
            }
        } else if url.host == "conversation" {
            let pathId = url.path.split(separator: "/").map(String.init).first(where: { !$0.isEmpty })
            if let conversationId = components?.queryItems?.first(where: { $0.name == "id" })?.value
                ?? pathId
            {
                pendingInboxConversationId = conversationId
                selectedTab = .messages
            }
        } else if url.host == "estimate" {
            let pathId = url.path.split(separator: "/").map(String.init).first(where: { !$0.isEmpty })
            if let estimateId = components?.queryItems?.first(where: { $0.name == "id" })?.value
                ?? pathId
            {
                pendingEstimateId = estimateId
                deepLinkNavigation = .estimate(estimateId)
                selectedTab = .schedule
            }
        } else if url.host == "sync" {

            selectedTab = .more

        } else if url.host == "dashboard" {

            selectedTab = .dashboard

        }

    }



    func openCustomerSmsInbox(customerId: String, name: String, phone: String?) {

        selectedTab = .messages

        Task {

            var query: [URLQueryItem] = [URLQueryItem(name: "customerId", value: customerId)]

            if let phone, !phone.isEmpty {

                query.append(URLQueryItem(name: "phone", value: phone))

            }



            if let response: ResolveConversationResponse = try? await apiClient.get(

                path: APIPath.smsConversationResolve,

                query: query

            ), let conversationId = response.conversation?.id {

                pendingInboxConversationId = conversationId

            } else {

                pendingInboxCustomer = InboxCustomerNavigation(

                    customerId: customerId,

                    name: name,

                    phone: phone

                )

            }

        }

    }

}



struct PaymentReturn: Identifiable {

    let id = UUID()

    let visitId: String

    let sessionId: String?

    let cancelled: Bool

}



struct ResolveConversationResponse: Decodable {

    let conversation: ConversationDTO?

}

