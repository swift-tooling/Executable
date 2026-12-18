import Foundation
import Version

public extension Build {
    static func resolve(
        _ request: Request
    ) async throws -> Plan {
        guard request.deploy
                || request.selection.requiresResolution
                || request.signing.requiresResolution else {
            return Plan(
                request: request,
                executableProducts: [],
                executableTargets: [],
                selectedProducts: [],
                perProductDestinations: [:]
            )
        }

        let manifest = try await Package.manifest(
            at: request.project
        )

        let executableProducts = try Products.executables(
            in: manifest
        )

        let executableTargets = try TargetsDetailed.list(
            in: manifest
        )

        let targetRoles = Dictionary(
            uniqueKeysWithValues: executableTargets.map {
                ($0.name, $0.role)
            }
        )

        let knownProducts = Set(
            executableProducts.map(\.name)
        )

        let knownTargets = Set(
            executableProducts.flatMap(\.targets)
        )

        let unknownSigningProducts = Set(
            request.signing.products.keys
        )
        .subtracting(knownProducts)
        .sorted()

        guard unknownSigningProducts.isEmpty else {
            throw ResolutionError.unknownSigningProducts(
                unknownSigningProducts
            )
        }

        let unknownProducts = request.selection.products
            .subtracting(knownProducts)
            .sorted()

        guard unknownProducts.isEmpty else {
            throw ResolutionError.unknownProducts(
                unknownProducts
            )
        }

        let unknownTargets = request.selection.legacyTargets
            .subtracting(knownTargets)
            .sorted()

        guard unknownTargets.isEmpty else {
            throw ResolutionError.unknownTargets(
                unknownTargets
            )
        }

        let unknownSkippedProducts = request.selection.skippedProducts
            .subtracting(knownProducts)
            .sorted()

        guard unknownSkippedProducts.isEmpty else {
            throw ResolutionError.unknownSkippedProducts(
                unknownSkippedProducts
            )
        }

        let unknownSkippedTargets = request.selection.legacySkippedTargets
            .subtracting(knownTargets)
            .sorted()

        guard unknownSkippedTargets.isEmpty else {
            throw ResolutionError.unknownSkippedTargets(
                unknownSkippedTargets
            )
        }

        var selectedProducts: [ExecutableProduct]

        if !request.selection.products.isEmpty
            || !request.selection.legacyTargets.isEmpty
        {
            selectedProducts = executableProducts.filter { product in
                request.selection.products.contains(
                    product.name
                )
                    || product.targets.contains { target in
                        request.selection.legacyTargets.contains(
                            target
                        )
                    }
            }
        } else if request.selection.cliOnly {
            selectedProducts = executableProducts.filter { product in
                product.targets.contains { target in
                    targetRoles[target] == .cli
                }
            }
        } else {
            selectedProducts = executableProducts
        }

        if request.selection.keepApps {
            selectedProducts.removeAll { product in
                product.targets.contains { target in
                    targetRoles[target] == .app
                }
            }
        }

        if !request.selection.skippedProducts.isEmpty
            || !request.selection.legacySkippedTargets.isEmpty
        {
            selectedProducts.removeAll { product in
                request.selection.skippedProducts.contains(
                    product.name
                )
                    || product.targets.contains { target in
                        request.selection.legacySkippedTargets.contains(
                            target
                        )
                    }
            }
        }

        var perProductDestinations: [String: URL] = [:]

        for product in executableProducts {
            if let destination = request.selection.destinationMappings[
                product.name
            ] {
                perProductDestinations[product.name] = destination
                continue
            }

            for target in product.targets {
                guard let destination = request.selection.destinationMappings[
                    target
                ] else {
                    continue
                }

                perProductDestinations[product.name] = destination
                break
            }
        }

        return Plan(
            request: request,
            executableProducts: executableProducts,
            executableTargets: executableTargets,
            selectedProducts: selectedProducts,
            perProductDestinations: perProductDestinations
        )
    }

