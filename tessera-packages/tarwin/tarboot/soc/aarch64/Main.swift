import KCore
import Tarboot
import TarwinBoot

// What the raw payload does differently on aarch64: CPU admission from the
// identification registers, PSCI for the other CPUs and for reset, and the
// section 6.6 entry at EL2 (decisions BO-038, BO-054).

@_silgen_name("tarboot_processor_evidence")
func readProcessorEvidence(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_entry_state")
func readEntryState(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_smc")
func secureMonitorCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
@_silgen_name("tarboot_clean_range")
func cleanRange(_ base: UInt64, _ bytes: UInt64)
@_silgen_name("tarboot_enter_kernel")
func enterKernel(_ entry: UInt64, _ tbib: UInt64) -> Never
@_silgen_name("tarboot_secondary_entry")
func secondaryProbeEntry() -> UInt64

let payloadMachine = ElfMachine.aarch64

/// Probe one powered-off CPU: start it at the register probe, wait for its
/// evidence, and wait until PSCI reports it off again.
func probeSecondary(
  _ hardwareID: UInt64, words: UnsafeMutablePointer<UInt64>
) -> AArch64ProcessorAdmission? {
  for index in 0..<18 { words[index] = 0 }
  guard secureMonitorCall(0xc400_0004, hardwareID, 0, 0) == 1,
    secureMonitorCall(
      0xc400_0003, hardwareID, secondaryProbeEntry(), UInt64(UInt(bitPattern: words))) == 0
  else { return nil }
  var spins = 0
  while mmioRead32(UInt64(UInt(bitPattern: words + 17))) != 1 {
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  spins = 0
  while secureMonitorCall(0xc400_0004, hardwareID, 0, 0) != 1 {
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  return admitAArch64ProcessorEvidence(UnsafeBufferPointer(start: words, count: 17))
}


func admitMachineProcessors(
  _ tree: PhysicalBytes, _ console: Console, _ arenaState: UnsafeMutablePointer<Arena>
) -> MachineProcessors {
  guard treeSupportsEL2PSCI(tree),
    let processors = arenaState.pointee.array(FirmwareProcessor.self, 256),
    let processorCount = treeProcessors(tree, family: .arm64, into: processors),
    processorCount > 0,
    let words = arenaState.pointee.array(UInt64.self, 18)?.baseAddress
  else { refuseMachine(console, "no PSCI processor inventory") }
  let processorInventory = UnsafeBufferPointer(rebasing: processors[..<processorCount])
  readProcessorEvidence(words)
  let bootHardwareID = words[11] & 0xff_00ff_ffff
  var intersection = CpuIntersection(count: 0, common: 0, refused: false)
  guard let bootCPU = admitAArch64ProcessorEvidence(UnsafeBufferPointer(start: words, count: 17)),
    addProcessor(&intersection, mandatory: bootCPU.mandatory, optional: bootCPU.optionalFeatures)
  else { refuseMachine(console, "the boot CPU lacks a mandatory feature") }
  for processor in processorInventory where processor.hardwareID != bootHardwareID {
    guard let secondary = probeSecondary(processor.hardwareID, words: words),
      addProcessor(
        &intersection, mandatory: secondary.mandatory, optional: secondary.optionalFeatures)
    else { refuseMachine(console, "a secondary CPU lacks a mandatory feature") }
  }
  return MachineProcessors(
    intersection: intersection, inventory: processorInventory, bootHardwareID: bootHardwareID)
}

func holdSecondaryProcessors(
  _ processors: MachineProcessors, _ console: Console
) -> SecondaryProcessorHold {
  let psciVersion = UInt32(truncatingIfNeeded: secureMonitorCall(0x8400_0000, 0, 0, 0))
  guard
    let held = admitAArch64SecondaryCPUHold(
      inventory: processors.inventory, bootHardwareID: processors.bootHardwareID,
      packedPSCIVersion: psciVersion,
      powerState: { PSCIProcessorPowerState(rawValue: secureMonitorCall(0xc400_0004, $0, 0, 0)) })
  else { refuseMachine(console, "secondary CPUs are not held by PSCI 1.1") }
  return SecondaryProcessorHold.aarch64(held)
}

func resetMachine() {
  _ = secureMonitorCall(0x8400_0009, 0, 0, 0)  // PSCI SYSTEM_RESET
}

/// Returns only when the entry state was refused.
func enterMeasuredKernel(
  _ handoff: PreparedMeasuredKernelHandoff, hold: SecondaryProcessorHold, tbib: UInt64
) {
  var state = InlineArray<3, UInt64>(repeating: 0)
  withUnsafeMutablePointer(to: &state) {
    $0.withMemoryRebound(to: UInt64.self, capacity: 3) { readEntryState($0) }
  }
  _ = transferAArch64MeasuredKernel(
    handoff: handoff,
    processorHold: hold,
    evidence: AArch64KernelEntryEvidence(
      currentEL: state[0], sctlrEL2: state[1], daif: state[2], x0: tbib, tbibPhysical: tbib),
    cacheCleanToPointOfCoherency: { range in
      cleanRange(range.lowerBound, range.upperBound - range.lowerBound)
      return true
    },
    transfer: { entry, block in enterKernel(entry, block) })
}
