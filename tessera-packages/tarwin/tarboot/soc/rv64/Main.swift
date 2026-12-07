import KCore
import Tarboot
import TarwinBoot

// What the raw payload does differently on rv64: CPU admission from the
// device tree's per-hart extension lists with the SBI version and each
// hart's own vlenb, SBI HSM for the other harts, SBI SRST for reset, and the
// section 6.6 entry in HS-mode (decisions BO-041, BO-068).

@_silgen_name("tarboot_boot_hart_id")
func bootHartID() -> UInt64
@_silgen_name("tarboot_vlenb")
func readVectorLengthBytes() -> UInt64
@_silgen_name("tarboot_supervisor_integrity")
func readSupervisorIntegrity(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_hypervisor_mode")
func hypervisorMode() -> UInt64
@_silgen_name("tarboot_entry_state")
func readEntryState(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_sbi")
func sbiCall(
  _ ext: UInt64, _ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64,
  _ result: UnsafeMutablePointer<Int64>)
@_silgen_name("tarboot_enter_kernel")
func enterKernel(_ entry: UInt64, _ tbib: UInt64, _ hart: UInt64) -> Never
@_silgen_name("tarboot_secondary_entry")
func secondaryProbeEntry() -> UInt64

let payloadMachine = ElfMachine.rv64

/// One SBI call: the value when the call succeeded, nil on any SBI error.
func sbi(_ ext: UInt64, _ function: UInt64, _ a: UInt64 = 0, _ b: UInt64 = 0, _ c: UInt64 = 0)
  -> UInt64?
{
  var result = InlineArray<2, Int64>(repeating: -1)
  withUnsafeMutablePointer(to: &result) {
    $0.withMemoryRebound(to: Int64.self, capacity: 2) { sbiCall(ext, function, a, b, c, $0) }
  }
  return result[0] == 0 ? UInt64(bitPattern: result[1]) : nil
}

let sbiBase: UInt64 = 0x10
let sbiHartState: UInt64 = 0x48_534d  // "HSM"
let sbiSystemReset: UInt64 = 0x5352_5354  // "SRST"

/// HSM hart_get_status: 0 started, 1 stopped; anything else is in transit.
func hartStatus(_ hart: UInt64) -> UInt64? { sbi(sbiHartState, 2, hart) }

/// Probe one stopped hart: start it at the probe, wait for its words (its
/// vlenb and its integrity record), and wait until HSM reports it stopped
/// again.
func probeSecondary(_ hart: UInt64, words: UnsafeMutablePointer<UInt64>) -> UInt64? {
  words[0] = 0
  words[1] = 0
  guard hartStatus(hart) == 1,
    sbi(sbiHartState, 0, hart, secondaryProbeEntry(), UInt64(UInt(bitPattern: words))) != nil
  else { return nil }
  var spins = 0
  while mmioRead32(UInt64(UInt(bitPattern: words + 1))) != 1 {
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  spins = 0
  while hartStatus(hart) != 1 {
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  return words[0]
}

/// The integrity record in a hart's probe words, reduced.
func probedIntegrity(_ words: UnsafeMutablePointer<UInt64>) -> RV64SupervisorIntegrityEvidence? {
  rv64SupervisorIntegrityEvidence(
    UnsafeBufferPointer(start: words + 2, count: rv64SupervisorIntegrityWords))
}

func admitMachineProcessors(
  _ tree: PhysicalBytes, _ console: Console, _ arenaState: UnsafeMutablePointer<Arena>
) -> MachineProcessors {
  // Section 6.6 enters the kernel in HS-mode; a payload started anywhere
  // else (plain S-mode, or a guest's VS-mode) cannot produce that state.
  guard hypervisorMode() != 0 else {
    refuseMachine(console, "tarboot was not entered in HS-mode")
  }
  guard let sbiVersion = sbi(sbiBase, 0),
    let processors = arenaState.pointee.array(
      FirmwareProcessor.self, FirmwareProcessor.maximumCount),
    let processorCount = treeProcessors(tree, family: .rv64, into: processors),
    processorCount > 0,
    let snapshot = arenaState.pointee.array(UInt64.self, rv64DiscoverySnapshotWords),
    let words = arenaState.pointee.array(UInt64.self, rv64HartProbeWords)?.baseAddress
  else { refuseMachine(console, "no SBI hart inventory") }
  let processorInventory = UnsafeBufferPointer(rebasing: processors[..<processorCount])
  let bootHardwareID = bootHartID()
  switch admitBootProcessorInventory(processorInventory, bootHardwareID: bootHardwareID) {
  case .admitted(_):
    break
  case .emptyInventory, .inventoryExceedsSupportedBound:
    refuseMachine(console, "no SBI hart inventory")
  case .bootProcessorAbsent, .duplicateBootProcessor:
    refuseMachine(console, "the boot hart is not in the processor inventory")
  }
  var intersection = CpuIntersection(count: 0, common: 0, refused: false)
  // `words` holds the record the hart being admitted wrote about itself.
  func admit(_ hart: UInt64, vlenb: UInt64) -> StaticString? {
    guard
      treeRV64ProcessorEvidence(
        tree, hardwareID: hart, sbiVersion: sbiVersion, vlenb: vlenb, into: snapshot),
      let integrity = probedIntegrity(words),
      let admitted = admitRV64ProcessorEvidence(
        UnsafeBufferPointer(snapshot),
        interrupts: treeRV64InterruptEvidence(tree, hardwareID: hart), integrity: integrity)
    else { return "firmware does not describe a hart" }
    guard admitted.mandatory,
      addProcessor(&intersection, mandatory: true, optional: admitted.optionalFeatures)
    else { return rv64ProcessorShortfall(admitted) }
    return nil
  }
  let bootVlenb = readVectorLengthBytes()
  readSupervisorIntegrity(words + 2)
  if let refusal = admit(bootHardwareID, vlenb: bootVlenb) {
    refuseMachine(console, refusal)
  }
  for processor in processorInventory where processor.hardwareID != bootHardwareID {
    // Threads move between harts: one vector register length for all.
    guard let vlenb = probeSecondary(processor.hardwareID, words: words), vlenb == bootVlenb
    else { refuseMachine(console, "a hart did not report the boot hart's vector length") }
    if let refusal = admit(processor.hardwareID, vlenb: vlenb) {
      refuseMachine(console, refusal)
    }
  }
  return MachineProcessors(
    intersection: intersection, inventory: processorInventory, bootHardwareID: bootHardwareID)
}

func holdSecondaryProcessors(
  _ processors: MachineProcessors, _ console: Console
) -> SecondaryProcessorHold {
  guard
    let held = admitRV64SecondaryHartHold(
      inventory: processors.inventory, bootHardwareID: processors.bootHardwareID,
      hartStatus: { hartStatus($0).flatMap { RVHartPowerState(rawValue: $0) } })
  else { refuseMachine(console, "secondary harts are not stopped through SBI HSM") }
  return SecondaryProcessorHold.rv64(held)
}

func resetMachine() {
  _ = sbi(sbiSystemReset, 0, 1, 0)  // cold reboot, no reason
}

/// Returns only when the entry state was refused.
func enterMeasuredKernel(
  _ handoff: PreparedMeasuredKernelHandoff, hold: SecondaryProcessorHold, tbib: UInt64
) {
  var state = InlineArray<2, UInt64>(repeating: 0)
  withUnsafeMutablePointer(to: &state) {
    $0.withMemoryRebound(to: UInt64.self, capacity: 2) { readEntryState($0) }
  }
  guard hypervisorMode() != 0 else { return }
  let hart = bootHartID()
  _ = transferRV64MeasuredKernel(
    handoff: handoff,
    processorHold: hold,
    evidence: RV64KernelEntryEvidence(
      privilege: .hypervisorSupervisor, satp: state[0], sstatus: state[1], a0: hart, a1: tbib,
      bootHartID: hart, tbibPhysical: tbib),
    transfer: { entry, block in enterKernel(entry, block, hart) })
}
