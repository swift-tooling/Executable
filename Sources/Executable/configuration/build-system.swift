import Frame

/// `.build.system` in package.frame: which SwiftPM build system builds the package
/// (`swift build --build-system`). Without it, the toolchain's default.
///
/// `.native` is the older llbuild-based system. On the API services' package (2026-12-18,
/// Swift 6.4.2) the default Swift Build threw its incremental state away on most runs
/// (80–128 s with nothing changed) where native stayed incremental (0.3 s no-op, ~6 s after a
/// change). Switching a package's system rebuilds it once into its own folder.
public enum BuildSystem: String, Codable, Sendable, CaseIterable, FrameDescribable {
    case native
    case swiftbuild
}
