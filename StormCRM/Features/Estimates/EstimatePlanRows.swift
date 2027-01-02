import SwiftUI

private struct PlanChoices: Decodable {
    let plans: [MaintenancePlanTemplateDTO]
    let offer: EstimatePlanLine?
}

extension EstimatePlanLine {
    @MainActor static func load(id: String, env: AppEnvironment) async throws -> EstimatePlanLine? {
        guard let role = env.auth.user?.role, UserRoles.canViewMaintenancePlans(role),
              env.branding.maintenancePlansEnabled else { return nil }
        let result: PlanChoices = try await env.apiClient.get(path: APIPath.estimatePlan(id))
        try Task.checkCancellation()
        return result.offer
    }
}

struct EstimatePlanItemRow: View {
    let plan: EstimatePlanLine
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(plan.name).font(.subheadline.weight(.medium))
                HStack {
                    Label(plan.badge, systemImage: plan.period.isEmpty ? "calendar" : "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(StormTheme.sky)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(StormTheme.sky.opacity(0.10), in: Capsule())
                    Text(plan.zones == 1 ? "1 zone" : "\(plan.zones) zones")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Text(plan.price).font(.subheadline.weight(.medium)).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

struct EstimatePlanTotal: View {
    let plan: EstimatePlanLine
    var body: some View {
        HStack {
            Text(plan.totalLabel)
            Spacer()
            Text(plan.price).monospacedDigit().fixedSize()
        }.font(.subheadline.weight(.semibold))
    }
}

struct EstimatePlanRows: View {
    let owner: LineItemsOwner
    var optionId: String? = nil
    var loadedEstimate: EstimateDetailDTO? = nil
    var onPlanChanged: (EstimatePlanLine?) -> Void = { _ in }
    var beforeLaunch: () async -> Void = {}
    var onReturn: () -> Void = {}
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var branding: CompanyBranding
    @ObservedObject private var network = NetworkReachability.shared
    @State private var estimate: EstimateDetailDTO?
    @State private var choices: PlanChoices?
    @State private var zones = 8
    @State private var selectedPlan: MaintenancePlanTemplateDTO?
    @State private var installation: InstallationLaunch?
    @State private var error: String?
    @State private var saving = false
    @State private var retry = 0
    @State private var loading = true

    private var hasRecommendations: Bool {
        option?.canDesignInstallation == true || (showPlans && choices?.offer != nil) ||
        (canOffer && choices?.plans.isEmpty == false) || error != nil
    }

    private var option: EstimateOptionDTO? {
        guard case .estimate(_, let selected) = owner, let estimate else { return nil }
        let target = optionId ?? selected ?? estimate.selectedOptionId ?? (estimate.options.count == 1 ? estimate.options.first?.id : nil)
        return estimate.options.first { $0.id == target }
    }

    private var showPlans: Bool {
        guard let role = env.auth.user?.role else { return false }
        return branding.maintenancePlansEnabled && UserRoles.canViewMaintenancePlans(role)
    }

    private var canOffer: Bool {
        guard let role = env.auth.user?.role, let estimate else { return false }
        return showPlans && role != "MARKETER" && !estimate.isApproved && estimate.employeeApproval == nil &&
            estimate.signatureBlobUrl == nil && ["DRAFT", "SENT"].contains(estimate.status)
    }

    var body: some View {
        if case .estimate(let id, _) = owner, network.isOnline || installation != nil {
            let path = APIPath.estimatePlan(id)
            Section {
                if loading && !hasRecommendations { ProgressView() }
                if let option, option.canDesignInstallation {
                    Button {
                        Task { await launch(id, option.id) }
                    } label: {
                        HStack {
                            Label("Full Installation", systemImage: "sprinkler.and.droplets")
                            Spacer()
                            Text(option.displayNumber).font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "arrow.up.forward.square")
                        }
                    }
                    .fullScreenCover(item: $installation, onDismiss: onReturn) { link in
                        InstallationDesigner(link: link)
                    }
                }
                if showPlans, let offer = choices?.offer {
                    if loadedEstimate == nil { EstimatePlanItemRow(plan: offer) }
                    if canOffer {
                        Button("Remove service plan", role: .destructive) {
                            Task { await save(path, nil, nil) }
                        }
                    }
                }
                if canOffer, let plans = choices?.plans, !plans.isEmpty {
                    Stepper(value: $zones, in: 1...10000) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Service plans").font(.headline)
                            Text("\(zones) property zones").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(plans) { plan in
                        Button {
                            selectedPlan = plan
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(plan.name, systemImage: "calendar.badge.plus").font(.headline)
                                HStack {
                                    Text("\(plan.payment(plan.annual(zones), "MONTHLY"))/mo equivalent")
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(choices?.offer == nil ? "Add plan" : "Replace plan")
                                }.font(.subheadline)
                            }.padding(.vertical, 4)
                        }
                    }
                }
                if saving { ProgressView() }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                    Button("Refresh") { retry += 1 }
                }
            } header: {
                if hasRecommendations { Text("Recommended") }
            }
            .disabled(saving || loading)
            .confirmationDialog(selectedPlan?.name ?? "Service plan", isPresented: Binding(
                get: { selectedPlan != nil }, set: { if !$0 { selectedPlan = nil } }
            ), titleVisibility: .visible, presenting: selectedPlan) { plan in
                ForEach(plan.allowedBillingFrequencies.sorted { $0 == "MONTHLY" && $1 != "MONTHLY" }, id: \.self) { frequency in
                    Button("\(choices?.offer == nil ? "Add" : "Replace") · \(plan.payment(plan.annual(zones), frequency)) \(ServicePlanFormatting.billingFrequencyLabel(frequency))") {
                        Task { await save(path, plan.id, frequency) }
                    }
                }
            } message: { _ in
                Text("\(zones) zones · Billed separately across all options")
            }
            .task(id: "\(id)-\(showPlans)-\(retry)") { await load(id, path) }
        }
    }

