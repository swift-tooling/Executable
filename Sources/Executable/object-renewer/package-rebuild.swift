import Foundation
import plate

/// Whether a discovered package needs a build: the one decision `sbm rr`, its dry run and
/// `sbm build -r` share. A package is behind when a product's recorded source fingerprint
/// differs from the source on disk (`PackageVersionStatus`).
public enum PackageRebuild {
    public enum Decision {
        /// A nested Tests/ package: run by `sbm test`, never built here.
        case tests

        /// A nested Benchmarks/ package: run by `sbm bench`, never built here.
        case benchmarks

        /// package.frame says `.ignore = true` (a retired generation).
        case ignored

        /// Only a legacy build-object.pkl: `sbm modernize` first.
        case legacy

        /// No package.frame.
        case unconfigured

        case current(PackageVersionStatus)
        case behind(PackageVersionStatus)
    }

    public static func decide(
        _ directory: URL
    ) async throws -> Decision {
        if let file = try BuildObjectDiscovery.local(named: PackageFrame.fileName, in: directory) {
            switch try PackageFrame.read(file) {
            case .tests:
                return .tests

            case .benchmarks:
                return .benchmarks

            default:
                break
            }
        }

        guard let package = try PackageFrame.package(in: directory) else {
            return try BuildObjectDiscovery.local(named: BuildObjectDiscovery.legacyConfiguration, in: directory) != nil
                ? .legacy
                : .unconfigured
        }

        guard !package.ignore else {
            return .ignored
        }

        let status = try await PackageVersionStatus.inspect(
            at: directory,
            configuration: package
        )

        return status.behind.isEmpty
            ? .current(status)
            : .behind(status)
    }
}

/// `sbm build -r [root]` / `sbm build-recursively`: every package below the root whose source
/// changed since its last build, each built as its own package.frame says. No git: updating
/// repositories is `sbm rr`'s job.
public enum RecursiveBuild {
    public static let defaultDepth = 6

    public static func run(
        root: URL,
        depth: Int?,
        dryRun: Bool
    ) async throws {
        let root = root.standardizedFileURL
        let objects = try ObjectRenewer.discover(
            under: root,
            maxDepth: depth ?? defaultDepth,
            criteria: .init(upstream: false, compiled: true)
        )

        print("Build recursively".ansi(.bold))
        print("Root: \(root.path)".ansi(.brightBlack))
        print("Depth: \(depth ?? defaultDepth)".ansi(.brightBlack))
        if dryRun {
            print("Dry run: ON".ansi(.yellow))
        }
        print()

        var built: [String] = []
        var failed: [String] = []
        var current = 0

        let packages = objects
            .filter { $0.compilable != false }
            .map { URL(fileURLWithPath: $0.path, isDirectory: true).standardizedFileURL }
            .filter { (try? PackageFrame.package(in: $0)) != nil }
        // target directories only of packages that hold another package
        var targets: [String: [URL]] = [:]
        for outer in packages where packages.contains(where: { $0 != outer && $0.path.hasPrefix(outer.path + "/") }) {
            targets[outer.path] = (try? await PackageTargetDirectories.of(outer)) ?? []
        }

        for object in objects where object.compilable != false {
            let directory = URL(fileURLWithPath: object.path, isDirectory: true)
            let label = relative(directory, to: root)

            if let outer = enclosingPackage(of: directory, among: packages, targets: targets) {
                print("  part of  ".ansi(.brightBlack) + label.ansi(.brightBlack) + "  inside \(relative(outer, to: root))".ansi(.brightBlack))
                continue
            }

            switch try await PackageRebuild.decide(directory) {
            case .tests, .benchmarks, .unconfigured:
                continue

            case .ignored:
                print("  ignored  ".ansi(.brightBlack) + label.ansi(.brightBlack))

            case .legacy:
                print("  legacy   ".ansi(.yellow) + label + "  build-object.pkl: run `sbm modernize`".ansi(.brightBlack))

            case .current:
                current += 1
                print("  current  ".ansi(.brightBlack) + label)

            case .behind(let status):
                for product in status.behind {
                    print("  build    ".ansi(.bold) + label + "  \(product): \(status.reason(product) ?? "unknown")".ansi(.brightBlack))
                }

                guard !dryRun else {
                    continue
                }

                print()
                do {
                    try await ObjectRenewer.execute(in: directory)
                    built.append(label)
                } catch {
                    print("  failed   ".ansi(.red, .bold) + label + "  \(error)".ansi(.brightBlack))
                    failed.append(label)
                }
                print()
            }
        }

        print()
        guard !dryRun else {
            print("Dry run: nothing built.".ansi(.yellow))
            return
        }

        print("Built \(built.count), current \(current), failed \(failed.count).".ansi(.bold))
        for label in failed {
            print("  failed   ".ansi(.red) + label)
        }

        guard failed.isEmpty else {
            throw RecursiveBuildError.failures(failed)
        }
    }

    static func relative(
        _ directory: URL,
        to root: URL
    ) -> String {
        let path = directory.standardizedFileURL.path
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"

        guard path.hasPrefix(base) else {
            return path == root.path ? "." : path
        }

        return String(path.dropFirst(base.count))
    }
}

public enum RecursiveBuildError: Error, LocalizedError, Equatable {
    case failures([String])
    case rootWithoutRecursion(String)
    case flagsWithRecursion([String])

    public var errorDescription: String? {
        switch self {
        case .failures(let packages):
            "\(packages.count) package(s) failed to build: \(packages.joined(separator: ", "))."

        case .rootWithoutRecursion(let value):
            "'\(value)' is not a command; a root, --depth and --dry-run apply only with -r (sbm build -r [root])."

        case .flagsWithRecursion(let names):
            "With -r each package builds as its own package.frame says; these flags do not apply: \(names.map { "--\($0)" }.joined(separator: ", "))."
        }
    }
}

extension RecursiveBuild {
    /// The package that `directory` belongs to, when there is one: an enclosing package one of
    /// whose targets lies inside it (a service folder left behind after its services moved into
    /// one package). Such a package is built by the outer one, never on its own. A package that
    /// only lives in a subfolder of another (the site service inside `api/swift`) is not.
    public static func enclosingPackage(
        of directory: URL,
        among packages: [URL],
        targets: [String: [URL]]
    ) -> URL? {
        let path = directory.standardizedFileURL.path
        return packages.first { outer in
            outer.path != path
                && path.hasPrefix(outer.path.hasSuffix("/") ? outer.path : outer.path + "/")
                && PackageTargetDirectories.holds(directory, anyOf: targets[outer.path] ?? [])
        }
    }
}
