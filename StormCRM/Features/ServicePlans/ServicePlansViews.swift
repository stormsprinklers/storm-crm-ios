import SwiftUI

enum ServicePlanStatusStyle {
    static func badgeStyle(for status: String) -> StormBadge.Style {
        switch status {
        case "ACTIVE", "PENDING_RENEWAL":
            return .success
        case "DRAFT", "SENT":
            return .accent
        case "EXPIRING_SOON", "CANCELLED", "EXPIRED":
            return .warning
        default:
            return .neutral
        }
    }
}

struct CustomerServicePlansSection: View {
    @EnvironmentObject private var env: AppEnvironment
    let customerId: String
    let properties: [CustomerPropertyDTO]
    let userRole: String

    @State private var enrollments: [MaintenanceEnrollmentDTO] = []
    @State private var isLoading = false
    @State private var error: String?
    @State private var showEnroll = false
    @State private var detailEnrollmentId: String?

    @ObservedObject private var network = NetworkReachability.shared
    private var canEnroll: Bool { network.isOnline && UserRoles.canStartEnrollment(userRole) }
    @EnvironmentObject private var branding: CompanyBranding
    private var canView: Bool { branding.maintenancePlansEnabled && UserRoles.canViewMaintenancePlans(userRole) }
    private var activePlans: [MaintenanceEnrollmentDTO] {
        enrollments.filter(\.isActivePlan)
    }

    var body: some View {
        Group {
            if canView {
                StormCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            StormSectionHeader(title: "Service plans", systemImage: "shield.lefthalf.filled")
                            Spacer()
                            if canEnroll {
                                Button("Enroll") { showEnroll = true }
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(StormTheme.coral)
                            }
                        }

                        if !isLoading, error == nil, activePlans.isEmpty && enrollments.filter({ $0.canAccept }).isEmpty {
                            Text("Not on a service plan")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        if let error {
                            Text(error).font(.caption).foregroundStyle(.red)
                        }

                        if isLoading && enrollments.isEmpty {
                            ProgressView()
                        } else {
                            ForEach(enrollments) { enrollment in
                                Button {
                                    detailEnrollmentId = enrollment.id
                                } label: {
                                    EnrollmentRow(enrollment: enrollment)
                                }
                                .buttonStyle(.plain)
                                if enrollment.id != enrollments.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                }
                .sheet(isPresented: $showEnroll) {
                    NavigationStack {
                        EnrollServicePlanView(
                            customerId: customerId,
                            properties: properties
                        ) { enrollmentId in
                            if userRole != "TECH" {
                                showEnroll = false
                                detailEnrollmentId = enrollmentId
                            }
                            Task { await load() }
                        }
                    }
                }
                .sheet(isPresented: Binding(
                    get: { detailEnrollmentId != nil },
                    set: { if !$0 { detailEnrollmentId = nil } }
                )) {
                    if let enrollmentId = detailEnrollmentId {
                        NavigationStack {
                            ServicePlanEnrollmentDetailView(
                                enrollmentId: enrollmentId,
                                userRole: userRole,
                                onUpdated: { Task { await load() } }
                            )
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Done") { detailEnrollmentId = nil }
                                }
                            }
                        }
                    }
                }
                .task { await load() }
            }
        }
    }

    private func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let response: MaintenanceEnrollmentsListResponse = try await env.apiClient.reference(
                path: APIPath.maintenancePlanEnrollments,
                query: [URLQueryItem(name: "customerId", value: customerId)]
            )
            enrollments = response.enrollments
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

struct EnrollmentRow: View {
    let enrollment: MaintenanceEnrollmentDTO

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(enrollment.template.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StormTheme.navy)
                Text(enrollment.property.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(ServicePlanFormatting.billingFrequencyLabel(enrollment.billingFrequency)) · \(ServicePlanFormatting.currency(enrollment.template.basePrice))/yr")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if enrollment.canAccept {
                    Text("Pending activation")
                        .font(.caption2)
                        .foregroundStyle(StormTheme.coral)
                }
            }
            Spacer()
            StormBadge(
                text: ServicePlanFormatting.statusLabel(enrollment.status),
                style: ServicePlanStatusStyle.badgeStyle(for: enrollment.status)
            )
        }
        .padding(.vertical, 2)
    }
}

