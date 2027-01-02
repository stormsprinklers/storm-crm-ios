import Foundation

enum EstimateRecommendation {
    static func annual(base: Double, included: Int, extra: Double, zones: Int) -> Double {
        ((base * 100).rounded() + Double(max(0, zones - included)) * (extra * 100).rounded()) / 100
    }

    static func zones(offer: Int?, design: Int?) -> Int {
        [offer, design].compactMap { $0 }.first { (1...10000).contains($0) } ?? 8
    }

    static func mergingInstallation<Item>(baseline: [Item], current: [Item], id: (Item) -> String) -> [Item] {
        baseline.filter { !id($0).hasPrefix("install-line-") } + current.filter { id($0).hasPrefix("install-line-") }
    }
}

struct InstallationLaunch: Decodable, Identifiable {
    static let endpoint = "https://designer.stormsprinklers.com/api/radar/open"
    let url: URL
    let ticket: String
    var id: String { ticket }

    var valid: Bool {
        url.absoluteString == Self.endpoint && ticket.utf8.count == 64 &&
            ticket.allSatisfy { "0123456789abcdef".contains($0) }
    }

    static func permits(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.host == "designer.stormsprinklers.com",
              url.user == nil, url.password == nil, url.port == nil else { return false }
        return url.absoluteString == endpoint || url.path == "/radar"
    }
}

/// The CRM offer spans all options and is collected independently of the job.
struct EstimatePlanLine: Decodable, Equatable {
    let name: String
    let amount: Double
    let frequency: String
    let zones: Int

    var period: String {
        switch frequency {
        case "MONTHLY": return "/mo"
        case "QUARTERLY": return "/quarter"
        case "ANNUAL": return "/yr"
        default: return ""
        }
    }

    var price: String { ServicePlanFormatting.currency(amount) + period }
    var badge: String { period.isEmpty ? "Upfront" : "Recurring" }
    var totalLabel: String { period.isEmpty ? "Upfront plan total" : "Recurring total" }
}
