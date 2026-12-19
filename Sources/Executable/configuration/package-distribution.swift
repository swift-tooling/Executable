import Distribution
import Foundation
import Frame
import Primitives

/// `.distribute` in package.frame: what `sbm publish` builds, checks and packs for the
/// distribution tree.
///
///     .distribute = .{
///         .products = ["offers"],
///         .summary = "Offers: list, show and render cases",
///     },
///
/// The project is named after the first product unless `.name` says otherwise; `.links` adds
/// names on `PATH` for a product (`.links = .{ .cl = "client" }`). `.minimum` (the oldest
/// macOS the binaries must run on) defaults to settings.frame's `.distribution.minimum`.
public struct PackageDistribution: Sendable, Equatable {
    public let name: ProjectName
    public let products: [ProductName]
    public let summary: String
    public let platforms: [Platform]
    public let minimum: PlatformVersion?
    public let links: [Artifact.Link]

    public init(
        name: ProjectName,
        products: [ProductName],
        summary: String,
        platforms: [Platform],
        minimum: PlatformVersion?,
        links: [Artifact.Link]
    ) throws(PackageDistributionError) {
        guard !products.isEmpty else { throw .no_products }
        guard !platforms.isEmpty else { throw .no_platforms }
        guard Set(products).count == products.count else { throw .duplicate_product }
        for link in links {
            guard products.contains(link.target) else { throw .link_without_target(link.name.raw, link.target.raw) }
            guard !products.contains(link.name) else { throw .link_shadows_product(link.name.raw) }
        }
        self.name = name
        self.products = products
        self.summary = summary
        self.platforms = platforms
        self.minimum = minimum
        self.links = links.sorted { $0.name < $1.name }
    }
}

public enum PackageDistributionError: Error, Sendable, Equatable, LocalizedError {
    case no_products
    case no_platforms
    case duplicate_product
    case invalid(field: String, value: String, reason: String)
    case link_without_target(String, String)
    case link_shadows_product(String)

    public var errorDescription: String? {
        switch self {
        case .no_products: "package.frame .distribute.products must name at least one product."
        case .no_platforms: "package.frame .distribute.platforms must name at least one platform."
        case .duplicate_product: "package.frame .distribute.products names a product twice."
        case .invalid(let field, let value, let reason): "package.frame .distribute.\(field) '\(value)': \(reason)"
        case .link_without_target(let name, let target): "package.frame .distribute.links: \(name) points at \(target), which .products doesn't name."
        case .link_shadows_product(let name): "package.frame .distribute.links: \(name) is already a product."
        }
    }
}

/// `.distribute.platforms` as written: members, since Frame names can't hold `-`.
public enum DistributePlatform: String, Codable, Sendable, CaseIterable, FrameDescribable {
    case darwin_arm64
    case darwin_x86_64
    case linux_arm64
    case linux_x86_64

    public var platform: Platform {
        switch self {
        case .darwin_arm64: .darwin_arm64
        case .darwin_x86_64: .darwin_x86_64
        case .linux_arm64: .linux_arm64
        case .linux_x86_64: .linux_x86_64
        }
    }

    public init(_ platform: Platform) {
        switch platform {
        case .darwin_arm64: self = .darwin_arm64
        case .darwin_x86_64: self = .darwin_x86_64
        case .linux_arm64: self = .linux_arm64
        case .linux_x86_64: self = .linux_x86_64
        }
    }
}

extension PackageFrame {
    struct DistributeFields: Codable, Sendable, FrameDescribable {
        let name: String?
        let products: [String]
        let summary: String?
        let platforms: [DistributePlatform]?
        let minimum: String?
        let links: [String: String]?

        init(_ distribution: PackageDistribution) {
            name = distribution.name == (try? ProjectName(distribution.products[0].raw)) ? nil : distribution.name.raw
            products = distribution.products.map(\.raw)
            summary = distribution.summary.isEmpty ? nil : distribution.summary
            platforms = distribution.platforms == [.darwin_arm64] ? nil : distribution.platforms.map(DistributePlatform.init)
            minimum = distribution.minimum?.raw
            links = distribution.links.isEmpty ? nil : Dictionary(
                uniqueKeysWithValues: distribution.links.map { ($0.name.raw, $0.target.raw) }
            )
        }

        func distribution() throws -> PackageDistribution {
            func parse<T>(_ field: String, _ value: String, _ make: (String) throws -> T) throws -> T {
                do {
                    return try make(value)
                } catch let failure as InvarianceFailure {
                    throw PackageDistributionError.invalid(field: field, value: value, reason: failure.reason)
                } catch {
                    throw PackageDistributionError.invalid(field: field, value: value, reason: "\(error)")
                }
            }
            guard let first = products.first else { throw PackageDistributionError.no_products }
            let products = try products.map { value in try parse("products", value) { try ProductName($0) } }
            return try PackageDistribution(
                name: try parse("name", name ?? first) { try ProjectName($0) },
                products: products,
                summary: summary ?? "",
                platforms: (platforms ?? [.darwin_arm64]).map(\.platform),
                minimum: try minimum.map { value in try parse("minimum", value) { try PlatformVersion($0) } },
                links: try (links ?? [:]).sorted { $0.key < $1.key }.map { name, target in
                    Artifact.Link(
                        name: try parse("links", name) { try ProductName($0) },
                        target: try parse("links", target) { try ProductName($0) }
                    )
                }
            )
        }

        static var frameSchema: Frame.Schema {
            .object([
                .init("products", .array(.string), required: true,
                      summary: "Executable products `sbm publish` builds, checks and packs; at least one."),
                .init("name", .string, summary: "The project name clients install (lowercase letters, digits, - and _); the first product's name by default."),
                .init("summary", .string, summary: "One line for the distribution homepage and `info`."),
                .init("platforms", .array(.of(DistributePlatform.self)), summary: "Platforms to publish for; .darwin_arm64 by default. Only this machine's platform can be built today."),
                .init("minimum", .string, summary: "The oldest macOS the binaries must run on (\"26.0\"); settings.frame's .distribution.minimum by default. A binary needing a newer one is refused."),
                .init("links", .init(.any, summary: "Extra names on PATH for a product: .{ .short = \"long-product\" }.")),
            ], summary: "What `sbm publish` publishes: release builds of these products, checked and packed into the distribution tree.")
        }
    }
}

extension InvarianceFailure {
    /// Every violation's message, as one readable reason.
    var reason: String {
        violations.map(\.message).joined(separator: " ")
    }
}
