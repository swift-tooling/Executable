import Foundation
import Path

public enum Deploy {
    private static let maximumBuildProductAncestorDepth = 6

    public static func all(
        from projectDir: URL,
        config: Build.Config,
        to defaultDestination: URL,
        identity: BuildIdentity? = nil
    ) async throws {
        try ensureDir(
            defaultDestination
        )

        let products = try await Products.executables(
            in: projectDir
        )

        for product in products {
            try moveOne(
                productName: product.name,
                from: projectDir,
                config: config,
                to: defaultDestination,
                identity: identity
            )
        }
    }

    public static func selected(
        from projectDir: URL,
        config: Build.Config,
        to defaultDestination: URL,
        products: [String],
        perProductDestinations: [String: URL] = [:],
        method: DeployMethod = .move,
        identity: BuildIdentity? = nil
    ) throws {
        try ensureDir(
            defaultDestination
        )

        if method == .copy {
            // per destination: when any of its products is about to change, keep the whole
            // current set beside it first (`<destination>.previous`), so the previous set can
            // be started again as one
            var byDestination: [URL: [String]] = [:]
            for productName in products {
                byDestination[perProductDestinations[productName] ?? defaultDestination, default: []].append(productName)
            }
            for (destination, names) in byDestination {
                let changing = names.contains { name in
                    !unchanged(productName: name, from: projectDir, config: config, to: destination)
                }
                if changing {
                    try keepPrevious(names, in: destination)
                }
            }
        }

        for productName in products {
            let destination =
                perProductDestinations[productName]
                ?? defaultDestination

            try ensureDir(
                destination
            )

            switch method {
            case .move:
                try moveOne(
                    productName: productName,
                    from: projectDir,
                    config: config,
                    to: destination,
                    identity: identity
                )
            case .copy:
                try copyOne(
                    productName: productName,
                    from: projectDir,
                    config: config,
                    to: destination,
                    identity: identity
                )
            }
        }
    }

    @available(
        *,
        deprecated,
        message: """
        Executable deployment is product-based. \
        Use selected(..., products:perProductDestinations:).
        """
    )
    public static func selected(
        from projectDir: URL,
        config: Build.Config,
        to defaultDestination: URL,
        targets: [String],
        perTargetDestinations: [String: URL] = [:]
    ) throws {
        try selected(
            from: projectDir,
            config: config,
            to: defaultDestination,
            products: targets,
            perProductDestinations: perTargetDestinations
        )
    }

    /// `<destination>.previous`: where a copy deploy keeps the set it replaces.
    public static func previousDirectory(
        of destination: URL
    ) -> URL {
        let destination = destination.standardizedFileURL
        return destination
            .deletingLastPathComponent()
            .appendingPathComponent(destination.lastPathComponent + ".previous", isDirectory: true)
    }

    /// Whether the deployed binary already has the build product's bytes.
    private static func unchanged(
        productName: String,
        from projectDir: URL,
        config: Build.Config,
        to destinationRoot: URL
    ) -> Bool {
        let source = resolvedBuildProductURL(productName: productName, from: projectDir, config: config)
        let destination = destinationRoot.appendingPathComponent(productName)
        let fileManager = FileManager.default
        return fileManager.fileExists(atPath: destination.path)
            && fileManager.contentsEqual(atPath: source.path, andPath: destination.path)
    }

    /// The current binaries of `names` in `destination`, hard-linked into
    /// `<destination>.previous` (no copy, no extra disk): the set as it was before this deploy.
    /// A product not deployed yet has no previous version, and loses a stale one.
    private static func keepPrevious(
        _ names: [String],
        in destination: URL
    ) throws {
        let fileManager = FileManager.default
        let previous = previousDirectory(of: destination)
        try ensureDir(previous)
        for name in names {
            let current = destination.appendingPathComponent(name)
            let kept = previous.appendingPathComponent(name)
            if fileManager.fileExists(atPath: kept.path) {
                try fileManager.removeItem(at: kept)
            }
            if fileManager.fileExists(atPath: current.path) {
                try fileManager.linkItem(at: current, to: kept)
            }
            let metadata = destination.appendingPathComponent("\(name).metadata")
            let keptMetadata = previous.appendingPathComponent("\(name).metadata")
            if fileManager.fileExists(atPath: keptMetadata.path) {
                try fileManager.removeItem(at: keptMetadata)
            }
            if fileManager.fileExists(atPath: metadata.path) {
                try fileManager.copyItem(at: metadata, to: keptMetadata)
            }
        }
        print("Kept ".ansi(.brightBlack) + "\(names.count) previous binaries".ansi(.bold) + " in \(previous.path)".ansi(.brightBlack))
    }

    /// Copies the product next to its destination and swaps it in with a rename, so a running
    /// process keeps the file it started from and nobody sees a half-written binary. `.build`
    /// keeps the product: the next build stays incremental. An identical binary already in place
    /// is left alone (same bytes, nothing to restart).
    private static func copyOne(
        productName: String,
        from projectDir: URL,
        config: Build.Config,
        to destinationRoot: URL,
        identity: BuildIdentity?
    ) throws {
        let sourceURL = resolvedBuildProductURL(
            productName: productName,
            from: projectDir,
            config: config
        )
        let destinationURL = destinationRoot.appendingPathComponent(productName)
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw DeployError.sourceMissing(sourceURL)
        }

        if fileManager.fileExists(atPath: destinationURL.path),
           fileManager.contentsEqual(atPath: sourceURL.path, andPath: destinationURL.path) {
            print("Unchanged ".ansi(.brightBlack) + productName.ansi(.bold) + " in \(destinationRoot.path)".ansi(.brightBlack))
            return
        }

