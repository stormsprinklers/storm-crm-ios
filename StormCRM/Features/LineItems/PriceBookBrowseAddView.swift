import SwiftUI

/// Browse / search / favorites / frequently-used price book picker for adding line items.
struct PriceBookBrowseAddView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var priceBookPins: PriceBookPinStore
    @StateObject private var quantities: PriceBookLineItemQuantities

    let owner: LineItemsOwner
    let itemType: String
    var optionId: String?
    var onAdded: () async -> Void
    /// Dismisses the whole add sheet (not just a pushed category).
    var closePicker: () -> Void

    init(
        owner: LineItemsOwner,
        itemType: String,
        optionId: String? = nil,
        onAdded: @escaping () async -> Void,
        closePicker: @escaping () -> Void
    ) {
        self.owner = owner
        self.itemType = itemType
        self.optionId = optionId
        self.onAdded = onAdded
        self.closePicker = closePicker
        _quantities = StateObject(wrappedValue: PriceBookLineItemQuantities(owner: owner, optionId: optionId))
    }

    @State private var tab: BrowseTab = .all
    @State private var search = ""
    @State private var categories: [PriceBookCategoryDTO] = []
    @State private var frequent: [PriceBookItemDTO] = []
    @State private var searchResults: [PriceBookItemDTO] = []
    @State private var isLoading = false
    @State private var error: String?
    @State private var showCreate = false

    private enum BrowseTab: String, CaseIterable, Identifiable {
        case all, favorites
        var id: String { rawValue }

        func title(itemType: String) -> String {
            switch self {
            case .all: return itemType == "MATERIAL" ? "All materials" : "All services"
            case .favorites: return "Favorites"
            }
        }
    }

    private var title: String {
        itemType == "MATERIAL" ? "Materials" : "Services"
    }

    private var favorites: [PriceBookItemDTO] {
        priceBookPins.items.filter { ($0.type ?? itemType).uppercased() == itemType }
    }

    private var isSearching: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        List {
            if itemType == "SERVICE" {
                EstimatePlanRows(owner: owner, optionId: optionId, onReturn: closePicker)
            }
            if let error {
                Section { Text(error).foregroundStyle(.red).font(.caption) }
            }
            if let qtyError = quantities.error {
                Section { Text(qtyError).foregroundStyle(.red).font(.caption) }
            }

            if isSearching {
                Section("Results") {
                    ForEach(searchResults) { item in
                        itemRow(item)
                    }
                }
            } else {
                Section {
                    Picker("Tab", selection: $tab) {
                        ForEach(BrowseTab.allCases) { tab in
                            Text(tab.title(itemType: itemType)).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                if tab == .favorites {
                    Section("Favorites") {
                        if favorites.isEmpty {
                            Text("No favorites")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(favorites) { item in
                                itemRow(item)
                            }
                        }
                    }
                } else {
                    Section("Categories") {
                        ForEach(categories) { category in
                            NavigationLink(value: category) {
                                Text(category.name)
                            }
                        }
                    }

                    if !frequent.isEmpty {
                        Section("Frequently used items") {
                            ForEach(frequent) { item in
                                itemRow(item)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    closePicker()
                } label: {
                    Label("Back", systemImage: "chevron.backward")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCreate = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Create new \(title.lowercased().dropLast())")
            }
        }
        // Register once on the browse root. Nested category screens must not also
        // declare this type — duplicates log "navigationDestination was declared
        // earlier on the stack" and only the root destination is used.
        .navigationDestination(for: PriceBookCategoryDTO.self) { category in
            PriceBookCategoryItemsAddView(
                owner: owner,
                category: category,
                itemType: itemType,
                optionId: optionId,
                onAdded: onAdded,
                closePicker: closePicker
            )
            .environmentObject(quantities)
        }
        .sheet(isPresented: $showCreate) {
            NavigationStack {
                CreatePriceBookItemSheet(itemType: itemType) { created in
                    quantities.increment(created)
                }
            }
        }
        .task {
            quantities.attach(api: env.apiClient)
            await loadBrowse()
            await quantities.loadExisting()
        }
        .onChange(of: search) { _, value in
            Task { await loadSearch(value) }
        }
        .overlay {
            if isLoading && categories.isEmpty && !isSearching {
                ProgressView()
            }
        }
        .environmentObject(quantities)
    }

    @ViewBuilder
    private func itemRow(_ item: PriceBookItemDTO) -> some View {
        PriceBookAddItemRow(item: item)
    }

    private func loadBrowse() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let cats: [PriceBookCategoryDTO] = env.apiClient.reference(
                path: APIPath.priceBookCategories,
                query: [URLQueryItem(name: "type", value: itemType)]
            )
            async let freq: FrequentItemsResponse = env.apiClient.reference(
                path: APIPath.priceBookFrequentItems,
                query: [
                    URLQueryItem(name: "type", value: itemType),
                    URLQueryItem(name: "limit", value: "20"),
                ]
            )
            categories = try await cats
            frequent = (try? await freq)?.items ?? []
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func loadSearch(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searchResults = []
            return
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        guard !Task.isCancelled else { return }
        guard search.trimmingCharacters(in: .whitespacesAndNewlines) == q else { return }
        do {
            searchResults = try await env.apiClient.reference(
                path: APIPath.priceBookItems,
                query: [
                    URLQueryItem(name: "q", value: q),
                    URLQueryItem(name: "type", value: itemType),
                ]
            )
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

struct PriceBookCategoryItemsAddView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var priceBookPins: PriceBookPinStore
    @EnvironmentObject private var quantities: PriceBookLineItemQuantities
    let owner: LineItemsOwner
    let category: PriceBookCategoryDTO
    let itemType: String
    var optionId: String?
    var onAdded: () async -> Void
    var closePicker: () -> Void

    @State private var items: [PriceBookItemDTO] = []
    @State private var children: [PriceBookCategoryDTO] = []
    @State private var error: String?
    @State private var isLoading = false

    var body: some View {
        List {
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            if let qtyError = quantities.error {
                Section { Text(qtyError).foregroundStyle(.red).font(.caption) }
            }
            if !children.isEmpty {
                Section("Categories") {
                    ForEach(children) { child in
                        NavigationLink(value: child) {
                            Text(child.name)
                        }
                    }
                }
            }
            Section(category.name) {
                ForEach(items) { item in
                    PriceBookAddItemRow(item: item)
                }
            }
        }
        .navigationTitle(category.name)
        .task { await load() }
        .overlay {
            if isLoading && items.isEmpty && children.isEmpty {
                ProgressView()
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let detail: PriceBookCategoryDetailDTO = env.apiClient.reference(path: APIPath.priceBookCategory(category.id))
            async let list: [PriceBookItemDTO] = env.apiClient.reference(
                path: APIPath.priceBookItems,
                query: [
                    URLQueryItem(name: "categoryId", value: category.id),
                    URLQueryItem(name: "type", value: itemType),
                ]
            )
            children = (try? await detail)?.children ?? []
            items = try await list
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

/// Quantity steppers are sky blue so they are not confused with the green add / red remove line-item buttons.
private struct PriceBookAddItemRow: View {
    @EnvironmentObject private var quantities: PriceBookLineItemQuantities
    let item: PriceBookItemDTO

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                quantities.increment(item)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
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

            PriceBookFavoriteStarButton(item: item)
        }
        .padding(.vertical, 4)
    }
}

/// Star control that observes `PriceBookPinStore` so favorites fill immediately on tap.
struct PriceBookFavoriteStarButton: View {
    @EnvironmentObject private var priceBookPins: PriceBookPinStore
    let item: PriceBookItemDTO

    var body: some View {
        let pinned = priceBookPins.isPinned(item.id)
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                priceBookPins.toggle(item)
            }
        } label: {
            Image(systemName: pinned ? "star.fill" : "star")
                .font(.body.weight(.semibold))
                .foregroundStyle(pinned ? StormTheme.sky : Color.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(pinned ? "Remove from favorites" : "Add to favorites")
    }
}

struct CreatePriceBookItemSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let itemType: String
    var onCreated: (PriceBookItemDTO) -> Void

    @State private var name = ""
    @State private var unitPrice = ""
    @State private var unit = "each"
    @State private var categories: [PriceBookCategoryDTO] = []
    @State private var categoryId: String?
    @State private var error: String?
    @State private var isSaving = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                TextField("Unit price", text: $unitPrice)
                    .keyboardType(.decimalPad)
                TextField("Unit", text: $unit)
                Picker("Category", selection: $categoryId) {
                    Text("Select…").tag(String?.none)
                    ForEach(categories) { category in
                        Text(category.name).tag(Optional(category.id))
                    }
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle(itemType == "MATERIAL" ? "New material" : "New service")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { Task { await create() } }
                    .disabled(isSaving)
            }
        }
        .task {
            categories = (try? await env.apiClient.reference(
                path: APIPath.priceBookCategories,
                query: [URLQueryItem(name: "type", value: itemType)]
            )) ?? []
            if categoryId == nil {
                categoryId = categories.first?.id
            }
        }
    }

    private func create() async {
        guard let categoryId,
              let price = Double(unitPrice.trimmingCharacters(in: .whitespacesAndNewlines)),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            error = "Name, category, and price are required"
            return
        }
        isSaving = true
        defer { isSaving = false }
        struct Body: Encodable {
            let categoryId: String
            let name: String
            let unitPrice: Double
            let unit: String
            let type: String
            let pricingMode: String
        }
        do {
            let created: PriceBookItemDTO = try await env.apiClient.post(
                path: APIPath.priceBookItems,
                body: Body(
                    categoryId: categoryId,
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    unitPrice: price,
                    unit: unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "each" : unit,
                    type: itemType,
                    pricingMode: "MANUAL"
                )
            )
            onCreated(created)
            dismiss()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}
