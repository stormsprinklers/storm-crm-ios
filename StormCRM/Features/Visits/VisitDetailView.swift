import SwiftUI

@MainActor
final class VisitDetailViewModel: ObservableObject {
    @Published var visit: VisitDetailDTO?
    @Published var checklists: [ChecklistDTO] = []
    @Published var timeEvents: [TimeEventDTO] = []
    @Published var customerHistory: CustomerHistoryDTO?
    @Published var isLoading = false
    @Published var isDeleting = false
    @Published var isSaving = false
    @Published var error: String?
    @Published var actionMessage: String?
    @Published var workSummaryDraft: String?
    @Published var savingSummary = false
    @Published var summaryError: String?
    private var summarySaveTask: Task<Bool, Never>?

    func load(api: APIClient, visitId: String, offlineSync: OfflineSyncManager? = nil) async {
        isLoading = visit == nil
        error = nil
        defer { isLoading = false }

        let useCache = { [self] in
            if let cached = offlineSync?.cachedVisitDetail(id: visitId) {
                self.visit = cached
                if self.checklists.isEmpty {
                    self.checklists = offlineSync?.cachedChecklists(visitId: visitId) ?? []
                }
                if self.timeEvents.isEmpty {
                    self.timeEvents = cached.timeEvents ?? []
                }
                self.error = nil
                return true
            }
            return false
        }

        if offlineSync?.hasPendingChanges(forVisitId: visitId) == true {
            if useCache() {
                actionMessage = "Unsynced changes are saved on this device and will upload when you're online."
            }
            if offlineSync?.isOnline == true {
                offlineSync?.flushOutbox()
            }
            if visit != nil { return }
        }

        if offlineSync?.isOnline == false {
            if useCache() {
                actionMessage = "You're offline — changes will sync when you're back online."
            } else {
                error = "This visit isn't available offline. Open it once while you have a connection so it can be cached."
            }
            return
        }

        do {
            let visitData = try await api.getData(path: APIPath.visit(visitId))
            offlineSync?.cacheVisitDetailJSON(visitData, id: visitId)
            visit = try JSONCoding.makeDecoder().decode(VisitDetailDTO.self, from: visitData)
            if let checklistData = try? await api.getData(path: APIPath.visitChecklists(visitId)) {
                OfflineVisitDetailStore.saveChecklistsJSON(checklistData, visitId: visitId)
                checklists = (try? JSONCoding.makeDecoder().decode(ChecklistListResponse.self, from: checklistData).checklists) ?? []
            } else {
                checklists = (try? await api.getVisitChecklists(visitId)) ?? checklists
            }
            timeEvents = (try? await api.get(path: APIPath.visitTime(visitId))) ?? []

            if let customerId = visit?.customer?.id {
                customerHistory = try? await api.get(
                    path: APIPath.customerHistory(customerId),
                    query: [URLQueryItem(name: "excludeVisitId", value: visitId)]
                )
            }
        } catch {
            guard !Task.isCancelled else { return }
            if let apiError = error as? APIError {
                switch apiError {
                case .unauthorized, .forbidden:
                    visit = nil; checklists = []; timeEvents = []; customerHistory = nil
                    self.error = apiError.message; return
                default: break
                }
            }
            if useCache() {
                actionMessage = "Showing cached visit — some details may be out of date."
            } else {
                self.error = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
    }

    func postTimeEvent(
        api: APIClient,
        visitId: String,
        type: String,
        location: (lat: Double, lng: Double)?,
        costReport: VisitMaterialReview.Submission? = nil,
        notifyCustomer: Bool? = nil
    ) async {
        struct Body: Encodable {
            let type: String
            let originLat: Double?
            let originLng: Double?
            let costReport: VisitMaterialReview.Submission?
            let notifyCustomer: Bool?
        }
        do {
            let body = Body(
                type: type,
                originLat: location?.lat,
                originLng: location?.lng,
                costReport: costReport,
                notifyCustomer: notifyCustomer
            )
            visit = try await api.post(path: APIPath.visitTime(visitId), body: body)
            timeEvents = (try? await api.get(path: APIPath.visitTime(visitId))) ?? timeEvents
            if type == "EN_ROUTE", let eta = visit?.eta?.formatted {
                actionMessage = "On my way — ETA \(eta)"
            } else {
                actionMessage = "Updated: \(type.visitDisplayLabel)"
            }
        } catch {
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func addNote(
        api: APIClient,
        visitId: String,
        body: String,
        offlineSync: OfflineSyncManager?,
        author: NamedColor?
    ) async {
        struct Body: Encodable { let body: String }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        func queueOffline() -> Bool {
            guard let data = try? JSONCoding.makeEncoder().encode(Body(body: trimmed)) else { return false }
            offlineSync?.enqueue(
                path: APIPath.visitNotes(visitId),
                method: "POST",
                bodyData: data,
                relatedVisitId: visitId
            )
            let note = VisitNoteDTO(
                id: "offline-\(UUID().uuidString)",
                body: trimmed,
                createdAt: APIDateFormatting.queryString(from: Date()),
                author: author
            )
            if var current = visit {
                var notes = current.notes ?? []
                notes.append(note)
                current.notes = notes
                visit = current
            }
            offlineSync?.applyOfflineNote(visitId: visitId, note: note)
            actionMessage = "Note saved on this device — will sync when online"
            return true
        }

        if offlineSync?.isOnline == false {
            if !queueOffline() {
                actionMessage = "Could not save note offline."
            }
            return
        }
        do {
            let _: VisitNoteDTO = try await api.post(path: APIPath.visitNotes(visitId), body: Body(body: trimmed))
            await load(api: api, visitId: visitId, offlineSync: offlineSync)
        } catch {
            if offlineSync?.isOnline == false || isLikelyOffline(error) {
                if queueOffline() { return }
            }
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func updateNote(
        api: APIClient,
        visitId: String,
        noteId: String,
        body: String,
        offlineSync: OfflineSyncManager?
    ) async throws {
        struct Body: Encodable { let noteId: String; let body: String }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let _: VisitNoteDTO = try await api.patch(
            path: APIPath.visitNotes(visitId),
            body: Body(noteId: noteId, body: trimmed)
        )
        await load(api: api, visitId: visitId, offlineSync: offlineSync)
    }

    func deleteNote(
        api: APIClient,
        visitId: String,
        noteId: String,
        offlineSync: OfflineSyncManager?
    ) async throws {
        try await api.delete(
            path: APIPath.visitNotes(visitId),
            query: [URLQueryItem(name: "noteId", value: noteId)]
        )
        await load(api: api, visitId: visitId, offlineSync: offlineSync)
    }

    func saveChecklistItem(
        api: APIClient,
        visitId: String,
        checklistId: String,
        itemId: String,
        response: JSONValue,
        offlineSync: OfflineSyncManager?
    ) async {
        struct Body: Encodable { let response: JSONValue }
        if offlineSync?.isOnline == false {
            if let data = try? JSONCoding.makeEncoder().encode(Body(response: response)) {
                offlineSync?.enqueue(
                    path: APIPath.visitChecklistItem(visitId, checklistId: checklistId, itemId: itemId),
                    method: "PATCH",
                    bodyData: data
                )
                actionMessage = "Saved offline — will sync when online"
            }
            return
        }
        do {
            let _: ChecklistItemDTO = try await api.patch(
                path: APIPath.visitChecklistItem(visitId, checklistId: checklistId, itemId: itemId),
                body: Body(response: response)
            )
            checklists = (try? await api.getVisitChecklists(visitId)) ?? checklists
        } catch {
            if offlineSync?.isOnline == false || isLikelyOffline(error) {
                if let data = try? JSONCoding.makeEncoder().encode(Body(response: response)) {
                    offlineSync?.enqueue(
                        path: APIPath.visitChecklistItem(visitId, checklistId: checklistId, itemId: itemId),
                        method: "PATCH",
                        bodyData: data
                    )
                    actionMessage = "Saved offline — will sync when online"
                    return
                }
            }
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func isLikelyOffline(_ error: Error) -> Bool {
        if let apiError = error as? APIError, case .network = apiError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && (
            nsError.code == NSURLErrorNotConnectedToInternet
                || nsError.code == NSURLErrorNetworkConnectionLost
                || nsError.code == NSURLErrorTimedOut
        )
    }

    func flushWorkSummary(api: APIClient, visitId: String, offlineSync: OfflineSyncManager?) async -> Bool {
        let summary = (workSummaryDraft ?? visit?.workSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = summarySaveTask
        let next = Task { @MainActor in
            if let previous { _ = await previous.value }
            if (self.visit?.workSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == summary { return true }
            self.savingSummary = true; self.summaryError = nil
            let saved = await self.saveWorkSummary(api: api, visitId: visitId, summary: summary.isEmpty ? nil : summary, offlineSync: offlineSync)
            self.savingSummary = false
            if !saved { self.summaryError = "Could not save the work summary. Try again." }
            return saved
        }
        summarySaveTask = next
        return await next.value
    }

    func saveWorkSummary(
        api: APIClient,
        visitId: String,
        summary: String?,
        offlineSync: OfflineSyncManager?
    ) async -> Bool {
        struct Body: Encodable { let workSummary: String? }

        func queueOffline() -> Bool {
            guard let data = try? JSONCoding.makeEncoder().encode(Body(workSummary: summary)) else { return false }
            offlineSync?.enqueue(
                path: APIPath.visit(visitId),
                method: "PATCH",
                bodyData: data,
                relatedVisitId: visitId
            )
            if var current = visit {
                current.workSummary = summary
                visit = current
            }
            offlineSync?.applyOfflineWorkSummary(visitId: visitId, summary: summary)
            actionMessage = "Work summary saved on this device — will sync when online"
            return true
        }

        if offlineSync?.isOnline == false {
            return queueOffline()
        }
        do {
            let updated: VisitDetailDTO = try await api.patch(
                path: APIPath.visit(visitId),
                body: Body(workSummary: summary)
            )
            visit = updated
            offlineSync?.applyOfflineWorkSummary(visitId: visitId, summary: summary)
            return true
        } catch {
            if offlineSync?.isOnline == false || isLikelyOffline(error) {
                return queueOffline()
            }
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
            return false
        }
    }

    func completeChecklist(api: APIClient, visitId: String, checklistId: String) async {
        do {
            let _: EmptyResponse = try await api.post(
                path: APIPath.visitChecklistComplete(visitId, checklistId: checklistId)
            )
            checklists = (try? await api.getVisitChecklists(visitId)) ?? checklists
            actionMessage = "Checklist completed"
        } catch {
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func assignChecklistTemplate(
        api: APIClient,
        visitId: String,
        templateId: String
    ) async {
        struct Body: Encodable { let templateId: String }
        do {
            let _: ChecklistDTO = try await api.post(
                path: APIPath.visitChecklists(visitId),
                body: Body(templateId: templateId)
            )
            checklists = (try? await api.getVisitChecklists(visitId)) ?? checklists
            actionMessage = "Checklist added"
        } catch {
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func deleteVisit(api: APIClient, visitId: String) async -> Bool {
        isDeleting = true
        actionMessage = nil
        defer { isDeleting = false }
        do {
            try await api.delete(path: APIPath.visit(visitId))
            return true
        } catch {
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
            return false
        }
    }

    func cancelVisit(api: APIClient, visitId: String) async -> Bool {
        isSaving = true
        actionMessage = nil
        defer { isSaving = false }
        struct Body: Encodable { let status: String }
        do {
            visit = try await api.patch(path: APIPath.visit(visitId), body: Body(status: "CANCELLED"))
            actionMessage = "Visit cancelled"
            return true
        } catch {
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
            return false
        }
    }

    func updateTitle(api: APIClient, visitId: String, title: String) async -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            actionMessage = "Title can’t be empty"
            return false
        }
        isSaving = true
        actionMessage = nil
        defer { isSaving = false }
        struct Body: Encodable { let title: String }
        do {
            visit = try await api.patch(path: APIPath.visit(visitId), body: Body(title: trimmed))
            actionMessage = "Title updated"
            return true
        } catch {
            actionMessage = (error as? APIError)?.message ?? error.localizedDescription
            return false
        }
    }
}

struct VisitDetailView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var branding: CompanyBranding
    @Environment(\.dismiss) private var dismiss
    let visitId: String
    @StateObject private var viewModel = VisitDetailViewModel()
    @State private var activeSheet: VisitActiveSheet?
    @State private var showFinishBillingPrompt = false
    @State private var finishNotificationChoice: ((Bool) -> Void)?
    @State private var materialReview: VisitMaterialReview?
    @State private var pendingBilling: Double?
    @State private var reportNotify: Bool?
    @State private var finishValidationMessage: String?
    @State private var finishBillingAmount: Double = 0
    @State private var showDeleteConfirm = false
    @State private var showCancelConfirm = false
    @State private var showRescheduleSheet = false
    @State private var showEditTitle = false
    @State private var titleDraft = ""
    @State private var newNote = ""

    private enum VisitActiveSheet: Identifiable {
        case payment(amount: Double)
        case partsRun

        var id: String {
            switch self {
            case .payment: return "payment"
            case .partsRun: return "partsRun"
            }
        }
    }

    var body: some View {
        Group {
            if let visit = viewModel.visit {
                ScrollView {
                    VStack(spacing: 0) {
                        // Leaves the still Street View header visible above the content card.
                        Color.clear.frame(height: 120)

                        VStack(alignment: .leading, spacing: 16) {
                                let subtotal = visitSubtotal(from: visit.lineItems ?? [])
                                let discountTotal = visitDiscountTotal(
                                    subtotal: subtotal,
                                    discounts: visit.discounts ?? []
                                )
                                let total = max(0, subtotal - discountTotal)
                                let paymentSummary = VisitPaymentSummary.from(
                                    visit: visit,
                                    computedTotal: total
                                )
                                let canEditSchedule = env.auth.user != nil

                                if visit.customer?.doNotService == true {
                                    DoNotServiceBanner()
                                }

                                if let message = viewModel.actionMessage {
                                    Text(message)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(visit.title)
                                        .font(.title2.weight(.semibold))
                                        .foregroundStyle(StormTheme.navy)
                                    HStack(spacing: 8) {
                                        StormBadge(text: visit.status.visitDisplayLabel, style: .accent)
                                        if visit.isCallback == true {
                                            StormBadge(text: "Callback", style: .warning)
                                        }
                                        if env.offlineSync.hasPendingPayment(forVisitId: visitId) {
                                            StormBadge(text: "Payment pending sync", style: .warning)
                                        }
                                    }
                                }

                                visitTimeActions(visit, total: total, paymentSummary: paymentSummary)

                                workSummarySection(visit)

                                InstallationTaskCard(visitId: visitId, status: visit.status)
                                    .id(visitId)
                                visitChecklistSection

                                visitDetails(visit, subtotal: subtotal, discountTotal: discountTotal, total: total, canEditSchedule: canEditSchedule)
                            }
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .fill(StormTheme.page)
                                    .shadow(color: StormTheme.navy.opacity(0.08), radius: 12, y: -4)
                            }
                            .contentShape(Rectangle())
                        }
                }
                .background(alignment: .top) {
                    // Background only — keeps the header out of the hit-test tree entirely.
                    VisitStreetViewHeader(addressQuery: formattedJobAddress(visit))
                        .allowsHitTesting(false)
                }
                .background(StormTheme.navy.opacity(0.08).ignoresSafeArea())
            } else if let error = viewModel.error {
                ContentUnavailableView("Error", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView("Loading visit…")
            }
        }
        .navigationTitle("Visit")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if branding.aiEnabled, let role = env.auth.user?.role, UserRoles.canUseAI(role) {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    StormAiChatView(visitId: visitId)
                } label: {
                    Image(systemName: "sparkles")
                        .accessibilityLabel(branding.aiName)
                }
            }
            }
            if env.auth.user != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            titleDraft = viewModel.visit?.title ?? ""
                            showEditTitle = true
                        } label: {
                            Label("Edit title", systemImage: "pencil")
                        }
                        .disabled(viewModel.visit == nil || viewModel.isSaving)

                        Button {
                            showRescheduleSheet = true
                        } label: {
                            Label("Reschedule", systemImage: "calendar")
                        }
                        .disabled(viewModel.visit == nil || viewModel.isSaving)

                        if let status = viewModel.visit?.status,
                           status != "CANCELLED",
                           status != "COMPLETED" {
                            Button(role: .destructive) {
                                showCancelConfirm = true
                            } label: {
                                Label("Cancel visit", systemImage: "xmark.circle")
                            }
                            .disabled(viewModel.isSaving)
                        }

                        if env.auth.user.map({ UserRoles.canDeleteVisit($0.role) }) == true {
                            Divider()
                            Button("Delete visit", role: .destructive) {
                                showDeleteConfirm = true
                            }
                            .disabled(viewModel.isDeleting)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("More")
                    }
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .payment(let amount):
                PaymentSheet(visitId: visitId, amountDue: amount) {
                    Task { await reloadVisit() }
                }
                .environmentObject(env)
            case .partsRun:
                PartsRunSheet(visitId: visitId) {
                    await viewModel.load(
                        api: env.apiClient,
                        visitId: visitId,
                        offlineSync: env.offlineSync
                    )
                }
                .environmentObject(env)
            }
        }
        .refreshable {
            await viewModel.load(api: env.apiClient, visitId: visitId, offlineSync: env.offlineSync)
        }
        .task {
            await viewModel.load(api: env.apiClient, visitId: visitId, offlineSync: env.offlineSync)
            syncLiveTracking()
        }
        .modifier(FinishNotificationPrompt(choice: $finishNotificationChoice))
        .sheet(item: $materialReview, onDismiss: {
            if viewModel.visit?.status == "COMPLETED", let amount = pendingBilling {
                finishBillingAmount = amount
                showFinishBillingPrompt = true
            }
            pendingBilling = nil
        }) { review in
            VisitMaterialsSheet(review: review) { data in
                await viewModel.postTimeEvent(api: env.apiClient, visitId: visitId, type: "FINISH", location: nil, costReport: data, notifyCustomer: reportNotify)
                syncLiveTracking()
                return viewModel.visit?.status == "COMPLETED"
            }
        }
        .alert("Cannot finish visit", isPresented: Binding(get: { finishValidationMessage != nil }, set: { if !$0 { finishValidationMessage = nil } })) {
            Button("OK", role: .cancel) { finishValidationMessage = nil }
        } message: { Text(finishValidationMessage ?? "") }
        .task(id: viewModel.workSummaryDraft) {
            guard viewModel.workSummaryDraft != nil else { return }
            do { try await Task.sleep(for: .milliseconds(650)); try Task.checkCancellation() } catch { return }
            _ = await viewModel.flushWorkSummary(api: env.apiClient, visitId: visitId, offlineSync: env.offlineSync)
        }
        .task(id: viewModel.timeEvents.last?.id) {
            guard viewModel.visit?.status == "EN_ROUTE", let event = VisitTimeTrackingLogic.latestEvent(in: viewModel.timeEvents, type: "EN_ROUTE"), let started = APIDateFormatting.parse(event.occurredAt) else { return }
            let remaining = max(0, started.addingTimeInterval(7200).timeIntervalSinceNow)
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            env.enRouteLocation.stop()
            await reloadVisit()
        }
        .onChange(of: viewModel.visit?.status) { _, _ in
            syncLiveTracking()
        }
        .onDisappear {
            env.enRouteLocation.stop()
            if viewModel.workSummaryDraft != nil { Task { _ = await viewModel.flushWorkSummary(api: env.apiClient, visitId: visitId, offlineSync: env.offlineSync) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .visitPaymentCompleted)) { notification in
            guard let visitId = notification.userInfo?["visitId"] as? String, visitId == self.visitId else { return }
            Task { await reloadVisit() }
        }
        .confirmationDialog(
            "Collect payment?",
            isPresented: $showFinishBillingPrompt,
            titleVisibility: .visible
        ) {
            Button("Collect payment now") {
                if let visit = viewModel.visit {
                    activeSheet = .payment(amount: paymentAmountDue(for: visit))
                } else {
                    activeSheet = .payment(amount: finishBillingAmount)
                }
            }
            Button("Send invoice to customer") {
                Task { await sendInvoiceAfterFinish() }
            }
            Button("Later", role: .cancel) {}
        } message: {
            Text(
                "This job has \((viewModel.visit.map(paymentAmountDue(for:)) ?? finishBillingAmount).formatted(.currency(code: "USD"))) outstanding. Collect now or send an invoice?"
            )
        }
        .sheet(isPresented: $showRescheduleSheet) {
            if let visit = viewModel.visit {
                VisitScheduleEditSheet(visit: visit) {
                    await reloadVisit()
                }
                .environmentObject(env)
            }
        }
        .alert("Edit visit title", isPresented: $showEditTitle) {
            TextField("Title", text: $titleDraft)
            Button("Save") {
                Task {
                    _ = await viewModel.updateTitle(
                        api: env.apiClient,
                        visitId: visitId,
                        title: titleDraft
                    )
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Cancel this visit?",
            isPresented: $showCancelConfirm,
            titleVisibility: .visible
        ) {
            Button("Cancel visit", role: .destructive) {
                Task {
                    _ = await viewModel.cancelVisit(api: env.apiClient, visitId: visitId)
                    syncLiveTracking()
                }
            }
            Button("Keep visit", role: .cancel) {}
        } message: {
            Text("The visit stays on the customer record and counts toward cancellation reporting. It is not deleted.")
        }
        .alert("Are you sure you want to delete this visit?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task {
                    if await viewModel.deleteVisit(api: env.apiClient, visitId: visitId) {
                        dismiss()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Balance due from current line items and discounts (minus any payments already recorded).
    private func paymentAmountDue(for visit: VisitDetailDTO) -> Double {
        let subtotal = visitSubtotal(from: visit.lineItems ?? [])
        let discountTotal = visitDiscountTotal(subtotal: subtotal, discounts: visit.discounts ?? [])
        let total = max(0, subtotal - discountTotal)
        let summary = VisitPaymentSummary.from(visit: visit, computedTotal: total)
        return summary.balanceDue ?? total
    }

    private func reloadVisit() async {
        await viewModel.load(
            api: env.apiClient,
            visitId: visitId,
            offlineSync: env.offlineSync
        )
        // Keep the finish-billing prompt amount in sync if line items changed underneath it.
        if showFinishBillingPrompt, let visit = viewModel.visit {
            finishBillingAmount = paymentAmountDue(for: visit)
        }
    }

    @ViewBuilder private func visitTimeActions(_ visit: VisitDetailDTO, total: Double, paymentSummary: VisitPaymentSummary) -> some View {
        TimeTrackingBar(visit: visit, timeEvents: viewModel.timeEvents) { event in
            await handleTimeEvent(
                event,
                visit: visit,
                total: total,
                paymentSummary: paymentSummary
            )
        }

        HStack(spacing: 10) {
            Button {
                activeSheet = .partsRun
            } label: {
                Label("Parts run", systemImage: "shippingbox.fill")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(StormSecondaryButtonStyle())
            .frame(maxWidth: .infinity)

            Button {
                guard paymentSummary.hasBalanceDue else { return }
                activeSheet = .payment(amount: paymentAmountDue(for: visit))
            } label: {
                Group {
                    if paymentSummary.isPaid {
                        Label("Paid", systemImage: "checkmark.circle.fill")
                    } else {
                        Label {
                            Text(paymentAmountDue(for: visit), format: .currency(code: "USD"))
                        } icon: {
                            Image(systemName: "creditcard.fill")
                        }
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(
                StormPrimaryButtonStyle(
                    tint: paymentSummary.isPaid ? StormTheme.lightGreen : StormTheme.coral
                )
            )
            .frame(maxWidth: .infinity)
            .disabled(!paymentSummary.hasBalanceDue)
            .opacity(paymentSummary.hasBalanceDue || paymentSummary.isPaid ? 1 : 0.55)
        }
    }

    private var visitChecklistSection: some View {
        VisitChecklistLauncherSection(
            checklists: viewModel.checklists,
            attachments: viewModel.visit?.attachments ?? [],
            onSaveItem: { checklistId, itemId, response in
                await viewModel.saveChecklistItem(
                    api: env.apiClient,
                    visitId: visitId,
                    checklistId: checklistId,
                    itemId: itemId,
                    response: response,
                    offlineSync: env.offlineSync
                )
            },
            onComplete: { checklistId in
                await viewModel.completeChecklist(
                    api: env.apiClient,
                    visitId: visitId,
                    checklistId: checklistId
                )
            },
            onAssignTemplate: { templateId in
                await viewModel.assignChecklistTemplate(
                    api: env.apiClient,
                    visitId: visitId,
                    templateId: templateId
                )
            }
        )
    }

    @ViewBuilder private func visitDetails(_ visit: VisitDetailDTO, subtotal: Double, discountTotal: Double, total: Double, canEditSchedule: Bool) -> some View {
        VisitCustomerInfoSection(
            visit: visit,
            voice: env.voice,
            customerHistory: viewModel.customerHistory
        )

        if branding.maintenancePlansEnabled, let role = env.auth.user?.role, UserRoles.canViewMaintenancePlans(role) {
            VisitMaintenanceSection(
                visitId: visitId,
                userRole: role,
                onUpdated: {
                    await viewModel.load(
                        api: env.apiClient,
                        visitId: visitId,
                        offlineSync: env.offlineSync
                    )
                }
            )
        }

        if branding.isHolidayCompany { HolidayVisitPlanSection(metadata: visit.designExportMetadata) }

        VisitEstimatesSection(
            visit: visit,
            visitId: visitId
        ) {
            await reloadVisit()
        }

        LineItemsSummarySection(
            owner: .visit(id: visitId),
            items: visit.lineItems ?? [],
            discounts: visit.discounts ?? [],
            // Live from line items — visit.subtotal/total can lag after edits.
            subtotal: subtotal,
            discountTotal: discountTotal,
            total: total,
            onUpdated: { await reloadVisit() }
        )

        VisitNotesSection(
            notes: visit.notes ?? [],
            newNote: $newNote,
            onAdd: {
                let text = newNote
                await viewModel.addNote(
                    api: env.apiClient,
                    visitId: visitId,
                    body: text,
                    offlineSync: env.offlineSync,
                    author: env.auth.user.map {
                        NamedColor(id: $0.id, name: $0.name, color: nil, photoUrl: nil)
                    }
                )
                newNote = ""
            },
            onUpdate: { noteId, body in
                try await viewModel.updateNote(
                    api: env.apiClient, visitId: visitId, noteId: noteId,
                    body: body, offlineSync: env.offlineSync
                )
            },
            onDelete: { noteId in
                try await viewModel.deleteNote(
                    api: env.apiClient, visitId: visitId, noteId: noteId,
                    offlineSync: env.offlineSync
                )
            }
        )

        VisitAttachmentsSection(visitId: visitId)

        if branding.irrigationEnabled && visit.hasInstallPlan {
            VisitInstallPlanSection(visit: visit)
        }

        VisitScheduleEditSection(
            visit: visit,
            canEdit: canEditSchedule,
            onSaved: { await reloadVisit() }
        )
    }

    private func workSummarySection(_ visit: VisitDetailDTO) -> some View {
        let binding = Binding<String>(get: { viewModel.workSummaryDraft ?? visit.workSummary ?? "" }, set: { viewModel.workSummaryDraft = $0 })
        return VisitWorkSummarySection(text: binding, isSaving: viewModel.savingSummary, error: viewModel.summaryError)
    }

    private func handleTimeEvent(
        _ type: String,
        visit: VisitDetailDTO,
        total: Double,
        paymentSummary: VisitPaymentSummary,
        notifyCustomer: Bool? = nil
    ) async {
        var location: (lat: Double, lng: Double)?
        if type == "EN_ROUTE" {
            if let loc = await env.location.awaitLocation(timeout: 12) {
                location = (loc.coordinate.latitude, loc.coordinate.longitude)
            } else {
                viewModel.actionMessage = "On my way without GPS — ETA may be less accurate"
            }
        }
        if type == "FINISH" {
            let summary = (viewModel.workSummaryDraft ?? viewModel.visit?.workSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if summary.isEmpty {
                finishValidationMessage = "Add a summary of work before completing the visit. Your summary saves automatically."
                return
            }
            guard await viewModel.flushWorkSummary(api: env.apiClient, visitId: visitId, offlineSync: env.offlineSync) else {
                finishValidationMessage = "The work summary could not be saved. Please try finishing again."; return
            }
            let incompleteRequired = viewModel.checklists.contains { checklist in
                (checklist.requiredForCompletion == true) && checklist.completedAt == nil
            }
            if incompleteRequired {
                finishValidationMessage = "Complete the required checklists before finishing."
                return
            }
        }

        if type == "FINISH", notifyCustomer == nil {
            finishNotificationChoice = { notify in
                Task { await handleTimeEvent(type, visit: visit, total: total, paymentSummary: paymentSummary, notifyCustomer: notify) }
            }
            return
        }

        if type == "FINISH" {
            reportNotify = notifyCustomer
            do {
                let review: VisitMaterialReview = try await env.apiClient.get(path: APIPath.visit(visitId) + "/cost-report")
                pendingBilling = !(visit.lineItems ?? []).isEmpty && paymentSummary.hasBalanceDue ? (paymentSummary.balanceDue ?? total) : nil
                materialReview = review
            } catch {
                finishValidationMessage = "Unable to load materials. Please try again."
            }
            return
        }

        await viewModel.postTimeEvent(
            api: env.apiClient,
            visitId: visitId,
            type: type,
            location: location,
            notifyCustomer: notifyCustomer
        )
        syncLiveTracking()
    }

    private func syncLiveTracking() {
        if viewModel.visit?.status == "EN_ROUTE" {
            env.enRouteLocation.start(visitId: visitId, startedAt: VisitTimeTrackingLogic.latestEvent(in: viewModel.timeEvents, type: "EN_ROUTE").flatMap { APIDateFormatting.parse($0.occurredAt) })
        } else {
            env.enRouteLocation.stop()
        }
    }

    private func sendInvoiceAfterFinish() async {
        struct Body: Encodable { let send: Bool }
        do {
            let _: VisitInvoiceResponse = try await env.apiClient.post(
                path: APIPath.visitInvoice(visitId),
                body: Body(send: true)
            )
            viewModel.actionMessage = "Invoice sent to customer"
            await reloadVisit()
        } catch {
            viewModel.actionMessage = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func formattedJobAddress(_ visit: VisitDetailDTO) -> String? {
        AppleMapsURL.formattedAddress(for: visit)
    }
}

private struct FinishNotificationPrompt: ViewModifier {
    @Binding var choice: ((Bool) -> Void)?
    func body(content: Content) -> some View {
        content.alert("Notify customer?", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } })) {
            Button("Finish and notify") { respond(true) }
            Button("Finish without notifying") { respond(false) }
            Button("Cancel", role: .cancel) { choice = nil }
        } message: { Text("Send the customer a notification that this job is finished?") }
    }
    private func respond(_ notify: Bool) {
        let action = choice
        choice = nil
        action?(notify)
    }
}

struct VisitMaterialReview: Codable, Identifiable {
    var id: String { version }
    let version: String
    let parts: [Part]
    struct Part: Codable, Identifiable {
        let id: String
        let name: String
        var quantity: Double
    }
    struct Submission: Encodable {
        let version: String
        let items: [Part]
        let confirmed = true
    }
}

private struct VisitMaterialsSheet: View {
    let review: VisitMaterialReview
    let submit: (VisitMaterialReview.Submission) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [VisitMaterialReview.Part]
    @State private var search = ""
    @State private var busy = false
    @State private var failed = false

    init(review: VisitMaterialReview, submit: @escaping (VisitMaterialReview.Submission) async -> Bool) {
        self.review = review
        self.submit = submit
        _rows = State(initialValue: review.parts.filter { $0.quantity > 0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Materials used · labor tracked automatically") {
                    ForEach($rows) { $part in
                        VStack(alignment: .leading) {
                            Text(part.name)
                            let expected = review.parts.first { $0.id == part.id }?.quantity ?? 0
                            Text("Expected \(expected.formatted())").font(.caption)
                            HStack {
                                TextField("Used", value: $part.quantity, format: .number)
                                    .keyboardType(.decimalPad)
                                Stepper("Used", value: $part.quantity, in: 0...100000).labelsHidden()
                                Button("Remove", role: .destructive) {
                                    let key = part.id
                                    rows.removeAll { $0.id == key }
                                }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
                Section("Add material") {
                    TextField("Search parts or SKU", text: $search)
                    if !search.isEmpty {
                        ForEach(review.parts.filter { option in
                            option.name.localizedCaseInsensitiveContains(search) && !rows.contains { $0.id == option.id }
                        }) { option in
                            Button("+ " + option.name) {
                                var added = option
                                added.quantity = 1
                                rows.append(added)
                                search = ""
                            }
                        }
                    }
                }
                if failed { Text("Could not finish. Check quantities or reopen the report to refresh.").foregroundStyle(.red) }
                Button(rows.contains { $0.quantity > 0 } ? "Submit report and finish" : "Confirm no materials and finish") {
                    busy = true
                    let data = VisitMaterialReview.Submission(version: review.version, items: rows.filter { $0.quantity > 0 })
                    Task {
                        if await submit(data) { dismiss() } else { failed = true }
                        busy = false
                    }
                }.disabled(rows.contains { $0.quantity < 0 || $0.quantity > 100000 })
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle("Visit cost report")
            .toolbar { Button("Cancel") { dismiss() }.disabled(busy) }
        }
    }
}

private struct InstallationTaskCard: View {
    let visitId: String
    let status: String
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.scenePhase) private var phase
    @State private var data: Payload?
    @State private var busy = false
    @State private var crew = 1
    @State private var error: String?
    @State private var offline = false
    @State private var loaded = Date()
    @State private var sequence = 0

    private struct Step: Decodable, Identifiable {
        let id: String
        let label: String
        let expectedSeconds: Double
        let actualSeconds: Double?
        let running: Bool
        let done: Bool
        let crew: Int
    }
    private struct Job: Decodable {
        let tasks: [Step]
        let current: String?
        let version: Int
        let complete: Bool
        let canControl: Bool
    }
    private struct Report: Decodable {
        let rateCents: Double
        let expected: Double?
        let actual: Double?
        let material: Double?
        let used: Double?
        let total: Double?
        let spent: Double?
        let jobExpected: Double?
        let jobActual: Double?
        let payrollCents: Double?
    }
    private struct Payload: Decodable { let job: Job?; let report: Report? }
    private struct Change: Encodable { let version: Int; let action: String; let task: String; let crew: Int? }
    private struct Saved: Decodable { let ok: Bool }
    private var path: String { APIPath.visit(visitId) + "/installation" }

    var body: some View {
        VStack(alignment: .leading) {
            if let job = data?.job {
                StormCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Installation checklist").font(.headline)
                            Spacer()
                            Button("Refresh") { Task { await load() } }
                        }
                        if let error { Text(error).font(.caption).foregroundStyle(.red) }
                        if let step = job.tasks.first(where: { $0.id == job.current }) {
                            controls(job, step)
                        } else {
                            Label("All steps complete", systemImage: "checkmark.circle.fill")
                        }
                        Text("Planned / worked · man-hours").font(.caption).foregroundStyle(.secondary)
                        ForEach(job.tasks.filter { $0.id != "estimate" }) { step in
                            HStack {
                                Image(systemName: step.done ? "checkmark.circle.fill" : (step.running ? "timer" : "circle"))
                                Text(step.label).font(.subheadline)
                                Spacer()
                                if step.running {
                                    TimelineView(.periodic(from: .now, by: 1)) { context in
                                        values(step, asOf: context.date)
                                    }
                                } else { values(step, asOf: loaded) }
                            }
                        }
                        if let report = data?.report {
                            Divider()
                            Text("Budget / actual").font(.headline)
                            comparison("Crew labor", report.expected, report.actual)
                            comparison("Materials", report.material, report.used)
                            comparison("Field cost", report.total, report.spent)
                            if let office = job.tasks.first(where: { $0.id == "estimate" }) {
                                comparison("Estimate visit", office.expectedSeconds / 3600 * report.rateCents, office.actualSeconds.map { $0 / 3600 * report.rateCents })
                                Text("Estimator · " + hours(office.expectedSeconds) + " / " + hours(office.actualSeconds)).font(.caption)
                            }
                            comparison("Job cost", report.jobExpected, report.jobActual)
                            Text("Labor at \(money(report.rateCents))/hr · Recorded visit payroll \(money(report.payrollCents))").font(.caption)
                            Text("— means data is pending or unavailable.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if offline {
                Button("Reconnect to check installation tasks") { Task { await load() } }
            }
        }
        .task(id: status) {
            await load()
            while !Task.isCancelled && data?.job?.complete == false {
                do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { break }
                if phase == .active && !busy { await load() }
            }
        }
        .onChange(of: phase) { _, value in
            if value == .active { Task { await load() } }
        }
    }

    @ViewBuilder
    private func controls(_ job: Job, _ step: Step) -> some View {
        Text(step.label).font(.headline)
        if status != "IN_PROGRESS" {
            Text("Start or resume the visit first.").font(.caption)
        } else if step.running && !job.canControl {
            Text("Timing \(step.crew) people · Crew lead controls this step.")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Stepper("People working · \(crew)", value: $crew, in: 1...100)
                if step.running {
                    if step.crew != crew {
                        Button("Apply size (currently \(step.crew))") { Task { await change(job, step, "resize") } }
                    }
                    HStack {
                        Button("Pause") { Task { await change(job, step, "pause") } }.buttonStyle(.bordered)
                        Button("✓ Complete step") { Task { await change(job, step, "complete") } }.buttonStyle(.borderedProminent)
                    }
                } else {
                    Button(step.crew > 0 ? "Resume" : "Start step") { Task { await change(job, step, "start") } }
                        .buttonStyle(.borderedProminent)
                }
            }.disabled(busy || offline)
        }
    }

    private func values(_ step: Step, asOf date: Date) -> some View {
        let elapsed = step.running ? max(0, date.timeIntervalSince(loaded)) * Double(step.crew) : 0
        let actual = step.actualSeconds.map { $0 + elapsed }
        return VStack(alignment: .trailing) {
            Text(hours(step.expectedSeconds) + " / " + hours(actual))
            if let rate = data?.report?.rateCents {
                Text(money(rate * step.expectedSeconds / 3600) + " / " + money(actual.map { $0 * rate / 3600 }))
                    .foregroundStyle(.secondary)
            }
        }.font(.caption.monospacedDigit())
    }
    private func comparison(_ title: String, _ a: Double?, _ b: Double?) -> some View {
        HStack { Text(title); Spacer(); Text(money(a) + " / " + money(b)).monospacedDigit() }.font(.caption)
    }
    private func money(_ n: Double?) -> String { n.map { ($0 / 100).formatted(.currency(code: "USD")) } ?? "—" }
    private func hours(_ seconds: Double?) -> String { seconds.map { String(format: "%.2f h", $0 / 3600) } ?? "—" }

    @MainActor
    private func load() async {
        sequence += 1
        let seq = sequence
        do {
            let result: Payload = try await env.apiClient.get(path: path)
            guard seq == sequence else { return }
            if data?.job?.version != result.job?.version {
                crew = result.job?.tasks.last(where: { $0.crew > 0 })?.crew ?? 1
            }
            data = result
            loaded = Date()
            offline = false
        } catch {
            if seq == sequence && !Task.isCancelled { offline = true }
        }
    }

    @MainActor
    private func change(_ job: Job, _ step: Step, _ action: String) async {
        guard !busy else { return }
        busy = true
        error = nil
        let input = Change(version: job.version, action: action, task: step.id, crew: ["start","resize"].contains(action) ? crew : nil)
        do {
            let _: Saved = try await env.apiClient.post(path: path, body: input)
        } catch { self.error = (error as? APIError)?.message ?? "Change unconfirmed. Check the refreshed timer." }
        await load()
        busy = false
    }
}
