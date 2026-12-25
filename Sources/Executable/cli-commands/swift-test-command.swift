import Primitives
import Arguments
import Foundation
import IO

public enum SwiftTestCommand: BoundArgumentCommand {
    public static let name = "test"

    public enum SelectionError: Error, LocalizedError {
        case conflictingOptions
        case argumentsForSeveral([String])
        public var errorDescription: String? {
            switch self {
            case .conflictingOptions:
                "Choose only one of --all, --live, --group and --product."
            case .argumentsForSeveral(let products):
                "Arguments after -- go to one product, and this runs \(products.joined(separator: ", ")): choose one with --product."
            }
        }
    }

    public struct Options: ArgumentGroup {
        @Opt("project", short: "p", help: "Project directory (defaults to CWD).")
        public var project: String?

        @Flag("all", help: "Run every product except the interactive and live ones.")
        public var all: Bool

        @Flag("live", help: "Run the live products (real services, network, credentials).")
        public var live: Bool

        @Opt("group", help: "Run a named group.")
        public var group: String?

        @Opt("product", help: "Run one product.")
        public var product: String?

        @Flag("changed", help: "Run only the flows the unpushed changes touch (TestFlows products with coverage; others run in full).")
        public var changed: Bool

        @Opt("since", help: "With --changed: compare with this ref instead of the upstream's merge base.")
        public var since: String?

        @Group("tidy")
        public var tidy: SwiftTidyOptions

        public init() {}
    }

    public static func components() throws -> [CommandComponentLowerable] {
        [
            about("Run the test products of the nested Tests/ package, as declared in its package.frame (debug)."),
            try params(Options.self),
            example("sbm test", description: "The Tests/ package's primary product."),
            example("sbm test --group flows", description: "One group of test products."),
            example("sbm test -- --failed-last -v", description: "What follows -- goes to the product (sbm test -- help lists what it takes)."),
        ]
    }

    public static func run(
        _ options: Options,
        invocation: ParsedInvocation
    ) async throws {
        try await run(options, kind: .tests, arguments: invocation.passthrough)
    }

    static func run(_ options: Options, kind: Tests.Kind, arguments: [String] = []) async throws {
        let choices = [options.all, options.live, options.group != nil, options.product != nil].filter { $0 }.count
        guard choices <= 1 else { throw SelectionError.conflictingOptions }
        let selection: TestConfiguration.Selection
        if options.all { selection = .all }
        else if options.live { selection = .live }
        else if let group = options.group { selection = .group(group) }
        else if let product = options.product { selection = .product(product) }
        else { selection = .primary }

        let root = try options.project.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileSystem.cwd()
        var environment: [String: String] = [:]
        if options.changed || options.since != nil {
            environment[changedEnvironmentKey] = options.since ?? "1"
        }
        try await run(at: root, selection: selection, kind: kind, arguments: arguments, steps: SwiftBuildSteps().with(options.tidy), environment: environment)
    }

    /// What TestFlows reads to choose flows by the changed files
    /// (`TestFlowArguments.changedEnvironmentKey`): `1` for the upstream's
    /// merge base, else a ref.
    static let changedEnvironmentKey = "TESTFLOWS_CHANGED"

    /// Runs the plan. With `steps` (the `test`/`bench` commands themselves), tidies the packages
    /// it ran in before and after, including their `.wipe.above`; build and pack pass none,
    /// because their own after-step covers these packages.
    static func run(
        at root: URL,
        selection: TestConfiguration.Selection,
        kind: Tests.Kind,
        arguments: [String] = [],
        steps: SwiftBuildSteps? = nil,
        environment: [String: String] = [:],
        output: TextSink = .standard
    ) async throws {
        let plan = try await Tests.resolve(at: root, selection: selection, kind: kind)
        let products = plan.runs.flatMap(\.products)
        guard arguments.isEmpty || products.count == 1 else {
            throw SelectionError.argumentsForSeveral(products)
        }
        var environment = environment
        // The product writes to a pipe; only this process knows where that ends up.
        environment["TESTFLOWS_COLOR"] = isatty(STDOUT_FILENO) == 1 ? "1" : "0"
        environment["TESTFLOWS_ROOT"] = try FileSystem.cwd().path
        var packages: [URL] = []
        for run in plan.runs where !packages.contains(run.package) {
            packages.append(run.package)
        }
        if let steps {
            try await SwiftBuildSteps.tidy(packages, clean: steps.cleanBefore, wipe: steps.wipeBefore, output: output)
        }
        for run in plan.runs {
            output.line("\(run.package.appendingPathComponent("Package.swift").path): \(run.products.joined(separator: ", "))")
        }
        let verb = kind == .benchmarks ? "sbm bench" : "sbm test"
        try await Tests.execute(plan, arguments: arguments, environment: environment, output: output) { product in
            selection == .primary ? "\(verb) --" : "\(verb) --product \(product) --"
        }
        if let steps {
            try await SwiftBuildSteps.tidyAfter(packages, clean: steps.clean, wipe: steps.wipe, output: output)
        }
    }
}

public enum SwiftBenchCommand: BoundArgumentCommand {
    public static let name = "bench"

    public static func components() throws -> [CommandComponentLowerable] {
        [
            about("Run the benchmark products of the nested Benchmarks/ package, as declared in its package.frame (release)."),
            try params(SwiftTestCommand.Options.self),
        ]
    }

    public static func run(
        _ options: SwiftTestCommand.Options,
        invocation: ParsedInvocation
    ) async throws {
        try await SwiftTestCommand.run(options, kind: .benchmarks, arguments: invocation.passthrough)
    }
}
