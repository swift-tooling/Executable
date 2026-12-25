import Foundation
@_spi(Testing) import Executable
import Frame
import Roots
import TestFlows
import Version

enum ExecutableFrameTests {
    static let binary = """
        import Executable;

        let package: Package = .{
            .build = .{ .arguments = ["--skip-products", "unifi_debug"] },
            .deploy = .{ .products = ["unifi", "unifi_agent"] },
        };
        """

    static let library = """
        import Executable;

        let package: Package = .{};
        """

    static let tests = """
        import Executable;

        let tests: Tests = .{
            .primary = "t_unifi",
            .groups = .{ .client = ["t_unifi_client"] },
            .interactive = ["t_unifi_shell"],
            .live = ["t_unifi_live"],
        };
        """

    static let suite = TestSuite("executable-frame", title: "Executable Frame module") {
        Test("a package with build and deploy clauses becomes flagless build arguments") {
            guard case .package(let package) = try PackageFrame.parse(binary) else {
                throw ExpectationError("binary declares a package")
            }
            try Expect.equal(package.buildArguments, ["--skip-products", "unifi_debug"], "build arguments")
            try Expect.equal(package.deployProducts, ["unifi", "unifi_agent"], "deployed products")
            try Expect.equal(
                package.flaglessArguments,
                ["--skip-products", "unifi_debug", "--products", "unifi", "unifi_agent", "--deploy"],
                "a flagless build builds and deploys the listed products"
            )
        }

        Test("an empty package builds plainly; build arguments alone never deploy") {
            guard case .package(let package) = try PackageFrame.parse(library) else {
                throw ExpectationError("library declares a package")
            }
            try Expect.isNil(package.flaglessArguments, "no clauses means a plain release build")
            let local = PackageConfiguration(buildArguments: ["--skip-products", "x"])
            try Expect.equal(local.flaglessArguments, ["--skip-products", "x"], "no .deploy keeps the build local")
        }

        Test("a test package declares its primary, groups, interactive and live products") {
            guard case .tests(let configuration) = try PackageFrame.parse(tests) else {
                throw ExpectationError("tests declares a test package")
            }
            try Expect.equal(configuration.primary, "t_unifi", "primary")
            try Expect.equal(configuration.groups["client"], ["t_unifi_client"], "groups")
            try Expect.equal(configuration.interactive, ["t_unifi_shell"], "interactive products")
            try Expect.equal(configuration.live, ["t_unifi_live"], "live products")
            guard case .tests(let empty) = try PackageFrame.parse("import Executable;\n\nlet tests: Tests = .{};\n") else {
                throw ExpectationError("an empty test package is a test package")
            }
            try Expect.isNil(empty.primary, "primary is optional")
        }

        Test("a benchmark package declares its products like a test package") {
            let source = "import Executable;\n\nlet benchmarks: Benchmarks = .{ .primary = \"b_io_fs\", .groups = .{ .hazard = [\"b_io_hazard\"] } };\n"
            guard case .benchmarks(let configuration) = try PackageFrame.parse(source) else {
                throw ExpectationError("benchmarks declares a benchmark package")
            }
            try Expect.equal(configuration.primary, "b_io_fs", "primary")
            try Expect.equal(configuration.groups["hazard"], ["b_io_hazard"], "groups")
            try Expect.equal(
                try PackageFrame.parse(PackageFrame.source(benchmarks: configuration)), .benchmarks(configuration),
                "benchmark package round-trips"
            )
            try Expect.throwsError("tests and benchmarks in one file") {
                _ = try PackageFrame.parse(source + "let tests: Tests = .{};\n")
            }
        }

        Test("mode: packages build in release unless .debug; test packages may override their default") {
            guard case .package(let debug) = try PackageFrame.parse("import Executable;\n\nlet package: Package = .{ .mode = .debug };\n") else {
                throw ExpectationError("a package with a mode")
            }
            try Expect.equal(debug.flaglessArguments, ["--debug"], ".debug builds locally in debug")
            guard case .package(let deployed) = try PackageFrame.parse("import Executable;\n\nlet package: Package = .{ .mode = .debug, .deploy = .{ .products = [\"gm\"] } };\n") else {
                throw ExpectationError("a deployed package with a mode")
            }
            try Expect.equal(deployed.flaglessArguments, ["--debug", "--products", "gm", "--deploy"], ".debug still deploys what .deploy names")
            guard case .package(let plain) = try PackageFrame.parse(library) else {
                throw ExpectationError("library")
            }
            try Expect.isNil(plain.mode, "release is the default, so nothing is written")

            guard case .tests(let tests) = try PackageFrame.parse("import Executable;\n\nlet tests: Tests = .{ .mode = .release };\n") else {
                throw ExpectationError("tests with a mode")
            }
            try Expect.equal(tests.mode, .release, "a test package may build in release")
            try Expect.equal(try PackageFrame.parse(PackageFrame.source(tests)), .tests(tests), "mode round-trips")
            try Expect.throwsError("an unknown mode") {
                _ = try PackageFrame.parse("import Executable;\n\nlet tests: Tests = .{ .mode = .fast };\n")
            }
        }

        Test("settings.frame sets where sbm deploys; without it, ~/sbm-bin") {
            let home = FileManager.default.temporaryDirectory
                .appendingPathComponent("sbm-settings-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: home) }
            let roots = Roots.load(file: home.appendingPathComponent(".config/roots.frame"), home: home)

            let none = try SbmSettings.load(roots: roots)
            try Expect.isNil(none.deploy, "no settings file means the default")
            try Expect.equal(none.deploymentDirectory, SbmSettings.expand("~/sbm-bin"), "the default is ~/sbm-bin")

            let directory = home.appendingPathComponent(".config/sbm", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "import Executable;\n\nlet settings: Settings = .{ .deploy = \"/opt/sbm-bin\" };\n"
                .write(to: directory.appendingPathComponent("settings.frame"), atomically: true, encoding: .utf8)
            let set = try SbmSettings.load(roots: roots)
            try Expect.equal(set.deploy, "/opt/sbm-bin", "the file's .deploy is used")
            try Expect.equal(set.deploymentDirectory.path, "/opt/sbm-bin", "absolute paths are kept")

            try Expect.equal(SbmSettings.expand("~/bin", home: home).path, home.appendingPathComponent("bin").path, "~ is the home directory")
            try Expect.equal(SbmSettings.expand("bin", home: home).path, home.appendingPathComponent("bin").path, "relative paths are relative to home")
            try Expect.throwsError("a settings file without its binding") {
                _ = try SbmSettings.parse("import Executable;\n\nlet package: Package = .{};\n")
            }
        }

        Test("sign: a typed identity with a policy for machines that lack it") {
            let source = """
                import Executable;

                let package: Package = .{
                    .sign = .{
                        .identity = .apple_development,
                        .identifier = "com.example.tool",
                        .entitlements = "Resources/tool.entitlements",
                        .missing = .ad_hoc,
                    },
                    .deploy = .{ .products = ["tool"] },
                };
                """
            guard case .package(let package) = try PackageFrame.parse(source) else {
                throw ExpectationError("a signed package")
            }
            let signing = try Expect.notNil(package.signing, "the package signs")
            try Expect.equal(signing.identity, .kind(.appleDevelopment), "a member names the identity kind")
            try Expect.equal(signing.identifier, "com.example.tool", "identifier")
            try Expect.equal(signing.missing, .adHoc, "missing policy")
            try Expect.false(signing.hardenedRuntime, "hardened runtime is off by default")
            try Expect.equal(package.flaglessArguments, ["--products", "tool", "--deploy", "--sign", "apple-development"], "shown as the equivalent flags")
            try Expect.equal(try PackageFrame.parse(PackageFrame.source(package)), .package(package), "signed package round-trips")
            try Expect.true(try PackageFrame.source(package).contains(".identity = .apple_development"), "written as a member")

            let project = URL(fileURLWithPath: "/tmp/tool", isDirectory: true)
            let configuration = signing.configuration(in: project, machineIdentity: .fingerprint("ABC"))
            try Expect.equal(configuration.identity, .fingerprint("ABC"), "this machine's identity replaces the package's")
            try Expect.equal(configuration.entitlements?.path, "/tmp/tool/Resources/tool.entitlements", "entitlements resolve from the package")
            try Expect.equal(configuration.missing, .adHoc, "the policy is kept")

            guard case .package(let defaulted) = try PackageFrame.parse(
                "import Executable;\n\nlet package: Package = .{ .sign = .{ .identity = \"fingerprint:0123456789ABCDEF0123456789ABCDEF01234567\" } };\n"
            ) else {
                throw ExpectationError("a package signed by fingerprint")
            }
            try Expect.equal(defaulted.signing?.missing, .fail, "a missing identity fails by default")
            try Expect.equal(defaulted.flaglessArguments, ["--sign", "fingerprint:0123456789ABCDEF0123456789ABCDEF01234567"], "signing alone builds locally")
            try Expect.equal(try PackageFrame.parse(PackageFrame.source(defaulted)), .package(defaulted), "fingerprint round-trips")

            try Expect.throwsError("an unknown identity") {
                _ = try PackageFrame.parse("import Executable;\n\nlet package: Package = .{ .sign = .{ .identity = .someone } };\n")
            }
            try Expect.throwsError("an unknown missing policy") {
                _ = try PackageFrame.parse("import Executable;\n\nlet package: Package = .{ .sign = .{ .identity = .ad_hoc, .missing = .maybe } };\n")
            }
            try Expect.throwsError("signing twice") {
                _ = try PackageFrame.parse(
                    "import Executable;\n\nlet package: Package = .{ .build = .{ .arguments = [\"--sign\", \"ad-hoc\"] }, .sign = .{ .identity = .ad_hoc } };\n"
                )
            }
        }

        Test("a flagless build signs as package.frame says") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("frame-sign-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try "import Executable;\n\nlet package: Package = .{ .sign = .{ .identity = .apple_development, .identifier = \"com.example.tool\", .missing = .skip }, .deploy = .{ .products = [\"tool\"] } };\n"
                .write(to: root.appendingPathComponent("package.frame"), atomically: true, encoding: .utf8)
            let request = try SwiftBuildCommand.projectDefaultRequest(from: root)
            let signing = try Expect.notNil(request.signing.defaultConfiguration, "the request signs")
            try Expect.equal(signing.identifier, "com.example.tool", "identifier from package.frame")
            try Expect.equal(signing.missing, .skip, "policy from package.frame")
            try Expect.true(request.deploy, "and still deploys")
        }

        Test("flags override package.frame field by field; --ignore-frame drops it") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("frame-merge-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let frame = root.appendingPathComponent("package.frame")
            try "import Executable;\n\nlet package: Package = .{ .sign = .{ .identity = .apple_development, .identifier = \"com.example.tool\", .missing = .skip }, .deploy = .{ .products = [\"tool\"] } };\n"
                .write(to: frame, atomically: true, encoding: .utf8)
            func build(_ arguments: String...) throws -> Build.Request {
                try SwiftBuildCommand.request(arguments: arguments, defaultProject: root)
            }

            let debug = try build("-d")
            try Expect.equal(debug.config.buildDirComponent, "debug", "-d sets the mode")
            try Expect.equal(debug.selection.products, ["tool"], "the frame's products stay")
            try Expect.equal(debug.signing.defaultConfiguration?.identifier, "com.example.tool", "signing stays")
            try Expect.true(debug.deploy, "the frame's deploy stays")
            guard case .merged(let url, _, let flags) = debug.source else {
                throw ExpectationError("a merged build says so")
            }
            try Expect.equal(url.lastPathComponent, "package.frame", "merged with package.frame")
            try Expect.equal(flags, ["--debug"], "and the flags")

            let local = try build("-l")
            try Expect.false(local.deploy, "-l skips the deploy")
            try Expect.notNil(local.signing.defaultConfiguration, "and still signs")

            try Expect.equal(try build("--sign", "ad-hoc").signing.defaultConfiguration?.identity, .adHoc, "--sign replaces the identity")
            try Expect.false(try build("--products", "other").deploy, "a product outside .deploy builds locally")
            try Expect.true(try build("--products", "other", "--deploy").deploy, "unless --deploy")

            let bare = try build("--ignore-frame", "-d")
            try Expect.isNil(bare.signing.defaultConfiguration, "--ignore-frame: no signing")
            try Expect.false(bare.deploy, "--ignore-frame: no deploy")
            try Expect.equal(bare.selection.products, [], "--ignore-frame: no product selection")
            try Expect.true(try build("--ignore-frame", "--deploy").deploy, "--ignore-frame --deploy deploys")

            try Expect.throwsError("-d and --release") { _ = try build("-d", "--release") }
            try Expect.throwsError("--deploy and -l") { _ = try build("--deploy", "-l") }

            try "import Executable;\n\nlet package: Package = .{ .mode = .debug };\n"
                .write(to: frame, atomically: true, encoding: .utf8)
            try Expect.false(try build("--products", "x").deploy, "without .deploy, flags don't deploy")
            try Expect.equal(try build("--release").config.buildDirComponent, "release", "--release overrides .mode")
            try Expect.equal(try build("--products", "x").config.buildDirComponent, "debug", "other flags keep .mode")
        }

        Test("the compiled version line says whether the version moved") {
            let next = ObjectVersion(major: 1, minor: 4, patch: 0)
            let identity = BuildIdentity(version: next, commit: "0123456789abcdef", dirty: false)
            try Expect.equal(identity.versionLine(previous: [nil]), "compiled version += 1.4.0", "first build")
            try Expect.equal(identity.versionLine(previous: [ObjectVersion(major: 1, minor: 3, patch: 2)]), "compiled version += 1.4.0", "a new release")
            try Expect.equal(identity.versionLine(previous: [next, next]), "compiled version == 1.4.0", "the same release")
            try Expect.equal(identity.versionLine(previous: [next, nil]), "compiled version += 1.4.0", "any product behind")
            try Expect.equal(
                BuildIdentity(version: nil, commit: "0123456789abcdef", dirty: true).versionLine(previous: []),
                "compiled version: untagged (0123456)", "before the first release"
            )
        }

        Test("settings.frame can name this machine's signing identity") {
            let home = FileManager.default.temporaryDirectory
                .appendingPathComponent("sbm-settings-sign-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: home) }
            let roots = Roots.load(file: home.appendingPathComponent(".config/roots.frame"), home: home)
            try Expect.isNil(try SbmSettings.load(roots: roots).signIdentity, "none without a file")

            let directory = home.appendingPathComponent(".config/sbm", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "import Executable;\n\nlet settings: Settings = .{ .sign = .{ .identity = .ad_hoc } };\n"
                .write(to: directory.appendingPathComponent("settings.frame"), atomically: true, encoding: .utf8)
            let settings = try SbmSettings.load(roots: roots)
            try Expect.equal(settings.signIdentity, .adHoc, "the machine's identity")
            try Expect.isNil(settings.deploy, "the deploy default is untouched")
            try Expect.throwsError("an unknown identity") {
                _ = try SbmSettings.parse("import Executable;\n\nlet settings: Settings = .{ .sign = .{ .identity = .nobody } };\n")
            }
        }

        Test("ignore: a retired package is skipped by renewals, absent means built") {
            guard case .package(let retired) = try PackageFrame.parse(
                "import Executable;\n\nlet package: Package = .{ .build = .{ .arguments = [\"--products\", \"Old\"] }, .ignore = true };\n"
            ) else {
                throw ExpectationError("package.frame with .ignore is a package")
            }
            try Expect.true(retired.ignore, ".ignore = true is read")
            try Expect.equal(retired.localProducts, ["Old"], "the rest of the package is unchanged")

            guard case .package(let plain) = try PackageFrame.parse("import Executable;\n\nlet package: Package = .{};\n") else {
                throw ExpectationError("an empty package.frame is a package")
            }
            try Expect.false(plain.ignore, "without .ignore a package is renewed")

            let written = PackageConfiguration(buildArguments: ["--products", "Old"], ignore: true)
            try Expect.equal(try PackageFrame.parse(PackageFrame.source(written)), .package(written), ".ignore round-trips")
            try Expect.false(try PackageFrame.source(PackageConfiguration()).contains("ignore"), "a renewed package does not write .ignore")
        }

        Test("written package.frame reads back the same") {
            let package = PackageConfiguration(buildArguments: ["--skip-products", "x"], deployProducts: ["gm"])
            try Expect.equal(try PackageFrame.parse(PackageFrame.source(package)), .package(package), "package round-trips")
            try Expect.equal(
                try PackageFrame.parse(PackageFrame.source(PackageConfiguration())), .package(PackageConfiguration()),
                "empty package round-trips"
            )
            let configuration = TestConfiguration(primary: "t_a", groups: ["b": ["t_b", "t_c"]], interactive: ["t_shell"])
            try Expect.equal(
                try PackageFrame.parse(PackageFrame.source(configuration)), .tests(configuration),
                "test package round-trips"
            )
        }

        Test("an existing .deploy keeps moving to the machine's directory; the new fields are optional") {
            guard case .package(let package) = try PackageFrame.parse(binary) else {
                throw ExpectationError("binary declares a package")
            }
            try Expect.equal(package.deployMethod, .move, "no .method moves, as before")
            try Expect.isNil(package.deployDestination, "no .destination: the machine's deploy directory")
            let written = try PackageFrame.source(package)
            try Expect.false(written.contains("method") || written.contains("destination"), "writing it back adds neither field")
        }

        Test(".deploy.method and .deploy.destination: copy, relative to the package, the flag still wins") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("frame-deploy-\(UUID().uuidString)", isDirectory: true)
            let project = root.appendingPathComponent("src/api/swift", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try "import Executable;\n\nlet package: Package = .{ .deploy = .{ .products = [\"dataman\", \"mailer\"], .method = .copy, .destination = \"../../../bin\" } };\n"
                .write(to: project.appendingPathComponent("package.frame"), atomically: true, encoding: .utf8)

            let package = try Expect.notNil(try PackageFrame.package(in: project), "a package")
            try Expect.equal(package.deployMethod, .copy, "the method")
            try Expect.equal(package.deployDestination, "../../../bin", "the destination as written")

            let request = try SwiftBuildCommand.projectDefaultRequest(from: project)
            try Expect.true(request.deploy, "deploys")
            try Expect.equal(request.deployMethod, .copy, "copies")
            try Expect.equal(
                request.destination.standardizedFileURL.resolvingSymlinksInPath().path,
                root.appendingPathComponent("bin").standardizedFileURL.resolvingSymlinksInPath().path,
                "relative to the package: the tree's root/bin"
            )

            let flagged = try SwiftBuildCommand.request(arguments: ["--destination", "/opt/elsewhere"], defaultProject: project)
            try Expect.equal(flagged.destination.path, "/opt/elsewhere", "--destination wins")
            try Expect.equal(flagged.deployMethod, .copy, "the method still from package.frame")

            let back = try PackageFrame.source(package)
            try Expect.true(back.contains(".copy") && back.contains("../../../bin"), "written back with both fields")
        }

        Test("copying keeps the build product, swaps the destination, leaves an identical binary alone") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("deploy-copy-\(UUID().uuidString)", isDirectory: true)
            let config = Build.Config(mode: .release)
            let products = root.appendingPathComponent(".build/\(config.buildDirComponent)", isDirectory: true)
            let destination = root.appendingPathComponent("bin", isDirectory: true)
            try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let built = products.appendingPathComponent("tool")
            try "first".write(to: built, atomically: true, encoding: .utf8)

            try Deploy.selected(from: root, config: config, to: destination, products: ["tool"], method: .copy)
            let deployed = destination.appendingPathComponent("tool")
            try Expect.equal(try String(contentsOf: deployed, encoding: .utf8), "first", "copied")
            try Expect.true(FileManager.default.fileExists(atPath: built.path), ".build keeps the product")

            let before = try FileManager.default.attributesOfItem(atPath: deployed.path)[.systemFileNumber] as? Int
            try Deploy.selected(from: root, config: config, to: destination, products: ["tool"], method: .copy)
            let same = try FileManager.default.attributesOfItem(atPath: deployed.path)[.systemFileNumber] as? Int
            try Expect.equal(same, before, "an identical binary is left in place")

            try "second".write(to: built, atomically: true, encoding: .utf8)
            try Deploy.selected(from: root, config: config, to: destination, products: ["tool"], method: .copy)
            try Expect.equal(try String(contentsOf: deployed, encoding: .utf8), "second", "a changed binary is swapped in")
            let after = try FileManager.default.attributesOfItem(atPath: deployed.path)[.systemFileNumber] as? Int
            try Expect.false(after == before, "by a rename: a new file, the old one untouched for a running process")
            try Expect.false(
                try FileManager.default.contentsOfDirectory(atPath: destination.path).contains { $0.hasPrefix(".tool") },
                "no staging file left behind"
            )
        }

        Test("sbm rb: a package inside another belongs to it only when it holds one of its targets") {
            let api = URL(fileURLWithPath: "/server/staging/src/api/swift", isDirectory: true)
            let dataman = URL(fileURLWithPath: "/server/staging/src/api/swift/dataman/v2", isDirectory: true)
            let site = URL(fileURLWithPath: "/server/staging/src/api/swift/site/v1", isDirectory: true)
            let packages = [api, dataman, site]
            let targets = [api.path: [URL(fileURLWithPath: "/server/staging/src/api/swift/dataman/v2/Sources/Dataman", isDirectory: true)]]
            try Expect.equal(RecursiveBuild.enclosingPackage(of: dataman, among: packages, targets: targets)?.path, api.path, "the old service folder holds a target: part of the package")
            try Expect.isNil(RecursiveBuild.enclosingPackage(of: site, among: packages, targets: targets), "the site only lives in a subfolder: built on its own")
            try Expect.isNil(RecursiveBuild.enclosingPackage(of: api, among: packages, targets: targets), "the package itself is not")
        }

        Test("target directories from dump-package: explicit paths and the conventional folders") {
            let package = URL(fileURLWithPath: "/p", isDirectory: true)
            let dump = Data(#"{"targets":[{"name":"Dataman","type":"executable","path":"dataman/v2/Sources/Dataman"},{"name":"Core","type":"regular"},{"name":"CoreTests","type":"test"}]}"#.utf8)
            let directories = try PackageTargetDirectories.parse(dump, package: package).map(\.path)
            try Expect.equal(directories, ["/p/dataman/v2/Sources/Dataman", "/p/Sources/Core", "/p/Tests/CoreTests"], "paths")
            try Expect.true(PackageTargetDirectories.holds(URL(fileURLWithPath: "/p/dataman/v2"), anyOf: [URL(fileURLWithPath: "/p/dataman/v2/Sources/Dataman")]), "holds a target below it")
            try Expect.false(PackageTargetDirectories.holds(URL(fileURLWithPath: "/p/data"), anyOf: [URL(fileURLWithPath: "/p/dataman/v2/Sources/Dataman")]), "a name prefix is not a folder")
        }

        Test("build outcome: .build/sbm/last-build says whether the last build succeeded") {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("outcome-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try Expect.isNil(try BuildOutcome.succeeded(project: root), "no build yet: no outcome")
            try BuildOutcome.write(succeeded: false, project: root)
            try Expect.equal(try BuildOutcome.succeeded(project: root), false, "a failed build")
            let text = try String(contentsOf: BuildOutcome.file(project: root), encoding: .utf8)
            try Expect.true(text.hasPrefix("Result=failed\n"), "the line the runtime reads: \(text)")
            try BuildOutcome.write(succeeded: true, project: root)
            try Expect.equal(try BuildOutcome.succeeded(project: root), true, "a later success replaces it")
            try Expect.equal(BuildOutcome.file(project: root).path, root.appendingPathComponent(".build/sbm/last-build").path, "beside sbm's other records")
        }

        Test("process output: a character split over chunks arrives whole") {
            for text in ["é✓😀 done", "plain"] {
                let chunks = UTF8Chunks()
                var decoded = ""
                for byte in Data(text.utf8) { decoded += await chunks.append(Data([byte])) }
                decoded += await chunks.finish()
                try Expect.equal(decoded, text, "byte by byte")
            }
            let cut = UTF8Chunks()
            let partial = await cut.append(Data([0x61, 0xE2, 0x9C]))
            try Expect.equal(partial, "a", "the unfinished character is held back")
            let rest = await cut.finish()
            try Expect.equal(rest, "\u{FFFD}", "and replaced when the output ends")
        }

        Test("tests and benchmarks: .system parsed, written back, passed to the test runs") {
            guard case .tests(let tests) = try PackageFrame.parse("import Executable;\n\nlet tests: Tests = .{ .primary = \"t_a\", .system = .native };\n") else {
                throw ExpectationError("a test package with a build system")
            }
            try Expect.equal(tests.system, .native, "the system")
            try Expect.equal(try PackageFrame.parse(PackageFrame.source(tests)), .tests(tests), "round-trips")
            guard case .benchmarks(let benchmarks) = try PackageFrame.parse("import Executable;\n\nlet benchmarks: Benchmarks = .{ .primary = \"b_a\", .system = .native };\n") else {
                throw ExpectationError("a benchmark package with a build system")
            }
            try Expect.equal(benchmarks.system, .native, "benchmarks too")
            guard case .tests(let plain) = try PackageFrame.parse("import Executable;\n\nlet tests: Tests = .{ .primary = \"t_a\" };\n") else {
                throw ExpectationError("a plain test package")
            }
            try Expect.isNil(plain.system, "existing files: no system")
            try Expect.false(try PackageFrame.source(plain).contains("system"), "and none written")
            try Expect.equal(SwiftRun.Request(product: "t_a", system: .native).system, .native, "reaches swift run")
        }

        Test(".build.system: parsed, passed to swift build, optional") {
            guard case .package(let native) = try PackageFrame.parse("import Executable;\n\nlet package: Package = .{ .build = .{ .system = .native } };\n") else {
                throw ExpectationError("a package with a build system")
            }
            try Expect.equal(native.buildSystem, .native, "the system")
            try Expect.equal(native.buildArguments, [], "no arguments needed beside it")
            try Expect.equal(Build.Config(mode: .release, system: .native).buildArgs, ["build", "-c", "release", "--build-system", "native"], "passed to swift build")
            try Expect.equal(Build.Config(mode: .release).buildArgs, ["build", "-c", "release"], "without it, the toolchain's default")
            guard case .package(let plain) = try PackageFrame.parse(binary) else {
                throw ExpectationError("binary declares a package")
            }
            try Expect.isNil(plain.buildSystem, "existing files: no system")
            try Expect.true(try PackageFrame.source(native).contains(".native"), "written back")

            let root = FileManager.default.temporaryDirectory.appendingPathComponent("frame-system-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try "import Executable;\n\nlet package: Package = .{ .build = .{ .system = .native }, .deploy = .{ .products = [\"tool\"] } };\n"
                .write(to: root.appendingPathComponent("package.frame"), atomically: true, encoding: .utf8)
            let request = try SwiftBuildCommand.projectDefaultRequest(from: root)
            try Expect.equal(request.config.system, .native, "the request builds with it")
        }

        Test("a copy deploy that changes something keeps the whole previous set in <destination>.previous") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("deploy-previous-\(UUID().uuidString)", isDirectory: true)
            let config = Build.Config(mode: .release)
            let products = root.appendingPathComponent(".build/\(config.buildDirComponent)", isDirectory: true)
            let destination = root.appendingPathComponent("bin", isDirectory: true)
            let previous = Deploy.previousDirectory(of: destination)
            try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            func build(_ name: String, _ text: String) throws { try text.write(to: products.appendingPathComponent(name), atomically: true, encoding: .utf8) }
            func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

            try Expect.equal(previous.path, root.appendingPathComponent("bin.previous").standardizedFileURL.path, "beside bin")
            try build("a", "a1"); try build("b", "b1")
            try Deploy.selected(from: root, config: config, to: destination, products: ["a", "b"], method: .copy)
            try Expect.false(FileManager.default.fileExists(atPath: previous.appendingPathComponent("a").path), "a first deploy has nothing to keep")

            try build("a", "a2")
            try Deploy.selected(from: root, config: config, to: destination, products: ["a", "b"], method: .copy)
            try Expect.equal(try read(destination.appendingPathComponent("a")), "a2", "a replaced")
            try Expect.equal(try read(previous.appendingPathComponent("a")), "a1", "a's previous kept")
            try Expect.equal(try read(previous.appendingPathComponent("b")), "b1", "b kept too, unchanged: the whole set")

            try Deploy.selected(from: root, config: config, to: destination, products: ["a", "b"], method: .copy)
            try Expect.equal(try read(previous.appendingPathComponent("a")), "a1", "nothing changed: the previous set stays")
        }

        Test("the source fingerprint includes an absorbed service folder and leaves a separate nested package out") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("fingerprint-absorb-\(UUID().uuidString)", isDirectory: true)
            let svc = root.appendingPathComponent("svc/v1/Sources/Svc", isDirectory: true)
            let site = root.appendingPathComponent("site/v1/Sources/Site", isDirectory: true)
            try FileManager.default.createDirectory(at: svc, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "api", targets: [.executableTarget(name: "Svc", path: "svc/v1/Sources/Svc")])
                """.write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
            for (dir, name) in [(root.appendingPathComponent("svc/v1"), "svc"), (root.appendingPathComponent("site/v1"), "site")] {
                try """
                    // swift-tools-version: 6.0
                    import PackageDescription
                    let package = Package(name: "\(name)")
                    """.write(to: dir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
            }
            try "print(1)".write(to: svc.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
            try "print(1)".write(to: site.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)

            let first = try await SourceFingerprint.compute(package: root)
            try "print(2)".write(to: site.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
            let siteChanged = try await SourceFingerprint.compute(package: root)
            try Expect.equal(siteChanged.value, first.value, "the separate package's change is not the api's")
            try "print(2)".write(to: svc.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
            let svcChanged = try await SourceFingerprint.compute(package: root)
            try Expect.false(svcChanged.value == first.value, "the absorbed service folder's change is")
        }

        Test("package.frame is a package or a test package, never neither or both") {
            try Expect.throwsError("no recognised binding") {
                _ = try PackageFrame.parse("import Executable;\n\nlet build: Package = .{};\n")
            }
            try Expect.throwsError("both bindings") {
                _ = try PackageFrame.parse(library + "\nlet tests: Tests = .{};\n")
            }
            try Expect.throwsError("deploy without products") {
                _ = try PackageFrame.parse("import Executable;\n\nlet package: Package = .{ .deploy = .{ .products = [] } };\n")
            }
            try Expect.throwsError("missing terminator") {
                _ = try PackageFrame.parse(library.replacingOccurrences(of: "};", with: "}"))
            }
        }

        Test("package.frame wins within a directory but does not shadow a nearer Pkl ancestor") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("frame-discovery-\(UUID().uuidString)", isDirectory: true)
            let child = root.appendingPathComponent("child", isDirectory: true)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let legacy = root.appendingPathComponent("build-object.pkl")
            try "legacy".write(to: legacy, atomically: true, encoding: .utf8)
            try Expect.equal(try BuildObjectDiscovery.configuration(in: root)?.lastPathComponent,
                             "build-object.pkl", "Pkl remains available")
            try library.write(to: root.appendingPathComponent("package.frame"), atomically: true, encoding: .utf8)
            try Expect.equal(try BuildObjectDiscovery.configuration(in: root)?.lastPathComponent,
                             "package.frame", "package.frame wins within a directory")
            try "child".write(to: child.appendingPathComponent("build-object.pkl"), atomically: true, encoding: .utf8)
            try Expect.equal(try BuildObjectDiscovery.nearestConfiguration(from: child).lastPathComponent,
                             "build-object.pkl", "nearer Pkl wins over farther package.frame")
        }

        Test("initialize writes package.frame and Tests/package.frame once, and refuses beside Pkl") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("frame-init-\(UUID().uuidString)", isDirectory: true)
            let tests = root.appendingPathComponent("Tests", isDirectory: true)
            try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try "// swift-tools-version: 6.2".write(to: tests.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

            let first = try PackageFrame.initialize(in: root)
            try Expect.equal(first.package?.lastPathComponent, "package.frame", "package.frame is written")
            try Expect.equal(first.tests?.deletingLastPathComponent().lastPathComponent, "Tests", "Tests/package.frame is written")
            guard case .tests = try PackageFrame.read(tests.appendingPathComponent("package.frame")) else {
                throw ExpectationError("Tests/package.frame declares tests")
            }
            let again = try PackageFrame.initialize(in: root)
            try Expect.isNil(again.package, "existing package.frame is kept")
            try Expect.isNil(again.tests, "existing Tests/package.frame is kept")

            let legacy = root.appendingPathComponent("legacy", isDirectory: true)
            try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
            try "name = \"Legacy\"".write(to: legacy.appendingPathComponent("build-object.pkl"), atomically: true, encoding: .utf8)
            try Expect.throwsError("no package.frame beside build-object.pkl") {
                _ = try PackageFrame.initialize(in: legacy)
            }
        }

        Test("the Executable module file describes package.frame on its own") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("executable-modules-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = try ExecutableFrame.install(into: directory)
            try Expect.equal(file.lastPathComponent, "Executable.frame", "written by module name")
            let loaded = Frame.Environment.loading(modulesIn: directory)
            try Expect.equal(loaded.failures.count, 0, "the module file reads back")

            for (label, source) in [
                ("binary", binary),
                ("library", library),
                ("tests", tests),
                ("written package", try PackageFrame.source(PackageConfiguration(buildArguments: ["-d"], deployProducts: ["gm"]))),
                ("written tests", try PackageFrame.source(TestConfiguration(primary: "t_a", interactive: ["t_b"], live: ["t_c"]))),
                ("written signed package", try PackageFrame.source(PackageConfiguration(
                    deployProducts: ["agentic"],
                    signing: .init(identity: .kind(.appleDevelopment), identifier: "com.example.agentic", hardenedRuntime: true, missing: .adHoc)
                ))),
            ] {
                try Expect.equal(
                    Frame.problems(in: try Frame.parse(source), environment: loaded.environment).map(\.message), [],
                    "\(label) passes the module file alone"
                )
            }

            let typo = binary
                .replacingOccurrences(of: ".deploy = .{ .products", with: ".deploy = .{ .product")
                .replacingOccurrences(of: ".build = ", with: ".biuld = ")
            try Expect.equal(
                Frame.problems(in: try Frame.parse(typo), environment: loaded.environment).map(\.message),
                [
                    "'package': unknown field 'biuld'",
                    "'package.deploy': unknown field 'product'",
                    "'package.deploy': missing field 'products'",
                ],
                "every mistake, by field"
            )
        }
    }
}

struct ExpectationError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
