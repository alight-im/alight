/// Consistency between the signed W0 kernel artifact and the boundary
/// recorded for the boot that uses it. As with the composition check this is
/// artifact evidence only: once the image assembles, only a QEMU boot can say
/// how far the chain then goes.
public enum W0Consistency: Equatable, Sendable {
  /// The recorded boundary agrees with whether the artifact assembles.
  case agrees
  /// The ledger has no entry for the signed W0 boot.
  case unrecorded
  /// The artifact no longer assembles, while the ledger records a boot chain
  /// that had it.
  case imageRegressed(from: ChainResult)
  /// The artifact assembles now, while the ledger still records it as
  /// unbuildable. The boot boundary must be established by a QEMU run and
  /// recorded in the same change that moved the artifact.
  case imageBoundaryStale(from: ChainResult)
}

public enum W0ConsistencyError: Error, Equatable {
  /// The configuration is not the signed W0 boot, so its boundary depends on
  /// artifacts this check does not assemble.
  case notASignedW0Configuration
}

extension BoundaryLedger {
  /// Compare whether the signed W0 boot set assembles for `key` with the boot
  /// boundary the ledger records. A boundary past `kernel-image-unbuildable`
  /// already implies the artifact assembled, so it remains consistent when it
  /// still does; only the exact unbuildable refusal becomes stale.
  public func w0Consistency(for key: Key, imageBuildable: Bool) throws -> W0Consistency {
    guard key.configuration == "signed-w0" else {
      throw W0ConsistencyError.notASignedW0Configuration
    }
    guard let recorded = entries[key] else { return .unrecorded }
    let unbuildable = KernelEntryOutcome.kernelImageUnbuildable.chainResult
    if imageBuildable {
      return recorded == unbuildable ? .imageBoundaryStale(from: recorded) : .agrees
    }
    return recorded == unbuildable ? .agrees : .imageRegressed(from: recorded)
  }
}
