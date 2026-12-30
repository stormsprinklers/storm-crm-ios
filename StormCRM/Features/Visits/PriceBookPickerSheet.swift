import SwiftUI
import WebKit

private enum PriceBookTypeFilter: String, CaseIterable, Identifiable {
    case service = "SERVICE"
    case material = "MATERIAL"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .service: return "Services"
        case .material: return "Materials"
        }
    }
}

struct PriceBookPickerSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var priceBookPins: PriceBookPinStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var quantities: PriceBookLineItemQuantities

    let owner: LineItemsOwner
    var optionId: String? = nil

    init(owner: LineItemsOwner, optionId: String? = nil) {
        self.owner = owner
        self.optionId = optionId
        _quantities = StateObject(wrappedValue: PriceBookLineItemQuantities(owner: owner, optionId: optionId))
    }

    @State private var search = ""
    @State private var typeFilter: PriceBookTypeFilter = .service
    @State private var categories: [PriceBookCategoryDTO] = []
    @State private var searchResults: [PriceBookItemDTO] = []
    @State private var isLoading = false
    @State private var error: String?

    private var isSearching: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if isSearching {
                    searchResultsList
                } else {
                    browseList
                }
            }
            .overlay {
                if isLoading && categories.isEmpty && !isSearching {
                    ProgressView()
                }
            }
            .navigationTitle("Price book")
            .searchable(text: $search, prompt: "Search services and materials")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                quantities.attach(api: env.apiClient)
                await quantities.loadExisting()
            }
            .task(id: typeFilter) {
                guard !isSearching else { return }
                await loadCategories()
            }
            .onChange(of: search) { _, newValue in
                Task { await loadSearch(query: newValue) }
            }
        }
        .environmentObject(quantities)
    }

    @ViewBuilder
    private var browseList: some View {
        List {
            if typeFilter == .service {
                EstimatePlanRows(owner: owner, optionId: optionId, onReturn: { dismiss() })
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if let qtyError = quantities.error {
                Text(qtyError).foregroundStyle(.red)
            }

            if !priceBookPins.items.isEmpty {
                Section("Pinned") {
                    ForEach(priceBookPins.items) { item in
                        PriceBookPickerRow(item: item) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                priceBookPins.toggle(item)
                            }
                        }
                    }
                }
            }

            Section {
                Picker("Type", selection: $typeFilter) {
                    ForEach(PriceBookTypeFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }

            if categories.isEmpty, !isLoading {
                Text("No categories yet.")
                    .foregroundStyle(.secondary)
            } else {
                Section(typeFilter.title) {
                    ForEach(categories) { category in
                        NavigationLink {
                            PriceBookCategoryBrowseView(
                                categoryId: category.id,
                                categoryName: category.name
                            )
                            .environmentObject(quantities)
                        } label: {
                            PriceBookCategoryRow(category: category)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private var searchResultsList: some View {
        List {
            if typeFilter == .service {
                EstimatePlanRows(owner: owner, optionId: optionId, onReturn: { dismiss() })
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }

            if searchResults.isEmpty, !isLoading {
                Text("No items found")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(groupedSearchResults, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            PriceBookPickerRow(item: item) {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    priceBookPins.toggle(item)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var groupedSearchResults: [(title: String, items: [PriceBookItemDTO])] {
        let grouped = Dictionary(grouping: searchResults) { item in
            item.displayCategoryName ?? "Other"
        }
        return grouped.keys.sorted().map { key in
            (title: key, items: grouped[key] ?? [])
        }
    }

    private func loadCategories() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            categories = try await env.apiClient.get(
                path: APIPath.priceBookCategories,
                query: [URLQueryItem(name: "type", value: typeFilter.rawValue)]
            )
        } catch {
            self.error = (error as? APIError)?.message
            categories = []
        }
    }

    private func loadSearch(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            error = nil
            return
        }

        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        guard search.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }

        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            searchResults = try await env.apiClient.get(
                path: APIPath.priceBookItems,
                query: [URLQueryItem(name: "q", value: trimmed)]
            )
        } catch {
            self.error = (error as? APIError)?.message
            searchResults = []
        }
    }
}

private struct PriceBookCategoryBrowseView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var priceBookPins: PriceBookPinStore
    @EnvironmentObject private var quantities: PriceBookLineItemQuantities

    let categoryId: String
    let categoryName: String

    @State private var childCategories: [PriceBookCategoryDTO] = []
    @State private var items: [PriceBookItemDTO] = []
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }

            if !childCategories.isEmpty {
                Section("Subcategories") {
                    ForEach(childCategories) { child in
                        NavigationLink {
                            PriceBookCategoryBrowseView(
                                categoryId: child.id,
                                categoryName: child.name
                            )
                        } label: {
                            PriceBookCategoryRow(category: child)
                        }
                    }
                }
            }

            if items.isEmpty, childCategories.isEmpty, !isLoading {
                Text("No items in this category.")
                    .foregroundStyle(.secondary)
            } else if !items.isEmpty {
                Section(categoryName) {
                    ForEach(items) { item in
                        PriceBookPickerRow(item: item) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                priceBookPins.toggle(item)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(categoryName)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if isLoading && items.isEmpty && childCategories.isEmpty {
                ProgressView()
            }
        }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }

        async let categoryRequest: PriceBookCategoryDetailDTO? = try? env.apiClient.get(
            path: APIPath.priceBookCategory(categoryId)
        )
        async let itemsRequest: [PriceBookItemDTO]? = try? env.apiClient.get(
            path: APIPath.priceBookItems,
            query: [URLQueryItem(name: "categoryId", value: categoryId)]
        )

        let loadedCategory = await categoryRequest
        let loadedItems = await itemsRequest

        if let loadedCategory {
            childCategories = loadedCategory.children ?? []
        } else {
            error = "Category could not be loaded"
            childCategories = []
        }

        items = loadedItems ?? []
        if loadedItems == nil, error == nil {
            error = "Items could not be loaded"
        }
    }
}

private struct PriceBookCategoryRow: View {
    let category: PriceBookCategoryDTO

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(category.name)
                    .font(.headline)
                    .foregroundStyle(StormTheme.navy)
                if let itemCount = category.itemCount, itemCount > 0 {
                    Text("\(itemCount) item\(itemCount == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let childCount = category.childCount, childCount > 0 {
                    Text("\(childCount) subcategor\(childCount == 1 ? "y" : "ies")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
    }
}

private struct PriceBookPickerRow: View {
    @EnvironmentObject private var priceBookPins: PriceBookPinStore
    @EnvironmentObject private var quantities: PriceBookLineItemQuantities

    let item: PriceBookItemDTO
    let onTogglePin: () -> Void

    var body: some View {
        let pinned = priceBookPins.isPinned(item.id)
        HStack(alignment: .center, spacing: 10) {
            Button {
                quantities.increment(item)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(StormTheme.navy)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 6) {
                        if let categoryName = item.displayCategoryName {
                            Text(categoryName)
                        }
                        Text(item.typeLabel)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    if let description = item.description, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Text(item.resolvedUnitPrice, format: .currency(code: "USD"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)

            PriceBookQuantityStepper(
                quantity: quantities.quantity(forBookId: item.id)
            ) {
                quantities.decrement(item)
            } onIncrement: {
                quantities.increment(item)
            }

            Button(action: onTogglePin) {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.body)
                    .foregroundStyle(pinned ? StormTheme.coral : .secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(pinned ? "Unpin item" : "Pin item")
        }
    }
}

struct EstimatePlanRows: View {
    let owner: LineItemsOwner
    var optionId: String? = nil
    var onReturn: () -> Void = {}
    @State private var installation: InstallationLaunch?
    @EnvironmentObject private var env: AppEnvironment
    @State private var result: Options?
    @State private var zones = 8
    @State private var error: String?
    @State private var saving = false
    struct Offer: Decodable {
        let name: String
        let amount: Double
        let frequency: String
        let zones: Int
    }
    struct Options: Decodable {
        let plans: [MaintenancePlanTemplateDTO]
        let offer: Offer?
    }
    struct Selection: Encodable {
        let id: String?
        let frequency: String?
        let zones: Int
        let remove: Bool
    }
    struct Saved: Decodable { let ok: Bool }
    var body: some View {
        if case .estimate(let id, let selected) = owner {
            let path = "/api/estimates/\(id)/plan"
            Section {
                if let error { Text(error).foregroundStyle(.red) }
                Button {
                    Task { await launch(id, optionId ?? selected) }
                } label: {
                    Label("Full Installation", systemImage: "sprinkler.and.droplets")
                }
                .fullScreenCover(item: $installation, onDismiss: onReturn) { link in
                    NavigationStack {
                        InstallationDesigner(link: link)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Return to Radar") { installation = nil }
                                }
                            }
                    }
                    .interactiveDismissDisabled()
                }
                if let offer = result?.offer {
                    Label("\(offer.name) · \(offer.zones) zones · \(ServicePlanFormatting.currency(offer.amount)) \(ServicePlanFormatting.billingFrequencyLabel(offer.frequency))", systemImage: "calendar.badge.checkmark")
                    Text("Billed separately across all options").font(.caption)
                    Button("Remove plan") { Task { await save(path, nil, nil) } }
                }
                if let plans = result?.plans, !plans.isEmpty {
                    Stepper("Property zones: \(zones)", value: $zones, in: 1...10000)
                    ForEach(plans) { plan in
                        let annual = plan.annual(zones)
                        Menu {
                            ForEach(plan.allowedBillingFrequencies.sorted { $0 == "MONTHLY" && $1 != "MONTHLY" }, id: \.self) { freq in
                                Button("\(ServicePlanFormatting.billingFrequencyLabel(freq)) · \(plan.payment(annual, freq))") {
                                    Task { await save(path, plan.id, freq) }
                                }
                            }
                        } label: {
                            Label("\(plan.name) · \(plan.payment(annual, "MONTHLY"))/mo equivalent", systemImage: "calendar.badge.plus")
                        }
                    }
                }
            }
            .disabled(saving)
            .task(id: path) { result = try? await env.apiClient.get(path: path) }
        }
    }
    private func launch(_ estimateId: String, _ optionId: String?) async {
        struct Target: Encodable { let estimateId: String; let optionId: String? }
        saving = true
        defer { saving = false }
        do {
            let link: InstallationLaunch = try await env.apiClient.post(
                path: "/api/estimates/installation",
                body: Target(estimateId: estimateId, optionId: optionId)
            )
            guard link.url.absoluteString == InstallationLaunch.endpoint,
                  link.ticket.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil
            else { throw URLError(.badServerResponse) }
            error = nil
            installation = link
        } catch { self.error = (error as? APIError)?.message ?? "Unable to open Full Installation." }
    }

    private func save(_ path: String, _ id: String?, _ frequency: String?) async {
        saving = true
        defer { saving = false }
        do {
            let _: Saved = try await env.apiClient.post(path: path, body: Selection(id: id, frequency: frequency, zones: zones, remove: id == nil))
            result = try await env.apiClient.get(path: path)
            error = nil
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }
}

private struct InstallationLaunch: Decodable, Identifiable {
    static let endpoint = "https://designer.stormsprinklers.com/api/radar/open"
    let url: URL
    let ticket: String
    var id: String { ticket }
}

private struct InstallationDesigner: UIViewRepresentable {
    let link: InstallationLaunch

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        var request = URLRequest(url: link.url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "x-radar-native")
        request.httpBody = Data(("ticket=" + link.ticket).utf8)
        view.load(request)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url
            let allowed = url?.scheme == "https" && url?.host == "designer.stormsprinklers.com"
                && url?.port == nil && (url?.absoluteString == InstallationLaunch.endpoint || url?.path == "/radar")
            decisionHandler(allowed ? .allow : .cancel)
        }
    }
}