struct EnrollServicePlanView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let customerId: String
    let properties: [CustomerPropertyDTO]
    var defaultPropertyId: String?
    let onEnrolled: (String) -> Void
    @State private var reviewID: String?
    private var fieldSale: Bool { env.auth.user?.role == "TECH" }

    @State private var templates: [MaintenancePlanTemplateDTO] = []
    @State private var propertyId = ""
    @State private var zones = 8
    @State private var templateId = ""
    @State private var billingFrequency = "ANNUAL"
    @State private var startDate = Date()
    @State private var autoRenew = true
    @State private var selectedAddonIds: Set<String> = []
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var error: String?
    @State private var cardSetupURL: URL?

    private var selectedTemplate: MaintenancePlanTemplateDTO? {
        templates.first { $0.id == templateId }
    }

    var body: some View {
        Form {
            Section("Property") {
                if properties.isEmpty {
                    Text("No properties")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Property", selection: $propertyId) {
                        ForEach(properties) { property in
                            Text(property.name).tag(property.id)
                        }
                    }
                }
            }

            Section("Plan") {
                if templates.isEmpty && !isLoading {
                    Text("No active plans")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Plan option", selection: $templateId) {
                        Text("Select plan").tag("")
                        ForEach(templates) { template in
                            Text("\(template.name) — \(ServicePlanFormatting.currency(template.basePrice))/yr")
                                .tag(template.id)
                        }
                    }
                }

                if let template = selectedTemplate {
                    if let description = template.description, !description.isEmpty {
                        Text(description).font(.caption).foregroundStyle(.secondary)
                    }
                    if let benefits = template.benefits, !benefits.isEmpty {
                        ForEach(benefits, id: \.self) { benefit in
                            Label(benefit, systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(StormTheme.success)
                        }
                    }
                }
            }

            if let plan = selectedTemplate {
                Section("Billing") {
                    Stepper("Zones: \(zones)", value: $zones, in: 1...10000)
                    let annual = plan.annual(zones) + plan.activeAddons.filter { selectedAddonIds.contains($0.id) }.reduce(0.0) { $0 + $1.price }
                    Picker("Frequency", selection: $billingFrequency) {
                        ForEach(selectedTemplate?.allowedBillingFrequencies ?? ["ANNUAL"], id: \.self) { freq in
                            Text(ServicePlanFormatting.billingFrequencyLabel(freq) + " · " + plan.payment(annual, freq)).tag(freq)
                        }
                    }
                    if fieldSale {
                        LabeledContent("Starts", value: "On payment")
                    } else {
                        DatePicker("Start date", selection: $startDate, displayedComponents: .date)
                        Toggle("Auto-renew", isOn: $autoRenew)
                    }
                }

                if let addons = selectedTemplate?.activeAddons, !addons.isEmpty {
                    Section("Add-ons") {
                        ForEach(addons) { addon in
                            Toggle(isOn: Binding(
                                get: { selectedAddonIds.contains(addon.id) },
                                set: { checked in
                                    if checked { selectedAddonIds.insert(addon.id) }
                                    else { selectedAddonIds.remove(addon.id) }
                                }
                            )) {
                                VStack(alignment: .leading) {
                                    Text(addon.name)
                                    Text("+\(ServicePlanFormatting.currency(addon.price))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            if let error {
                Section {
                    Text(error).foregroundStyle(.red).font(.caption)
                    if cardSetupURL != nil {
                        Button("Add card on file") {
                            if let url = cardSetupURL { openURL(url) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Enroll in plan")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(fieldSale ? "Review" : "Create") { Task { await submit() } }
                    .disabled(isSaving || propertyId.isEmpty || templateId.isEmpty || properties.isEmpty)
            }
        }
        .navigationDestination(item: $reviewID) { id in
            ServicePlanEnrollmentDetailView(enrollmentId: id, userRole: "TECH", onUpdated: { onEnrolled(id) })
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .task { await loadTemplates() }
        .onChange(of: templateId) { _, newValue in
            guard let template = templates.first(where: { $0.id == newValue }) else { return }
            billingFrequency = template.allowedBillingFrequencies.contains("MONTHLY") ? "MONTHLY" : (template.allowedBillingFrequencies.first ?? "ANNUAL")
            zones = max(1, template.includedZones)
            autoRenew = template.autoRenewDefault
            selectedAddonIds = []
        }
    }

    private func loadTemplates() async {
        isLoading = true
        defer { isLoading = false }
        propertyId = defaultPropertyId
            ?? properties.first(where: { $0.isPrimary == true })?.id
            ?? properties.first?.id
            ?? ""
        do {
            let response: MaintenancePlanTemplatesResponse = try await env.apiClient.reference(
                path: APIPath.maintenancePlanTemplates
            )
            templates = response.templates.filter(\.active)
            if templateId.isEmpty {
                templateId = templates.first?.id ?? ""
            }
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func submit() async {
        isSaving = true
        error = nil
        cardSetupURL = nil
        defer { isSaving = false }
        let body = CreateMaintenanceEnrollmentBody(
            customerId: customerId,
            propertyId: propertyId,
            zoneCount: zones,
            templateId: templateId,
            billingFrequency: billingFrequency,
            startDate: APIDateFormatting.queryString(from: startDate),
            autoRenew: autoRenew,
            selectedAddonIds: Array(selectedAddonIds)
        )
        do {
            let enrollment: MaintenanceEnrollmentDTO = try await env.apiClient.post(
                path: APIPath.maintenancePlanEnrollments,
                body: body
            )
            onEnrolled(enrollment.id)
            if fieldSale { reviewID = enrollment.id } else { dismiss() }
        } catch let apiError as APIError {
            if case .cardRequired(let message, let setupUrl) = apiError {
                error = message
                cardSetupURL = URL(string: setupUrl)
                if let url = cardSetupURL { openURL(url) }
            } else {
                self.error = apiError.message
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ServicePlanEnrollmentDetailView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.openURL) private var openURL
    let enrollmentId: String
    let userRole: String
    let onUpdated: () -> Void

    @State private var enrollment: MaintenanceEnrollmentDTO?
    @State private var error: String?
    @State private var cardSetupURL: URL?
    @State private var isLoading = false
    @State private var signer = ""
    @State private var consent = false
    @State private var isActivating = false
    @State private var checkout: PlanCheckoutLink?

    @ObservedObject private var network = NetworkReachability.shared
    private var canManage: Bool { network.isOnline && UserRoles.canManageEnrollments(userRole) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let enrollment {
                    StormCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(enrollment.template.name)
                                        .font(.title3.weight(.semibold))
                                    Text("\(enrollment.customer.name) · \(enrollment.property.name)")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                StormBadge(
                                    text: ServicePlanFormatting.statusLabel(enrollment.status),
                                    style: ServicePlanStatusStyle.badgeStyle(for: enrollment.status)
                                )
                            }

                            LabeledContent("Billing") {
                                Text(ServicePlanFormatting.billingFrequencyLabel(enrollment.billingFrequency))
                            }
                            if enrollment.fieldRevision == nil {
                                LabeledContent("Annual price") {
                                    Text(ServicePlanFormatting.currency(enrollment.template.basePrice))
                                }
                                LabeledContent("Start date") {
                                    Text(APIDateFormatting.displayString(from: enrollment.startDate))
                                }
                            }
                            if let nextBilling = enrollment.nextBillingDate {
                                LabeledContent("Next billing") {
                                    Text(APIDateFormatting.displayString(from: nextBilling))
                                }
                            }
                            LabeledContent("Auto-renew") {
                                Text(enrollment.autoRenew ? "Yes" : "No")
                            }

                            if userRole == "TECH", enrollment.fieldRevision != nil, enrollment.status == "DRAFT" {
                                fieldAgreement(enrollment)
                            }
                            if canManage && enrollment.canAccept && enrollment.fieldCheckout != true {
                                if enrollment.agreementSignedAt == nil {
                                    Text(enrollment.template.termsText ?? enrollment.template.name)
                                    if let amount = enrollment.paymentAmount {
                                        Text(ServicePlanFormatting.currency(amount) + " · " + ServicePlanFormatting.billingFrequencyLabel(enrollment.billingFrequency))
                                    }
                                    Text(enrollment.autoRenew ? "Renews automatically" : "Does not renew automatically")
                                    TextField("Customer signature · full name", text: $signer)
                                    Toggle("I agree to the terms and authorize payments on my saved card", isOn: $consent)
                                }
                                Button(isActivating ? "Activating…" : "Accept & activate plan") {
                                    Task { await acceptEnrollment() }
                                }
                                .buttonStyle(StormPrimaryButtonStyle())
                                .disabled(isActivating || (enrollment.agreementSignedAt == nil && (!consent || signer.isEmpty)))
                            }
                        }
                    }

                    if let visits = enrollment.planVisits, !visits.isEmpty {
                        StormCard {
                            VStack(alignment: .leading, spacing: 8) {
                                StormSectionHeader(title: "Plan visits", systemImage: "calendar")
                                ForEach(visits) { visit in
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(visit.visitTemplate?.visitTitle ?? visit.visitTemplate?.name ?? "Maintenance visit")
                                                .font(.subheadline)
                                            Text(ServicePlanFormatting.monthYear(visit.dueMonth, visit.dueYear))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        StormBadge(text: visit.status.visitDisplayLabel)
                                    }
                                    if visit.id != visits.last?.id { Divider() }
                                }
                            }
                        }
                    }

                    if let periods = enrollment.billingPeriods, !periods.isEmpty {
                        StormCard {
                            VStack(alignment: .leading, spacing: 8) {
                                StormSectionHeader(title: "Billing", systemImage: "dollarsign.circle")
                                ForEach(periods) { period in
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text("\(APIDateFormatting.displayString(from: period.periodStart)) – \(APIDateFormatting.displayString(from: period.periodEnd))")
                                                .font(.caption)
                                            Text("Due \(APIDateFormatting.displayString(from: period.dueDate))")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        VStack(alignment: .trailing) {
                                            Text(ServicePlanFormatting.currency(period.amount))
                                                .font(.subheadline.weight(.medium))
                                            StormBadge(text: period.status)
                                        }
                                    }
                                    if period.id != periods.last?.id { Divider() }
                                }
                            }
                        }
                    }
                } else if isLoading {
                    ProgressView("Loading plan…")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }

                if let error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.red)
                        if cardSetupURL != nil {
                            Button("Add card on file") {
                                if let url = cardSetupURL { openURL(url) }
                            }
                            .buttonStyle(StormSecondaryButtonStyle())
                        }
                    }
                }
            }
            .padding()
        }
        .background(StormTheme.page.ignoresSafeArea())
        .navigationTitle("Service plan")
        .sheet(item: $checkout, onDismiss: {
            Task { await fieldPayment(checkOnly: true) }
        }) { link in
            SafariView(url: link.url).ignoresSafeArea()
        }
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let latest: MaintenanceEnrollmentDTO = try await env.apiClient.reference(path: APIPath.maintenancePlanEnrollment(enrollmentId))
            if latest.fieldRevision != enrollment?.fieldRevision {
                signer = ""
                consent = false
            }
            enrollment = latest
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    @ViewBuilder
    private func fieldAgreement(_ plan: MaintenanceEnrollmentDTO) -> some View {
        LabeledContent("Starts", value: "On payment")
        if let zones = plan.zoneCount { LabeledContent("Zones", value: String(zones)) }
        if let years = plan.durationYears {
            LabeledContent("Term", value: years == 1 ? "1 year" : "\(years) years")
        } else {
            LabeledContent("Term", value: "Until cancelled")
        }
        if let names = plan.addonNames, !names.isEmpty {
            LabeledContent("Add-ons", value: names.joined(separator: ", "))
        }
        if let days = plan.cancellationNoticeDays, days > 0 {
            LabeledContent("Cancellation notice", value: "\(days) days")
        }
        if let policy = plan.cancellationPolicy { LabeledContent("Cancellation fee", value: policy) }
        if let terms = plan.terms, let amount = plan.paymentAmount {
            Divider()
            Text("Customer agreement").font(.headline)
            Text(terms).font(.subheadline)
            LabeledContent("Due now", value: ServicePlanFormatting.currency(amount)).bold()
            if plan.fieldSigned != true {
                TextField("Customer signature · full name", text: $signer)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                Toggle(plan.billingFrequency == "MULTI_YEAR_UPFRONT"
                       ? "I sign this agreement and authorize the one-time payment."
                       : "I sign this agreement and authorize the recurring payments shown above.", isOn: $consent)
            } else {
                Label("Agreement signed", systemImage: "checkmark.circle")
            }
            Button(isActivating ? "Checking…" : "Continue to payment") {
                Task { await fieldPayment(checkOnly: false) }
            }
            .buttonStyle(StormPrimaryButtonStyle())
            .disabled(!network.isOnline || isActivating || (plan.fieldSigned != true &&
                (!consent || signer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
        } else {
            Text("Agreement unavailable. Refresh the plan.").foregroundStyle(.red)
        }
    }

    private func fieldPayment(checkOnly: Bool) async {
        guard !isActivating, userRole == "TECH", let revision = enrollment?.fieldRevision else { return }
        isActivating = true
        error = nil
        defer { isActivating = false }
        struct Request: Encodable {
            let checkOnly: Bool
            let revision: String
            let consent: Bool
            let signer: String
        }
        do {
            let result: PlanCheckoutResult = try await env.apiClient.post(
                path: APIPath.maintenancePlanCheckout(enrollmentId),
                body: Request(checkOnly: checkOnly, revision: revision, consent: consent, signer: checkOnly ? "" : signer))
            if result.active {
                await load()
                onUpdated()
            } else if !checkOnly, let url = result.checkoutURL {
                signer = ""
                consent = false
                checkout = PlanCheckoutLink(url: url)
            } else {
                await load()
                if enrollment?.isActivePlan != true { error = "Payment hasn’t been confirmed yet. Refresh or resume checkout." }
            }
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func acceptEnrollment() async {
        isActivating = true
        error = nil
        cardSetupURL = nil
        defer { isActivating = false }
        struct Body: Encodable {
            let signer: String
            let consent: Bool
            let mobileReturn: Bool
            let platform: String
        }
        do {
            enrollment = try await env.apiClient.post(
                path: APIPath.maintenancePlanEnrollmentAccept(enrollmentId),
                body: Body(signer: signer, consent: consent, mobileReturn: true, platform: "ios")
            )
            onUpdated()
        } catch let apiError as APIError {
            if case .cardRequired(let message, let setupUrl) = apiError {
                error = message
                cardSetupURL = URL(string: setupUrl)
                if let url = cardSetupURL { openURL(url) }
            } else {
                self.error = apiError.message
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
