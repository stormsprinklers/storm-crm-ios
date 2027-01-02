import SwiftUI

/// Compact line-items card with pencil → full builder (shared by visit + estimate).
struct LineItemsSummarySection: View {
    @EnvironmentObject private var env: AppEnvironment

    let owner: LineItemsOwner
    let items: [LineItemDTO]
    let discounts: [DiscountDTO]
    let subtotal: Double
    let discountTotal: Double
    let total: Double
    var canEdit: Bool = true
    var onUpdated: () async -> Void

    @State private var plan: EstimatePlanLine?
    @State private var showBuilder = false

    private var serviceItems: [LineItemDTO] {
        items.filter { !$0.isMaterial }
    }

    private var materialItems: [LineItemDTO] {
        items.filter(\.isMaterial)
    }

    /// Only real discount records count — never infer a phantom discount from subtotal/total gaps.
    private var hasActiveDiscounts: Bool {
        !discounts.isEmpty
    }

    private var computedSubtotal: Double {
        items.reduce(0) { $0 + $1.displayTotal }
    }

    private var displaySubtotal: Double {
        subtotal.positiveOr(computedSubtotal)
    }

    private var activeDiscountTotal: Double {
        guard hasActiveDiscounts else { return 0 }
        if discountTotal > 0 { return discountTotal }
        return visitDiscountTotal(subtotal: displaySubtotal, discounts: discounts)
    }

    private var displayGrandTotal: Double {
        total.positiveOr(max(0, displaySubtotal - activeDiscountTotal))
    }

    var body: some View {
        StormCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    StormSectionHeader(title: "Line items", systemImage: "list.bullet")
                    Spacer()
                    if canEdit {
                        Button {
                            showBuilder = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(StormTheme.sky)
                                .padding(8)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit line items")
                    }
                }

                if items.isEmpty && !hasActiveDiscounts && plan == nil {
                    Text("No line items")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(serviceItems) { item in
                        summaryRow(item)
                    }
                    ForEach(materialItems) { item in
                        summaryRow(item)
                    }
                    if let plan { EstimatePlanItemRow(plan: plan) }
                    if hasActiveDiscounts {
                        ForEach(discounts) { discount in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(discount.name)
                                        .font(.subheadline.weight(.medium))
                                    Text(discount.type.uppercased() == "PERCENT"
                                          ? "\(discount.amount.formatted())% off"
                                          : discount.amount.formatted(.currency(code: "USD")))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    }

                    Divider()
                    HStack {
                        Text("Subtotal")
                        Spacer()
                        Text(displaySubtotal, format: .currency(code: "USD"))
                    }
                    .font(.subheadline)
                    if hasActiveDiscounts, activeDiscountTotal > 0 {
                        HStack {
                            Text("Discounts")
                            Spacer()
                            Text(-activeDiscountTotal, format: .currency(code: "USD"))
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text(plan == nil ? "Total" : "One-time total").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(displayGrandTotal, format: .currency(code: "USD"))
                            .font(.subheadline.weight(.semibold))
                    }
                    if let plan { EstimatePlanTotal(plan: plan) }
                }
            }
        }
        .task(id: "\(owner.reloadPath)-\(showBuilder)") {
            guard !showBuilder, case .estimate(let id, _) = owner else { return }
            let saved = try? await EstimatePlanLine.load(id: id, env: env)
            if !Task.isCancelled { plan = saved }
        }
        .sheet(isPresented: $showBuilder) {
            NavigationStack {
                LineItemsBuilderView(owner: owner) {
                    await onUpdated()
                }
            }
            .environmentObject(env)
        }
    }

    private func summaryRow(_ item: LineItemDTO) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.subheadline.weight(.medium))
                if let description = item.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(item.qtyPriceLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(item.displayTotal, format: .currency(code: "USD"))
                .font(.subheadline.weight(.semibold))
        }
    }
}
