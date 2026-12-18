import Arguments
import Foundation

/// `sbm build-recursively [root]` (`br`, `rb`, `recursively-build`): `sbm build -r` as its own
/// command. Builds every package below the root whose source changed since its last build.
public enum SwiftBuildRecursivelyCommand: BoundArgumentCommand {
    public static let name = "build-recursively"
    public static let aliases = [
        "br",
        "rb",
        "recursively-build",
    ]

    public struct Options: ArgumentGroup {
        @Arg(
            "root",
            help: "The directory to search (defaults to the current directory).",
            default: ""
        )
        public var root: String

        @Opt(
            "depth",
            short: "d",
            help: "How deep to search (root = 0; default 6)."
        )
        public var depth: Int?

        @Flag(
            "dry-run",
            short: "n",
            help: "List what would build (current, build with the reason, ignored), without building."
        )
        public var dryRun: Bool

        @Opt(
            "jobs",
            short: "j",
            help: "Build up to this many packages at once, each package's output printed when it finishes (default 1: one after another, output streamed)."
        )
        public var jobs: Int?

        public init() {}
    }

    public static func components() throws -> [CommandComponentLowerable] {
        [
            about(
                "Build every package below the root whose source changed since its last build, each as its own package.frame says. Like `sbm rr` without git: nothing is fetched, reset or discarded. Same as `sbm build -r`."
            ),
            try params(
                Options.self
            ),
        ]
    }

    public static func run(
        _ options: Options,
        invocation: ParsedInvocation
    ) async throws {
        try await RecursiveBuild.run(
            root: options.root.isEmpty
                ? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                : URL(fileURLWithPath: (options.root as NSString).expandingTildeInPath, isDirectory: true),
            depth: options.depth,
            dryRun: options.dryRun,
            jobs: options.jobs
        )
    }
}
