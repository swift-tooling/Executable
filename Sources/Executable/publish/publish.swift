import Arguments
import Distribution
import Foundation
import Interfaces
import IO
import Primitives
import Processes
import Readers
import Terminal
import Version
import Writers

/// `sbm publish`: a release build of a package's `.distribute` products, checked so it runs on
/// the oldest macOS allowed, packed as `<project>-<platform>.tar.gz` with its `release.json`
/// into the distribution tree, which is then regenerated and pushed with `syncer <route>`.
///
/// A release is a clean, pushed HEAD with a release tag (`sbm release`); the tag is the version.
/// A version is published once, unless `replace` says otherwise.
public enum Publish {
    public struct Options: Sendable {
        /// Don't push the tree, even when settings.frame names a route.
        public let local: Bool
        /// Publish over an existing release of this version.
        public let replace: Bool
        /// Build and check only: no release needed, nothing written.
        public let check: Bool

        public init(local: Bool = false, replace: Bool = false, check: Bool = false) {
            self.local = local
            self.replace = replace
            self.check = check
        }
    }

    public struct Outcome: Sendable {
        public let project: ProjectName
        /// Nil for a check.
        public let release: Release?
        public let releaseDirectory: URL?
        public let regenerated: DistributionTree.Regenerated?
        public let pushed: Bool
    }

    public static func run(
        project: URL,
        configuration: PackageConfiguration,
        settings: DistributionSettings,
        options: Options = .init(),
        output: TextSink = .standard
    ) async throws -> Outcome {
        guard !options.check else {
            _ = try await check(project: project, configuration: configuration, fallbackMinimum: settings.minimum, output: output)
            guard let distribution = configuration.distribution else { throw PublishError.not_distributed(project) }
            return Outcome(project: distribution.name, release: nil, releaseDirectory: nil, regenerated: nil, pushed: false)
        }
        let (distribution, platform, minimum) = try target(project: project, configuration: configuration, fallbackMinimum: settings.minimum)

        let release = try await releasePoint(at: project)
        let hooks = try await hooks(of: distribution, project: project)
        let tree = DistributionTree(root: settings.directory)
        let existing = tree.releaseDirectory(project: distribution.name, version: release.version)
        if FileSystem.default.exists(existing), !options.replace {
            throw PublishError.already_published(distribution.name, release.version)
        }
        output.line("Publishing \(distribution.name) \(release.version) (\(release.commit.prefix(12)))")

        let checked = try await buildAndCheck(
            project: project,
            configuration: configuration,
            distribution: distribution,
            platform: platform,
            minimum: minimum,
            output: output
        )

        let manuals = await manuals(of: checked, distribution: distribution, output: output)
        try await checkExamples(of: checked, with: manuals)
        let published = try await pack(
            checked,
            distribution: distribution,
            platform: platform,
            release: release,
            tree: tree,
            replace: options.replace,
            project: project,
            signing: configuration.signing,
            manuals: manuals,
            hooks: hooks
        )
        let regenerated = try tree.regenerate(settings: settings)
        output.line("Published \(published.directory.path)".ansi(.green))
        output.line("    \(published.release.artifacts.map { "\($0.path)  sha256 \($0.sha256)" }.joined(separator: "\n    "))".ansi(.brightBlack))
        for note in [regenerated.installerNote].compactMap({ $0 }) + regenerated.suiteNotes {
            output.line(note.ansi(.yellow))
        }

        let pushed = try await push(settings: settings, local: options.local, output: output)
        return Outcome(
            project: distribution.name,
            release: published.release,
            releaseDirectory: published.directory,
            regenerated: regenerated,
            pushed: pushed
        )
    }

