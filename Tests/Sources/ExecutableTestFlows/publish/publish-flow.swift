import Distribution
@_spi(Testing) import Executable
import Foundation
import IO
import Processes
import Readers
import TestFlows
import Writers

extension ExecutableFlowSuite {
    static var publishFlow: TestFlow {
        TestFlow(
            "publish",
            tags: ["publish", "distribution", "frame"]
        ) {
            Step("package.frame .distribute parses, defaults and writes back") {
                let source = """
                import Executable;

                let package: Package = .{
                    .deploy = .{ .products = ["client"] },
                    .distribute = .{
                        .products = ["client", "helper"],
                        .summary = "Installs the other tools",
                        .links = .{ .cl = "client" },
                    },
                };
                """
                guard case .package(let package) = try PackageFrame.parse(source) else {
                    throw PublishFlowError.notAPackage
                }
                let distribution = try Expect.notNil(package.distribution, ".distribute read")
                try Expect.equal(distribution.name.raw, "client", "named after the first product")
                try Expect.equal(distribution.products.map(\.raw), ["client", "helper"], "products in order")
                try Expect.equal(distribution.platforms, [.darwin_arm64], "darwin-arm64 by default")
                try Expect.isNil(distribution.minimum, "minimum left to settings.frame")
                try Expect.equal(distribution.links.map { "\($0.name)->\($0.target)" }, ["cl->client"], "link")

                guard case .package(let again) = try PackageFrame.parse(try PackageFrame.source(package)) else {
                    throw PublishFlowError.notAPackage
                }
                try Expect.equal(again, package, "written and read back unchanged")
            }

            Step("broken .distribute fields are refused with their field") {
                for (fields, label) in [
                    (#".products = []"#, "no products"),
                    (#".products = ["a"], .links = .{ .b = "c" }"#, "a link to an unknown product"),
                    (#".products = ["a", "b"], .links = .{ .b = "a" }"#, "a link shadowing a product"),
                    (#".products = ["a"], .name = "Bad Name""#, "an invalid project name"),
                    (#".products = ["a"], .minimum = "26""#, "a minimum without minor"),
                ] {
                    try Expect.throwsError(label) {
                        _ = try PackageFrame.parse("import Executable;\nlet package: Package = .{ .distribute = .{ \(fields) } };")
                    }
                }
            }

            Step("settings.frame .distribution parses; a broken url or route is refused") {
                let settings = try SbmSettings.parse("""
                import Executable;

                let settings: Settings = .{
                    .distribution = .{
                        .url = "https://dist.example.lan",
                        .directory = "/tmp/sbm-dist",
                        .route = "dist",
                        .client = "client",
                        .minimum = "26.0",
                    },
                };
                """)
                let distribution = try Expect.notNil(settings.distribution, ".distribution read")
                try Expect.equal(distribution.url, "https://dist.example.lan", "url")
                try Expect.equal(distribution.directory.path, "/tmp/sbm-dist", "directory")
                try Expect.equal(distribution.route, "dist", "route")
                try Expect.equal(distribution.client?.raw, "client", "client")
                try Expect.equal(distribution.minimum, try PlatformVersion("26.0"), "minimum")
                try Expect.equal(distribution.title, "Distribution", "default title")

                for (url, route) in [("https://dist.example.lan/", "dist"), ("ftp://x", "dist"), ("https://x/a'b", "dist"), ("https://x", "a b")] {
                    try Expect.throwsError("url \(url), route \(route)") {
                        _ = try SbmSettings.parse("import Executable;\nlet settings: Settings = .{ .distribution = .{ .url = \"\(url)\", .route = \"\(route)\" } };")
                    }
                }
            }

            Step("the tree regenerates index, latest, homepage and a valid install.sh") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                try PublishFixture.release(root, "client", "0.1.0", links: [("cl", "client")])
                try PublishFixture.release(root, "client", "0.2.0", links: [("cl", "client")])
                try PublishFixture.release(root, "tool", "1.0.0", summary: "A <small> tool")

                let settings = try DistributionSettings(
                    directory: root,
                    url: "https://dist.example.lan",
                    client: ProjectName("client"),
                    title: "Our <tools>"
                )
                let regenerated = try DistributionTree(root: root).regenerate(settings: settings, now: Date(timeIntervalSince1970: 1_800_000_000))
                try Expect.equal(regenerated.index.projects.map(\.name.raw), ["client", "tool"], "both projects")
                try Expect.isNil(regenerated.installerNote, "install.sh written")

                let index = try DistributionCoding.decode(
                    DistributionIndex.self,
                    from: try DataFileReader(root.appendingPathComponent("index.json")).read().data
                )
                try Expect.equal(index, regenerated.index, "index.json is the index")

                let latest = try LatestFile.parse(try TextFileReader(root.appendingPathComponent("client/latest")).read().text)
                try Expect.equal(latest.map(\.version.raw), ["0.2.0"], "client/latest names the newest release")

                let homepage = try TextFileReader(root.appendingPathComponent("index.html")).read().text
                try Expect.true(homepage.contains("<code>curl -fsSL https://dist.example.lan/install.sh | sh</code>"), "install command")
                try Expect.true(homepage.contains(#"data-copy="client install tool""#), "copy button per project")
                try Expect.false(homepage.contains(#"data-copy="client install client""#), "the client isn't listed as a tool to install")
                try Expect.true(homepage.contains("<title>Our &lt;tools&gt;</title>"), "title escaped")
                try Expect.true(homepage.contains("A &lt;small&gt; tool"), "summary escaped")
                try Expect.false(homepage.contains("<small>"), "no raw markup from a summary")

                let installer = root.appendingPathComponent("install.sh")
                let script = try TextFileReader(installer).read().text
                try Expect.true(script.contains("base='https://dist.example.lan'"), "base url")
                try Expect.true(script.contains("  darwin-arm64) minimum=26.0 ;;"), "minimum from the client's newest artifact")
                try Expect.true(script.contains(#""$work/bin/$client" install "$client" --bootstrap "$work/archive.tar.gz" --source "$base""#), "hands off to the client")
                let syntax = try await ProcessRunner().run(.init(executable: .path("/bin/sh"), arguments: ["-n", installer.path]))
                try Expect.true(syntax.isSuccess, "sh -n accepts install.sh: \(syntax.stderrText)")
            }

            Step("suites: parsed from settings.frame, unpublished members left out with a note, a card each") {
                let settings = try SbmSettings.parse("""
                import Executable;

                let settings: Settings = .{
                    .distribution = .{
                        .url = "https://dist.example.lan",
                        .client = "client",
                        .suites = .{
                            .team = .{ .summary = "What every teammate needs", .projects = ["tool", "later"] },
                            .empty = .{ .projects = ["later"] },
                        },
                    },
                };
                """)
                let declared = try Expect.notNil(settings.distribution, ".distribution read")
                try Expect.equal(declared.suites.map(\.name.raw), ["empty", "team"], "suites by name")
                try Expect.equal(declared.suites.last?.projects.map(\.raw), ["tool", "later"], "members in order")
                try Expect.throwsError("a bad member name") {
                    _ = try SbmSettings.parse("import Executable;\nlet settings: Settings = .{ .distribution = .{ .url = \"https://x\", .suites = .{ .team = .{ .projects = [\"Bad Name\"] } } } };")
                }

                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                try PublishFixture.release(root, "client", "0.1.0")
                try PublishFixture.release(root, "tool", "1.0.0")
                let distribution = try DistributionSettings(
                    directory: root,
                    url: declared.url,
                    client: declared.client,
                    suites: declared.suites
                )
                let regenerated = try DistributionTree(root: root).regenerate(settings: distribution)
                try Expect.equal(regenerated.index.suites.map(\.name.raw), ["team"], "a suite with nothing published is left out")
                try Expect.equal(regenerated.index.suite(try ProjectName("team"))?.projects.map(\.raw), ["tool"], "only published members")
                try Expect.equal(regenerated.suiteNotes.count, 2, "a note for the missing member and the empty suite")
                let homepage = try TextFileReader(root.appendingPathComponent("index.html")).read().text
                try Expect.true(homepage.contains(#"data-copy="client install team""#), "a copy button for the suite")
                try Expect.true(homepage.contains(##"<a href="#tool">tool</a>"##), "its members link to their cards")

                try Expect.throwsError("a suite named like a project") {
                    _ = try DistributionTree(root: root).regenerate(settings: try DistributionSettings(
                        directory: root,
                        url: declared.url,
                        suites: [try Suite(name: ProjectName("tool"), summary: "", projects: [ProjectName("client")])]
                    ))
                }
            }

            Step("without the client published, install.sh is skipped with a reason") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                try PublishFixture.release(root, "tool", "1.0.0")
                let settings = try DistributionSettings(directory: root, url: "https://dist.example.lan", client: ProjectName("client"))
                let regenerated = try DistributionTree(root: root).regenerate(settings: settings)
                try Expect.true(regenerated.installerNote?.contains("isn't published yet") == true, "the reason")
                try Expect.false(FileSystem.default.exists(root.appendingPathComponent("install.sh")), "no install.sh")
                let homepage = try TextFileReader(root.appendingPathComponent("index.html")).read().text
                try Expect.true(homepage.contains(#"<a href="tool/1.0.0/tool-darwin-arm64.tar.gz">"#), "a download link instead of a command")
            }

            Step("pack stages an archive and release.json, then moves them into place") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                let tree = DistributionTree(root: root)
                let binary = URL(fileURLWithPath: "/usr/bin/true")
                let image = try MachOImage(parsing: try DataFileReader(binary).read().data)
                let bundle = root.appendingPathComponent(".fixture/Kit_Kit.bundle", isDirectory: true)
                try FileWriter(bundle.appendingPathComponent("Contents/Resources/lexicon.txt")).write("words", options: .overwriteWithoutBackup)
                let checked = [Publish.CheckedBinary(
                    product: try ProductName("client"),
                    binary: binary,
                    minimum: image.slices.first?.minimum,
                    size: 0,
                    resources: [bundle]
                )]
                let distribution = try PackageDistribution(
                    name: ProjectName("client"),
                    products: [ProductName("client")],
                    summary: "Installs the other tools",
                    platforms: [.darwin_arm64],
                    minimum: PlatformVersion("26.0"),
                    links: [Artifact.Link(name: ProductName("cl"), target: ProductName("client"))]
                )
                let point = Publish.ReleasePoint(version: try PublishedVersion("0.1.0"), commit: "0123abcd")

                let packed = try await Publish.pack(checked, distribution: distribution, platform: .darwin_arm64, release: point, tree: tree, replace: false)
                try Expect.equal(packed.directory.standardizedFileURL.path, tree.releaseDirectory(project: distribution.name, version: point.version).standardizedFileURL.path, "moved into <project>/<version>")
                let artifact = try Expect.notNil(packed.release.artifacts.first, "one artifact")
                try Expect.equal(artifact.path.raw, "client/0.1.0/client-darwin-arm64.tar.gz", "archive path")
                try Expect.equal(artifact.links.map(\.name.raw), ["cl"], "links recorded")
                let archive = try DataFileReader(tree.url(artifact.path)).read()
                try Expect.equal(SHA256Digest.of(archive.data), artifact.sha256, "recorded digest is the archive's")
                try Expect.equal(archive.byteCount, artifact.size, "recorded size is the archive's")

                let listing = try await ProcessRunner().run(.init(executable: .path("/usr/bin/tar"), arguments: ["-tzf", tree.url(artifact.path).path]))
                let entries = listing.stdoutText.split(whereSeparator: \.isNewline).map(String.init).sorted()
                try Expect.equal(
                    entries,
                    ["BUILD", "bin/", "bin/Kit_Kit.bundle/", "bin/Kit_Kit.bundle/Contents/", "bin/Kit_Kit.bundle/Contents/Resources/", "bin/Kit_Kit.bundle/Contents/Resources/lexicon.txt", "bin/client"],
                    "bin/<product>, its bundle and BUILD, no AppleDouble files"
                )
                try Expect.equal(artifact.resources.map(\.raw), ["Kit_Kit.bundle"], "the bundle is recorded")

                let manifests = try tree.manifests()
                try Expect.equal(manifests.map(\.release), [packed.release], "release.json is the release")
                let leftovers = try FileSystem.default.directory.entries(root).filter { $0.url.lastPathComponent.hasPrefix(".staging") }
                try Expect.equal(leftovers.count, 0, "no staging directory left behind")

                try await Expect.throwsError("the same version again") {
                    _ = try await Publish.pack(checked, distribution: distribution, platform: .darwin_arm64, release: point, tree: tree, replace: false)
                }
                let replaced = try await Publish.pack(checked, distribution: distribution, platform: .darwin_arm64, release: point, tree: tree, replace: true)
                try Expect.equal(try tree.manifests().map(\.release), [replaced.release], "--replace swaps the release")
            }

            Step("a product's manual comes from help --json, is stored beside the release, and is optional") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                let manual = #"{"schema":1,"tool":"tool","command":{"name":"tool","path":["tool"],"usage":"tool <subcommand>","arguments":[],"examples":[],"commands":[{"name":"go","path":["tool","go"],"usage":"tool go","arguments":[],"examples":[],"commands":[]}]}}"#
                let answers = root.appendingPathComponent(".fixture/tool")
                let silent = root.appendingPathComponent(".fixture/quiet")
                let other = root.appendingPathComponent(".fixture/newer")
                try FileWriter(answers).write("#!/bin/sh\n[ \"$1 $2\" = \"help --json\" ] && printf '%s' '\(manual)'\nexit 0\n", options: .overwriteWithoutBackup)
                try FileWriter(silent).write("#!/bin/sh\necho 'usage: quiet'\n", options: .overwriteWithoutBackup)
                try FileWriter(other).write("#!/bin/sh\nprintf '%s' '\(manual.replacingOccurrences(of: "\"schema\":1", with: "\"schema\":2"))'\n", options: .overwriteWithoutBackup)
                let chmod = try await ProcessRunner().run(.init(executable: .path("/bin/chmod"), arguments: ["+x", answers.path, silent.path, other.path]))
                try Expect.true(chmod.isSuccess, "fixtures are executable")

                let products = ["tool", "quiet", "newer"]
                let checked = try zip(products, [answers, silent, other]).map {
                    Publish.CheckedBinary(product: try ProductName($0.0), binary: $0.1, minimum: nil, size: 0)
                }
                let distribution = try PackageDistribution(
                    name: ProjectName("tool"),
                    products: products.map { try ProductName($0) },
                    summary: "Does things",
                    platforms: [.darwin_arm64],
                    minimum: PlatformVersion("26.0"),
                    links: []
                )
                let manuals = await Publish.manuals(of: checked, distribution: distribution, output: .discard)
                try Expect.equal(manuals.keys.map(\.raw).sorted(), ["tool"], "only the product that answers with schema 1")

                let tree = DistributionTree(root: root)
                let point = Publish.ReleasePoint(version: try PublishedVersion("0.2.0"), commit: "0123abcd")
                let packed = try await Publish.pack(checked, distribution: distribution, platform: .darwin_arm64, release: point, tree: tree, replace: false, manuals: manuals)
                try Expect.equal(packed.release.manuals.map(\.raw), ["tool"], "the release lists its manuals")
                let stored = try TextFileReader(packed.directory.appendingPathComponent("manual/tool.json")).read().text
                try Expect.true(stored.contains("\"usage\" : \"tool go\""), "the manual is stored, readable")
                try Expect.equal(try tree.manifests().map(\.release), [packed.release], "the tree accepts it")

                try FileSystem.default.remove(packed.directory.appendingPathComponent("manual/tool.json"))
                try Expect.throwsError("a listed manual that is missing") { _ = try tree.manifests() }

                try await Publish.checkExamples(of: checked, with: manuals)
                try FileWriter(answers).write("#!/bin/sh\n[ \"$2\" = \"--check-examples\" ] && { echo 'tool go --nope: it does not parse' >&2; exit 1; }\nprintf '%s' '\(manual)'\n", options: .overwriteWithoutBackup)
                try await Expect.throwsError("a program whose examples don't work") {
                    try await Publish.checkExamples(of: checked, with: manuals)
                }
            }

            Step("an app is assembled with the release version, signed, verified and packed") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                let project = root.appendingPathComponent(".package", isDirectory: true)
                let plist: [String: Any] = ["CFBundleExecutable": "ToolApp", "CFBundleIdentifier": "com.example.toolapp", "CFBundleName": "Tool"]
                try FileWriter(project.appendingPathComponent("Support/Info.plist"))
                    .write(try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), options: .overwriteWithoutBackup)
                try FileWriter(project.appendingPathComponent("Support/Tool.icns")).write("icns, for tests", options: .overwriteWithoutBackup)
                try FileWriter(project.appendingPathComponent("Support/Tool.png")).write("a png", options: .overwriteWithoutBackup)
                let checked = [
                    Publish.CheckedBinary(product: try ProductName("tool"), binary: URL(fileURLWithPath: "/usr/bin/true"), minimum: nil, size: 0),
                    Publish.CheckedBinary(product: try ProductName("ToolApp"), binary: URL(fileURLWithPath: "/usr/bin/true"), minimum: nil, size: 0),
                ]
                let distribution = try PackageDistribution(
                    name: ProjectName("tool"),
                    products: [ProductName("tool")],
                    summary: "",
                    platforms: [.darwin_arm64],
                    minimum: PlatformVersion("26.0"),
                    links: [],
                    apps: [PackageDistribution.App(product: ProductName("ToolApp"), bundle: ProductName("Tool.app"), infoPlist: "Support/Info.plist", icon: "Support/Tool.icns")]
                )
                let point = Publish.ReleasePoint(version: try PublishedVersion("1.2.3"), commit: "0123abcd")
                let packed = try await Publish.pack(checked, distribution: distribution, platform: .darwin_arm64, release: point, tree: DistributionTree(root: root), replace: false, project: project)
                let artifact = try Expect.notNil(packed.release.artifacts.first, "artifact")
                try Expect.equal(artifact.products.map(\.raw), ["tool"], "only the tool goes onto PATH")
                try Expect.equal(artifact.apps.map(\.raw), ["Tool.app"], "the app is recorded")

                let unpacked = root.appendingPathComponent(".unpacked", isDirectory: true)
                try FileSystem.default.directory.create(unpacked)
                let tar = try await ProcessRunner().run(.init(executable: .path("/usr/bin/tar"), arguments: ["-xzf", DistributionTree(root: root).url(artifact.path).path, "-C", unpacked.path]))
                try Expect.true(tar.isSuccess, "unpacks")
                let app = unpacked.appendingPathComponent("Applications/Tool.app")
                let info = try PropertyListSerialization.propertyList(from: try DataFileReader(app.appendingPathComponent("Contents/Info.plist")).read().data, format: nil) as? [String: Any]
                try Expect.equal(info?["CFBundleShortVersionString"] as? String, "1.2.3", "the release version is written in")
                try Expect.true(FileSystem.default.exists(app.appendingPathComponent("Contents/MacOS/ToolApp")), "the executable is in place")
                try Expect.equal(info?["CFBundleIconFile"] as? String, "AppIcon.icns", "the icon is named")
                try Expect.equal(try TextFileReader(app.appendingPathComponent("Contents/Resources/AppIcon.icns")).read().text, "icns, for tests", "and inside")
                for icon in ["Support/Tool.png", "Support/None.icns"] {
                    let refused = try PackageDistribution(
                        name: ProjectName("tool"), products: [], summary: "", platforms: [.darwin_arm64], minimum: nil, links: [],
                        apps: [PackageDistribution.App(product: ProductName("ToolApp"), bundle: ProductName("Tool.app"), infoPlist: "Support/Info.plist", icon: icon)]
                    )
                    try await Expect.throwsError(icon) {
                        _ = try await Publish.pack(checked, distribution: refused, platform: .darwin_arm64, release: Publish.ReleasePoint(version: try PublishedVersion("1.2.5"), commit: "0123abcd"), tree: DistributionTree(root: root), replace: false, project: project)
                    }
                }
                let verify = try await ProcessRunner().run(.init(executable: .path("/usr/bin/codesign"), arguments: ["--verify", "--strict", "--deep", app.path]))
                try Expect.true(verify.isSuccess, "the unpacked app's signature verifies: \(verify.stderrText)")

                let wrong = try PackageDistribution(
                    name: ProjectName("tool"), products: [], summary: "", platforms: [.darwin_arm64], minimum: nil, links: [],
                    apps: [PackageDistribution.App(product: ProductName("tool"), bundle: ProductName("Tool.app"), infoPlist: "Support/Info.plist")]
                )
                try await Expect.throwsError("CFBundleExecutable naming another product") {
                    _ = try await Publish.pack(checked, distribution: wrong, platform: .darwin_arm64, release: Publish.ReleasePoint(version: try PublishedVersion("1.2.4"), commit: "0123abcd"), tree: DistributionTree(root: root), replace: false, project: project)
                }
            }

            Step("extras are read from package.frame, built, and packed apart from the products") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                func declared(_ fields: String) throws -> PackageConfiguration {
                    let source = "import Executable;\nlet package: Package = .{ .distribute = .{ \(fields) } };"
                    guard case .package(let package) = try PackageFrame.parse(source) else { throw PublishFlowError.notAPackage }
                    return package
                }
                let package = try declared(#".products = ["tool"], .extras = ["helper"]"#)
                let distribution = try Expect.notNil(package.distribution, ".distribute read")
                try Expect.equal(distribution.builtProducts.map(\.raw), ["tool", "helper"], "both are built")
                guard case .package(let again) = try PackageFrame.parse(try PackageFrame.source(package)) else { throw PublishFlowError.notAPackage }
                try Expect.equal(again, package, "written and read back unchanged")
                try Expect.throwsError("an extra that is a product") { _ = try declared(#".products = ["a"], .extras = ["a"]"#) }

                func bundle(_ name: String) throws -> URL {
                    let bundle = root.appendingPathComponent("built/\(name)")
                    try FileWriter(bundle.appendingPathComponent("data.txt")).write("data", options: .overwriteWithoutBackup)
                    return bundle
                }
                let shared = try bundle("Kit_Shared.bundle")
                let own = try bundle("Kit_Own.bundle")
                func binary(_ name: String, _ resources: [URL]) throws -> Publish.CheckedBinary {
                    let file = root.appendingPathComponent("built/\(name)")
                    try FileWriter(file).write(name, options: .overwriteWithoutBackup)
                    return .init(product: try ProductName(name), binary: file, minimum: nil, size: 1, resources: resources)
                }
                let packed = try await Publish.pack(
                    [try binary("tool", [shared]), try binary("helper", [shared, own])],
                    distribution: distribution,
                    platform: .darwin_arm64,
                    release: .init(version: PublishedVersion("1.0.0"), commit: "0123abcd"),
                    tree: DistributionTree(root: root.appendingPathComponent("tree")),
                    replace: false
                )
                let artifact = packed.release.artifacts[0]
                try Expect.equal(artifact.products.map(\.raw), ["tool"], "products")
                try Expect.equal(artifact.resources.map(\.raw), ["Kit_Shared.bundle"], "a shared bundle stays with the products")
                try Expect.equal(artifact.extras.map(\.raw), ["helper", "Kit_Own.bundle"], "the extra and the bundle only it loads")
                let archive = packed.directory.appendingPathComponent("tool-darwin-arm64.tar.gz")
                let listed = try await ProcessRunner().run(.init(executable: .path("/usr/bin/tar"), arguments: ["-tzf", archive.path]))
                for file in ["bin/tool", "bin/helper", "bin/Kit_Shared.bundle/data.txt", "bin/Kit_Own.bundle/data.txt"] {
                    try Expect.true(listed.stdoutText.split(separator: "\n").contains(Substring(file)), file)
                }
            }

            Step("hooks are read from package.frame, checked, and packed as executable scripts") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                let project = root.appendingPathComponent(".package", isDirectory: true)
                func script(_ name: String, _ text: String) throws {
                    try FileWriter(project.appendingPathComponent(name)).write(text, options: .overwriteWithoutBackup)
                }
                func declared(_ hooks: String) throws -> PackageDistribution {
                    let source = "import Executable;\nlet package: Package = .{ .distribute = .{ .products = [\"tool\"], .hooks = .{ \(hooks) } } };"
                    guard case .package(let package) = try PackageFrame.parse(source) else { throw PublishFlowError.notAPackage }
                    return try Expect.notNil(package.distribution, ".distribute read")
                }
                try script("after.sh", "#!/bin/sh\necho after\n")
                let distribution = try declared(".after = \"after.sh\"")
                try Expect.equal(distribution.hooks, [.after: "after.sh"], "declared")
                let hooks = try await Publish.hooks(of: distribution, project: project)

                let checked = [Publish.CheckedBinary(product: try ProductName("tool"), binary: URL(fileURLWithPath: "/usr/bin/true"), minimum: nil, size: 0)]
                let tree = DistributionTree(root: root)
                let point = Publish.ReleasePoint(version: try PublishedVersion("1.0.0"), commit: "0123abcd")
                let packed = try await Publish.pack(checked, distribution: distribution, platform: .darwin_arm64, release: point, tree: tree, replace: false, hooks: hooks)
                let artifact = try Expect.notNil(packed.release.artifacts.first, "artifact")
                try Expect.equal(artifact.hooks, [.after], "the release lists its hooks")
                let listed = try await ProcessRunner().run(.init(executable: .path("/usr/bin/tar"), arguments: ["-tvzf", tree.url(artifact.path).path]))
                try Expect.true(listed.stdoutText.split(separator: "\n").contains { $0.hasPrefix("-rwxr-xr-x") && $0.hasSuffix("hooks/after") }, "packed, executable")

                try script("bare.sh", "echo no interpreter\n")
                try script("broken.sh", "#!/bin/sh\nif true; then\n")
                try FileWriter(root.appendingPathComponent("outside.sh")).write("#!/bin/sh\n", options: .overwriteWithoutBackup)
                for path in ["bare.sh", "broken.sh", "missing.sh", "../outside.sh"] {
                    let refused = try declared(".before = \"\(path)\"")
                    try await Expect.throwsError(path) { _ = try await Publish.hooks(of: refused, project: project) }
                }
            }

            Step("a site folder replaces the built-in page; site.json carries what it needs") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                try PublishFixture.release(root, "client", "0.1.0")
                let site = root.appendingPathComponent(".site", isDirectory: true)
                for (name, text) in [("index.html", "<!doctype html><p>site</p>"), ("style.css", "body{}"), ("app.js", "1")] {
                    try FileWriter(site.appendingPathComponent(name)).write(text, options: .overwriteWithoutBackup)
                }
                let settings = try DistributionSettings(directory: root, url: "https://dist.example.lan", client: ProjectName("client"), title: "Tools", site: site)
                let tree = DistributionTree(root: root)
                try tree.regenerate(settings: settings)
                try Expect.equal(try TextFileReader(root.appendingPathComponent("index.html")).read().text, "<!doctype html><p>site</p>", "the site's page")
                try Expect.true(FileSystem.default.exists(root.appendingPathComponent("style.css")), "its other files")
                let configuration = try DistributionCoding.decode(SiteConfiguration.self, from: try DataFileReader(root.appendingPathComponent("site.json")).read().data)
                try Expect.equal(configuration.install, "curl -fsSL https://dist.example.lan/install.sh | sh", "the install command")
                try Expect.equal(configuration.upgrade, "client upgrade", "the upgrade command")
                try Expect.equal(configuration.title, "Tools", "the title")

                try FileSystem.default.remove(site.appendingPathComponent("app.js"))
                try tree.regenerate(settings: settings)
                try Expect.false(FileSystem.default.exists(root.appendingPathComponent("app.js")), "a file the site dropped is removed")

                try FileSystem.default.directory.create(site.appendingPathComponent("assets"))
                try Expect.throwsError("a folder inside the site") { _ = try tree.regenerate(settings: settings) }
                try FileSystem.default.remove(site.appendingPathComponent("assets"))
                try FileWriter(site.appendingPathComponent("index.json")).write("{}", options: .overwriteWithoutBackup)
                try Expect.throwsError("a name the tree writes") { _ = try tree.regenerate(settings: settings) }
                try FileSystem.default.remove(site.appendingPathComponent("index.json"))
                try FileSystem.default.remove(site.appendingPathComponent("index.html"))
                try Expect.throwsError("no index.html") { _ = try tree.regenerate(settings: settings) }

                let builtIn = try DistributionSettings(directory: root, url: "https://dist.example.lan", client: ProjectName("client"))
                try tree.regenerate(settings: builtIn)
                try Expect.false(FileSystem.default.exists(root.appendingPathComponent("style.css")), "back to the built-in page, the site's files go")
                try Expect.true(try TextFileReader(root.appendingPathComponent("index.html")).read().text.contains("<!DOCTYPE html>"), "the built-in page")
            }

            Step("release notes are the package's commits since the previous release") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                let package = root.appendingPathComponent("tool", isDirectory: true)
                let other = root.appendingPathComponent("other", isDirectory: true)
                func git(_ arguments: [String]) async throws {
                    let result = try await ProcessRunner().run(.init(
                        executable: .path("/usr/bin/git"),
                        arguments: ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"] + arguments,
                        workingDirectory: root
                    ))
                    guard result.isSuccess else { throw PublishFlowError.git(result.stderrText) }
                }
                func commit(_ folder: URL, _ file: String, _ subject: String) async throws {
                    try FileWriter(folder.appendingPathComponent(file)).write(subject, options: .overwriteWithoutBackup)
                    try await git(["add", "-A"])
                    try await git(["commit", "-q", "-m", subject])
                }
                try await git(["init", "-q"])
                try await commit(package, "a", "First version")
                try await git(["tag", "-a", "1.0.0", "-m", "1.0.0"])
                try await commit(package, "b", "Read amounts from stdin")
                try await commit(other, "c", "Something in another package")
                try await commit(package, "d", "bump pins")
                try await commit(package, "e", "Fix the --json flag")

                let notes = try await Publish.releaseNotes(at: package, version: .init(major: 1, minor: 1, patch: 0))
                try Expect.equal(notes, ["Fix the --json flag", "Read amounts from stdin"], "this package's commits since 1.0.0, newest first, no pin bumps")
                let first = try await Publish.releaseNotes(at: package, version: .init(major: 1, minor: 0, patch: 0))
                try Expect.equal(first.last, "First version", "a first release gets its history")
            }

            Step("download sizes read the same in every locale") {
                try Expect.equal(DistributionPages.sizeText(218_000), "218 KB", "kilobytes")
                try Expect.equal(DistributionPages.sizeText(5_432_100), "5.4 MB", "one decimal below ten")
                try Expect.equal(DistributionPages.sizeText(108_753_666), "109 MB", "whole above ten")
                try Expect.equal(DistributionPages.sizeText(999), "999 bytes", "bytes")
                try Expect.equal(DistributionPages.sizeText(2_000_000_000), "2 GB", "gigabytes")
            }

            Step("a damaged tree derives nothing") {
                let root = try PublishFixture.tree()
                defer { try? FileSystem.default.remove(root) }
                try PublishFixture.release(root, "tool", "1.0.0")
                try FileSystem.default.directory.create(root.appendingPathComponent("tool/1.1.0"))
                let settings = try DistributionSettings(directory: root, url: "https://dist.example.lan")
                try Expect.throwsError("a release without release.json") {
                    _ = try DistributionTree(root: root).regenerate(settings: settings)
                }
                try FileSystem.default.remove(root.appendingPathComponent("tool/1.1.0"))
                try FileSystem.default.remove(root.appendingPathComponent("tool/1.0.0/tool-darwin-arm64.tar.gz"))
                try Expect.throwsError("an archive listed but missing") {
                    _ = try DistributionTree(root: root).regenerate(settings: settings)
                }
            }
        }
    }
}

enum PublishFlowError: Error {
    case notAPackage
    case git(String)
}

/// Distribution trees in a scratch directory, with releases written the way `sbm publish` writes them.
enum PublishFixture {
    static func tree() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sbm-publish-flow-\(UUID().uuidString)", isDirectory: true)
        try FileSystem.default.directory.create(root)
        return root
    }

    static func release(
        _ root: URL,
        _ project: String,
        _ version: String,
        summary: String = "",
        links: [(String, String)] = []
    ) throws {
        let name = try ProjectName(project)
        let published = try PublishedVersion(version)
        let directory = DistributionTree(root: root).releaseDirectory(project: name, version: published)
        try FileSystem.default.directory.create(directory)
        let archiveName = ReleaseManifest.archiveName(project: name, platform: .darwin_arm64)
        let bytes = Data("\(project) \(version)".utf8)
        try FileWriter(directory.appendingPathComponent(archiveName)).write(bytes, options: .overwriteWithoutBackup)
        let manifest = ReleaseManifest(
            project: name,
            summary: summary,
            kind: .tool,
            release: try Release(
                version: published,
                commit: "0123abc",
                published: Date(timeIntervalSince1970: 1_800_000_000),
                artifacts: [
                    Artifact(
                        platform: .darwin_arm64,
                        path: ArtifactPath("\(project)/\(version)/\(archiveName)"),
                        sha256: SHA256Digest.of(bytes),
                        size: bytes.count,
                        products: [ProductName(project)],
                        links: links.map { try Artifact.Link(name: ProductName($0.0), target: ProductName($0.1)) },
                        minimum: PlatformVersion("26.0")
                    ),
                ]
            )
        )
        try FileWriter(directory.appendingPathComponent(ReleaseManifest.fileName))
            .write(try DistributionCoding.encode(manifest), options: .overwriteWithoutBackup)
    }
}
