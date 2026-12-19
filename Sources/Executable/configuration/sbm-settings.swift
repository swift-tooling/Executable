import Distribution
import Foundation
import Frame
import IO
import Readers
import Roots

/// sbm's settings for this machine: `.config/sbm/settings.frame` in each root, home first.
///
///     import Executable;
///
///     let settings: Settings = .{
///         .deploy = "~/sbm-bin",
///         .sign = .{ .identity = "fingerprint:<SHA1>" },
///     };
///
/// `.deploy` is where builds deploy to and where deployed products and their metadata are
/// read from; without a settings file it is `~/sbm-bin`. `.sign.identity` is the identity this
/// machine signs with, in place of the one a package.frame `.sign` names. `.distribution` is
/// where `sbm publish` writes the distribution tree and how it is served ([DistributionSettings]).
/// Each field comes from the first root (home first) that sets it.
public struct SbmSettings: Sendable, Equatable {
    public static let location = RootLocation.config("sbm")
    public static let fileName = "settings.frame"
    public static let defaultDeploy = "~/sbm-bin"

    /// As written in the file; nil means the default.
    public let deploy: String?
    /// This machine's signing identity; nil keeps the package's.
    public let signIdentity: CodeSigning.IdentitySelector?
    /// `sbm publish`'s tree and server; nil until a root sets `.distribution`.
    public let distribution: DistributionSettings?
    /// The first file that set a field; nil when no root has one.
    public let source: URL?

    public init(
        deploy: String? = nil,
        signIdentity: CodeSigning.IdentitySelector? = nil,
        distribution: DistributionSettings? = nil,
        source: URL? = nil
    ) {
        self.deploy = deploy
        self.signIdentity = signIdentity
        self.distribution = distribution
        self.source = source
    }

    /// `.deploy` with `~` and home-relative paths expanded.
    public var deploymentDirectory: URL {
        Self.expand(deploy ?? Self.defaultDeploy)
    }

    public static func expand(_ path: String, home: URL = Roots.home) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2)), isDirectory: true) }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        return home.appendingPathComponent(path, isDirectory: true)
    }

    /// Each field from the first settings file in the roots (home first) that sets it.
    public static func load(roots: RootSet = Roots.load()) throws -> SbmSettings {
        var deploy: String?
        var signIdentity: CodeSigning.IdentitySelector?
        var distribution: DistributionSettings?
        var source: URL?
        for (_, directory) in roots.existing(location) {
            let file = directory.appendingPathComponent(fileName)
            guard FileSystem.default.exists(file) else { continue }
            let settings = try parse(TextFileReader(file).read().text, source: file)
            if settings.deploy != nil || settings.signIdentity != nil || settings.distribution != nil {
                source = source ?? file
            }
            deploy = deploy ?? settings.deploy
            signIdentity = signIdentity ?? settings.signIdentity
            distribution = distribution ?? settings.distribution
            if deploy != nil, signIdentity != nil, distribution != nil { break }
        }
        return SbmSettings(deploy: deploy, signIdentity: signIdentity, distribution: distribution, source: source)
    }

    public static func parse(_ source: String, source file: URL? = nil) throws -> SbmSettings {
        let document = try Frame.parse(source, environment: ExecutableFrame.environment)
        guard document.binding(named: "settings")?.type?.components.last == "Settings" else {
            throw SbmSettingsError.missing_binding
        }
        let fields = try document.decode(Fields.self, binding: "settings")
        return SbmSettings(
            deploy: fields.deploy,
            signIdentity: try fields.sign.map { try CodeSigning.IdentitySelector(argument: $0.identity.value) },
            distribution: try fields.distribution.map { try $0.settings() },
            source: file
        )
    }

    /// What the commands use: the settings file, or the defaults when it is missing or broken
    /// (a broken file is reported, never silently ignored).
    public static var resolved: SbmSettings {
        do {
            return try load()
        } catch {
            fputs("warning: \(location)/\(fileName): \(error.localizedDescription); using the defaults (deploy to \(defaultDeploy), the package's signing identity)\n", stderr)
            return SbmSettings()
        }
    }

    struct Fields: Codable, Sendable, FrameDescribable {
        let deploy: String?
        let sign: SignFields?
        let distribution: DistributionFields?

        static var frameSchema: Frame.Schema {
            .object([
                .init("deploy", .string, summary: "Where builds deploy to and deployed products are read from; ~/sbm-bin by default. ~ and home-relative paths are expanded."),
                .init("sign", .of(SignFields.self)),
                .init("distribution", .of(DistributionFields.self)),
            ], summary: "sbm's settings for this machine: the `settings` binding of .config/sbm/settings.frame.")
        }
    }

    struct SignFields: Codable, Sendable, FrameDescribable {
        let identity: PackageFrame.IdentityField

        static var frameSchema: Frame.Schema {
            .object([
                .init("identity", .init(.any, summary: "The identity this machine signs with: .ad_hoc, .apple_development, .developer_id_application, .apple_distribution, or \"fingerprint:<SHA1>\"."), required: true),
            ], summary: "How this machine signs packages whose package.frame has `.sign`: its identity replaces the package's.")
        }
    }
}

