import Arguments
import Foundation

public enum SwiftUpdateCommand: RunnableArgumentCommand {
    public static let name = "update"

    public static func components() throws -> [CommandComponentLowerable] {
        [
            about(
                "Update and rebuild the current repo"
            ),
            flag(
                "discard-local-changes",
                help: "Reset to upstream, discarding local commits and uncommitted changes. Without it, a dirty or diverged repository is left alone."
            ),
            arg(
                "directory",
                as: String.self,
                arity: .optional,
                help: "Repository directory (defaults to current working directory)."
            ),
        ]
    }

    public static func run(
        _ invocation: ParsedInvocation
    ) async throws {
        let current = URL(
            fileURLWithPath: FileManager.default.currentDirectoryPath,
            isDirectory: true
        )

        let directory = try invocation.value(
            "directory",
            as: String.self
        ).map {
            URL(
                fileURLWithPath: $0,
                isDirectory: true
            )
        } ?? current

        try await ObjectRenewer.check(
            object: RenewableObject(
                path: directory.path
            ),
            discardLocalChanges: try invocation.flag(
                "discard-local-changes"
            )
        )
    }
}
