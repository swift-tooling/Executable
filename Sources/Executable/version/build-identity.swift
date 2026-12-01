import Foundation
import Interfaces
import Readers
import Version
import Writers

/// What a binary was built from, written beside it in `<product>.metadata`: in the deploy
/// directory after a successful deploy, and in `.build/<mode>/` after every successful build.
/// It replaces compiled.pkl: a failed build, or a machine that did not update, never looks
/// current, because only a successful build or deploy writes it.
public struct BuildIdentity: Sendable, Equatable {
    /// The newest release tag reachable from the built commit; nil before the first release.
    public let version: ObjectVersion?
    public let commit: String
    public let dirty: Bool
    /// The package's source fingerprint ([SourceFingerprint]); what decides whether a build is current.
    public let source: String?

    public init(version: ObjectVersion?, commit: String, dirty: Bool, source: String? = nil) {
        self.version = version
        self.commit = commit
        self.dirty = dirty
        self.source = source
    }

    /// This identity with the source fingerprint taken before a build.
    public func with(source: String?) -> BuildIdentity {
        .init(version: version, commit: commit, dirty: dirty, source: source)
    }

    /// The identity of HEAD; nil outside a git repository.
    public static func current(at directory: URL) async -> BuildIdentity? {
        guard let commit = try? await GitRepo.gitOut(directory, ["rev-parse", "HEAD"])
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !commit.isEmpty
        else { return nil }
        return .init(
            version: (try? await GitRepo.latestRelease(at: directory)) ?? nil,
            commit: commit,
            dirty: (try? await GitRepo.isDirty(directory)) ?? true
        )
    }

    /// `compiled version += 1.4.0` when the version differs from what the products' metadata
    /// held before this build (or there was none), `compiled version == 1.4.0` when it does not.
    public func versionLine(previous: [ObjectVersion?]) -> String {
        guard let version else { return "compiled version: untagged (\(commit.prefix(7)))" }
        let name = ReleaseTag.name(for: version)
        return previous.allSatisfy { $0 == version }
            ? "compiled version == \(name)"
            : "compiled version += \(name)"
    }

    var metadataLines: [String] {
        [
            "Version=\(version.map(ReleaseTag.name(for:)) ?? "")",
            "Commit=\(commit)",
            "Dirty=\(dirty)",
        ] + (source.map { ["Source=\($0)"] } ?? [])
    }
}

extension ProductMetadata {
    /// The metadata of a product in `root` (a deploy directory or a build directory), or nil
    /// when no deploy or build recorded it there.
    public static func read(product: String, in root: URL) throws -> ProductMetadata? {
        let file = root.appendingPathComponent("\(product).metadata")
        let result = try TextFileReader(file).read(options: .init(missingFilePolicy: .returnEmpty))
        return result.existed ? .init(parsing: result.text) : nil
    }
}

/// The record a successful build leaves beside its binaries in `.build/<mode>/`, deployed or
/// not. A product that is not deployed (an app running from its own `.app`, whose binary links
/// into `.build`) is current while this records HEAD; wiping `.build` removes the binary and the
/// record together, so the next renewal builds again.
public enum BuildRecord {
    public static func directory(project: URL, mode: Build.Config.Mode) -> URL {
        project
            .standardizedFileURL
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent(Build.Config(mode: mode).buildDirComponent, isDirectory: true)
    }

    /// `identity` is nil outside a git repository (a deployed tree synced without `.git`):
    /// the source fingerprint is then still recorded, so `sbm rb` there knows what is current.
    public static func write(
        products: [String],
        project: URL,
        mode: Build.Config.Mode,
        identity: BuildIdentity?,
        source: String? = nil
    ) throws {
        let directory = directory(project: project, mode: mode)
        let identityLines = identity?.metadataLines
            ?? (source.map { ["Source=\($0)"] } ?? [])
        let content = ([
            "ProjectRootPath=\(project.path)",
            "BuildType=\(Build.Config(mode: mode).buildDirComponent)",
            "BuiltAt=\(ISO8601DateFormatter().string(from: Date()))",
        ] + identityLines).joined(separator: "\n")
        for product in products {
            try FileWriter(directory.appendingPathComponent("\(product).metadata"))
                .write(content, options: .overwriteWithoutBackup)
        }
    }
}
