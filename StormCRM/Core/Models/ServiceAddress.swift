import Foundation

// Always encode all four original values, including absent ones as empty strings.
// Radar compares them to the locked row before accepting a changed street or unit.
struct ServiceAddress: Encodable, Equatable {
    let address: String
    let city: String
    let state: String
    let zip: String

    init(address: String?, city: String?, state: String?, zip: String?) {
        self.address = address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.city = city?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.state = state?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.zip = zip?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    init(_ customer: CustomerDTO) {
        self.init(address: customer.address, city: customer.city, state: customer.state, zip: customer.zip)
    }

    init(_ property: CustomerPropertyDTO) {
        self.init(address: property.address, city: property.city, state: property.state, zip: property.zip)
    }

    private var normalized: [String] {
        [address, city, state, zip].map { $0.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
    }

    var hasStreet: Bool {
        !address.isEmpty && address.range(of: #"^p\.?\s*o\.?\s*box\b"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    func matches(_ other: ServiceAddress) -> Bool { normalized == other.normalized }

    func apply(to patch: inout CustomerUpdateBody, original: CustomerDTO) throws {
        let previous = ServiceAddress(original)
        guard !matches(previous) else { return }
        guard original.serviceAddressVersion == 1 else {
            throw APIError.badRequest("Refresh this customer after Radar is updated before changing the address.")
        }
        if previous.hasStreet && !hasStreet {
            throw APIError.badRequest("Keep a street address for this service location.")
        }
        patch.expectedAddress = previous
        if address != previous.address { patch.address = address }
        if city != previous.city { patch.city = city }
        if state != previous.state { patch.state = state }
        if zip != previous.zip { patch.zip = zip }
    }
}

extension CustomerPropertyDTO {
    var locationLabel: String {
        if formattedAddress.isEmpty { return name }
        if ["Primary", "Imported property", "Service address"].contains(name) { return formattedAddress }
        return "\(name) · \(formattedAddress)"
    }
}

extension Array where Element == CustomerPropertyDTO {
    func primarySite(for customer: CustomerDTO? = nil) -> CustomerPropertyDTO? {
        if count == 1 { return first }
        let marked = filter { $0.isPrimary == true }
        if marked.count == 1 { return marked.first }
        guard let customer, ServiceAddress(customer).hasStreet else { return nil }
        let matches = filter { ServiceAddress($0).matches(ServiceAddress(customer)) }
        return matches.count == 1 ? matches.first : nil
    }

    func enrollmentSite(preferred: String?) -> String {
        if let preferred, contains(where: { $0.id == preferred }) { return preferred }
        return count == 1 ? (first?.id ?? "") : ""
    }
}

struct EnsureServiceProperty: Encodable {
    let name = "Primary"
    let ensurePrimary = true
    let isPrimary = true
    let address: String
    let city: String?
    let state: String?
    let zip: String?

    init(customer: CustomerDTO) throws {
        guard customer.serviceAddressVersion == 1 else {
            throw APIError.badRequest("Refresh after Radar is updated to use this saved address.")
        }
        guard ServiceAddress(customer).hasStreet, let street = customer.address else {
            throw APIError.badRequest("Add a service street address to this customer first.")
        }
        address = street
        city = customer.city
        state = customer.state
        zip = customer.zip
    }
}

extension APIClient {
    // An empty successful response is different from an unavailable property list.
    // Never post to an older server, which would treat this as an ordinary insert.
    func enrollmentSites(customerId: String, displayed: CustomerDTO? = nil,
                         visitPropertyId: String? = nil) async throws -> [CustomerPropertyDTO] {
        let sites: [CustomerPropertyDTO] = try await get(path: APIPath.customerProperties(customerId))
        guard sites.allSatisfy({ $0.customerId == customerId }),
              visitPropertyId == nil || sites.contains(where: { $0.id == visitPropertyId }) else {
            throw APIError.badRequest("The visit location changed. Refresh and verify the service address.")
        }
        if !sites.isEmpty { return sites }
        let customer: CustomerDTO = try await get(path: APIPath.customer(customerId))
        guard customer.id == customerId, customer.propertyCount == 0 else {
            throw APIError.badRequest("Service locations changed. Refresh the customer and try again.")
        }
        if let displayed, displayed.id != customerId || !ServiceAddress(displayed).matches(ServiceAddress(customer)) {
            throw APIError.badRequest("The saved address changed. Refresh the customer and try again.")
        }
        let request = try EnsureServiceProperty(customer: customer)
        let created: CustomerPropertyDTO = try await post(path: APIPath.customerProperties(customerId), body: request)
        guard created.customerId == customerId, !created.id.isEmpty,
              ServiceAddress(created).matches(ServiceAddress(customer)) else {
            throw APIError.badRequest("Verify the service address before continuing.")
        }
        return [created]
    }
}
