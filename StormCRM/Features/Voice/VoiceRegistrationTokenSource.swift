import Foundation

/// Retains an immutable provider snapshot across suspension. Replacement and logout
/// happen on the same actor as registration, so an async call cannot borrow a
/// closure context that another executor is replacing or releasing.
@MainActor
final class VoiceRegistrationTokenSource {
    private var provider: (@MainActor () async -> String?)?

    func replace(with provider: @escaping @MainActor () async -> String?) {
        self.provider = provider
    }

    func clear() -> (@MainActor () async -> String?)? {
        let previous = provider
        provider = nil
        return previous
    }

    var isConfigured: Bool { provider != nil }

    func token() async -> String? {
        guard let provider else { return nil }
        return await provider()
    }
}