    /// `sbm publish --check`: the release build and every check, nothing written and no release
    /// needed, so it works on a dirty tree and without settings.frame's `.distribution`.
    @discardableResult
    public static func check(
        project: URL,
        configuration: PackageConfiguration,
        fallbackMinimum: PlatformVersion? = nil,
        output: TextSink = .standard
    ) async throws -> [CheckedBinary] {
        let (distribution, platform, minimum) = try target(project: project, configuration: configuration, fallbackMinimum: fallbackMinimum)
        output.line("Checking \(distribution.name) (nothing is written)")
        for hook in try await hooks(of: distribution, project: project).keys.sorted(by: { $0.rawValue > $1.rawValue }) {
            output.line("    hook \(hook.rawValue)  \(distribution.hooks[hook] ?? "")".ansi(.brightBlack))
        }
        let checked = try await buildAndCheck(
            project: project,
            configuration: configuration,
            distribution: distribution,
            platform: platform,
            minimum: minimum,
            output: output
        )
        if !distribution.apps.isEmpty {
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("sbm-publish-check-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileSystem.default.remove(scratch) }
            for app in distribution.apps {
                let bundle = try await assembleApp(
                    app,
                    binaries: checked,
                    version: "0.0.0",
                    project: project,
                    signing: configuration.signing,
                    into: scratch
                )
                output.line("    \(bundle.lastPathComponent)  assembled, signed and verified".ansi(.brightBlack))
            }
        }
        let names = distribution.tools.map(\.raw) + distribution.apps.map(\.bundle.raw)
        output.line("Checks passed: \(names.joined(separator: ", ")) can be published for macOS \(minimum) and newer.".ansi(.green))
        return checked
    }

    static let iconFile = "AppIcon.icns"

    /// `<bundle>.app` in `directory`: the product's binary as `Contents/MacOS/<CFBundleExecutable>`,
    /// the package's Info.plist with this release's version, the binary's resource bundles in
    /// `Contents/Resources`, signed as one bundle and verified (`codesign --verify --strict`).
    static func assembleApp(
        _ app: PackageDistribution.App,
        binaries: [CheckedBinary],
        version: String,
        project: URL,
        signing: PackageSigning?,
        into directory: URL
    ) async throws -> URL {
        guard let binary = binaries.first(where: { $0.product == app.product }) else {
            throw PublishError.app_failed(app.bundle.raw, "its product \(app.product) wasn't built")
        }
        let plistFile = URL(fileURLWithPath: app.infoPlist, relativeTo: project).standardizedFileURL
        let read = try DataFileReader(plistFile).read(options: .init(missingFilePolicy: .returnEmpty))
        guard read.existed else { throw PublishError.app_failed(app.bundle.raw, "\(plistFile.path) doesn't exist") }
        guard var plist = try PropertyListSerialization.propertyList(from: read.data, format: nil) as? [String: Any] else {
            throw PublishError.app_failed(app.bundle.raw, "\(plistFile.path) isn't a dictionary")
        }
        guard let executable = plist["CFBundleExecutable"] as? String, executable == app.product.raw else {
            throw PublishError.app_failed(app.bundle.raw, "CFBundleExecutable in \(plistFile.lastPathComponent) must be \(app.product)")
        }
        plist["CFBundleShortVersionString"] = version
        plist["CFBundleVersion"] = version
        var icon: Data?
        if let path = app.icon {
            let file = URL(fileURLWithPath: path, relativeTo: project).standardizedFileURL
            let image = try DataFileReader(file).read(options: .init(missingFilePolicy: .returnEmpty))
            guard image.existed else { throw PublishError.app_failed(app.bundle.raw, "its icon \(file.path) doesn't exist") }
            guard image.data.starts(with: Data("icns".utf8)) else {
                throw PublishError.app_failed(app.bundle.raw, "its icon \(file.lastPathComponent) isn't an .icns file (iconutil -c icns makes one)")
            }
            icon = image.data
            plist["CFBundleIconFile"] = Self.iconFile
        }

        let bundle = directory.appendingPathComponent(app.bundle.raw, isDirectory: true)
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        try FileSystem.default.directory.create(contents.appendingPathComponent("MacOS", isDirectory: true))
        try FileWriter(contents.appendingPathComponent("Info.plist")).write(
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
            options: .overwriteWithoutBackup
        )
        try FileSystem.default.copy(binary.binary, to: contents.appendingPathComponent("MacOS").appendingPathComponent(executable))
        if let icon {
            try FileWriter(contents.appendingPathComponent("Resources").appendingPathComponent(Self.iconFile)).write(icon, options: .overwriteWithoutBackup)
        }
        if !binary.resources.isEmpty {
            let resources = contents.appendingPathComponent("Resources", isDirectory: true)
            try FileSystem.default.directory.create(resources)
            for resource in binary.resources {
                try FileSystem.default.copy(resource, to: resources.appendingPathComponent(resource.lastPathComponent))
            }
        }

        // the package's identity (this machine's from settings.frame), else ad-hoc: a bundle
        // with an Info.plist needs a signature that seals it
        let configuration = signing?.configuration(in: project, machineIdentity: SbmSettings.resolved.signIdentity)
            ?? CodeSigning.Configuration(identity: .adHoc)
        let signer: CodeSigning.Signer
        switch try await CodeSigning.resolve(configuration) {
        case .sign(let resolved):
            signer = resolved
        case .fallback(let fallback, let reason):
            guard let fallback else { throw PublishError.app_failed(app.bundle.raw, reason) }
            signer = fallback
        }
        _ = try await CodeSigning.sign(.init(
            target: bundle,
            signer: signer,
            entitlements: configuration.entitlements,
            hardenedRuntime: configuration.hardenedRuntime
        ))
        let verification = try await CodeSigning.verify(bundle)
        guard verification.valid else {
            throw PublishError.app_failed(app.bundle.raw, "the signature doesn't verify: \(verification.output)")
        }
        return bundle
    }

    /// Regenerates the index and pages from the tree as it is, then pushes it: after pruning by
    /// hand, or to retry a failed push.
    public static func reindex(
        settings: DistributionSettings,
        local: Bool = false,
        output: TextSink = .standard
    ) async throws -> (regenerated: DistributionTree.Regenerated, pushed: Bool) {
        let regenerated = try DistributionTree(root: settings.directory).regenerate(settings: settings)
        let projects = regenerated.index.projects.count
        let suites = regenerated.index.suites.count
        output.line("Regenerated \(settings.directory.path): \(projects) project\(projects == 1 ? "" : "s"), \(suites) suite\(suites == 1 ? "" : "s")".ansi(.green))
        for note in [regenerated.installerNote].compactMap({ $0 }) + regenerated.suiteNotes {
            output.line(note.ansi(.yellow))
        }
        return (regenerated, try await push(settings: settings, local: local, output: output))
    }

    // MARK: - Steps

    static func target(
        project: URL,
        configuration: PackageConfiguration,
        fallbackMinimum: PlatformVersion?
    ) throws -> (PackageDistribution, Platform, PlatformVersion) {
        guard let distribution = configuration.distribution else { throw PublishError.not_distributed(project) }
        guard let platform = Platform.current else { throw PublishError.unsupported_host }
        guard distribution.platforms == [platform] else {
            throw PublishError.cross_platform(distribution.platforms.filter { $0 != platform })
        }
        guard let minimum = distribution.minimum ?? fallbackMinimum else { throw PublishError.no_minimum }
        return (distribution, platform, minimum)
    }

    static func buildAndCheck(
        project: URL,
        configuration: PackageConfiguration,
        distribution: PackageDistribution,
        platform: Platform,
        minimum: PlatformVersion,
        output: TextSink
    ) async throws -> [CheckedBinary] {
        let products = try await build(project: project, configuration: configuration, distribution: distribution)
        let checked = try check(products, platform: platform, minimum: minimum, project: project)
        for binary in checked {
            let bundles = binary.resources.isEmpty ? "" : ", with \(binary.resources.map(\.lastPathComponent).joined(separator: ", "))"
            output.line("    \(binary.product)  macOS \(binary.minimum?.raw ?? "?") or newer, \(binary.size) bytes\(bundles)".ansi(.brightBlack))
        }
        return checked
    }

    @_spi(Testing) public struct ReleasePoint: Sendable {
        public let version: PublishedVersion
        public let commit: String
        public let notes: [String]

        public init(version: PublishedVersion, commit: String, notes: [String] = []) {
            self.version = version
            self.commit = commit
            self.notes = notes
        }
    }

    /// What changed in `version`: the subjects of the commits since the previous release tag
    /// that touch the package's own folder, newest first. Merges and pin bumps ("bump …") are left
    /// out; at most 30. A first release gets its most recent history.
    @_spi(Testing) public static func releaseNotes(at project: URL, version: ObjectVersion) async throws -> [String] {
        let tags = try await GitRepo.gitOut(project, ["tag", "--merged", "HEAD", "--list"])
            .split(whereSeparator: \.isNewline)
            .compactMap { tag -> (String, ObjectVersion)? in
                let name = tag.trimmingCharacters(in: .whitespaces)
                return ReleaseTag.version(of: name).map { (name, $0) }
            }
        let previous = tags.filter { $0.1 < version }.max { $0.1 < $1.1 }?.0
        let range = previous.map { "\($0)..HEAD" } ?? "HEAD"
        return try await GitRepo.gitOut(project, ["log", "--no-merges", "--format=%s", "-n", "60", range, "--", "."])
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("bump ") }
            .prefix(30)
            .map { String($0) }
    }

