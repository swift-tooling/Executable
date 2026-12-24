import Distribution
import Foundation
import IO
import Processes
import Readers
import Writers

extension Publish {
    /// Shells whose `-n` reads a script without running it.
    private static let shells: Set<String> = ["/bin/sh", "/bin/bash", "/bin/zsh"]

    /// Every hook's text, checked: a file inside the package that starts with `#!` and, for a
    /// shell script, parses. All problems are reported together.
    @_spi(Testing) public static func hooks(of distribution: PackageDistribution, project: URL) async throws -> [InstallHook: Data] {
        var texts: [InstallHook: Data] = [:]
        var problems: [String] = []
        let package = FileSystem.default.resolve(project).path + "/"
        for hook in InstallHook.allCases {
            guard let path = distribution.hooks[hook] else { continue }
            let file = FileSystem.default.resolve(project.appendingPathComponent(path))
            guard file.path.hasPrefix(package) else {
                problems.append("hook \(hook.rawValue): \(path) is outside the package")
                continue
            }
            let read = try DataFileReader(file).read(options: .init(missingFilePolicy: .returnEmpty))
            guard read.existed else {
                problems.append("hook \(hook.rawValue): \(path) doesn't exist")
                continue
            }
            let first = String(decoding: read.data.prefix { $0 != 0x0A }, as: UTF8.self)
            guard first.hasPrefix("#!") else {
                problems.append("hook \(hook.rawValue): \(path) must start with #! and its interpreter (#!/bin/sh)")
                continue
            }
            let interpreter = first.dropFirst(2).split(separator: " ").first.map(String.init) ?? ""
            if shells.contains(interpreter) {
                let parsed = try await ProcessRunner().run(.init(
                    executable: .path(interpreter),
                    arguments: ["-n", file.path],
                    timeout: .seconds(10)
                ))
                guard parsed.isSuccess else {
                    problems.append("hook \(hook.rawValue): \(parsed.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))")
                    continue
                }
            }
            texts[hook] = read.data
        }
        guard problems.isEmpty else { throw PublishError.checks_failed(problems) }
        return texts
    }

    /// The checked scripts, executable, at their places in an archive's payload.
    static func write(_ hooks: [InstallHook: Data], into payload: URL) throws {
        for (hook, text) in hooks {
            let file = payload.appendingPathComponent(hook.path)
            try FileWriter(file).write(text, options: .overwriteWithoutBackup)
            try FileSystem.default.setPermissions(file, 0o755)
        }
    }
}
