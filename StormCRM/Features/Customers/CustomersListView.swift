import SwiftUI

@MainActor
final class CustomersListViewModel: ObservableObject {
    @Published var customers: [CustomerDTO] = []
    @Published var isLoading = false
    @Published var error: String?

    @Published private(set) var nextPage: Int?
    private var currentSearch = ""
    private var loadGeneration = 0

    func load(api: APIClient, search: String, page: Int = 1) async {
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if page == 1 {
            if trimmed != currentSearch { customers = [] }
            currentSearch = trimmed
            nextPage = nil
        } else {
            guard !isLoading, page == nextPage, trimmed == currentSearch else { return }
        }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        error = nil
        defer { if generation == loadGeneration { isLoading = false } }

        var query: [URLQueryItem] = [URLQueryItem(name: "status", value: "ALL")]
        query.append(URLQueryItem(name: "page", value: String(page)))
        query.append(URLQueryItem(name: "pageSize", value: "20"))
        if !trimmed.isEmpty {
            query.append(URLQueryItem(name: "search", value: trimmed))
        }

        do {
            let response: CustomersListResponse = try await api.get(
                path: APIPath.customers,
                query: query
            )
            guard generation == loadGeneration, !Task.isCancelled else { return }
            var rows = page == 1 ? [] : customers
            var seen = Set(rows.map(\.id))
            rows.append(contentsOf: response.customers.filter { seen.insert($0.id).inserted })
            customers = rows
            let more = response.total.map { page * 20 < $0 } ?? (response.customers.count == 20)
            nextPage = more && !response.customers.isEmpty ? page + 1 : nil
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
            if page == 1 { customers = [] }
        }
    }
}

struct CustomersListView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var env: AppEnvironment
    @StateObject private var viewModel = CustomersListViewModel()
    @State private var search = ""
    @State private var showCreate = false
    @State private var searchTask: Task<Void, Never>?
    @State private var navigationPath = NavigationPath()

    private var canCreate: Bool {
        env.auth.user.map { UserRoles.canEditCustomers($0.role) } ?? false
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if viewModel.isLoading && viewModel.customers.isEmpty {
                    ProgressView("Loading customers…")
                } else if viewModel.customers.isEmpty {
                    ContentUnavailableView(
                        "No customers found",
                        systemImage: "person.2",
                        description: Text(viewModel.error ?? "")
                    )
                } else {
                    List {
                        ForEach(viewModel.customers) { customer in
                            NavigationLink(value: CustomerListRoute.detail(id: customer.id)) {
                                CustomerListRow(customer: customer)
                            }
                        }
                        if let page = viewModel.nextPage {
                            if let error = viewModel.error {
                                Button("Retry · " + error) {
                                    Task { await viewModel.load(api: env.apiClient, search: search, page: page) }
                                }
                            } else {
                                ProgressView().frame(maxWidth: .infinity)
                                    .task(id: page) {
                                        await viewModel.load(api: env.apiClient, search: search, page: page)
                                    }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Customers")
            .searchable(text: $search, prompt: "Name, phone, or address")
            .toolbar {
                if canCreate {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showCreate = true
                        } label: {
                            Image(systemName: "plus")
                        }
                    }
                }
            }
            .customerDetailDestination()
            .customerHistoryDestinations()
            .sheet(isPresented: $showCreate) {
                NavigationStack {
                    NewCustomerView { id in
                        showCreate = false
                        navigationPath.append(CustomerListRoute.detail(id: id))
                        Task { await viewModel.load(api: env.apiClient, search: search) }
                    }
                }
            }
            .refreshable { await viewModel.load(api: env.apiClient, search: search) }
            .task { await viewModel.load(api: env.apiClient, search: search) }
            .onChange(of: env.selectedTab) { _, tab in
                if tab == .customers { Task { await viewModel.load(api: env.apiClient, search: search) } }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && env.selectedTab == .customers { Task { await viewModel.load(api: env.apiClient, search: search) } }
            }
            .onChange(of: env.deepLinkNavigation) { _, navigation in
                guard let navigation else { return }
                if case .customer(let customerId) = navigation {
                    navigationPath.append(CustomerListRoute.detail(id: customerId))
                    env.deepLinkNavigation = nil
                }
            }
            .onChange(of: search) { _, newValue in
                searchTask?.cancel()
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    await viewModel.load(api: env.apiClient, search: newValue)
                }
            }
        }
    }
}

