import Foundation
import Path

public extension Build {
    struct Request: Sendable {
        public enum Source: Sendable {
            case direct(arguments: [String])
            case buildObject(url: URL, arguments: [String])
            /// package.frame with this run's flags over it, field by field.
            case merged(url: URL, frame: [String], flags: [String])

            public var arguments: [String] {
                switch self {
                case .direct(let arguments):
                    return arguments

                case .buildObject(_, let arguments):
                    return arguments

                case .merged(_, let frame, let flags):
                    return frame + flags
                }
            }

            public var description: String {
                switch self {
                case .direct:
                    return "direct invocation"

                case .buildObject(let url, _):
                    return url.lastPathComponent

                case .merged(let url, _, _):
                    return "\(url.lastPathComponent) + flags"
                }
            }
        }

        public struct Selection: Sendable {
            public let products: Set<String>
            public let legacyTargets: Set<String>
            public let skippedProducts: Set<String>
            public let legacySkippedTargets: Set<String>
            public let cliOnly: Bool
            public let keepApps: Bool
            public let destinationMappings: [String: URL]

            public init(
                products: Set<String> = [],
                legacyTargets: Set<String> = [],
                skippedProducts: Set<String> = [],
                legacySkippedTargets: Set<String> = [],
                cliOnly: Bool = false,
                keepApps: Bool = false,
                destinationMappings: [String: URL] = [:]
            ) {
                self.products = products
                self.legacyTargets = legacyTargets
                self.skippedProducts = skippedProducts
                self.legacySkippedTargets = legacySkippedTargets
                self.cliOnly = cliOnly
                self.keepApps = keepApps
                self.destinationMappings = destinationMappings
            }

            public var requiresResolution: Bool {
                !products.isEmpty
                    || !legacyTargets.isEmpty
                    || !skippedProducts.isEmpty
                    || !legacySkippedTargets.isEmpty
                    || cliOnly
                    || keepApps
                    || !destinationMappings.isEmpty
            }
        }

        public let project: URL
        public let config: Config
        public let destination: URL
        public let deploy: Bool
        /// Move or copy the deployed products (`.deploy.method`).
        public let deployMethod: DeployMethod
        public let selection: Selection
        public let signing: Signing
        public let source: Source

        public init(
            project: URL,
            config: Config,
            destination: URL = Build.defaultDeploymentDirectory,
            // deploy: Bool = true,
            deploy: Bool = false,
            deployMethod: DeployMethod = .move,
            selection: Selection = .init(),
            signing: Signing = .init(),
            source: Source = .direct(arguments: [])
        ) {
            self.project = project
            self.config = config
            self.destination = destination
            self.deploy = deploy
            self.deployMethod = deployMethod
            self.selection = selection
            self.signing = signing
            self.source = source
        }
    }

    /// `.deploy` from .config/sbm/settings.frame, or ~/sbm-bin.
    static var defaultDeploymentDirectory: URL {
        SbmSettings.resolved.deploymentDirectory
    }
}
