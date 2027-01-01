import Foundation

// In-memory credentials keep transport checks away from the app's real Keychain.
final class TokenStore {
    var accessToken: String? = "old-token"
    var tokens: AuthTokens? = AuthTokens(refreshToken: "refresh")
    func isAccessTokenExpiringSoon() -> Bool { false }
    func save(accessToken: String, refreshToken: String, expiresIn: Int) {
        self.accessToken = accessToken; tokens = AuthTokens(refreshToken: refreshToken)
    }
    func clear() { accessToken = nil; tokens = nil }
}
struct AuthTokens { let refreshToken: String }
struct VisitDetailDTO: Decodable {}

final class MockProtocol: URLProtocol {
    static var handle: ((URLRequest) -> (Int, Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data) = Self.handle(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct APIClientChecks {
    @MainActor static func main() async throws {
        let source = VoiceRegistrationTokenSource()
        var firstStarted = false
        var resumeFirst: CheckedContinuation<String?, Never>?
        source.replace {
            firstStarted = true
            return await withCheckedContinuation { resumeFirst = $0 }
        }
        let pending = Task { await source.token() }
        while !firstStarted { await Task.yield() }
        source.replace { "replacement" }
        let replacement = await source.token()
        precondition(replacement == "replacement")
        _ = source.clear()
        resumeFirst?.resume(returning: "original")
        let original = await pending.value
        let cleared = await source.token()
        precondition(original == "original" && cleared == nil)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockProtocol.self]
        let store = TokenStore()
        let api = APIClient(tokenStore: store, session: URLSession(configuration: config))
        var refreshes = 0, uploads = 0
        var refreshedRole: String?
        api.onSessionRefreshed = { refreshedRole = $0.role }
        MockProtocol.handle = { request in
            if request.url!.path == APIPath.mobileRefresh {
                refreshes += 1
                return (200, Data(#"{"accessToken":"new-token","refreshToken":"rotated","expiresIn":900,"user":{"id":"reviewer","email":"review@example.com","name":"Reviewer","companyId":"demo","role":"TECH"}}"#.utf8))
            }
            precondition(request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Content-Type")!.contains("multipart/form-data"))
            uploads += 1
            if uploads == 1 { return (401, Data(#"{"error":"Unauthorized"}"#.utf8)) }
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer new-token")
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        struct Uploaded: Decodable { let ok: Bool }
        let result: Uploaded = try await api.uploadMultipart(path: "/api/test/upload", fileData: Data("synthetic-photo".utf8), fileName: "photo.jpg", mimeType: "image/jpeg")
        precondition(result.ok && uploads == 2 && refreshes == 1)
        precondition(refreshedRole == "TECH" && store.tokens?.refreshToken == "rotated")
        let checklist = #"[{"id":"check","name":"Materials","items":[],"requiredForCompletion":true}]"#
        for payload in [checklist, "{\"mergeVisitChecklists\":true,\"checklists\":\(checklist)}"] {
            let decoded = try JSONDecoder().decode(ChecklistListResponse.self, from: Data(payload.utf8))
            precondition(decoded.checklists.count == 1 && decoded.checklists[0].requiredForCompletion == true)
        }
        let unchecked = try JSONDecoder().decode(ChecklistItemDTO.self, from: Data(#"{"id":"item","label":"Verify","type":"CHECKBOX","response":{"checked":false},"completedAt":"2026-12-20T00:00:00Z"}"#.utf8))
        precondition(!unchecked.isCompleted)
        try await checkServiceAddresses(api: api)
        // A completed old-account request must not publish data after logout/switch.
        MockProtocol.handle = { _ in
            api.invalidateInFlightRequests()
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        do {
            let _: Uploaded = try await api.get(path: "/api/test/stale")
            preconditionFailure("Old identity response escaped cancellation")
        } catch is CancellationError {} catch { preconditionFailure("Cancellation was converted to a user-facing network error: \(error)") }
        print("PASS: VoIP provider replacement/logout lifetime, multipart 401 refresh/retry, rotated tokens/profile, checklist envelopes and stale identity cancellation")
    }
}
