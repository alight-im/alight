/// Consistency between a composed-kernel artifact and the boundary recorded
/// for a boot that enters that artifact directly. This check uses no QEMU
/// evidence: it cannot say how far a kernel that now builds will boot, only
/// whether the artifact fact the ledger already records is still true.
public enum CompositionConsistency: Equatable, Sendable {
  /// The recorded boundary agrees with the composition outcome.
  case agrees
  /// The ledger has no entry for the direct kernel boot.
  case unrecorded
  /// The composition no longer builds, while the ledger records a boot of it.
  case compositionRegressed(from: ChainResult)
  /// The composition builds now, while the ledger still records it as
  /// unbuildable. The boot boundary must be established by a QEMU run and
  /// recorded in the same change that moved the composition.
  case compositionBoundaryStale(from: ChainResult, build: BuildOutcome)
  /// The composition is partial but the recorded boot evaluation does not
  /// carry that fact.
  case partialMarkerMissing(from: ChainResult)
  /// The composition is complete but the recorded boot evaluation still
  /// carries the partial-composition marker.
  case partialMarkerStale(from: ChainResult)
}

public enum CompositionConsistencyError: Error, Equatable {
  /// The configuration is not entered directly as a composed kernel or one
  /// of its probe variants, so its boundary also depends on artifacts this
  /// check does not compose.
  case notADirectKernelConfiguration
}

extension BoundaryLedger {
  /// Compare the outcome of composing the kernel for `key` with the boot
  /// boundary the ledger records. Only the direct entries are meaningful:
  /// `staged-kernel` and the six probe configurations. A chain through
  /// tarboot also depends on the boot set and boot image, so an unbuildable
  /// result there need not be the composition outcome even when the kernel
  /// builds.
  public func compositionConsistency(
    for key: Key, build: BuildOutcome
  ) throws -> CompositionConsistency {
    let direct = [
      "staged-kernel", "preempt-probe", "panic-probe", "observe-probe", "guard-probe",
      "shootdown-probe", "lockup-probe",
    ]
    guard direct.contains(key.configuration) else {
      throw CompositionConsistencyError.notADirectKernelConfiguration
    }
    guard let recorded = entries[key] else { return .unrecorded }
    let unbuildable = BuildOutcome.kernelUnbuildable.refusal!
    if build == .kernelUnbuildable {
      return recorded == unbuildable ? .agrees : .compositionRegressed(from: recorded)
    }
    if recorded == unbuildable {
      return .compositionBoundaryStale(from: recorded, build: build)
    }
    if build.partial, !recorded.reasons.contains(.kernelCompositionPartial) {
      return .partialMarkerMissing(from: recorded)
    }
    if build == .complete, recorded.reasons.contains(.kernelCompositionPartial) {
      return .partialMarkerStale(from: recorded)
    }
    return .agrees
  }
}
