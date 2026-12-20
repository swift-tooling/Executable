import Arguments
import Foundation
import IO

/// `sbm publish`: release build, checks, archive into the distribution tree, regenerate, push.
public enum SwiftPublishCommand: BoundArgumentCommand {
    public static let name = "publish"

    public struct Options: ArgumentGroup {
        @Opt(
            "project",
            short: "p",
            help: "Project directory (defaults to CWD)."
        )
        public var project: String?

        @Flag(
            "check",
            help: "Build and check the .distribute products only: no release tag needed, nothing written or pushed."
        )
        public var check: Bool

        @Flag(
            "local",
            short: "l",
            help: "Write the tree but don't push it, even when settings.frame names a route."
        )
        public var local: Bool

        @Flag(
            "replace",
            help: "Publish over an existing release of this version."
        )
        public var replace: Bool

        @Flag(
            "index",
            help: "Don't build: regenerate the index and pages from the tree as it is, then push it."
        )
        public var index: Bool

        public init() {}
    }

    public static func components() throws -> [CommandComponentLowerable] {
        [
            about(
                "Publish the package.frame .distribute products: a release build of the tagged, pushed HEAD, checked against the minimum macOS, packed into the distribution tree (settings.frame .distribution), which is regenerated and pushed with syncer <route>. --check builds and checks only."
            ),
            try params(Options.self),
            example("sbm publish --check", description: "Build and check only; no tag needed, nothing written."),
            example("sbm publish", description: "Publish the tagged HEAD and push the tree."),
            example("sbm publish --index", description: "Regenerate the pages and index from the tree as it is, and push it."),
        ]
    }

    public static func run(
        _ options: Options,
        invocation: ParsedInvocation
    ) async throws {
        let settings = try SbmSettings.load()

        if options.index {
            guard let distribution = settings.distribution else { throw PublishError.no_settings }
            guard !options.check, !options.replace, options.project == nil else {
                throw ArgumentValidationError("--index regenerates the tree as it is; it takes only --local.")
            }
            _ = try await Publish.reindex(settings: distribution, local: options.local)
            return
        }

        let project = try options.project.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
        } ?? FileSystem.cwd()
        guard let configuration = try PackageFrame.package(in: project) else {
            throw BuildObjectDiscoveryError.notFound(filename: PackageFrame.fileName, maxDepth: 1, startURL: project)
        }
        if options.check {
            guard !options.replace, !options.local else {
                throw ArgumentValidationError("--check writes nothing; drop --replace and --local.")
            }
            try await Publish.check(project: project, configuration: configuration, fallbackMinimum: settings.distribution?.minimum)
            return
        }
        guard let distribution = settings.distribution else { throw PublishError.no_settings }
        _ = try await Publish.run(
            project: project,
            configuration: configuration,
            settings: distribution,
            options: .init(local: options.local, replace: options.replace)
        )
    }
}