    /// The release HEAD is: clean, on its upstream, with a release tag pointing at it.
    static func releasePoint(at project: URL) async throws -> ReleasePoint {
        guard try await !GitRepo.isDirty(project) else { throw PublishError.dirty(project) }
        let commit = try await GitRepo.gitOut(project, ["rev-parse", "HEAD"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = try await GitRepo.gitOut(project, ["tag", "--points-at", "HEAD"])
            .split(whereSeparator: \.isNewline)
            .compactMap { ReleaseTag.version(of: $0.trimmingCharacters(in: .whitespaces)) }
        guard let version = tags.max() else {
            let latest = try? await GitRepo.latestRelease(at: project)
            throw PublishError.untagged(latest: latest.flatMap { $0 }.map(ReleaseTag.name(for:)))
        }
        let divergence = try await GitRepo.divergence(project)
        guard divergence.ahead == 0 else { throw PublishError.unpushed(divergence.ahead) }
        let notes = (try? await releaseNotes(at: project, version: version)) ?? []
        return ReleasePoint(version: PublishedVersion(version), commit: commit, notes: notes)
    }

    /// A release build of exactly the distributed products, signed as package.frame says.
    static func build(
        project: URL,
        configuration: PackageConfiguration,
        distribution: PackageDistribution
    ) async throws -> [(product: ProductName, binary: URL)] {
        let signing = configuration.signing.map {
            Build.Signing(defaultConfiguration: $0.configuration(in: project, machineIdentity: SbmSettings.resolved.signIdentity))
        } ?? Build.Signing()
        let request = Build.Request(
            project: project,
            config: .init(mode: .release, system: configuration.buildSystem),
            deploy: false,
            selection: .init(products: Set(distribution.builtProducts.map(\.raw))),
            signing: signing,
            source: .direct(arguments: ["publish"])
        )
        let plan = try await Build.resolve(request)
        SwiftBuildCommand.present(plan)
        _ = try await Build.execute(plan)
        let directory = BuildRecord.directory(project: project, mode: .release)
        return distribution.builtProducts.map { ($0, directory.appendingPathComponent($0.raw)) }
    }

    /// A built product that passed every check.
    public struct CheckedBinary: Sendable {
        public let product: ProductName
        public let binary: URL
        public let minimum: PlatformVersion?
        public let size: Int
        /// The resource bundles the binary loads (`Bundle.module`), packed beside it.
        public let resources: [URL]

        @_spi(Testing) public init(product: ProductName, binary: URL, minimum: PlatformVersion?, size: Int, resources: [URL] = []) {
            self.product = product
            self.binary = binary
            self.minimum = minimum
            self.size = size
            self.resources = resources
        }
    }

    /// Every binary parsed and checked; all violations of all products are reported together.
    static func check(
        _ products: [(product: ProductName, binary: URL)],
        platform: Platform,
        minimum: PlatformVersion,
        project: URL
    ) throws -> [CheckedBinary] {
        let buildDirectory = BuildRecord.directory(project: project, mode: .release)
        // a target's resources, built as `Package_Target.bundle` beside the products
        var bundles: [String: URL] = [:]
        for entry in try FileSystem.default.directory.entries(buildDirectory) where entry.kind == .directory {
            let name = entry.url.lastPathComponent
            guard name.hasSuffix(".bundle") else { continue }
            bundles[String(name.dropLast(".bundle".count))] = entry.url
        }

        var checked: [CheckedBinary] = []
        var problems: [(ProductName, String)] = []
        for (product, binary) in products {
            let read = try DataFileReader(binary).read(options: .init(missingFilePolicy: .returnEmpty))
            guard read.existed else {
                problems.append((product, "\(binary.path) wasn't built."))
                continue
            }
            let image: MachOImage
            do {
                image = try MachOImage(parsing: read.data)
            } catch {
                problems.append((product, error.localizedDescription))
                continue
            }
            let requirements = ArtifactCheck.Requirements(platform: platform, minimum: minimum)
            problems += ArtifactCheck.violations(of: image, requirements: requirements).map { (product, $0.description) }
            let resources = ArtifactCheck.referencedBundles(Array(bundles.keys), in: read.data).compactMap { bundles[$0] }
            let slice = image.slices.first { [.arm64, .arm64e, .x86_64].contains($0.architecture) }
            checked.append(.init(product: product, binary: binary, minimum: slice?.minimum, size: read.byteCount, resources: resources))
        }
        guard problems.isEmpty else { throw PublishError.checks_failed(problems.map { "\($0.0): \($0.1)" }) }
        return checked
    }

    /// Each distributed product's manual: what `<product> help --json` prints, when that is a
    /// manual of a schema this build reads. A product without one (not built on Arguments, or
    /// older) simply has none; publishing never fails on it. Runs the built binary, beside its
    /// resource bundles, with no input and a short timeout.
    @_spi(Testing) public static func manuals(
        of binaries: [CheckedBinary],
        distribution: PackageDistribution,
        output: TextSink = .standard
    ) async -> [ProductName: Data] {
        var manuals: [ProductName: Data] = [:]
        for binary in binaries where distribution.tools.contains(binary.product) {
            let result = try? await ProcessRunner().run(.init(
                executable: .path(binary.binary.path),
                arguments: ["help", "--json"],
                input: .none,
                outputLimit: 4 * 1024 * 1024,
                timeout: .seconds(10)
            ))
            guard let result, result.isSuccess,
                  let manual = try? JSONDecoder().decode(ArgumentManual.self, from: result.stdout),
                  manual.schema == ArgumentManual.currentSchema,
                  let json = try? manual.json() else {
                output.line("    no manual for \(binary.product) (it doesn't answer 'help --json')".ansi(.brightBlack))
                continue
            }
            manuals[binary.product] = Data((json + "\n").utf8)
            output.line("    manual for \(binary.product): \(Self.count(manual.command)) commands".ansi(.brightBlack))
        }
        return manuals
    }

    /// Every program with a manual checks its own examples (`help --check-examples`); a release
    /// with an example that doesn't work isn't published.
    @_spi(Testing) public static func checkExamples(
        of binaries: [CheckedBinary],
        with manuals: [ProductName: Data]
    ) async throws {
        var problems: [String] = []
        for binary in binaries where manuals[binary.product] != nil {
            let result = try await ProcessRunner().run(.init(
                executable: .path(binary.binary.path),
                arguments: ["help", "--check-examples"],
                input: .none,
                timeout: .seconds(10)
            ))
            guard !result.isSuccess else { continue }
            let said = (result.stderrText + result.stdoutText).trimmingCharacters(in: .whitespacesAndNewlines)
            problems.append("\(binary.product): \(said.isEmpty ? "help --check-examples failed" : said)")
        }
        guard problems.isEmpty else { throw PublishError.checks_failed(problems) }
    }

    private static func count(_ command: ArgumentManual.Command) -> Int {
        1 + command.commands.map(count).reduce(0, +)
    }

    /// The archive and `release.json`, staged under a hidden directory of the tree and moved into
    /// place in one rename, so a failed publish leaves the tree as it was.
    @_spi(Testing) public static func pack(
        _ binaries: [CheckedBinary],
        distribution: PackageDistribution,
        platform: Platform,
        release point: ReleasePoint,
        tree: DistributionTree,
        replace: Bool,
        project: URL? = nil,
        signing: PackageSigning? = nil,
        manuals: [ProductName: Data] = [:],
        hooks: [InstallHook: Data] = [:]
    ) async throws -> (release: Release, directory: URL) {
        let staging = tree.root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileSystem.default.remove(staging) }
        let payload = staging.appendingPathComponent("payload", isDirectory: true)
        let bin = payload.appendingPathComponent("bin", isDirectory: true)
        let releaseStage = staging.appendingPathComponent(point.version.raw, isDirectory: true)
        try FileSystem.default.directory.create(bin)
        try FileSystem.default.directory.create(releaseStage)

        var resources: [ProductName] = []
        var extraResources: [ProductName] = []
        for binary in binaries where distribution.tools.contains(binary.product) {
            try FileSystem.default.copy(binary.binary, to: bin.appendingPathComponent(binary.product.raw))
            for bundle in binary.resources {
                let name = try ProductName(bundle.lastPathComponent)
                let packed = resources + extraResources
                if !packed.contains(name) {
                    try FileSystem.default.copy(bundle, to: bin.appendingPathComponent(name.raw))
                }
                // only an extra's own when no product loads it as well
                if distribution.products.contains(binary.product) {
                    extraResources.removeAll { $0 == name }
                    if !resources.contains(name) { resources.append(name) }
                } else if !packed.contains(name) {
                    extraResources.append(name)
                }
            }
        }
        // whole seconds: release.json stores ISO 8601 without fractions, so the release returned
        // here equals the one read back from the tree
        var apps: [ProductName] = []
        if !distribution.apps.isEmpty {
            guard let project else { throw PublishError.app_failed(distribution.apps[0].bundle.raw, "no package directory to assemble it from") }
            let applications = payload.appendingPathComponent("Applications", isDirectory: true)
            for app in distribution.apps {
                _ = try await assembleApp(app, binaries: binaries, version: point.version.raw, project: project, signing: signing, into: applications)
                apps.append(app.bundle)
            }
        }
        try write(hooks, into: payload)
        let published = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        try FileWriter(payload.appendingPathComponent("BUILD")).write(
            [
                "project=\(distribution.name)",
                "version=\(point.version)",
                "commit=\(point.commit)",
                "platform=\(platform)",
                "built=\(ISO8601DateFormatter().string(from: published))",
            ].joined(separator: "\n") + "\n",
            options: .overwriteWithoutBackup
        )

        let archiveName = ReleaseManifest.archiveName(project: distribution.name, platform: platform)
        let archive = releaseStage.appendingPathComponent(archiveName)
        let tar = try await ProcessRunner().run(.init(
            executable: .path("/usr/bin/tar"),
            arguments: ["-czf", archive.path, "-C", payload.path] + (FileSystem.default.exists(bin) && !distribution.tools.isEmpty ? ["bin"] : []) + (apps.isEmpty ? [] : ["Applications"]) + (hooks.isEmpty ? [] : ["hooks"]) + ["BUILD"],
            // no AppleDouble `._` files for extended attributes
            environment: .inheritedUpdating(["COPYFILE_DISABLE": "1"])
        ))
        guard tar.isSuccess else { throw PublishError.archive_failed(tar.stderrText) }

        let archived = try DataFileReader(archive).read()
        let tools = binaries.filter { distribution.tools.contains($0.product) }
        let minimums = binaries.compactMap(\.minimum)
        let directory = ReleaseManifest.directory(project: distribution.name, version: point.version)
        let artifact = try Artifact(
            platform: platform,
            path: ArtifactPath("\(directory.raw)/\(archiveName)"),
            sha256: SHA256Digest.of(archived.data),
            size: archived.byteCount,
            products: distribution.products,
            links: distribution.links,
            resources: resources.sorted(),
            extras: distribution.extras + extraResources.sorted(),
            apps: apps,
            hooks: Array(hooks.keys),
            minimum: minimums.count == binaries.count ? minimums.max() : nil
        )
        let manualDirectory = releaseStage.appendingPathComponent("manual", isDirectory: true)
        for (product, manual) in manuals where tools.contains(where: { $0.product == product }) {
            try FileWriter(manualDirectory.appendingPathComponent("\(product.raw).json")).write(manual, options: .overwriteWithoutBackup)
        }
        let release = try Release(
            version: point.version,
            commit: point.commit,
            published: published,
            artifacts: [artifact],
            notes: point.notes,
            manuals: manuals.keys.filter { product in tools.contains { $0.product == product } }
        )
        let manifest = ReleaseManifest(project: distribution.name, summary: distribution.summary, kind: .tool, release: release)
        try FileWriter(releaseStage.appendingPathComponent(ReleaseManifest.fileName))
            .write(try DistributionCoding.encode(manifest), options: .overwriteWithoutBackup)

        let final = tree.releaseDirectory(project: distribution.name, version: point.version)
        try FileSystem.default.directory.create(final.deletingLastPathComponent())
        if FileSystem.default.exists(final) {
            guard replace else { throw PublishError.already_published(distribution.name, point.version) }
            try FileSystem.default.remove(final)
        }
        try FileSystem.default.move(releaseStage, to: final)
        return (release, final)
    }

    /// `syncer <route> --yes`, streamed; false when publishing stays local. Running `sbm publish`
    /// is the confirmation: syncer still prints its preflight, but the pseudo-terminal it runs on
    /// has no input, so its own question would wait forever.
    static func push(settings: DistributionSettings, local: Bool, output: TextSink) async throws -> Bool {
        guard !local else {
            output.line("Not pushed (--local).")
            return false
        }
        guard let route = settings.route else {
            output.line("Not pushed: settings.frame has no .distribution.route.".ansi(.yellow))
            return false
        }
        output.line("")
        output.line("syncer \(route) --yes")
        let result = try await ProcessRunner().run(
            .init(
                executable: .path("/usr/bin/env"),
                arguments: ["syncer", route, "--yes"],
                io: .pseudoTerminal,
                outputLimit: .max
            ),
            onStdout: { chunk in Terminal.write(chunk, to: .standardOutput) }
        )
        guard result.isSuccess else { throw PublishError.push_failed(route) }
        return true
    }
}

public enum PublishError: Error, Sendable, LocalizedError {
    case not_distributed(URL)
    case unsupported_host
    case cross_platform([Platform])
    case no_minimum
    case dirty(URL)
    case untagged(latest: String?)
    case unpushed(Int)
    case already_published(ProjectName, PublishedVersion)
    case checks_failed([String])
    case archive_failed(String)
    case push_failed(String)
    case no_settings
    case app_failed(String, String)

