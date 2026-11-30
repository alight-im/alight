/// Live AArch64 control and register evidence at the kernel-entry instruction.
/// The boot path supplies these values atomically at handoff; cached or later
/// reads are not entry evidence.
public struct AArch64KernelEntryEvidence {
  public let currentEL: UInt64
  public let sctlrEL2: UInt64
  public let daif: UInt64
  public let x0: UInt64
  public let tbibPhysical: UInt64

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

/// Validate the AArch64 §6.6 kernel-entry state on the entering CPU: EL2,
/// stage-1 MMU off at EL2, IRQ and FIQ masked, `x0` equal to the aligned TBIB
/// physical address, and explicit cache-maintenance completion evidence for
/// every caller-established loaded-image extent. Cache
/// cleaning is operational rather than later-observable state, so the closure
/// must represent the boot path's completed data-and-instruction maintenance
/// to the point of coherency for exactly that extent. Other-CPU PSCI hold
/// evidence remains the separate inventory check.
public func aarch64KernelEntryStateValid(
  evidence: AArch64KernelEntryEvidence, loadedImageExtents: UnsafeBufferPointer<Range<UInt64>>,
  cacheCleanToPointOfCoherency: (Range<UInt64>) -> Bool
) -> Bool {
  guard (evidence.currentEL >> 2) & 3 == 2,
    evidence.sctlrEL2 & 1 == 0,
    evidence.daif & 0xc0 == 0xc0,
    evidence.tbibPhysical & 4095 == 0,
    evidence.x0 == evidence.tbibPhysical,
    !loadedImageExtents.isEmpty
  else { return false }
  for index in loadedImageExtents.indices {
    let extent = loadedImageExtents[index]
    guard validAArch64MeasuredExtent(extent), cacheCleanToPointOfCoherency(extent)
    else { return false }
  }
  return true
}
