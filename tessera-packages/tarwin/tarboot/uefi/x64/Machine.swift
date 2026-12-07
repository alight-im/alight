import KCore
import Tarboot
import TarwinBoot

// What is particular to x64 in tarboot's boot sequence (Tarwin.md sections
// 5.1 and 6.6; decision BO-069): evidence from every processor, holding the
// application processors, and the identity map the kernel is entered on.

@_silgen_name("tarboot_processor_evidence")
func readProcessorEvidence(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_apic_id")
func localAPICIdentifier() -> UInt64
@_silgen_name("tarboot_processor_probe_entry")
func processorProbeEntry() -> UnsafeRawPointer
@_silgen_name("tarboot_reset_processor")
func resetProcessor(_ hardwareID: UInt64)
@_silgen_name("tarboot_entry_state")
func readEntryState(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_map_switch")
func mapSwitchRoutine(_ count: UnsafeMutablePointer<UInt64>) -> UnsafeRawPointer
@_silgen_name("tarboot_run")
func run(_ routine: UInt64, _ argument: UInt64)
@_silgen_name("tarboot_enter_kernel")
func enterKernel(_ entry: UInt64, _ tbib: UInt64) -> Never
@_silgen_name("tarboot_stop")
func stopProcessor() -> Never

/// The first section 5.1 requirement one processor misses, for the line
/// printed after TARWIN-B0004. Admission itself is `admitX64ProcessorEvidence`.
func processorShortfall(_ processor: X64ProcessorAdmission) -> StaticString {
  if !processor.shadowStack { return "a CPU lacks CET shadow stacks" }
  if !processor.indirectBranchTracking { return "a CPU lacks CET indirect branch tracking" }
  if !processor.namedBaseline { return "a CPU is below x64.v3" }
  if !processor.supervisorMemoryProtections { return "a CPU lacks SMEP, SMAP or UMIP" }
  if !processor.x2APICAndTSC { return "a CPU lacks x2APIC" }
  if !processor.invariantCounter { return "a CPU lacks an invariant TSC" }
  if !processor.deadlineTimer { return "a CPU lacks the TSC-deadline timer" }
  return "a CPU lacks VMX with EPT, unrestricted guest and posted interrupts, or SVM with NPT and AVIC"
}

enum ProcessorSurvey {
  case admitted(CpuIntersection, bootHardwareID: UInt64)
  case refused(StaticString)
}

/// Hand `visit` the 44-word evidence of every processor of `inventory`,
/// each read on the processor it describes: the boot processor reads its
/// own; firmware runs the same probe on each of the others, one at a time.
/// Returns the boot processor's hardware identifier, or the reason the
/// survey stopped: `visit`'s own, or that some processor of the inventory
/// could not be reached. `words` holds 46 words and `seen` one byte per
/// inventory entry.
func visitProcessors(
  firmware: borrowing FirmwareBootServices, inventory: UnsafeBufferPointer<FirmwareProcessor>,
  words: UnsafeMutablePointer<UInt64>, seen: UnsafeMutableRawBufferPointer,
  visit: (UnsafeBufferPointer<UInt64>) -> StaticString?
) -> (bootHardwareID: UInt64, refusal: StaticString?) {
  let evidence = UnsafeBufferPointer(start: words, count: 44)
  let bootHardwareID = localAPICIdentifier()
  guard seen.count >= inventory.count else { return (bootHardwareID, "no processor inventory") }
  for index in 0..<inventory.count { seen[index] = 0 }
  readProcessorEvidence(words)
  if let refusal = visit(evidence) { return (bootHardwareID, refusal) }
  guard let bootIndex = inventory.firstIndex(where: { $0.hardwareID == bootHardwareID })
  else { return (bootHardwareID, "the boot CPU is not in the processor inventory") }
  seen[bootIndex] = 1
  if inventory.count == 1 { return (bootHardwareID, nil) }

  guard let service = firmware.processorService(), let count = service.processorCount(),
    count == UInt(inventory.count), let current = service.currentProcessor(),
    service.hardwareID(of: current) == bootHardwareID
  else { return (bootHardwareID, "firmware cannot run every CPU of the processor inventory") }
  for number in 0..<count where number != current {
    guard let hardwareID = service.hardwareID(of: number),
      let index = inventory.firstIndex(where: { $0.hardwareID == hardwareID }), seen[index] == 0
    else { return (bootHardwareID, "firmware's CPUs are not those of the processor inventory") }
    seen[index] = 1
    for word in 0..<46 { words[word] = 0 }
    guard
      service.run(
        on: number, procedure: processorProbeEntry(), argument: UnsafeMutableRawPointer(words),
        timeoutMicroseconds: 1_000_000),
      words[45] == 1, words[44] == hardwareID
    else { return (bootHardwareID, "a CPU did not report its features") }
    if let refusal = visit(evidence) { return (bootHardwareID, refusal) }
  }
  return (bootHardwareID, nil)
}

/// Section 5.1: admit every processor of `inventory` from its own CPUID and
/// capability registers.
func surveyProcessors(
  firmware: borrowing FirmwareBootServices, inventory: UnsafeBufferPointer<FirmwareProcessor>,
  words: UnsafeMutablePointer<UInt64>, seen: UnsafeMutableRawBufferPointer
) -> ProcessorSurvey {
  var intersection = CpuIntersection(count: 0, common: 0, refused: false)
  let survey = visitProcessors(
    firmware: firmware, inventory: inventory, words: words, seen: seen
  ) { evidence in
    guard let processor = admitX64ProcessorEvidence(evidence) else {
      return "a CPU did not report its features"
    }
    guard processor.mandatory,
      addProcessor(&intersection, mandatory: true, optional: processor.optionalFeatures)
    else { return processorShortfall(processor) }
    return nil
  }
  if let refusal = survey.refusal { return .refused(refusal) }
  var machineWide = intersection
  machineWide.common = x64CanonicalCommonOptionalFeatures(machineWide.common)
  return .admitted(machineWide, bootHardwareID: survey.bootHardwareID)
}

/// Physical memory as the processor reads it while every address tarboot
/// touches is mapped to itself.
struct PhysicalMemory: ByteSource {
  let top: UInt64
  func byteCount() -> UInt64 { top }
  func byteAt(_ offset: UInt64) -> UInt8 {
    guard let address = UnsafeRawPointer(bitPattern: UInt(offset)) else { return 0 }
    return address.load(as: UInt8.self)
  }
}

/// Everything the switch to the kernel's identity map needs, reserved while
/// firmware can still allocate: the tables and the switch routine, both
/// below 4 GiB.
struct IdentityMapPlan {
  let top: UInt64
  let tables: UnsafeMutableRawBufferPointer
  let routine: UInt64
}

func planIdentityMap(
  firmware: borrowing FirmwareBootServices, regions: UnsafeBufferPointer<FirmwareRegion>
) -> IdentityMapPlan? {
  let limit = UInt64(1) << 32
  var routineBytes: UInt64 = 0
  let source = mapSwitchRoutine(&routineBytes)
  // The routine's 32-bit stack is the top of its own page.
  guard let top = x64IdentityMapTop(regions), let pages = x64IdentityMapTablePages(top: top),
    routineBytes > 0, routineBytes <= 4096 - 64,
    let tables = firmware.reserveLoaderPages(UInt(pages), below: limit, executable: false),
    let code = firmware.reserveLoaderPages(1, below: limit, executable: true),
    let tableBase = UnsafeMutableRawPointer(bitPattern: UInt(tables.base)),
    let codeBase = UnsafeMutableRawPointer(bitPattern: UInt(code.base))
  else { return nil }
  codeBase.copyMemory(from: source, byteCount: Int(routineBytes))
  return IdentityMapPlan(
    top: top,
    tables: UnsafeMutableRawBufferPointer(start: tableBase, count: Int(tables.length)),
    routine: code.base)
}

/// After ExitBootServices: build the kernel's identity map and make it the
/// active translation. Returns the memory the map covers.
func enterIdentityMap(_ plan: IdentityMapPlan) -> PhysicalMemory? {
  let base = UInt64(UInt(bitPattern: plan.tables.baseAddress))
  guard let root = buildX64IdentityMap(tables: plan.tables, physical: base, top: plan.top)
  else { return nil }
  run(plan.routine, root)
  return PhysicalMemory(top: (plan.top + (1 << 30) - 1) & ~((UInt64(1) << 30) - 1))
}

/// After ExitBootServices: send INIT to every processor but this one and
/// record the section 6.6 state: this processor running, the rest not
/// started. INIT is the evidence: a processor cannot mask or refuse it, and
/// nothing but a start-up IPI, which only the kernel will send, takes a
/// processor out of the state INIT leaves it in.
func holdApplicationProcessors(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64
) -> SecondaryProcessorHold? {
  guard localAPICIdentifier() == bootHardwareID else { return nil }
  for processor in inventory where processor.hardwareID != bootHardwareID {
    guard processor.hardwareID < UInt64(UInt32.max) else { return nil }
    resetProcessor(processor.hardwareID)
  }
  guard
    let held = admitX64ApplicationProcessorHold(
      inventory: inventory, bootHardwareID: bootHardwareID,
      startState: { $0 == bootHardwareID ? .running : .notStarted })
  else { return nil }
  return .x64(held)
}

/// The section 6.6 entry state as the processor has it now.
func entryEvidence(tbib: UInt64) -> X64KernelEntryEvidence {
  var state = InlineArray<6, UInt64>(repeating: 0)
  withUnsafeMutablePointer(to: &state) {
    $0.withMemoryRebound(to: UInt64.self, capacity: 6) { readEntryState($0) }
  }
  return X64KernelEntryEvidence(
    cr0: state[0], cr3: state[1], cr4: state[2], efer: state[3], rflags: state[4],
    rdi: tbib, tbibPhysical: tbib, codeSegmentIs64Bit: state[5] == 1)
}
