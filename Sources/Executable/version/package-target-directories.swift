import Foundation
import IO
import Readers
import Version
import Writers

/// The directories a package's targets are built from, from `swift package dump-package`,
/// cached in `.build/sbm/target-directories` against the fingerprint of `Package.swift`.
///
/// Used where a package sits inside another: it belongs to the outer package (not built on
/// its own, and part of the outer package's source) only when one of the outer package's
/// target directories lies inside it. A service folder left behind after its services moved
/// into one package qualifies; a separate package that only lives in a subfolder does not.
public enum PackageTargetDirectories {
    public static func of(
        _ package: URL
    ) async throws -> [URL] {
        let package = package.resolvingSymlinksInPath().standardizedFileURL
        let manifest = package.appendingPathComponent("Package.swift")
        let manifestRead = try DataFileReader(manifest).read(
            options: .init(missingFilePolicy: .returnEmpty)
        )

        guard manifestRead.existed else {
            return []
        }

        let manifestFingerprint = ContentFingerprint.fingerprint(for: manifestRead.data).description
        let cache = package
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("sbm", isDirectory: true)
            .appendingPathComponent("target-directories")

        let cached = try TextFileReader(cache).read(
            options: .init(missingFilePolicy: .returnEmpty)
        )

        if cached.existed {
            var lines = cached.text.split(whereSeparator: \.isNewline).map(String.init)
            if lines.first == "Manifest=\(manifestFingerprint)" {
                lines.removeFirst()
                return lines.compactMap { line in
                    guard line.hasPrefix("Path=") else { return nil }
                    return URL(fileURLWithPath: String(line.dropFirst(5)), isDirectory: true)
                }
            }
        }

        let dump = try await SwiftPackageDumpInvocation.data(in: package)
        let directories = try parse(dump, package: package)

        let content = (["Manifest=\(manifestFingerprint)"] + directories.map { "Path=\($0.path)" })
            .joined(separator: "\n")
        _ = try? FileWriter(cache).write(content, options: .overwriteWithoutBackup)

        return directories
    }

    /// `targets[].path` of a dump-package document, or the conventional folder when a target
    /// names none (`Sources/<name>`, `Tests/<name>` for tests, `Plugins/<name>` for plugins).
    public static func parse(
        _ dump: Data,
        package: URL
    ) throws -> [URL] {
        guard let root = try JSONSerialization.jsonObject(with: dump) as? [String: Any],
              let targets = root["targets"] as? [[String: Any]]
        else {
            return []
        }

        return targets.compactMap { target in
            guard let name = target["name"] as? String else { return nil }
            let path: String
            if let explicit = target["path"] as? String {
                path = explicit
            } else {
                switch target["type"] as? String {
                case "test": path = "Tests/\(name)"
                case "plugin": path = "Plugins/\(name)"
                default: path = "Sources/\(name)"
                }
            }
            return URL(fileURLWithPath: path, isDirectory: true, relativeTo: package).standardizedFileURL
        }
    }

    /// Whether `directory` (a nested package) holds one of `targets`.
    public static func holds(
        _ directory: URL,
        anyOf targets: [URL]
    ) -> Bool {
        let base = directory.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return targets.contains { target in
            let path = target.standardizedFileURL.path
            return path == base || path.hasPrefix(prefix)
        }
    }
}