public enum SbmSettingsError: Error, Sendable, LocalizedError {
    case missing_binding

    public var errorDescription: String? {
        switch self {
        case .missing_binding: return "settings.frame must declare `let settings: Settings`."
        }
    }
}

/// `.distribution` in settings.frame: where `sbm publish` keeps the distribution tree and how
/// the server and its homepage name things.
///
///     .distribution = .{
///         .url = "https://dist.example.lan",
///         .route = "dist",
///         .client = "getit",
///         .title = "Our tools",
///         .minimum = "26.0",
///         .suites = .{
///             .team = .{ .summary = "What every teammate needs", .projects = ["app", "tool"] },
///         },
///     },
///
/// The tree on this machine is the source of truth (`.directory`, default
/// `~/.local/share/sbm/dist`); `sbm publish` regenerates its index and pages, then runs
/// `syncer <route>` to push it, unless `.route` is unset or `--local` is given.
public struct DistributionSettings: Sendable, Equatable {
    public static let defaultDirectory = "~/.local/share/sbm/dist"

    public let directory: URL
    /// The served root, without a trailing `/` (`https://dist.example.lan`).
    public let url: String
    /// The syncer route that pushes the tree; nil keeps publishing local.
    public let route: String?
    /// The project whose binary installs the others; `install.sh` bootstraps it.
    public let client: ProjectName?
    /// The homepage's heading and title.
    public let title: String
    /// The oldest macOS binaries must run on, unless a package.frame `.distribute.minimum` says otherwise.
    public let minimum: PlatformVersion?
    /// Named sets of projects (`depaix install team`), by name.
    public let suites: [Suite]
    /// A folder of static files (index.html, style.css, app.js) copied into the tree as its
    /// homepage, rendering from index.json and site.json; nil keeps the built-in page.
    public let site: URL?

    public init(
        directory: URL,
        url: String,
        route: String? = nil,
        client: ProjectName? = nil,
        title: String = "Distribution",
        minimum: PlatformVersion? = nil,
        suites: [Suite] = [],
        site: URL? = nil
    ) throws(DistributionSettingsError) {
        guard let parsed = URL(string: url), ["https", "http"].contains(parsed.scheme ?? ""), parsed.host != nil,
              !url.hasSuffix("/"), parsed.query == nil, parsed.fragment == nil,
              !url.contains("\'"), !url.contains(" ")
        else { throw .invalid_url(url) }
        if let route {
            guard !route.isEmpty, route.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
                throw .invalid_route(route)
            }
        }
        self.directory = directory.standardizedFileURL
        self.url = url
        self.route = route
        self.client = client
        self.title = title
        self.minimum = minimum
        self.suites = suites.sorted { $0.name < $1.name }
        self.site = site?.standardizedFileURL
    }
}

public enum DistributionSettingsError: Error, Sendable, Equatable, LocalizedError {
    case invalid_url(String)
    case invalid_route(String)
    case invalid_client(String)
    case invalid_minimum(String)
    case invalid_suite(String, String)