struct CustomerListRow: View {
    let customer: CustomerDTO

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(customer.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if customer.isArchived {
                    StormBadge(text: "Archived", style: .warning)
                } else if customer.doNotService == true {
                    StormBadge(text: "DNS", style: .warning)
                }
            }
            if !customer.subtitleLine.isEmpty {
                Text(customer.subtitleLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let counts = countSummary(customer) {
                Text(counts)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }

    private func countSummary(_ customer: CustomerDTO) -> String? {
        var parts: [String] = []
        if let count = customer.propertyCount, count > 0 { parts.append("\(count) propert\(count == 1 ? "y" : "ies")") }
        if let count = customer.visitCount, count > 0 { parts.append("\(count) visit\(count == 1 ? "" : "s")") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct NewCustomerView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let onCreated: (String) -> Void

    @State private var firstName = ""
    @State private var lastName = ""
    private var name: String { [firstName.nilIfBlank, lastName.nilIfBlank].compactMap { $0 }.joined(separator: " ") }
    @State private var suggestions: [AddressSuggestion] = []
    @State private var selectedStreet: String?
    @State private var addressTask: Task<Void, Never>?
    @State private var resolvingAddress = false
    @State private var addressError: String?

    @State private var phone = ""
    @State private var email = ""
    @State private var companyName = ""
    @State private var address = ""
    @State private var city = ""
    @State private var state = ""
    @State private var zip = ""
    @State private var leadSource = ""
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        Form {
            Section("Customer") {
                TextField("First name", text: $firstName)
                    .textContentType(.givenName).textInputAutocapitalization(.words)
                TextField("Last name", text: $lastName)
                    .textContentType(.familyName).textInputAutocapitalization(.words)
                TextField("Company name (optional)", text: $companyName)
            }
            Section("Contact") {
                TextField("Phone", text: $phone)
                    .keyboardType(.phonePad)
                TextField("Email", text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
            }
            Section("Address") {
                TextField("Street", text: $address)
                    .textContentType(.streetAddressLine1).textInputAutocapitalization(.words)
                    .onChange(of: address) { _, street in searchStreet(street) }
                if resolvingAddress { ProgressView() }
                if let addressError { Text(addressError).font(.caption).foregroundStyle(.secondary) }
                ForEach(suggestions, id: \.placeId) { suggestion in
                    Button(suggestion.label) { resolve(suggestion) }.buttonStyle(.borderless)
                }
                if !suggestions.isEmpty {
                    Text("Google Maps").font(.caption).foregroundStyle(.secondary)
                }
                TextField("City", text: $city)
                TextField("State", text: $state)
                TextField("ZIP", text: $zip)
                    .keyboardType(.numbersAndPunctuation)
            }
            Section("Other") {
                TextField("Lead source", text: $leadSource)
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.red).font(.caption)
                }
            }
        }
        .navigationTitle("New customer")
        .onDisappear { addressTask?.cancel() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(isSaving || resolvingAddress || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private struct AddressSuggestion: Decodable {
        let placeId: String
        let label: String
    }
    private struct Suggestions: Decodable { let suggestions: [AddressSuggestion] }
    private struct Place: Decodable {
        struct Fields: Decodable {
            let address, city, state, zip: String?
        }
        let address: Fields
    }

    private func searchStreet(_ street: String) {
        addressTask?.cancel()
        suggestions = []
        addressError = nil
        resolvingAddress = false
        guard street != selectedStreet else { return }
        selectedStreet = nil
        let input = street.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.count >= 3 else { return }
        addressTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(300))
                let result: Suggestions = try await env.apiClient.get(
                    path: "/api/maps/address-autocomplete", query: [.init(name: "input", value: input)])
                guard !Task.isCancelled, address == street else { return }
                suggestions = Array(result.suggestions.prefix(5))
            } catch {
                if !Task.isCancelled { addressError = "Suggestions unavailable. Enter the address manually." }
            }
        }
    }

    private func resolve(_ suggestion: AddressSuggestion) {
        addressTask?.cancel()
        suggestions = []
        resolvingAddress = true
        let original = address
        addressTask = Task {
            defer { if !Task.isCancelled { resolvingAddress = false } }
            do {
                let place: Place = try await env.apiClient.get(
                    path: "/api/maps/address-autocomplete", query: [.init(name: "placeId", value: suggestion.placeId)])
                guard !Task.isCancelled, original == address else { return }
                let fields = place.address
                selectedStreet = fields.address ?? original
                address = fields.address ?? original
                city = fields.city ?? ""
                state = fields.state ?? ""
                zip = fields.zip ?? ""
            } catch {
                if !Task.isCancelled { addressError = "Couldn’t load this address. Enter it manually." }
            }
        }
    }

    private func save() async {
        isSaving = true
        error = nil
        defer { isSaving = false }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = CustomerCreateBody(name: trimmedName)
        body.phone = phone.nilIfBlank
        body.email = email.nilIfBlank
        body.companyName = companyName.nilIfBlank
        body.address = address.nilIfBlank
        body.city = city.nilIfBlank
        body.state = state.nilIfBlank
        body.zip = zip.nilIfBlank
        body.leadSource = leadSource.nilIfBlank

        do {
            let created: CustomerDTO = try await env.apiClient.post(path: APIPath.customers, body: body)
            onCreated(created.id)
            dismiss()
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
