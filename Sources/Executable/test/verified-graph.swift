import Foundation
import IO
import Readers
import Version
import Writers

/// Remembers that a test package's dependency graph passed `Tests.verifyGraph`, in
/// `.build/sbm/verified-graph`, so SwiftPM is asked again only when the graph can have changed.
///
/// The graph follows from the manifests on this disk (the package's, its parent's and those of
/// other path dependencies) and from the revisions in the package's `Package.resolved`. The
/// record lists each of those files with its fingerprint and counts only while all of them
/// match. A refused graph is never recorded.
@_spi(Testing) public struct VerifiedGraph: Sendable {
    public let package: URL
    public let parent: URL

    public init(package: URL, parent: URL) {
        self.package = package.resolvingSymlinksInPath().standardizedFileURL
        self.parent = parent.resolvingSymlinksInPath().standardizedFileURL
    }

    public var isCurrent: Bool {
        guard let record = try? TextFileReader(file).read(options: .init(missingFilePolicy: .returnEmpty)),
              record.existed
        else { return false }

        var recorded: Set<String> = []
        for line in record.text.split(whereSeparator: \.isNewline) {
            // `<fingerprint>\t<path>`
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2,
                  Self.fingerprint(URL(fileURLWithPath: parts[1])) == parts[0]
            else { return false }
            recorded.insert(parts[1])
        }
        return recorded.isSuperset(of: required.map(\.path))
    }

    /// Called after SwiftPM answered, which may itself have updated `Package.resolved`.
    func record(_ graph: SwiftPackageGraph) {
        let build = package.appendingPathComponent(".build", isDirectory: true).path + "/"
        let local = graph.packages
            .compactMap(\.path)
            .map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL }
            .filter { !$0.path.hasPrefix(build) }
            .map { $0.appendingPathComponent("Package.swift") }

        var lines: Set<String> = []
        for input in required + local {
            guard let fingerprint = Self.fingerprint(input) else { return }
            lines.insert("\(fingerprint)\t\(input.path)")
        }
        _ = try? FileWriter(file).write(lines.sorted().joined(separator: "\n"), options: .overwriteWithoutBackup)
    }
}

private extension VerifiedGraph {
    var file: URL {
        package
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("sbm", isDirectory: true)
            .appendingPathComponent("verified-graph")
    }

    var required: [URL] {
        [
            package.appendingPathComponent("Package.swift"),
            package.appendingPathComponent("Package.resolved"),
            parent.appendingPathComponent("Package.swift"),
        ]
    }

    /// `missing` for a file that isn't there (a package with only path dependencies has no
    /// `Package.resolved`); nil when it can't be read, which matches no record.
    static func fingerprint(_ file: URL) -> String? {
        guard let read = try? DataFileReader(file).read(options: .init(missingFilePolicy: .returnEmpty)) else { return nil }
        return read.existed ? ContentFingerprint.fingerprint(for: read.data).description : "missing"
    }
}
