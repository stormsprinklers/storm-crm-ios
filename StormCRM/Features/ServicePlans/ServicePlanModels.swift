import Foundation

enum ServicePlanFormatting {
    static func currency(_ amount: Double) -> String {
        amount.formatted(.currency(code: "USD"))
    }

    static func billingFrequencyLabel(_ value: String) -> String {
        switch value {
        case "MONTHLY": return "Monthly"
        case "QUARTERLY": return "Quarterly"
        case "ANNUAL": return "Annual"
        case "MULTI_YEAR_UPFRONT": return "Multi-year upfront"
        default: return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func statusLabel(_ status: String) -> String {
        status.replacingOccurrences(of: "_", with: " ")
    }

    static func monthYear(_ month: Int, _ year: Int) -> String {
        var components = DateComponents()
        components.month = month
        components.day = 1
        components.year = year
        if let date = Calendar.current.date(from: components) {
            return date.formatted(.dateTime.month(.abbreviated).year())
        }
        return "Month \(month) \(year)"
    }
}

struct MaintenancePlanTemplatesResponse: Decodable {
    let templates: [MaintenancePlanTemplateDTO]
}

struct MaintenancePlanTemplateDTO: Decodable, Identifiable {
    let id: String
    let name: String
    let description: String?
    let basePrice: Double
    let includedZones: Int
    let extraZonePrice: Double
    let durationYears: Int
    func annual(_ zones: Int) -> Double {
        EstimateRecommendation.annual(base: basePrice, included: includedZones,
                                      extra: extraZonePrice, zones: zones)
    }
    func payment(_ annual: Double, _ frequency: String) -> String {
        let divisor: Double = frequency == "MONTHLY" ? 12 : (frequency == "QUARTERLY" ? 4 : 1)
        let years = frequency == "MULTI_YEAR_UPFRONT" ? durationYears : 1
        return ServicePlanFormatting.currency((annual * 100 * Double(years) / divisor).rounded() / 100)
    }
    let active: Bool
    let allowedBillingFrequencies: [String]
    let autoRenewDefault: Bool
    let benefits: [String]?
    let addons: [MaintenancePlanAddonDTO]?

    enum CodingKeys: String, CodingKey {
        case includedZones, extraZonePrice, durationYears, id, name, description, basePrice, active, allowedBillingFrequencies, autoRenewDefault, benefits, addons
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        basePrice = try container.decodeFlexibleDouble(forKey: .basePrice) ?? 0
        includedZones = try container.decodeIfPresent(Int.self, forKey: .includedZones) ?? 8
        extraZonePrice = try container.decodeFlexibleDouble(forKey: .extraZonePrice) ?? 0
        durationYears = try container.decodeIfPresent(Int.self, forKey: .durationYears) ?? 1
        active = try container.decodeIfPresent(Bool.self, forKey: .active) ?? true
        allowedBillingFrequencies = try container.decodeIfPresent([String].self, forKey: .allowedBillingFrequencies) ?? ["ANNUAL"]
        autoRenewDefault = try container.decodeIfPresent(Bool.self, forKey: .autoRenewDefault) ?? true
        benefits = try container.decodeIfPresent([String].self, forKey: .benefits)
        addons = try container.decodeIfPresent([MaintenancePlanAddonDTO].self, forKey: .addons)
    }

    var activeAddons: [MaintenancePlanAddonDTO] {
        (addons ?? []).filter(\.active)
    }
}

struct MaintenancePlanAddonDTO: Decodable, Identifiable {
    let id: String
    let name: String
    let description: String?
    let price: Double
    let active: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, description, price, active
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        price = try container.decodeFlexibleDouble(forKey: .price) ?? 0
        active = try container.decodeIfPresent(Bool.self, forKey: .active) ?? true
    }
}

struct MaintenanceEnrollmentsListResponse: Decodable {
    let enrollments: [MaintenanceEnrollmentDTO]
}

struct MaintenanceEnrollmentDTO: Decodable, Identifiable {
    let id: String
    let status: String
    let billingFrequency: String
    let startDate: String
    let endDate: String?
    let nextBillingDate: String?
    let autoRenew: Bool
    let paymentAmount: Double?
    let agreementSignedAt: String?
    let fieldRevision: String?
    let fieldCheckout: Bool?
    let fieldSigned: Bool?
    let terms: String?
    let durationYears: Int?
    let zoneCount: Int?
    let addonNames: [String]?
    let cancellationNoticeDays: Int?
    let cancellationFeeType: String?
    let cancellationFeeAmount: Double?