    public var errorDescription: String? {
        switch self {
        case .invalid_url(let url): "settings.frame .distribution.url '\(url)' must be an http(s) URL with a host and no trailing /, query or quote."
        case .invalid_route(let route): "settings.frame .distribution.route '\(route)' must be a syncer route name."
        case .invalid_client(let client): "settings.frame .distribution.client '\(client)' isn't a project name."
        case .invalid_minimum(let minimum): "settings.frame .distribution.minimum '\(minimum)' isn't a macOS version (26.0)."
        case .invalid_suite(let name, let reason): "settings.frame .distribution.suites.\(name): \(reason)"
        }
    }
}

extension SbmSettings {
    struct DistributionFields: Codable, Sendable, FrameDescribable {
        let directory: String?
        let url: String
        let route: String?
        let client: String?
        let title: String?
        let minimum: String?
        let suites: [String: SuiteFields]?
        let site: String?

        struct SuiteFields: Codable, Sendable, FrameDescribable {
            let summary: String?
            let projects: [String]

            static var frameSchema: Frame.Schema {
                .object([
                    .init("projects", .array(.string), required: true, summary: "The projects `depaix install <suite>` installs, in order."),
                    .init("summary", .string, summary: "One line for the homepage and `depaix search`."),
                ], summary: "A named set of projects installed together.")
            }
        }

        func settings() throws -> DistributionSettings {
            let client = try client.map { value -> ProjectName in
                guard let name = try? ProjectName(value) else { throw DistributionSettingsError.invalid_client(value) }
                return name
            }
            let minimum = try minimum.map { value -> PlatformVersion in
                guard let version = try? PlatformVersion(value) else { throw DistributionSettingsError.invalid_minimum(value) }
                return version
            }
            let suites = try (suites ?? [:]).sorted { $0.key < $1.key }.map { name, fields -> Suite in
                guard let suiteName = try? ProjectName(name) else {
                    throw DistributionSettingsError.invalid_suite(name, "not a valid name (lowercase letters, digits, - and _)")
                }
                var members: [ProjectName] = []
                for project in fields.projects {
                    guard let member = try? ProjectName(project) else {
                        throw DistributionSettingsError.invalid_suite(name, "'\(project)' isn't a project name")
                    }
                    members.append(member)
                }
                do {
                    return try Suite(name: suiteName, summary: fields.summary ?? "", projects: members)
                } catch {
                    throw DistributionSettingsError.invalid_suite(name, error.localizedDescription)
                }
            }
            return try DistributionSettings(
                directory: SbmSettings.expand(directory ?? DistributionSettings.defaultDirectory),
                url: url,
                route: route,
                client: client,
                title: title ?? "Distribution",
                minimum: minimum,
                suites: suites,
                site: site.map { SbmSettings.expand($0) }
            )
        }

        static var frameSchema: Frame.Schema {
            .object([
                .init("url", .string, required: true, summary: "Where the tree is served (\"https://dist.example.lan\"); install.sh and the homepage use it."),
                .init("directory", .string, summary: "The distribution tree on this machine; ~/.local/share/sbm/dist by default."),
                .init("route", .string, summary: "The syncer route `sbm publish` runs to push the tree; without it publishing stays local."),
                .init("client", .string, summary: "The project that installs the others; install.sh bootstraps it and the homepage shows its commands."),
                .init("title", .string, summary: "The homepage's title; \"Distribution\" by default."),
                .init("minimum", .string, summary: "The oldest macOS published binaries must run on (\"26.0\"), unless a package.frame says otherwise."),
                .init("site", .string, summary: "A folder of static files (index.html, style.css, app.js) to use as the homepage instead of the built-in one; it renders from index.json and site.json. ~ is expanded."),
                .init("suites", .init(.any, summary: "Named sets of projects: .{ .team = .{ .summary = \"…\", .projects = [\"app\", \"tool\"] } }. A project that isn't published yet is left out of the index until it is.")),
            ], summary: "Where `sbm publish` writes the distribution tree and how it is served.")
        }
    }
}
