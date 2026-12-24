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
    /// Executable products packed along but installed only with `depaix install <name> --extras`.
    public let extras: [ProductName]
    public let summary: String
    public let platforms: [Platform]
    public let minimum: PlatformVersion?
    public let links: [Artifact.Link]
    /// Apps built from executable products and installed into the Applications folder.
    public let apps: [App]
    /// Scripts `depaix` runs on the installing machine, relative to the package.
    ///
    ///     .hooks = .{ .after = "Support/hooks/after.sh" },
    public let hooks: [InstallHook: String]

    /// `.distribute.apps`: an executable product as a signed `.app`.
    ///
    ///     .apps = [.{ .product = "AgenticMacOS", .name = "Agentic", .info_plist = "Support/macos/Info.plist" }],
    public struct App: Sendable, Equatable {
        public let product: ProductName
        /// The bundle's file name, `Agentic.app`.
        public let bundle: ProductName
        /// Relative to the package; its `CFBundleExecutable` must name `product`.
        public let infoPlist: String
        /// An .icns file relative to the package; the bundle's icon.
        public let icon: String?

        public init(product: ProductName, bundle: ProductName, infoPlist: String, icon: String? = nil) {
            self.product = product
            self.bundle = bundle
            self.infoPlist = infoPlist
            self.icon = icon
        }
    }

    public init(
        name: ProjectName,
        products: [ProductName],
        summary: String,
        platforms: [Platform],
        minimum: PlatformVersion?,
        links: [Artifact.Link],
        extras: [ProductName] = [],
        apps: [App] = [],
        hooks: [InstallHook: String] = [:]
    ) throws(PackageDistributionError) {
        guard !products.isEmpty || !apps.isEmpty else { throw .no_products }
        guard Set(apps.map(\.bundle)).count == apps.count else { throw .duplicate_product }
        guard !platforms.isEmpty else { throw .no_platforms }
        guard Set(products + extras).count == products.count + extras.count else { throw .duplicate_product }
        for link in links {
            guard products.contains(link.target) else { throw .link_without_target(link.name.raw, link.target.raw) }
            guard !(products + extras).contains(link.name) else { throw .link_shadows_product(link.name.raw) }
        }
        self.name = name
        self.products = products
        self.extras = extras
        self.summary = summary
        self.platforms = platforms
        self.minimum = minimum
        self.links = links.sorted { $0.name < $1.name }
        self.apps = apps
        self.hooks = hooks
    }

    /// The executables packed into the archive's `bin/`.
    public var tools: [ProductName] {
        products + extras
    }

    /// Every executable product the publish builds: the tools, then the apps' products.
    public var builtProducts: [ProductName] {
        tools + apps.map(\.product).filter { !tools.contains($0) }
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
        case .no_products: "package.frame .distribute needs at least one of .products and .apps."
        case .no_platforms: "package.frame .distribute.platforms must name at least one platform."
        case .duplicate_product: "package.frame .distribute names a product twice (in .products, .extras or .apps)."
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
        let products: [String]?
        let extras: [String]?
        let summary: String?
        let platforms: [DistributePlatform]?
        let minimum: String?
        let links: [String: String]?
        let apps: [AppFields]?
        let hooks: HookFields?

        struct HookFields: Codable, Sendable, FrameDescribable {
            let before: String?
            let after: String?

            static var frameSchema: Frame.Schema {
                .object([
                    .init("before", .string, summary: "Runs before anything changes; when it fails, nothing is installed."),
                    .init("after", .string, summary: "Runs once the release is in place; when it fails, the next install or upgrade runs it again."),
                ], summary: "Scripts (relative to the package) that depaix runs on every install and upgrade; they start with #! and must be safe to run again.")
            }
        }

        struct AppFields: Codable, Sendable, FrameDescribable {
            let product: String
            let name: String
            let info_plist: String
            let icon: String?

            static var frameSchema: Frame.Schema {
                .object([
                    .init("product", .string, required: true, summary: "The executable product the app runs."),
                    .init("name", .string, required: true, summary: "The app's name; the bundle is <name>.app."),
                    .init("info_plist", .string, required: true, summary: "Info.plist relative to the package; CFBundleExecutable must name the product. sbm sets the version from the release."),
                    .init("icon", .string, summary: "The app's icon, an .icns file relative to the package; sbm names it in the Info.plist."),
                ], summary: "An executable product published as a signed .app.")
            }
        }

        init(_ distribution: PackageDistribution) {
            name = distribution.name == distribution.products.first.flatMap({ try? ProjectName($0.raw) }) ? nil : distribution.name.raw
            products = distribution.products.isEmpty ? nil : distribution.products.map(\.raw)
            extras = distribution.extras.isEmpty ? nil : distribution.extras.map(\.raw)
            summary = distribution.summary.isEmpty ? nil : distribution.summary
            platforms = distribution.platforms == [.darwin_arm64] ? nil : distribution.platforms.map(DistributePlatform.init)
            minimum = distribution.minimum?.raw
            links = distribution.links.isEmpty ? nil : Dictionary(
                uniqueKeysWithValues: distribution.links.map { ($0.name.raw, $0.target.raw) }
            )
            apps = distribution.apps.isEmpty ? nil : distribution.apps.map {
                AppFields(product: $0.product.raw, name: String($0.bundle.raw.dropLast(".app".count)), info_plist: $0.infoPlist, icon: $0.icon)
            }
            hooks = distribution.hooks.isEmpty ? nil : HookFields(before: distribution.hooks[.before], after: distribution.hooks[.after])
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
            let products = try (products ?? []).map { value in try parse("products", value) { try ProductName($0) } }
            let apps = try (apps ?? []).map { app in
                PackageDistribution.App(
                    product: try parse("apps.product", app.product) { try ProductName($0) },
                    bundle: try parse("apps.name", app.name) { try ProductName("\($0).app") },
                    infoPlist: app.info_plist,
                    icon: app.icon
                )
            }
            guard let first = products.first?.raw ?? apps.first.map({ String($0.bundle.raw.dropLast(".app".count)).lowercased() }) else {
                throw PackageDistributionError.no_products
            }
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
                },
                extras: try (extras ?? []).map { value in try parse("extras", value) { try ProductName($0) } },
                apps: apps,
                hooks: [InstallHook.before: hooks?.before, .after: hooks?.after].compactMapValues { $0 }
            )
        }

        static var frameSchema: Frame.Schema {
            .object([
                .init("products", .array(.string),
                      summary: "Executable products `sbm publish` builds, checks and packs onto PATH."),
                .init("extras", .array(.string), summary: "Executable products packed along but put on PATH only by `depaix install <name> --extras`."),
                .init("apps", .array(.of(AppFields.self)), summary: "Executable products published as signed .app bundles, installed into ~/Applications."),
                .init("hooks", .of(HookFields.self), summary: "Scripts depaix runs on the installing machine, before and after a release is put in place."),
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
