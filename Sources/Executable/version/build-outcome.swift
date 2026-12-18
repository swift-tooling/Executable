import Foundation
import Readers
import Writers

/// `.build/sbm/last-build`: whether the package's last build succeeded
/// (`Result=succeeded` or `Result=failed`, then `At=`). A successful `sbm build` writes it, and
/// `sbm rb` writes it when a package fails. A deploy's runtime reads it: a service whose package
/// failed to build keeps its running process instead of restarting onto new data files beside
/// its old binary.
public enum BuildOutcome {
    public static func file(
        project: URL
    ) -> URL {
        project
            .standardizedFileURL
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("sbm", isDirectory: true)
            .appendingPathComponent("last-build", isDirectory: false)
    }

    public static func write(
        succeeded: Bool,
        project: URL
    ) throws {
        let content = [
            "Result=\(succeeded ? "succeeded" : "failed")",
            "At=\(ISO8601DateFormatter().string(from: Date()))",
        ].joined(separator: "\n") + "\n"
        try FileWriter(file(project: project)).write(content, options: .overwriteWithoutBackup)
    }

    /// nil when no build recorded an outcome yet.
    public static func succeeded(
        project: URL
    ) throws -> Bool? {
        let result = try TextFileReader(file(project: project)).read(options: .init(missingFilePolicy: .returnEmpty))
        guard result.existed else {
            return nil
        }
        let lines = result.text.split(whereSeparator: \.isNewline)
        if lines.contains("Result=failed") { return false }
        if lines.contains("Result=succeeded") { return true }
        return nil
    }
}
