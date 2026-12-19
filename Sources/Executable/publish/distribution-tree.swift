import Distribution
import Foundation
import IO
import Readers
import Writers

/// The distribution tree on this machine: `<project>/<version>/` per release (its archives and
/// `release.json`), and the files derived from them: `index.json`, `<project>/latest`,
/// `index.html` and `install.sh`. Only `sbm publish` writes it; the derived files are
/// regenerated from the release manifests every time, never edited.
public struct DistributionTree: Sendable {
    public static let homepage = "index.html"
    public static let installer = "install.sh"

    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    public func url(_ path: ArtifactPath) -> URL {
        path.components.reduce(root) { $0.appendingPathComponent($1) }
    }

    public func releaseDirectory(project: ProjectName, version: PublishedVersion) -> URL {
        url(ReleaseManifest.directory(project: project, version: version))
    }

    /// Every release manifest in the tree. A release directory without a readable, matching
    /// `release.json` is an error: the tree is damaged and nothing is derived from it.
    public func manifests() throws -> [ReleaseManifest] {
        guard FileSystem.default.exists(root) else { return [] }
        var manifests: [ReleaseManifest] = []
        for projectDirectory in try directories(in: root) {
            guard let project = try? ProjectName(projectDirectory.lastPathComponent) else {
                throw DistributionTreeError.unexpected(projectDirectory)
            }
            for releaseDirectory in try directories(in: projectDirectory) {
                guard let version = try? PublishedVersion(releaseDirectory.lastPathComponent) else {
                    throw DistributionTreeError.unexpected(releaseDirectory)
                }
                let file = releaseDirectory.appendingPathComponent(ReleaseManifest.fileName)
                let read = try DataFileReader(file).read(options: .init(missingFilePolicy: .returnEmpty))
                guard read.existed else { throw DistributionTreeError.missing_manifest(releaseDirectory) }
                let manifest: ReleaseManifest
                do {
                    manifest = try DistributionCoding.decode(ReleaseManifest.self, from: read.data)
                } catch {
                    throw DistributionTreeError.unreadable_manifest(file, "\(error)")
                }
                guard manifest.project == project, manifest.release.version == version else {
                    throw DistributionTreeError.misplaced_manifest(file)
                }
                for artifact in manifest.release.artifacts where !FileSystem.default.exists(url(artifact.path)) {
                    throw DistributionTreeError.missing_artifact(url(artifact.path))
                }
                manifests.append(manifest)
            }
        }
        return manifests
    }

    public struct Regenerated: Sendable {
        public let index: DistributionIndex
        public let written: [URL]
        /// Why `install.sh` wasn't written, when it wasn't.
        public let installerNote: String?
        /// Suite members left out because they aren't published yet.
        public let suiteNotes: [String]
    }

    /// Writes `index.json`, every project's `latest`, `index.html` and (when the client project is
    /// published) `install.sh`.
    @discardableResult
    public func regenerate(
        settings: DistributionSettings,
        now: Date = Date()
    ) throws -> Regenerated {
        let manifests = try manifests()
        let published = Set(manifests.map(\.project))
        var suiteNotes: [String] = []
        var suites: [Suite] = []
        for suite in settings.suites {
            let missing = suite.projects.filter { !published.contains($0) }
            let present = suite.projects.filter { published.contains($0) }
            guard !present.isEmpty else {
                suiteNotes.append("suite \(suite.name) left out: none of its projects (\(missing.map(\.raw).joined(separator: ", "))) are published yet.")
                continue
            }
            if !missing.isEmpty {
                suiteNotes.append("suite \(suite.name): \(missing.map(\.raw).joined(separator: ", ")) not published yet; left out until it is.")
            }
            suites.append(try Suite(name: suite.name, summary: suite.summary, projects: present))
        }
        let index = try DistributionIndex.assemble(manifests, suites: suites, generated: now)
        var written: [URL] = []

        func write(_ data: Data, to file: URL) throws {
            try FileWriter(file).write(data, options: .overwriteWithoutBackup)
            written.append(file)
        }

        try write(try DistributionCoding.encode(index), to: root.appendingPathComponent(DistributionIndex.fileName))
        for project in index.projects {
            try write(
                Data(LatestFile.render(LatestFile.entries(for: project)).utf8),
                to: root.appendingPathComponent(project.name.raw).appendingPathComponent(LatestFile.fileName)
            )
        }
        try write(Data(DistributionPages.homepage(index: index, settings: settings).utf8), to: root.appendingPathComponent(Self.homepage))

        var installerNote: String?
        if let client = settings.client, let project = index.project(client) {
            try write(
                Data(DistributionPages.installer(client: project, settings: settings).utf8),
                to: root.appendingPathComponent(Self.installer)
            )
        } else if let client = settings.client {
            installerNote = "install.sh not written: the client project \(client) isn't published yet."
        } else {
            installerNote = "install.sh not written: settings.frame has no .distribution.client."
        }
        return Regenerated(index: index, written: written, installerNote: installerNote, suiteNotes: suiteNotes)
    }

    private func directories(in directory: URL) throws -> [URL] {
        try FileSystem.default.directory.entries(directory)
            .filter { $0.kind == .directory && !$0.url.lastPathComponent.hasPrefix(".") }
            .map(\.url)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

public enum DistributionTreeError: Error, Sendable, LocalizedError {
    case unexpected(URL)
    case missing_manifest(URL)
    case unreadable_manifest(URL, String)
    case misplaced_manifest(URL)
    case missing_artifact(URL)

    public var errorDescription: String? {
        switch self {
        case .unexpected(let url): "\(url.path) doesn't belong in a distribution tree (projects hold version directories only)."
        case .missing_manifest(let url): "\(url.path) has no release.json."
        case .unreadable_manifest(let url, let reason): "\(url.path) can't be read: \(reason)"
        case .misplaced_manifest(let url): "\(url.path) describes another project or version than its directory."
        case .missing_artifact(let url): "\(url.path) is listed in its release.json but missing."
        }
    }
}