        print("")
        print("Deploying ".ansi(.brightBlack) + productName.ansi(.bold) + " → \(destinationRoot.path) (copy)".ansi(.brightBlack))

        let staging = destinationRoot.appendingPathComponent(".\(productName).sbm-copy")
        if fileManager.fileExists(atPath: staging.path) {
            try fileManager.removeItem(at: staging)
        }
        try fileManager.copyItem(at: sourceURL, to: staging)
        if rename(staging.path, destinationURL.path) != 0 {
            let code = errno
            try? fileManager.removeItem(at: staging)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        print("Binary ".ansi(.brightBlack) + "placed at ".ansi(.brightBlack) + destinationURL.path.ansi(.bold, .brightBlack))

        try writeMetadata(
            for: productName,
            projectDir: projectDir,
            config: config,
            destinationRoot: destinationRoot,
            identity: identity
        )
    }

    private static func moveOne(
        productName: String,
        from projectDir: URL,
        config: Build.Config,
        to destinationRoot: URL,
        identity: BuildIdentity?
    ) throws {
        let sourceURL = resolvedBuildProductURL(
            productName: productName,
            from: projectDir,
            config: config
        )

        let destinationURL = destinationRoot
            .appendingPathComponent(
                productName
            )

        guard FileManager.default.fileExists(
            atPath: sourceURL.path
        ) else {
            throw DeployError.sourceMissing(
                sourceURL
            )
        }

        print("")

        print(
            "Deploying ".ansi(.brightBlack)
            + productName.ansi(.bold)
            + " → \(destinationRoot.path)"
                .ansi(.brightBlack)
        )

        let fileManager = FileManager.default
        let existed = fileManager.fileExists(
            atPath: destinationURL.path
        )

        do {
            if existed {
                print(
                    destinationURL.path
                        .ansi(
                            .brightBlack,
                            .bold
                        )
                    + " exists — replacing..."
                        .ansi(
                            .brightBlack
                        )
                )

                if let replaced = try fileManager.replaceItemAt(
                    destinationURL,
                    withItemAt: sourceURL
                ) {
                    print(
                        "Binary ".ansi(.brightBlack)
                        + "re".ansi(.brightBlack)
                        + "placed at ".ansi(.brightBlack)
                        + replaced.path.ansi(
                            .bold,
                            .brightBlack
                        )
                    )
                } else {
                    print(
                        """
                        Binary replaced, but no new URL was returned.
                        """
                        .ansi(.yellow)
                    )
                }
            } else {
                try fileManager.moveItem(
                    at: sourceURL,
                    to: destinationURL
                )

                print(
                    "Binary ".ansi(.brightBlack)
                    + "placed at ".ansi(.brightBlack)
                    + destinationURL.path.ansi(
                        .bold,
                        .brightBlack
                    )
                )
            }
        } catch {
            throw DeployError.replaceFailed(
                src: sourceURL,
                dst: destinationURL,
                underlying: error.localizedDescription
            )
        }

        do {
            try writeMetadata(
                for: productName,
                projectDir: projectDir,
                config: config,
                destinationRoot: destinationRoot,
                identity: identity
            )
        } catch {
            print(
                DeployError.metadataWriteFailed(
                    destinationRoot
                        .appendingPathComponent(
                            "\(productName).metadata"
                        ),
                    underlying: error.localizedDescription
                )
                .formatted()
            )
        }

        let banner =
            "\n        \(productName) "
                .ansi(.bold)
            + "is now an executable binary for "
            + projectDir.lastPathComponent
                .ansi(.italic)
            + "\n    "

        print(
            banner
        )
    }

    private static func resolvedBuildProductURL(
        productName: String,
        from projectDir: URL,
        config: Build.Config
    ) -> URL {
        let fallbackURL = buildProductURL(
            productName: productName,
            from: projectDir,
            config: config
        )

        guard let ancestor = PathAncestorSearch.nearestAncestor(
            startingAt: projectDir,
            treatingStartAsDirectory: true,
            includingStart: true,
            maxDepth: maximumBuildProductAncestorDepth,
            where: {
                candidate in

                FileManager.default.fileExists(
                    atPath: buildProductURL(
                        productName: productName,
                        from: candidate,
                        config: config
                    ).path
                )
            }
        ) else {
            return fallbackURL
        }

        return buildProductURL(
            productName: productName,
            from: ancestor,
            config: config
        )
    }

    private static func buildProductURL(
        productName: String,
        from projectDir: URL,
        config: Build.Config
    ) -> URL {
        projectDir
            .standardizedFileURL
            .appendingPathComponent(
                ".build",
                isDirectory: true
            )
            .appendingPathComponent(
                config.buildDirComponent,
                isDirectory: true
            )
            .appendingPathComponent(
                productName,
                isDirectory: false
            )
    }

    private static func ensureDir(
        _ directory: URL
    ) throws {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        } catch {
            throw DeployError.createDirectoryFailed(
                directory,
                underlying: error.localizedDescription
            )
        }
    }

    private static func writeMetadata(
        for productName: String,
        projectDir: URL,
        config: Build.Config,
        destinationRoot: URL,
        identity: BuildIdentity?
    ) throws {
        let metadataURL = destinationRoot
            .appendingPathComponent(
                "\(productName).metadata"
            )

        let content = ([
            "ProjectRootPath=\(projectDir.path)",
            "BuildType=\(config.buildDirComponent)",
            "DeployedAt=\(ISO8601DateFormatter().string(from: Date()))",
            "DestinationRoot=\(destinationRoot.path)",
        ] + (identity?.metadataLines ?? [])).joined(separator: "\n")

        try content.write(
            to: metadataURL,
            atomically: true,
            encoding: .utf8
        )
    }
}