    public var errorDescription: String? {
        switch self {
        case .not_distributed(let url):
            "\(url.path)/package.frame has no .distribute: say which products to publish."
        case .unsupported_host:
            "This machine's platform has no distribution builds."
        case .cross_platform(let platforms):
            "Only this machine's platform can be built; drop \(platforms.map(\.rawValue).joined(separator: ", ")) from .distribute.platforms."
        case .no_minimum:
            "No minimum macOS: set .distribute.minimum in package.frame or .distribution.minimum in settings.frame."
        case .dirty(let url):
            "\(url.path) has uncommitted changes; publish a committed, released HEAD (or run with --check)."
        case .untagged(let latest):
            "HEAD has no release tag (latest: \(latest ?? "none")); release it first: sbm release <version>, or gm commit … --release patch."
        case .unpushed(let ahead):
            "HEAD is \(ahead) commit\(ahead == 1 ? "" : "s") ahead of its upstream; push before publishing."
        case .already_published(let project, let version):
            "\(project) \(version) is already published; release a new version, or --replace."
        case .checks_failed(let problems):
            "The binaries can't be published:\n    " + problems.joined(separator: "\n    ")
        case .archive_failed(let output):
            "tar failed: \(output)"
        case .push_failed(let route):
            "syncer \(route) failed; the tree is published locally. Retry with sbm publish --index."
        case .app_failed(let app, let reason):
            "\(app) can't be assembled: \(reason)"
        case .no_settings:
            "settings.frame has no .distribution: set at least .url (sbm publish --help)."
        }
    }
}