    private func load(_ id: String, _ path: String) async {
        error = nil
        loading = true
        defer { loading = false }
        do {
            if let loadedEstimate, retry == 0 { estimate = loadedEstimate }
            else { estimate = try await env.apiClient.get(path: APIPath.estimate(id)) }
            guard showPlans else { choices = nil; onPlanChanged(nil); return }
            let next: PlanChoices = try await env.apiClient.get(path: path)
            try Task.checkCancellation()
            choices = next
            onPlanChanged(next.offer)
            zones = EstimateRecommendation.zones(offer: next.offer?.zones, design: option?.installationQuote?.zones)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func launch(_ estimateId: String, _ optionId: String) async {
        struct Target: Encodable { let estimateId: String; let optionId: String }
        guard !saving else { return }
        saving = true
        defer { saving = false }
        await beforeLaunch()
        do {
            let link: InstallationLaunch = try await env.apiClient.post(
                path: "/api/estimates/installation", body: Target(estimateId: estimateId, optionId: optionId))
            guard link.valid else { throw APIError.server("Unexpected Sprinkler Designer destination.") }
            error = nil
            installation = link
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ path: String, _ id: String?, _ frequency: String?) async {
        struct Selection: Encodable {
            let id: String?
            let frequency: String?
            let zones: Int
            let remove: Bool
        }
        struct Saved: Decodable { let ok: Bool }
        guard !saving, canOffer else { return }
        saving = true
        defer { saving = false }
        do {
            let response: Saved = try await env.apiClient.post(path: path, body: Selection(
                id: id, frequency: frequency, zones: zones, remove: id == nil))
            guard response.ok else { throw APIError.server("Plan could not be saved.") }
            if loadedEstimate == nil { onReturn() }
            else {
                choices = try await env.apiClient.get(path: path)
                onPlanChanged(choices?.offer)
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