    var cancellationPolicy: String? {
        switch cancellationFeeType {
        case "FIXED": return ServicePlanFormatting.currency(cancellationFeeAmount ?? 0)
        case "PERCENT": return String(format: "%g%%", cancellationFeeAmount ?? 0)
        case "REMAINDER_OF_YEAR": return "Unpaid balance for this plan year"
        default: return nil
        }
    }
    let acceptedAt: String?
    let customer: MaintenanceEnrollmentCustomerDTO
    let property: MaintenanceEnrollmentPropertyDTO
    let template: MaintenanceEnrollmentTemplateDTO
    let planVisits: [MaintenancePlanVisitDTO]?
    let billingPeriods: [MaintenanceBillingPeriodDTO]?

    var isActivePlan: Bool {
        ["ACTIVE", "PENDING_RENEWAL", "EXPIRING_SOON"].contains(status)
    }

    var canAccept: Bool {
        status == "DRAFT" || status == "SENT"
    }
}

struct MaintenanceEnrollmentCustomerDTO: Decodable {
    let id: String
    let name: String
    let phone: String?
    let email: String?
    let doNotService: Bool?
}

struct MaintenanceEnrollmentPropertyDTO: Decodable, Identifiable {
    let id: String
    let name: String
    let address: String?
}

struct MaintenanceEnrollmentTemplateDTO: Decodable {
    let termsText: String?
    let id: String
    let name: String
    let basePrice: Double

    enum CodingKeys: String, CodingKey {
        case id, name, basePrice, termsText
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        basePrice = try container.decodeFlexibleDouble(forKey: .basePrice) ?? 0
        termsText = try container.decodeIfPresent(String.self, forKey: .termsText)
    }
}

struct MaintenancePlanVisitDTO: Decodable, Identifiable {
    let id: String
    let dueYear: Int
    let dueMonth: Int
    let status: String
    let visitTemplate: MaintenancePlanVisitTemplateDTO?
    let visit: MaintenancePlanLinkedVisitDTO?
}

struct MaintenancePlanVisitTemplateDTO: Decodable {
    let visitTitle: String?
    let name: String?
}

struct MaintenancePlanLinkedVisitDTO: Decodable, Identifiable {
    let id: String
    let title: String
    let startAt: String
}

struct MaintenanceBillingPeriodDTO: Decodable, Identifiable {
    let id: String
    let periodStart: String
    let periodEnd: String
    let amount: Double
    let status: String
    let dueDate: String

    enum CodingKeys: String, CodingKey {
        case id, periodStart, periodEnd, amount, status, dueDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        periodStart = try container.decode(String.self, forKey: .periodStart)
        periodEnd = try container.decode(String.self, forKey: .periodEnd)
        amount = try container.decodeFlexibleDouble(forKey: .amount) ?? 0
        status = try container.decode(String.self, forKey: .status)
        dueDate = try container.decode(String.self, forKey: .dueDate)
    }
}

struct CreateMaintenanceEnrollmentBody: Encodable {
    let customerId: String
    let propertyId: String
    let zoneCount: Int
    let templateId: String
    let billingFrequency: String
    let startDate: String
    let autoRenew: Bool
    let selectedAddonIds: [String]
    let mobileReturn: Bool
    let platform: String

    init(
        customerId: String,
        propertyId: String,
        zoneCount: Int,
        templateId: String,
        billingFrequency: String,
        startDate: String,
        autoRenew: Bool,
        selectedAddonIds: [String],
        mobileReturn: Bool = true,
        platform: String = "ios"
    ) {
        self.customerId = customerId
        self.propertyId = propertyId
        self.zoneCount = zoneCount
        self.templateId = templateId
        self.billingFrequency = billingFrequency
        self.startDate = startDate
        self.autoRenew = autoRenew
        self.selectedAddonIds = selectedAddonIds
        self.mobileReturn = mobileReturn
        self.platform = platform
    }
}

struct PlanCheckoutLink: Identifiable {
    let url: URL
    var id: URL { url }
}

struct PlanCheckoutResult: Decodable {
    let active: Bool
    let url: String?

    var checkoutURL: URL? {
        guard let url, let target = URL(string: url), target.scheme == "https",
              target.host == "checkout.stripe.com", target.user == nil, target.password == nil,
              target.port == nil else { return nil }
        return target
    }
}
