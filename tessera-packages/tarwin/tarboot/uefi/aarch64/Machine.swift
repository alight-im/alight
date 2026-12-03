import KCore
import Tarboot
import TarwinBoot

// What is particular to aarch64 in tarboot's UEFI boot sequence (Tarwin.md
// sections 5.1 and 6.6): evidence read on every CPU itself, the PSCI hold of
// the other CPUs, and the machine state at kernel entry. The routines are in
// Entry.S.

@_silgen_name("tarboot_processor_evidence")
func readProcessorEvidence(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_entry_state")
func readEntryState(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_current_el")
func currentExceptionLevel() -> UInt64
@_silgen_name("tarboot_smc")
func secureMonitorCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
@_silgen_name("tarboot_clean_range")
func cleanRange(_ base: UInt64, _ bytes: UInt64)
@_silgen_name("tarboot_discard_cached")
func discardCached(_ base: UInt64, _ bytes: UInt64)
@_silgen_name("tarboot_leave_translation")
func leaveTranslation()
@_silgen_name("tarboot_enter_kernel")
func enterKernel(_ entry: UInt64, _ tbib: UInt64) -> Never
@_silgen_name("tarboot_stop")
func stopProcessor() -> Never
@_silgen_name("tarboot_secondary_entry")
func secondaryProbeEntry() -> UInt64

/// Probe one powered-off CPU: start it at the register probe, wait for its
/// identification registers, and wait until PSCI reports it off again. The CPU writes with
/// its caches off, so every read here first drops the boot CPU's cached copy.
func probeSecondary(
  _ hardwareID: UInt64, words: UnsafeMutablePointer<UInt64>
) -> UnsafeBufferPointer<UInt64>? {
  let address = UInt64(UInt(bitPattern: words))
  for index in 0..<18 { words[index] = 0 }
  discardCached(address, 18 * 8)
  guard secureMonitorCall(0xc400_0004, hardwareID, 0, 0) == 1,
    secureMonitorCall(0xc400_0003, hardwareID, secondaryProbeEntry(), address) == 0
  else { return nil }
  var spins = 0
  while true {
    discardCached(address, 18 * 8)
    if words[17] == 1 { break }
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  spins = 0
  while secureMonitorCall(0xc400_0004, hardwareID, 0, 0) != 1 {
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  discardCached(address, 18 * 8)
  return UnsafeBufferPointer(start: words, count: 17)
}

/// Hand `visit` the 17-word register evidence of every CPU of `inventory`,
/// each read on the CPU it describes: the boot CPU reads its own; each other
/// CPU is started through PSCI for the same read and powered off again.
/// Returns the boot CPU's hardware identifier, or the reason the survey
/// stopped. `words` holds 18 words.
func visitProcessors(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, words: UnsafeMutablePointer<UInt64>,
  visit: (UnsafeBufferPointer<UInt64>) -> StaticString?
) -> (bootHardwareID: UInt64, refusal: StaticString?) {
  let evidence = UnsafeBufferPointer(start: words, count: 17)
  readProcessorEvidence(words)
  let bootHardwareID = words[11] & 0xff_00ff_ffff
  if let refusal = visit(evidence) { return (bootHardwareID, refusal) }
  var foundBoot = false
  for processor in inventory where processor.hardwareID == bootHardwareID {
    foundBoot = true
    break
  }
  guard foundBoot
  else { return (bootHardwareID, "the boot CPU is not in the processor inventory") }
  for processor in inventory where processor.hardwareID != bootHardwareID {
    guard let secondary = probeSecondary(processor.hardwareID, words: words)
    else { return (bootHardwareID, "a CPU did not report its features") }
    if let refusal = visit(secondary) { return (bootHardwareID, refusal) }
  }
  return (bootHardwareID, nil)
}

enum ProcessorSurvey {
  case admitted(CpuIntersection, UInt64, UInt32)
  case refused(StaticString)
}

/// Section 5.1: admit every CPU of `inventory` from its own identification
/// registers. Tarwin runs at EL2, so PSCI is reached by SMC and never by HVC.
func surveyProcessors(
  tables: FirmwareTableLocations, regions: UnsafeBufferPointer<FirmwareRegion>,
  inventory: UnsafeBufferPointer<FirmwareProcessor>, words: UnsafeMutablePointer<UInt64>,
  observe: (UnsafeBufferPointer<UInt64>, AArch64ProcessorAdmission) -> Void
) -> ProcessorSurvey {
  guard currentExceptionLevel() == 8 else { return .refused("not entered at EL2") }
  guard let conduit = armPSCIConduit(tables, in: regions), conduit == .smc
  else { return .refused("PSCI is not reachable by SMC") }
  let packedPSCIVersion = UInt32(
    truncatingIfNeeded: secureMonitorCall(0x8400_0000, 0, 0, 0))
  guard validTarwinPSCIVersion(packedPSCIVersion)
  else { return .refused("PSCI is below 1.1") }
  var intersection = CpuIntersection(count: 0, common: 0, refused: false)
  var bootEvidence = true
  let survey = visitProcessors(inventory: inventory, words: words) { evidence in
    guard let processor = admitAArch64ProcessorEvidence(evidence)
    else { return "a CPU did not report its features" }
    observe(evidence, processor)
    let wasBoot = bootEvidence
    bootEvidence = false
    guard addProcessor(
      &intersection, mandatory: processor.mandatory, optional: processor.optionalFeatures)
    else {
      let reason: StaticString =
        wasBoot ? "the boot CPU lacks a mandatory feature" : "a CPU lacks a mandatory feature"
      return reason
    }
    return nil
  }
  if let refusal = survey.refusal { return .refused(refusal) }
  return .admitted(intersection, survey.bootHardwareID, packedPSCIVersion)
}
