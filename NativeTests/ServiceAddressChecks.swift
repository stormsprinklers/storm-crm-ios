import Foundation

// The transport is the same ephemeral URLProtocol used by APIClientChecks.
@MainActor
func checkServiceAddresses(api: APIClient) async throws {
    let person = Data(#"{"id":"c","name":"Fixture","propertyCount":0,"serviceAddressVersion":1,"address":"12 Pine #1","city":"Lehi","state":"UT"}"#.utf8)
    let site = #"{"id":"s","name":"Primary","customerId":"c","isPrimary":true,"address":"12 Pine #1","city":"Lehi","state":"UT"}"#
    let rental = #"{"id":"r","name":"Rental","customerId":"c","isPrimary":false,"address":"12 Pine #2","city":"Lehi","state":"UT"}"#
    let decoder = JSONCoding.makeDecoder()
    let customer = try decoder.decode(CustomerDTO.self, from: person)
    let multiple = try decoder.decode([CustomerPropertyDTO].self, from: Data("[\(rental),\(site)]".utf8))
    precondition(multiple.primarySite(for: customer)?.id == "s")
    precondition(multiple.enrollmentSite(preferred: nil).isEmpty)
    precondition(multiple.enrollmentSite(preferred: "r") == "r")
    precondition(multiple.enrollmentSite(preferred: "gone").isEmpty)
    precondition(multiple[0].locationLabel.contains("#2"))
    let edit = ServiceAddress(address: "12 Pine #3", city: "Lehi", state: "UT", zip: nil)
    var patch = CustomerUpdateBody()
    patch.phone = "5550101"
    try ServiceAddress(customer).apply(to: &patch, original: customer)
    let encoder = JSONCoding.makeEncoder()
    let unchanged = try JSONSerialization.jsonObject(with: encoder.encode(patch)) as! [String: Any]
    precondition(unchanged.count == 1 && unchanged["phone"] as? String == "5550101")
    try edit.apply(to: &patch, original: customer)
    let payload = try JSONSerialization.jsonObject(with: encoder.encode(patch)) as! [String: Any]
    precondition(payload["address"] as? String == "12 Pine #3" && payload["city"] == nil)
    let expected = payload["expectedAddress"] as! [String: String]
    precondition(expected == ["address": "12 Pine #1", "city": "Lehi", "state": "UT", "zip": ""])
    let legacy = try decoder.decode(CustomerDTO.self, from: Data(#"{"id":"c","name":"Old","address":"12 Pine #1"}"#.utf8))
    do {
        _ = try EnsureServiceProperty(customer: legacy)
        preconditionFailure("Do not insert using a server without the safe ensure operation")
    } catch APIError.badRequest(_) {}
    do {
        try edit.apply(to: &patch, original: legacy)
        preconditionFailure("Do not send unguarded address edits to an old server")
    } catch APIError.badRequest(_) {}
    var inserts = 0
    MockProtocol.handle = { request in
        if request.url!.path == APIPath.customer("c") { return (200, person) }
        precondition(request.url!.path == APIPath.customerProperties("c"))
        if request.httpMethod == "GET" {
            return (200, Data((inserts == 0 ? "[]" : "[\(site)]").utf8))
        }
        precondition(request.httpMethod == "POST")
        inserts += 1
        return (201, Data(site.utf8))
    }
    let ensure = try EnsureServiceProperty(customer: customer)
    let body = try JSONSerialization.jsonObject(with: encoder.encode(ensure)) as! [String: Any]
    precondition(body["ensurePrimary"] as? Bool == true && body["address"] as? String == "12 Pine #1")
    let created = try await api.enrollmentSites(customerId: "c", displayed: customer)
    let reused = try await api.enrollmentSites(customerId: "c", visitPropertyId: "s")
    precondition(inserts == 1 && created.first?.id == "s" && reused.first?.id == "s")
    do {
        _ = try await api.enrollmentSites(customerId: "c", visitPropertyId: "removed")
        preconditionFailure("Missing visit property must never fall back to another address")
    } catch APIError.badRequest(_) {}
    MockProtocol.handle = { request in
        precondition(request.httpMethod == "GET")
        return (503, Data(#"{"error":"Unavailable"}"#.utf8))
    }
    do {
        _ = try await api.enrollmentSites(customerId: "c")
        preconditionFailure("Failed property lookup must not create a property")
    } catch APIError.server(_) {}
    print("PASS: stale edit protection, safe enrollment, primary selection and reuse")
}
