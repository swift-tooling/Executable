import Frame

/// `.deploy.method` in package.frame: how a deployed product gets to its destination.
public enum DeployMethod: String, Codable, Sendable, CaseIterable, FrameDescribable {
    /// Out of `.build` into the destination (the next build relinks it): `~/sbm-bin`'s tools.
    case move
    /// A copy into the destination, swapped in atomically; `.build` keeps the product, so the
    /// next build stays incremental and an unchanged product is not relinked.
    case copy
}
