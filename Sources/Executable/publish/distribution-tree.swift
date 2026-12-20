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
    /// What a site folder's page reads besides index.json: title, URL and the client's commands.
    public static let siteConfiguration = "site.json"
    /// The files the last site copy wrote, so files the site dropped are removed.
    static let siteFiles = ".site-files"
    /// Names a site folder can't use: the tree writes them itself.
    static let reserved: Set<String> = [DistributionIndex.fileName, siteConfiguration, installer, siteFiles]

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
                for product in manifest.release.manuals {
                    let manual = url(ReleaseManifest.manualPath(project: project, version: version, product: product))
                    guard FileSystem.default.exists(manual) else { throw DistributionTreeError.missing_artifact(manual) }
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
        let client = settings.client.flatMap { index.project($0) }
        try write(
            try DistributionCoding.encode(SiteConfiguration(
                title: settings.title,
                url: settings.url,
                client: client?.name.raw,
                install: client.map { _ in "curl -fsSL \(settings.url)/\(Self.installer) | sh" },
                upgrade: client.map { "\($0.name.raw) upgrade" }
            )),
            to: root.appendingPathComponent(Self.siteConfiguration)
        )
        if let site = settings.site {
            written += try copySite(site)
        } else {
            try removeSiteFiles(keeping: [])
            try write(Data(DistributionPages.homepage(index: index, settings: settings).utf8), to: root.appendingPathComponent(Self.homepage))
        }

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

    /// Copies a site folder's files into the root, then removes the ones an earlier copy wrote
    /// that the folder no longer has. The folder is flat (the tree's directories are projects)
    /// and needs an index.html.
    private func copySite(_ site: URL) throws -> [URL] {
        guard FileSystem.default.exists(site) else { throw DistributionTreeError.site(site, "doesn't exist") }
        let entries = try FileSystem.default.directory.entries(site)
            .filter { !$0.url.lastPathComponent.hasPrefix(".") }
        if let directory = entries.first(where: { $0.kind != .file }) {
            throw DistributionTreeError.site(directory.url, "a site folder holds files only (the tree's folders are projects)")
        }
        let names = entries.map(\.url.lastPathComponent).sorted()
        guard names.contains(Self.homepage) else { throw DistributionTreeError.site(site, "has no \(Self.homepage)") }
        if let clash = names.first(where: { Self.reserved.contains($0) }) {
            throw DistributionTreeError.site(site.appendingPathComponent(clash), "is a name the tree writes itself")
        }
        var written: [URL] = []
        for name in names {
            let target = root.appendingPathComponent(name)
            try FileWriter(target).write(try DataFileReader(site.appendingPathComponent(name)).read().data, options: .overwriteWithoutBackup)
            written.append(target)
        }
        try removeSiteFiles(keeping: Set(names))
        try FileWriter(root.appendingPathComponent(Self.siteFiles)).write(names.joined(separator: "\n") + "\n", options: .overwriteWithoutBackup)
        return written
    }

    /// Removes files the last site copy wrote, except `keeping`.
    private func removeSiteFiles(keeping: Set<String>) throws {
        let list = try TextFileReader(root.appendingPathComponent(Self.siteFiles)).read(options: .init(missingFilePolicy: .returnEmpty))
        guard list.existed else { return }
        for name in list.text.split(whereSeparator: \.isNewline).map(String.init) where !keeping.contains(name) && !Self.reserved.contains(name) {
            let file = root.appendingPathComponent(name)
            if FileSystem.default.exists(file) { try FileSystem.default.remove(file) }
        }
        if keeping.isEmpty { try FileSystem.default.remove(root.appendingPathComponent(Self.siteFiles)) }
    }

    private func directories(in directory: URL) throws -> [URL] {
        try FileSystem.default.directory.entries(directory)
            .filter { $0.kind == .directory && !$0.url.lastPathComponent.hasPrefix(".") }
            .map(\.url)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

/// `site.json`: what a site folder's page needs besides the index.
public struct SiteConfiguration: Codable, Sendable, Equatable {
    public let title: String
    public let url: String
    /// The client project, when it's published.
    public let client: String?
    /// `curl -fsSL <url>/install.sh | sh`, when the client is published.
    public let install: String?
    /// `<client> upgrade`, when the client is published.
    public let upgrade: String?
}

public enum DistributionTreeError: Error, Sendable, LocalizedError {
    case unexpected(URL)
    case missing_manifest(URL)
    case unreadable_manifest(URL, String)
    case misplaced_manifest(URL)
    case missing_artifact(URL)
    case site(URL, String)

    public var errorDescription: String? {
        switch self {
        case .unexpected(let url): "\(url.path) doesn't belong in a distribution tree (projects hold version directories only)."
        case .missing_manifest(let url): "\(url.path) has no release.json."
        case .unreadable_manifest(let url, let reason): "\(url.path) can't be read: \(reason)"
        case .misplaced_manifest(let url): "\(url.path) describes another project or version than its directory."
        case .missing_artifact(let url): "\(url.path) is listed in its release.json but missing."
        case .site(let url, let reason): "site \(url.path): \(reason)"
        }
    }
}
