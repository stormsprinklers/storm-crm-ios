import SwiftUI

struct CustomerPropertiesSection: View {
    let customer: CustomerDTO
    let properties: [CustomerPropertyDTO]

    var body: some View {
        let primary = properties.primarySite(for: customer)
        let others = properties.filter { $0.id != primary?.id }
        let saved = ServiceAddress(customer)
        if properties.isEmpty {
            if customer.formattedAddress.isEmpty {
                StormCard { Text("No service address on file").foregroundStyle(.secondary) }
            } else {
                CustomerAddressCard(title: saved.hasStreet ? "Service Address" : "Saved address",
                                    address: customer.formattedAddress)
            }
        } else {
            if let primary {
                StormSectionHeader(title: "Service Address", systemImage: "house")
                CustomerPropertyInlineSection(customerId: customer.id, property: primary)
                    .id(primary.id)
            }
            if !others.isEmpty {
                StormSectionHeader(title: primary == nil ? "Service Addresses" : "Additional Properties", systemImage: "building.2")
                ForEach(others) { property in
                    CustomerPropertyInlineSection(customerId: customer.id, property: property)
                }
            }
            if !customer.formattedAddress.isEmpty,
               !properties.contains(where: { ServiceAddress($0).matches(saved) }) {
                CustomerAddressCard(title: "Other saved address", address: customer.formattedAddress)
            }
        }
    }
}

struct CustomerPropertyInlineSection: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var branding: CompanyBranding
    let customerId: String
    let property: CustomerPropertyDTO

    var body: some View {
        StormCard {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(property.locationLabel).font(.headline)
                }

                if !property.formattedAddress.isEmpty {
                    PropertyLocationEmbedsView(addressQuery: property.formattedAddress)
                        .id(property.formattedAddress)
                }

                if branding.irrigationEnabled {
                PropertyIrrigationInlineSection(
                    customerId: customerId,
                    propertyId: property.id,
                    propertyName: property.name,
                    fallbackAerialUrl: nil,
                    showsEditLink: true
                )

                RachioPropertySection(
                    customerId: customerId,
                    propertyId: property.id,
                    embedded: true
                )
                }
            }
        }
    }
}

struct PropertyLocationEmbedsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var branding: CompanyBranding
    let addressQuery: String

    @State private var embeds: MapsEmbedResponse?
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StormSectionHeader(title: "Location", systemImage: "map")

            if isLoading {
                ProgressView("Loading street view…")
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                if let streetURL = streetViewImageURL {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Street view")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        GoogleMapsStaticImageView(url: streetURL, height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }

                if let mapURL = placeMapImageURL {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Map")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        GoogleMapsStaticImageView(url: mapURL, height: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }

                if embeds?.configured == false {
                    Text("Set GOOGLE_MAPS_API_KEY on the CRM server to show street view and map embeds.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if streetViewImageURL == nil, placeMapImageURL == nil {
                    Text("Map preview is not available for this address.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let formatted = embeds?.formattedAddress, !formatted.isEmpty {
                    Text(formatted)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let url = mapsDirectionsURL {
                    Link(destination: url) {
                        Label("Open in Maps", systemImage: "arrow.triangle.turn.up.right.diamond")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(StormTheme.sky)
                }
            }
        }
        .task(id: addressQuery) { await load() }
    }

    private var mapsDirectionsURL: URL? {
        AppleMapsURL.directionsURL(latitude: nil, longitude: nil, address: addressQuery)
    }

    /// Prefer a still Street View image over an interactive embed iframe.
    private var streetViewImageURL: URL? {
        if let direct = embeds?.streetImage, let url = URL(string: direct) {
            return url
        }
        guard let embed = embeds?.streetEmbed, let embedURL = URL(string: embed) else { return nil }
        return GoogleMapsStaticImage.streetViewURL(fromEmbed: embedURL, width: 640, height: 400)
    }

    private var placeMapImageURL: URL? {
        if let direct = embeds?.placeImage, let url = URL(string: direct) {
            return url
        }
        guard let embed = embeds?.placeEmbed, let embedURL = URL(string: embed) else { return nil }
        return GoogleMapsStaticImage.mapURL(fromPlaceEmbed: embedURL, width: 640, height: 360)
    }

    private func load() async {
        guard !addressQuery.isEmpty else { return }
        isLoading = embeds == nil
        error = nil
        defer { isLoading = false }
        do {
            embeds = try await env.apiClient.get(
                path: APIPath.mapsEmbed,
                query: [URLQueryItem(name: "q", value: addressQuery)]
            )
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

