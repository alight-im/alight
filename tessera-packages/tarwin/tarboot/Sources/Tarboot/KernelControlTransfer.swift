import KCore
import TarwinBoot

/// Result of the final architecture-state composition before kernel control
/// transfer.
public enum KernelControlTransfer: Equatable, Sendable {
  /// Every boot-chain proof and live architecture entry-state check passed and
  /// the platform transfer boundary was entered. On a production boot path the
  /// boundary does not return; a test or implementation shim may report entry.
  case transferEntered
  /// The handoff token, architecture or live entry evidence was invalid. The
  /// transfer boundary was not called.
  case refused
  /// The proofs passed but the platform transfer boundary reported that it
  /// could not transfer control. This is terminal for the boot attempt.
  case transferFailed
}

private func withSingleLoadedExtent<Result>(
  _ extent: Range<UInt64>,
  _ body: (UnsafeBufferPointer<Range<UInt64>>) -> Result
) -> Result {
  var copy = extent
  return withUnsafePointer(to: &copy) { pointer in
    body(UnsafeBufferPointer(start: pointer, count: 1))
  }
}

private func validKernelTransferHandoff(
  _ handoff: PreparedMeasuredKernelHandoff, machine: UInt16
) -> Bool {
  let installed = handoff.installed
  // The evidence gate is the construction invariant of the proof token made
  // explicit at the last gate before control transfer: the kernel's early
  // composition cannot admit a handoff without the nonzero boot-entropy seed
  // and nonempty measured-boot event log, so no control transfer may run on
  // one however the token was produced.
  guard installed.machine == machine, validBootInfo(handoff.bootInfo),
    bootHandoffMachineEvidencePresent(handoff.bootInfo),
    handoff.tbibPhysical & 4095 == 0, handoff.bootInformation.length >= 4096,
    validExtent(handoff.bootInformation.base, length: handoff.bootInformation.length),
    validExtent(installed.physicalBase, length: installed.reservationBytes),
    installed.entryPhysical >= installed.physicalBase,
    installed.entryPhysical - installed.physicalBase < installed.reservationBytes,
    handoff.bootInfo.kernelVirtual == installed.virtualBase,
    handoff.bootInfo.kernelPhysical == installed.physicalBase,
    handoff.memoryMapCount > 0
  else { return false }
  return true
}

private func finishKernelControlTransfer(
  valid: Bool,
  handoff: PreparedMeasuredKernelHandoff,
  transfer: (_ entryPhysical: UInt64, _ tbibPhysical: UInt64) -> Bool
) -> KernelControlTransfer {
  guard valid else { return .refused }
  return transfer(handoff.entryPhysical, handoff.tbibPhysical)
    ? .transferEntered
    : .transferFailed
}

/// Validate the live aarch64 §6.6 entry state for a proof-bound measured
/// kernel handoff, then enter the architecture transfer boundary.
///
/// The measured kernel reservation is the loaded-image extent whose cache
/// maintenance must be complete. `processorHold` and `evidence` must be sampled at
/// the final pre-entry point on the boot CPU; stale values are caller error.
/// `transfer` is the architecture machine-code boundary that jumps to the
/// kernel entry. It is invoked only after every validator has passed.
public func transferAArch64MeasuredKernel(
  handoff: PreparedMeasuredKernelHandoff,
  processorHold: SecondaryProcessorHold,
  evidence: AArch64KernelEntryEvidence,
  cacheCleanToPointOfCoherency: (Range<UInt64>) -> Bool,
  transfer: (_ entryPhysical: UInt64, _ tbibPhysical: UInt64) -> Bool
) -> KernelControlTransfer {
  guard validKernelTransferHandoff(handoff, machine: ElfMachine.aarch64),
    processorHoldMatches(machine: ElfMachine.aarch64, hold: processorHold)
  else { return .refused }
  let kernelStart = handoff.installed.physicalBase
  let kernel = kernelStart..<(kernelStart + handoff.installed.reservationBytes)
  let valid = withSingleLoadedExtent(kernel) { extents in
    aarch64KernelEntryStateValid(
      evidence: evidence, loadedImageExtents: extents,
      cacheCleanToPointOfCoherency: cacheCleanToPointOfCoherency)
      && evidence.tbibPhysical == handoff.tbibPhysical
  }
  return finishKernelControlTransfer(valid: valid, handoff: handoff, transfer: transfer)
}

/// Validate the live x64 §6.6 entry state and identity map for a proof-bound
/// measured kernel handoff, then enter the architecture transfer boundary.
/// `physicalMemory` is a byte source over machine physical memory sufficient
/// for walking the active page tables; it is evidence input only and is never
/// written by this composition.
public func transferX64MeasuredKernel<S: ByteSource>(
  handoff: PreparedMeasuredKernelHandoff,
  processorHold: SecondaryProcessorHold,
  evidence: X64KernelEntryEvidence,
  physicalMemory: S,
  transfer: (_ entryPhysical: UInt64, _ tbibPhysical: UInt64) -> Bool
) -> KernelControlTransfer {
  guard validKernelTransferHandoff(handoff, machine: ElfMachine.x64),
    processorHoldMatches(machine: ElfMachine.x64, hold: processorHold)
  else { return .refused }
  let kernelStart = handoff.installed.physicalBase
  let kernel = kernelStart..<(kernelStart + handoff.installed.reservationBytes)
  let valid = withSingleLoadedExtent(kernel) { extents in
    // CR4.PGE must be clear at the boundary: clearing it is what evicted
    // firmware's global translations when tarboot switched roots, while a
    // boundary with it still set can retain those translations across CR3.
    x64KernelEntryStateValid(
      evidence: evidence, loadedImageExtents: extents, physicalMemory: physicalMemory)
      && (evidence.cr4 & (1 << 7)) == 0
      && evidence.tbibPhysical == handoff.tbibPhysical
  }
  return finishKernelControlTransfer(valid: valid, handoff: handoff, transfer: transfer)
}

/// Validate the live rv64 §6.6 entry state for a proof-bound measured kernel
/// handoff, then enter the architecture transfer boundary.
public func transferRV64MeasuredKernel(
  handoff: PreparedMeasuredKernelHandoff,
  processorHold: SecondaryProcessorHold,
  evidence: RV64KernelEntryEvidence,
  transfer: (_ entryPhysical: UInt64, _ tbibPhysical: UInt64) -> Bool
) -> KernelControlTransfer {
  guard validKernelTransferHandoff(handoff, machine: ElfMachine.rv64),
    processorHoldMatches(machine: ElfMachine.rv64, hold: processorHold)
  else { return .refused }
  let valid = rv64KernelEntryStateValid(evidence)
    && evidence.tbibPhysical == handoff.tbibPhysical
  return finishKernelControlTransfer(valid: valid, handoff: handoff, transfer: transfer)
}
