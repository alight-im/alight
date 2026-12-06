/// Live AArch64 control and register evidence at the kernel-entry instruction.
/// The boot path supplies these values atomically at handoff; cached or later
/// reads are not entry evidence.
public struct AArch64KernelEntryEvidence {
  /// Raw `CurrentEL` value; the exception-level field is bits 3:2.
  public let currentEL: UInt64
  /// Raw `SCTLR_EL2` value; bit 0 clear means the EL2 stage-1 MMU is off.
  public let sctlrEL2: UInt64
  /// Raw `DAIF` mask bits; bits 7:6 set mean IRQ and FIQ are masked.
  public let daif: UInt64
  /// General-purpose register `x0` at the entry instruction.
  public let x0: UInt64
  /// Physical base address of the Tarwin boot information block the boot
  /// path claims to have handed over; must be page-aligned.
  public let tbibPhysical: UInt64

  /// Capture one atomic entry-state sample. The caller supplies raw register
  /// values; validation of every invariant is `aarch64KernelEntryStateValid`.
  public init(
    currentEL: UInt64, sctlrEL2: UInt64, daif: UInt64, x0: UInt64, tbibPhysical: UInt64
  ) {
    self.currentEL = currentEL
    self.sctlrEL2 = sctlrEL2
    self.daif = daif
    self.x0 = x0
    self.tbibPhysical = tbibPhysical
  }
}

private func validAArch64MeasuredExtent(_ extent: Range<UInt64>) -> Bool {
  return !extent.isEmpty && extent.lowerBound <= extent.upperBound
}

/// The exact reason one AArch64 kernel-entry state sample is not §6.6
/// evidence. The register values are part of the public evidence because a
/// bad-boot diagnosis must distinguish an architecturally wrong entry from a
/// later corrupted or substituted sample.
public enum AArch64KernelEntryStateFailure: Error, Equatable, Sendable {
  /// The exception-level field of `CurrentEL` is not EL2.
  case wrongExceptionLevel(currentEL: UInt64)
  /// The EL2 stage-1 MMU enable bit is set.
  case mmuEnabled(sctlrEL2: UInt64)
  /// IRQ or FIQ is not masked in `DAIF`.
  case interruptsNotMasked(daif: UInt64)
  /// The claimed boot-information-block physical base is not 4 KiB aligned.
  case misalignedBootInformationBlock(address: UInt64)
  /// `x0` does not carry the same physical block address.
  case handoffRegisterMismatch(x0: UInt64, tbibPhysical: UInt64)
  /// No loaded-image extent was supplied, so cache maintenance can cover
  /// nothing and the sample cannot be complete entry evidence.
  case noLoadedImageExtents
  /// One supplied loaded-image extent is empty or otherwise malformed.
  case malformedLoadedImageExtent(index: Int)
  /// The boot path has no completed point-of-coherency maintenance evidence
  /// for one loaded-image extent.
  case cacheMaintenanceMissing(index: Int)
}

/// Validate the AArch64 §6.6 kernel-entry state on the entering CPU with
/// exact failure evidence: EL2, stage-1 MMU off at EL2, IRQ and FIQ masked,
/// `x0` equal to the aligned TBIB physical address, and explicit
/// cache-maintenance completion evidence for every caller-established
/// loaded-image extent. Cache cleaning is operational rather than
/// later-observable state, so the closure must represent the boot path's
/// completed data-and-instruction maintenance to the point of coherency for
/// exactly that extent. Other-CPU PSCI hold evidence remains the separate
/// inventory check.
public func checkAArch64KernelEntryState(
  evidence: AArch64KernelEntryEvidence, loadedImageExtents: UnsafeBufferPointer<Range<UInt64>>,
  cacheCleanToPointOfCoherency: (Range<UInt64>) -> Bool
) -> Result<Void, AArch64KernelEntryStateFailure> {
  guard (evidence.currentEL >> 2) & 3 == 2 else {
    return .failure(.wrongExceptionLevel(currentEL: evidence.currentEL))
  }
  guard evidence.sctlrEL2 & 1 == 0 else {
    return .failure(.mmuEnabled(sctlrEL2: evidence.sctlrEL2))
  }
  guard evidence.daif & 0xc0 == 0xc0 else {
    return .failure(.interruptsNotMasked(daif: evidence.daif))
  }
  guard evidence.tbibPhysical & 4095 == 0 else {
    return .failure(.misalignedBootInformationBlock(address: evidence.tbibPhysical))
  }
  guard evidence.x0 == evidence.tbibPhysical else {
    return .failure(
      .handoffRegisterMismatch(x0: evidence.x0, tbibPhysical: evidence.tbibPhysical))
  }
  guard !loadedImageExtents.isEmpty else { return .failure(.noLoadedImageExtents) }
  for index in loadedImageExtents.indices {
    let extent = loadedImageExtents[index]
    guard validAArch64MeasuredExtent(extent) else {
      return .failure(.malformedLoadedImageExtent(index: index))
    }
    guard cacheCleanToPointOfCoherency(extent) else {
      return .failure(.cacheMaintenanceMissing(index: index))
    }
  }
  return .success(())
}

/// Boolean compatibility form of `checkAArch64KernelEntryState` for callers
/// already on the terminal bad-boot path. New boot composition uses the
/// checked form so the exact architectural refusal remains public evidence.
public func aarch64KernelEntryStateValid(
  evidence: AArch64KernelEntryEvidence, loadedImageExtents: UnsafeBufferPointer<Range<UInt64>>,
  cacheCleanToPointOfCoherency: (Range<UInt64>) -> Bool
) -> Bool {
  guard case .success = checkAArch64KernelEntryState(
    evidence: evidence, loadedImageExtents: loadedImageExtents,
    cacheCleanToPointOfCoherency: cacheCleanToPointOfCoherency)
  else { return false }
  return true
}
