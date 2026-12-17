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