    static func execute(
        _ plan: Plan,
        captureOutput: Bool = false
    ) async throws -> ExecutionResult {
        let result: BuildResult

        // What is about to be compiled; recorded only if the build succeeds.
        let source = try? await SourceFingerprint.compute(package: plan.request.project)

        if captureOutput {
            result = try await captured(
                at: plan.request.project,
                config: plan.request.config
            )
        } else {
            result = try await build(
                at: plan.request.project,
                config: plan.request.config
            )
        }

        var sourceSignings: [(
            product: String,
            result: CodeSigning.SignResult
        )] = []

        for product in plan.selectedProducts {
            guard let configuration = plan.request.signing.configuration(
                for: product.name
            ) else {
                continue
            }

            let signer: CodeSigning.Signer
            switch try await CodeSigning.resolve(configuration) {
            case .sign(let resolved):
                signer = resolved

            case .fallback(let fallback, let reason):
                let action = fallback == nil ? "Leaving \(product.name) unsigned" : "Signing \(product.name) ad-hoc"
                print("warning: \(reason) \(action) (.sign.missing = .\(configuration.missing.rawValue)).".ansi(.yellow))
                guard let fallback else { continue }
                signer = fallback
            }
            let target = plan.request.project
                .standardizedFileURL
                .appendingPathComponent(
                    ".build",
                    isDirectory: true
                )
                .appendingPathComponent(
                    plan.request.config.buildDirComponent,
                    isDirectory: true
                )
                .appendingPathComponent(
                    product.name,
                    isDirectory: false
                )

            let signing = try await CodeSigning.sign(
                .init(
                    target: target,
                    signer: signer,
                    identifier: configuration.identifier,
                    entitlements: configuration.entitlements,
                    hardenedRuntime: configuration.hardenedRuntime
                )
            )

            sourceSignings.append(
                (
                    product: product.name,
                    result: signing
                )
            )
        }

        let identity = await BuildIdentity.current(at: plan.request.project)?.with(source: source?.value)
        let records = BuildRecord.directory(
            project: plan.request.project,
            mode: plan.request.config.mode
        )
        // Where each product's metadata lands: the deploy directory, or its build record.
        let metadataRoots = plan.selectedProductNames.map { product in
            (
                product: product,
                root: plan.request.deploy
                    ? plan.perProductDestinations[product] ?? plan.request.destination
                    : records
            )
        }
        let previousVersions = metadataRoots.map { entry in
            ((try? ProductMetadata.read(product: entry.product, in: entry.root)) ?? nil)?.version
        }

        // The build succeeded (it throws otherwise): record what it was built from, so a
        // renewal knows whether these products are current, deployed or not.
        var metadataPaths: [String] = []
        do {
            try BuildRecord.write(
                products: plan.selectedProductNames,
                project: plan.request.project,
                mode: plan.request.config.mode,
                identity: identity,
                source: source?.value
            )
            metadataPaths += plan.selectedProductNames.map {
                records.appendingPathComponent("\($0).metadata").path
            }
        } catch {
            print("Build record not written: \(error.localizedDescription)".ansi(.yellow))
        }
        do {
            try BuildOutcome.write(succeeded: true, project: plan.request.project)
        } catch {
            print("Build outcome not written: \(error.localizedDescription)".ansi(.yellow))
        }

        if plan.request.deploy {
            try Deploy.selected(
                from: plan.request.project,
                config: plan.request.config,
                to: plan.request.destination,
                products: plan.selectedProductNames,
                perProductDestinations: plan.perProductDestinations,
                method: plan.request.deployMethod,
                identity: identity
            )
            metadataPaths = metadataRoots.map {
                $0.root.appendingPathComponent("\($0.product).metadata").path
            } + metadataPaths
            // The deployed metadata carries the fingerprint too: without git (a synced tree)
            // the identity is nil, and a copy deploy leaves an identical binary and its old
            // metadata alone, so `sbm rb` would otherwise see these products as behind forever.
            if let source {
                for entry in metadataRoots {
                    do {
                        try BuildRecord.recordSource(source.value, product: entry.product, in: entry.root)
                    } catch {
                        print("Source not recorded for \(entry.product): \(error.localizedDescription)".ansi(.yellow))
                    }
                }
            }
        }

        if let identity, !plan.selectedProductNames.isEmpty {
            print("")
            print(identity.versionLine(previous: previousVersions))
            for path in metadataPaths {
                print("    \(path)".ansi(.brightBlack))
            }
        }

        var signingResults: [ProductSigningResult] = []

        for signing in sourceSignings {
            guard plan.request.deploy else {
                signingResults.append(
                    .init(
                        product: signing.product,
                        source: signing.result,
                        deployedVerification: nil,
                        deployedInspection: nil
                    )
                )
                continue
            }

            let destinationRoot = plan.perProductDestinations[
                signing.product
            ] ?? plan.request.destination
            let deployedTarget = destinationRoot
                .appendingPathComponent(
                    signing.product,
                    isDirectory: false
                )
            let verification = try await CodeSigning.verify(
                deployedTarget
            )

            guard verification.valid else {
                throw SigningError.deployedSignatureInvalid(
                    product: signing.product,
                    target: deployedTarget,
                    output: verification.output
                )
            }

            signingResults.append(
                .init(
                    product: signing.product,
                    source: signing.result,
                    deployedVerification: verification,
                    deployedInspection: try await CodeSigning.inspect(
                        deployedTarget
                    )
                )
            )
        }

        return ExecutionResult(
            plan: plan,
            build: result,
            signing: signingResults
        )
    }
}
