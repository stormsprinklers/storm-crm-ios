import Foundation

@main struct EstimateChecks {
    static func main() throws {
        let sale = try JSONDecoder().decode(MaintenanceEnrollmentDTO.self, from: Data("""
        {"id":"e","fieldRevision":"v1","fieldSigned":false,"status":"DRAFT","billingFrequency":"MONTHLY",
        "paymentAmount":29.99,"startDate":"2027-01-01","autoRenew":true,"terms":"Example terms",
        "customer":{"id":"c","name":"Customer"},"property":{"id":"p","name":"Home"},
        "template":{"id":"plan","name":"Seasonal","basePrice":359.88},"addonNames":["Inspection"]}
        """.utf8))
        precondition(sale.fieldRevision == "v1" && sale.paymentAmount == 29.99 && sale.fieldSigned == false)
        precondition(PlanCheckoutResult(active: false, url: "https://checkout.stripe.com/c/pay/session").checkoutURL != nil)
        for url in ["http://checkout.stripe.com", "https://checkout.stripe.com.example.org", "https://user@checkout.stripe.com"] {
            precondition(PlanCheckoutResult(active: false, url: url).checkoutURL == nil)
        }
        let plan = try JSONDecoder().decode(MaintenancePlanTemplateDTO.self, from: Data("""
        {"id":"plan","name":"Seasonal","basePrice":"100.00","extraZonePrice":"2.50","includedZones":8,
         "durationYears":3,"allowedBillingFrequencies":["MONTHLY","ANNUAL","QUARTERLY","MULTI_YEAR_UPFRONT"]}
        """.utf8))
        precondition(plan.annual(4) == 100 && plan.annual(12) == 110)
        for (frequency, amount) in [("MONTHLY",9.17), ("QUARTERLY",27.5), ("ANNUAL",110), ("MULTI_YEAR_UPFRONT",330)] {
            precondition(plan.payment(plan.annual(12),frequency) == ServicePlanFormatting.currency(amount))
        }
        for (frequency, period) in [("MONTHLY", "/mo"), ("QUARTERLY", "/quarter"), ("ANNUAL", "/yr"), ("MULTI_YEAR_UPFRONT", "")] {
            let offer = try JSONDecoder().decode(EstimatePlanLine.self, from: Data("""
            {"name":"Seasonal","amount":29.99,"frequency":"\(frequency)","zones":8}
            """.utf8))
            precondition(offer.price == ServicePlanFormatting.currency(29.99) + period)
            precondition(offer.badge == (period.isEmpty ? "Upfront" : "Recurring"))
            precondition(offer.totalLabel == (period.isEmpty ? "Upfront plan total" : "Recurring total"))
        }
        let option = try JSONDecoder().decode(EstimateOptionDTO.self, from: Data("""
        {"id":"b","canDesignInstallation":true,"installationQuote":{"revision":"second","zones":12}}
        """.utf8))
        precondition(option.canDesignInstallation && option.installationQuote?.revision == "second")
        precondition(EstimateRecommendation.zones(offer:nil, design:option.installationQuote?.zones) == 12)
        precondition(EstimateRecommendation.zones(offer:9, design:12) == 9)
        precondition(EstimateRecommendation.zones(offer:nil, design:nil) == 8)
        let old = try JSONDecoder().decode(EstimateOptionDTO.self, from: Data(#"{"id":"a"}"#.utf8))
        precondition(!old.canDesignInstallation && old.installationQuote == nil)
        let updated = EstimateRecommendation.mergingInstallation(
            baseline: ["manual", "install-line-old", "install-line-system:old"],
            current: ["added", "install-line-system:new", "install-line-new"],
            id: { $0 })
        precondition(updated == ["manual", "install-line-system:new", "install-line-new"])
        let url = URL(string: InstallationLaunch.endpoint)!
        precondition(InstallationLaunch(url:url, ticket:String(repeating:"1", count:64)).valid)
        precondition(!InstallationLaunch(url:url, ticket:"invalid").valid)
        precondition(InstallationLaunch.permits(url))
        precondition(InstallationLaunch.permits(URL(string:"https://designer.stormsprinklers.com/radar")))
        precondition(!InstallationLaunch.permits(URL(string:"https://example.org/radar")))
        precondition(!InstallationLaunch.permits(URL(string:"https://designer.stormsprinklers.com/elsewhere")))
        print("PASS: service pricing, zone defaults, option metadata, installation replacement, and Designer navigation")
    }
}
