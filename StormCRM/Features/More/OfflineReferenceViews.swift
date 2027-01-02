import SwiftUI

struct SavedPriceBookView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var items: [PriceBookItemDTO] = []
    @State private var search = ""
    @State private var type = "SERVICE"
    @State private var loading = true

    var body: some View {
        List {
            Picker("Type", selection: $type) {
                Text("Services").tag("SERVICE")
                Text("Materials").tag("MATERIAL")
            }.pickerStyle(.segmented)
            if loading { ProgressView() }
            else if items.isEmpty { Text(search.isEmpty ? "No saved items" : "No matches") }
            ForEach(items) { item in
                DisclosureGroup {
                    if let category = item.displayCategoryName { LabeledContent("Category", value: category) }
                    if let sku = item.sku, !sku.isEmpty { LabeledContent("SKU", value: sku) }
                    if let unit = item.unit { LabeledContent("Unit", value: unit) }
                    if let description = item.description { Text(description).font(.subheadline) }
                } label: {
                    LabeledContent(item.name, value: ServicePlanFormatting.currency(item.resolvedUnitPrice))
                }
            }
        }
        .navigationTitle("Price Book")
        .searchable(text: $search)
        .task(id: type + search) {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(180)) }
            guard !Task.isCancelled else { return }
            let result: [PriceBookItemDTO]? = try? await env.apiClient.reference(path: APIPath.priceBookItems,
                query: [URLQueryItem(name: "type", value: type), URLQueryItem(name: "q", value: search)])
            guard !Task.isCancelled else { return }
            items = result ?? []
            loading = false
        }
    }
}

struct PlanCatalogView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var templates: [MaintenancePlanTemplateDTO] = []
    @State private var loading = true
    var body: some View {
        List {
            if loading { ProgressView() }
            else if templates.isEmpty { Text("No available plans") }
            ForEach(templates) { template in
                Section(template.name) {
                    if let description = template.description, !description.isEmpty { Text(description) }
                    LabeledContent("Base price", value: ServicePlanFormatting.currency(template.basePrice))
                    LabeledContent("Included zones", value: String(template.includedZones))
                    LabeledContent("Per extra zone", value: ServicePlanFormatting.currency(template.extraZonePrice))
                    LabeledContent("Years", value: String(template.durationYears))
                }
            }
        }
        .navigationTitle("Maintenance Plans")
        .task {
            let result: MaintenancePlanTemplatesResponse? = try? await env.apiClient.reference(path: APIPath.maintenancePlanTemplates)
            templates = result?.templates ?? []
            loading = false
        }
    }
}
