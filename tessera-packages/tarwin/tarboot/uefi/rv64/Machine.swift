import KCore
import Tarboot
import TarwinBoot

// What the rv64 application reads from and does to the machine itself
// (decision BO-071); the routines are in Entry.S.

@_silgen_name("tarboot_vlenb")
func readVectorLengthBytes() -> UInt64
@_silgen_name("tarboot_hypervisor_mode")
func hypervisorMode() -> UInt64
@_silgen_name("tarboot_entry_state")
func readEntryState(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_sbi")
func sbiCall(
  _ ext: UInt64, _ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64,
  _ result: UnsafeMutablePointer<Int64>)
@_silgen_name("tarboot_leave_translation")
func leaveTranslation()
@_silgen_name("tarboot_supervisor_integrity")
func readSupervisorIntegrity(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_enter_kernel")
func enterKernel(_ entry: UInt64, _ tbib: UInt64, _ hart: UInt64) -> Never
@_silgen_name("tarboot_stop")
func stopProcessor() -> Never
@_silgen_name("tarboot_secondary_entry")
func secondaryProbeEntry() -> UInt64
@_silgen_name("tarboot_read32")
func read32(_ address: UInt64) -> UInt32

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

/// HSM hart_get_status: 0 started, 1 stopped; anything else is in transit.
func hartStatus(_ hart: UInt64) -> UInt64? { sbi(sbiHartState, 2, hart) }

/// Probe one stopped hart: start it at the probe, wait for its words (its
/// vlenb and its integrity record), and wait until HSM reports it stopped
/// again. A hart SBI starts runs
/// untranslated; firmware maps memory one to one, so the addresses this
/// hart holds are the ones that hart needs.
func probeSecondary(_ hart: UInt64, words: UnsafeMutablePointer<UInt64>) -> UInt64? {
  words[0] = 0
  words[1] = 0
  guard hartStatus(hart) == 1,
    sbi(sbiHartState, 0, hart, secondaryProbeEntry(), UInt64(UInt(bitPattern: words))) != nil
  else { return nil }
  var spins = 0
  while read32(UInt64(UInt(bitPattern: words + 1))) != 1 {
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

/// The first section 5.1 requirement one hart misses, for the line printed
/// after TARWIN-B0004. Admission itself is `admitRV64ProcessorEvidence`.
func hartShortfall(_ hart: RV64ProcessorAdmission) -> StaticString {
  if !hart.profileBaseline { return "a hart is below RVA23U64" }
  if !hart.supervisorProfile { return "a hart is below RVA23S64" }
  if !hart.hypervisor { return "a hart lacks the H extension" }
  if !hart.sstc { return "a hart lacks Sstc" }
  if !hart.svpbmt { return "a hart lacks Svpbmt" }
  if !hart.svinval { return "a hart lacks Svinval" }
  if !hart.svnapot { return "a hart lacks Svnapot" }
  if !hart.sv48 { return "a hart lacks Sv48" }
  if !hart.shadowStack { return "a hart lacks Zicfiss" }
  if !hart.landingPad { return "a hart lacks Zicfilp" }
  if !hart.supervisorShadowStack { return "firmware gives supervisor mode no shadow stacks" }
  if !hart.supervisorLandingPad { return "firmware gives supervisor mode no landing pads" }
  if !hart.supervisorAIA { return "a hart lacks Ssaia" }
  if !hart.interruptFile { return "a hart has no IMSIC interrupt file" }
  if !hart.wiredDomain { return "no APLIC delivers to the IMSIC" }
  if !hart.sbi2 { return "firmware is below SBI 2.0" }
  return "a hart has no usable vector register length"
}

/// The integrity record in a hart's probe words, reduced.
func probedIntegrity(_ words: UnsafeMutablePointer<UInt64>) -> RV64SupervisorIntegrityEvidence? {
  rv64SupervisorIntegrityEvidence(
    UnsafeBufferPointer(start: words + 2, count: rv64SupervisorIntegrityWords))
}

enum HartSurvey {
  case admitted(CpuIntersection, bootHardwareID: UInt64)
  case refused(StaticString)
}

/// Hand `visit` every hart of `inventory` with its seven-word discovery
/// snapshot, the interrupt evidence firmware's tables give for it and the
/// hart's own record of supervisor control-flow integrity. The snapshot is
/// the ISA string and MMU type firmware's tables give for that hart, the
/// SBI version, and the vlenb the hart itself read (the boot hart here;
/// each other hart started through SBI HSM for its reads and stopped
/// again). Returns the boot hart's identifier, or the reason the
/// survey stopped: `visit`'s own, or that the machine is not in the state
/// section 6.6 starts from. `words` holds `rv64HartProbeWords` words,
/// `evidence` seven.
func visitHarts(
  firmware: borrowing FirmwareBootServices, tables: FirmwareTableLocations,
  regions: UnsafeBufferPointer<FirmwareRegion>, inventory: UnsafeBufferPointer<FirmwareProcessor>,
  words: UnsafeMutablePointer<UInt64>, evidence: UnsafeMutableBufferPointer<UInt64>,
  visit: (
    FirmwareProcessor, UnsafeBufferPointer<UInt64>, RV64InterruptEvidence,
    RV64SupervisorIntegrityEvidence
  ) -> StaticString?
) -> (bootHardwareID: UInt64, refusal: StaticString?) {
  // Section 6.6 enters the kernel in HS-mode; an application started
  // anywhere else (plain S-mode, or a guest's VS-mode) cannot produce that.
  guard hypervisorMode() != 0 else { return (0, "not started in HS-mode") }
  guard let sbiVersion = sbi(sbiBase, 0) else { return (0, "no SBI") }
  // Firmware names the hart it runs on; SBI HSM must agree that it alone
  // is started.
  guard let bootHart = firmware.bootHart(),
    let bootHardwareID = bootHart.verifiedID(in: inventory, hsmStatus: hartStatus)
  else { return (0, "no boot hart, or another hart is running") }
  let bootVlenb = readVectorLengthBytes()
  readSupervisorIntegrity(words + 2)
  // `words` holds the record the hart being reported wrote about itself.
  func report(_ processor: FirmwareProcessor, vlenb: UInt64) -> StaticString? {
    guard
      firmwareRV64ProcessorEvidence(
        tables, processor: processor, sbiVersion: sbiVersion, vlenb: vlenb, in: regions,
        into: evidence),
      let integrity = probedIntegrity(words)
    else { return "firmware does not describe a hart" }
    return visit(
      processor, UnsafeBufferPointer(evidence),
      firmwareRV64InterruptEvidence(tables, processor: processor, in: regions), integrity)
  }
  for processor in inventory where processor.hardwareID == bootHardwareID {
    if let refusal = report(processor, vlenb: bootVlenb) { return (bootHardwareID, refusal) }
  }
  for processor in inventory where processor.hardwareID != bootHardwareID {
    // Threads move between harts: one vector register length for all.
    guard let vlenb = probeSecondary(processor.hardwareID, words: words), vlenb == bootVlenb
    else { return (bootHardwareID, "a hart did not report the boot hart's vector length") }
    if let refusal = report(processor, vlenb: vlenb) { return (bootHardwareID, refusal) }
  }
  return (bootHardwareID, nil)
}

/// Section 5.1: admit every hart of `inventory`.
func surveyHarts(
  firmware: borrowing FirmwareBootServices, tables: FirmwareTableLocations,
  regions: UnsafeBufferPointer<FirmwareRegion>, inventory: UnsafeBufferPointer<FirmwareProcessor>,
  words: UnsafeMutablePointer<UInt64>, evidence: UnsafeMutableBufferPointer<UInt64>
) -> HartSurvey {
  var intersection = CpuIntersection(count: 0, common: 0, refused: false)
  let survey = visitHarts(
    firmware: firmware, tables: tables, regions: regions, inventory: inventory, words: words,
    evidence: evidence
  ) { _, snapshot, interrupts, integrity in
    guard
      let admitted = admitRV64ProcessorEvidence(
        snapshot, interrupts: interrupts, integrity: integrity)
    else {
      return "firmware does not describe a hart"
    }
    guard admitted.mandatory,
      addProcessor(&intersection, mandatory: true, optional: admitted.optionalFeatures)
    else { return hartShortfall(admitted) }
    return nil
  }
  if let refusal = survey.refusal { return .refused(refusal) }
  return .admitted(intersection, bootHardwareID: survey.bootHardwareID)
}

/// After ExitBootServices: the section 6.6 state of the other harts, each
/// asked of SBI HSM now: this hart started, every other one stopped.
func holdOtherHarts(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64
) -> SecondaryProcessorHold? {
  guard
    let held = admitRV64SecondaryHartHold(
      inventory: inventory, bootHardwareID: bootHardwareID,
      hartStatus: { hartStatus($0).flatMap { RVHartPowerState(rawValue: $0) } })
  else { return nil }
  return .rv64(held)
}

/// The section 6.6 entry state as the hart has it now. A hart not in
/// HS-mode reports plain supervisor mode, which the transfer refuses.
func entryEvidence(bootHardwareID: UInt64, tbib: UInt64) -> RV64KernelEntryEvidence {
  var state = InlineArray<2, UInt64>(repeating: 0)
  withUnsafeMutablePointer(to: &state) {
    $0.withMemoryRebound(to: UInt64.self, capacity: 2) { readEntryState($0) }
  }
  return RV64KernelEntryEvidence(
    privilege: hypervisorMode() != 0 ? .hypervisorSupervisor : .supervisor, satp: state[0],
    sstatus: state[1], a0: bootHardwareID, a1: tbib, bootHartID: bootHardwareID,
    tbibPhysical: tbib)
}
