import Foundation

/// What a project's package.frame says about building it: the `package` binding.
///
///     let package: Package = .{
///         .build = .{ .arguments = ["--skip-products", "unifi_debug"] },
///         .deploy = .{ .products = ["unifi"] },
///     };
public struct PackageConfiguration: Sendable, Equatable {
    /// Raw sbm build flags `sbm build` starts from; this run's flags override them per field.
    public let buildArguments: [String]
    /// Executable products `sbm build` builds and deploys (unless `-l`); nil without a `.deploy` clause.
    public let deployProducts: [String]?
    /// How deployed products get to their destination: moved out of `.build` (default), or
    /// copied, so `.build` keeps them and the next build stays incremental.
    public let deployMethod: DeployMethod
    /// Where `.deploy` puts the products, relative to the package directory (`"../../../bin"`);
    /// nil is the machine's deploy directory. `--destination` still wins.
    public let deployDestination: String?
    /// Release when nil.
    public let mode: BuildMode?
    /// SwiftPM's build system (`.build.system`); nil is the toolchain's default.
    public let buildSystem: BuildSystem?
    /// Wipe the caches after a build when they exceed a size.
    public let wipe: WipePolicy?
    /// How `sbm build` signs the products it builds (unless `--sign` or `--ignore-frame`); nil leaves them unsigned.
    public let signing: PackageSigning?
    /// `sbm rr` never builds this package (a retired generation); `sbm build` by hand still does.
    public let ignore: Bool
    /// Directories, relative to the package, that are part of what it is built from although
    /// they are not Swift source: data the product reads at run time, such as a site's
    /// sources. Their files join the package's source fingerprint, so a change there makes
    /// `sbm rr`/`sbm build -r` rebuild the package and every package depending on it.
    public let inputs: [String]
    /// What `sbm publish` publishes (`.distribute`); nil when the package isn't distributed.
    public let distribution: PackageDistribution?

    public init(
        buildArguments: [String] = [],
        deployProducts: [String]? = nil,
        deployMethod: DeployMethod = .move,
        deployDestination: String? = nil,
        mode: BuildMode? = nil,
        buildSystem: BuildSystem? = nil,
        wipe: WipePolicy? = nil,
        signing: PackageSigning? = nil,
        ignore: Bool = false,
        inputs: [String] = [],
        distribution: PackageDistribution? = nil
    ) {
        self.buildArguments = buildArguments
        self.deployProducts = deployProducts
        self.deployMethod = deployMethod
        self.deployDestination = deployDestination
        self.mode = mode
        self.buildSystem = buildSystem
        self.wipe = wipe
        self.signing = signing
        self.ignore = ignore
        self.inputs = inputs
        self.distribution = distribution
    }

    /// `deployDestination` resolved against the package directory.
    public func deployDestination(
        in project: URL
    ) -> URL? {
        deployDestination.map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true, relativeTo: project)
                .standardizedFileURL
        }
    }

    /// Products a plain `sbm build` builds without deploying them: the `--products` in
    /// `.build.arguments` of a package without `.deploy` (an app that runs from its own `.app`).
    public var localProducts: [String] {
        guard deployProducts == nil else { return [] }
        var products: [String] = []
        var collecting = false
        for argument in buildArguments {
            if argument.hasPrefix("-") {
                collecting = argument == "--products"
                continue
            }
            guard collecting else { continue }
            products += argument.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        }
        return products
    }

    /// package.frame as sbm flags, for showing what a build does; nil for a plain release build.
    /// Deploying follows `.deploy`, not these.
    public var flaglessArguments: [String]? {
        var arguments = (mode == .debug ? ["--debug"] : []) + buildArguments
            + (buildSystem.map { ["(\($0.rawValue) build system)"] } ?? [])
        if let deployProducts {
            arguments += ["--products"] + deployProducts + ["--deploy"]
            if deployMethod == .copy { arguments += ["(copy)"] }
            if let deployDestination { arguments += ["--destination", deployDestination] }
        }
        if let signing {
            arguments += ["--sign", signing.identity.argumentValue]
        }
        return arguments.isEmpty ? nil : arguments
    }
}

/// `.sign` in package.frame: what the package's products are signed with.
///
///     .sign = .{
///         .identity = .apple_development,
///         .identifier = "com.example.tool",
///         .missing = .ad_hoc,
///     },
///
/// The identity is the package's preference. A machine can replace it with `.sign.identity` in
/// its settings.frame, and `--sign` replaces both for one run. When the chosen identity is not on
/// this machine, `.missing` decides: fail (default), sign ad-hoc, or leave the product unsigned.
public struct PackageSigning: Sendable, Equatable {
    public let identity: CodeSigning.IdentitySelector
    public let identifier: String?
    /// Relative to the package directory.
    public let entitlements: String?
    public let hardenedRuntime: Bool
    public let missing: CodeSigning.MissingIdentity

    public init(
        identity: CodeSigning.IdentitySelector,
        identifier: String? = nil,
        entitlements: String? = nil,
        hardenedRuntime: Bool = false,
        missing: CodeSigning.MissingIdentity = .fail
    ) {
        self.identity = identity
        self.identifier = identifier
        self.entitlements = entitlements
        self.hardenedRuntime = hardenedRuntime
        self.missing = missing
    }

    /// The signing configuration for a build of `project`, with this machine's identity (from
    /// settings.frame) in place of the package's when it has one.
    public func configuration(
        in project: URL,
        machineIdentity: CodeSigning.IdentitySelector? = nil
    ) -> CodeSigning.Configuration {
        .init(
            identity: machineIdentity ?? identity,
            identifier: identifier,
            entitlements: entitlements.map { URL(fileURLWithPath: $0, relativeTo: project) },
            hardenedRuntime: hardenedRuntime,
            missing: missing
        )
    }
}
