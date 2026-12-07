import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate

// The kernel of a recovery boot set (Tarwin §6.5 rule 4, §30.3; decision
// PN-059): entered by `tarboot` under §6.6 with the boot information block,
// it runs the recovery program of `../LiveRecoveryProbe/Probe.swift` and
// nothing else. The slot, the memory map and the previous kernel's panic
// record are the ones `tarboot` states; the device's parts are the probe's.

/// Admit the block `tarboot` left at `physical` through the recovery
/// module's canonical surface and this build's generated train window.
private func decodeHandoff(_ physical: UInt64) -> BootInfo? {
  guard
    let direct = DirectMapDiagnosticMemory(
      physicalBase: UInt64(machineMemoryBase), physicalBytes: UInt64(machineMemoryBytes),
      virtualBase: UInt64(machineMemoryBase))
  else { return nil }
  return admitRecoveryBootHandoff(
    physical: physical, memory: direct, compatibilityWindow: runningTrainWindow)
}

/// Returns only when the kernel cannot serve, with why: 20 the boot
/// information is unreadable or another train's, 21 the boot set was not
/// started as the recovery set, 22 the machine's recovery memory is absent,
/// and `serveRecovery`'s numbers.
@_cdecl("recovery_kernel_main")
public func recoveryKernelMain(_ handoff: UInt64) -> UInt32 {
  guard let info = decodeHandoff(handoff) else { return 20 }
  // The recovery program erases and reinstalls: it runs from the recovery
  // set only, never as slot A's or slot B's kernel.
  guard let slot = TarwinPanic.BootSlot(rawValue: info.slot), slot == .recovery else { return 21 }
  guard configureMachine(info: info) else { return 22 }
  return serveRecovery(info: info, bootSlot: slot)
}
