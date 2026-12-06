// A small two-CPU kernel that boots CPU 1 through the production x64 AP
// trampoline. The probe proves the complete architectural chain that boot
// composition relies on:
//
// - the exact Entry.S template is copied to a low SIPI page unchanged;
// - X64APTrampoline publishes the boot control and upper-half handoff words;
// - INIT-SIPI-SIPI reaches real-mode offset zero and the template enters long
//   mode on the published root;
// - the template publishes the CPU's per-CPU base, activates its supervisor
//   shadow stack, marks its own status word ready and enters the kernel half;
// - the architectural upper-half entry ran before the composition entry;
// - the composition entry receives the published CPU number on the published
//   stack with the published GS base.
//
// The production template is intentionally CET-gated. A processor without
// supervisor shadow stacks or indirect-branch tracking prints the absent
// marker rather than claiming evidence.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_absent") func reportAbsent()
@_extern(c, "probe_stop") func stopThisCPU()
@_extern(c, "probe_secondary_entry_address") func secondaryEntryAddress() -> UInt64
@_extern(c, "probe_cpu1_block_address") func cpu1BlockAddress() -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_secondary_stack_base_address") func secondaryStackBase() -> UInt64
@_extern(c, "probe_secondary_stack_top_address") func secondaryStackTop() -> UInt64
@_extern(c, "probe_trampoline_address") func trampolineAddress() -> UInt64
@_extern(c, "probe_shadow_token_address") func shadowTokenAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64

let trampolinePhysical: UInt64 = 0x8000
let spuriousVector: UInt8 = 0xff
let patience: UInt64 = 200_000_000

enum Word: UInt64 {
  case online, evidence, stack, trampolineStatus
}

// Invariant: Boot.S reserves eight zeroed 8-byte-aligned words at
// `probe_words`, never used as anything but `KernelAtomicUInt64`, whose
// layout is one such word; `Word` has fewer than eight cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(wordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }

// Invariant: `address` is an 8-byte-aligned kernel-memory word inside one of
// the probe's reserved objects or copied trampoline page.
func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

// Invariant: Boot.S reserves `count` writable bytes at `address`.
func bytes(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer {
  unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: count)
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    x64SpinPause()
  }
  return true
}

func cpuid(_ leaf: UInt32, _ subleaf: UInt32, _ registerIndex: Int) -> UInt32 {
  var row = InlineArray<4, UInt32>(repeating: 0)
  // Invariant: the row is four contiguous aligned UInt32 values alive for the
  // whole closure, and registerIndex is always a constant below four below.
  withUnsafeMutableBytes(of: &row) { raw in
    let words = raw.bindMemory(to: UInt32.self)
    _ = unsafe x64ReadCPUID(leaf: leaf, subleaf: subleaf, into: words)
  }
  switch registerIndex {
  case 0: return row[0]
  case 1: return row[1]
  case 2: return row[2]
  default: return row[3]
  }
}

func absent() -> Never {
  reportAbsent()
  while true {}
}

/// The composition entry CPU 1 reaches through the architectural upper-half
/// secondary entry. Bit evidence is published before the online edge so the
/// boot CPU never reads a partial result.
@_cdecl("probe_secondary_main")
func secondaryMain(_ cpu: UInt64, _ architecturalEntryMarker: UInt64) {
  var evidence: UInt64 = 0
  if cpu == 1 { evidence |= 1 }
  if x64PerCPUBase() == cpu1BlockAddress() { evidence |= 2 }
  let stack = stackPointer()
  if stack > secondaryStackBase() && stack <= secondaryStackTop() { evidence |= 4 }
  if load(trampolineAddress(), X64APTrampoline.statusOffset) == X64APTrampoline.statusReady {
    evidence |= 8
  }
  if architecturalEntryMarker == trampolinePhysical { evidence |= 0x10 }
  write(.stack, stack)
  write(.trampolineStatus, load(trampolineAddress(), X64APTrampoline.statusOffset))
  write(.evidence, evidence)
  write(.online, 1)
  stopThisCPU()
  while true {}
}

@_cdecl("tarwin_x64_exception_dispatch")
func exceptionDispatch(_ frame: UInt64, _ vector: UInt64) { fail(0x70) }

@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x71) }

@_cdecl("probe_main")
func main() -> UInt64 {
  // The measured trampoline requires x2APIC startup commands and both CET
  // mechanisms. Absence is explicit non-evidence, not a failure of the host.
  let leaf1ECX = cpuid(1, 0, 2)
  guard leaf1ECX & (UInt32(1) << 21) != 0 else { absent() }
  guard cpuid(0, 0, 0) >= 7 else { absent() }
  let leaf7EBX = cpuid(7, 0, 1)
  let leaf7ECX = cpuid(7, 0, 2)
  let leaf7EDX = cpuid(7, 0, 3)
  guard leaf7EBX & (UInt32(1) << 7) != 0, leaf7EBX & (UInt32(1) << 20) != 0,
    leaf7ECX & (UInt32(1) << 2) != 0, leaf7ECX & (UInt32(1) << 7) != 0,
    leaf7EDX & (UInt32(1) << 20) != 0
  else { absent() }

  guard x64EnableX2APIC(),
    x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false)
  else { return 0x01 }

  // Initialize the exact block the copied trampoline publishes in GS base.
  // CPU 1 takes no exception in this probe, so its thread stack is also the
  // exception-stack evidence required by the control-word layout.
  guard let section = X64PerCPUSection(), let stride = section.blockStride, stride <= 128,
    unsafe section.initializeBlock(
      base: cpu1BlockAddress(),
      control: X64PerCPUControl(
        exceptionStackTop: secondaryStackTop(), syscallStackTop: secondaryStackTop(),
        speculation: .none, threadStackTop: secondaryStackTop(), processor: 1))
  else { return 0x02 }

  // Copy the production template byte-for-byte into the low SIPI page. Both
  // sides are page-aligned, so the copy is exact at qword granularity.
  let template = x64APTrampolineTemplate()
  guard template.bytes == X64APTrampoline.bytes else { return 0x03 }
  var index = 0
  while index < X64APTrampoline.bytes / 8 {
    store(
      trampolineAddress(), index * 8,
      load(template.imageVirtualAddress, index * 8))
    index += 1
  }

  // Publish a complete machine-state handoff with the production serializer.
  // EFER.LMA is a read-only consequence of long mode and is therefore clear in
  // the input image; CET is part of the AP's CR4 because the template proves
  // shadow-stack construction before composition code runs.
  let cr0 = (x64ReadControl0() & ~X64CR0.tarwinForbidden) | X64CR0.tarwinRequired
  let cr4 = x64ReadControl4() | X64CR4.tarwinMandatory
  let efer = (x64MSR(X64MSRNumber.efer) & ~X64EFER.lma) | X64EFER.tarwinMandatory
  guard
    X64APTrampoline.encode(
      into: bytes(trampolineAddress(), X64APTrampoline.bytes),
      cr0: cr0, cr3: x64ReadControl3(), cr4: cr4, efer: efer,
      supervisorCET: X64SupervisorCET.tarwinKernel,
      shadowToken: shadowTokenAddress(), stackTop: secondaryStackTop(),
      perCPUBase: cpu1BlockAddress(), entry: secondaryEntryAddress(), cpuID: 1,
      la57: false, secondaryEntry: x64SecondaryHighHalfEntry())
  else { return 0x04 }
  guard load(trampolineAddress(), X64APTrampoline.highHalfEntryOffset)
    == x64SecondaryHighHalfEntry()
  else { return 0x05 }

  // INIT then SIPI, with the architected second SIPI when the first is not
  // taken promptly. QEMU numbers the second CPU's x2APIC ID one in this
  // two-processor machine.
  guard let start = X64StartupIPIs(trampolinePhysical: trampolinePhysical, destination: 1)
  else { return 0x06 }
  x64SendInterruptCommand(start.initAssertCommand)
  _ = spinUntil(1_000_000, { false })
  x64SendInterruptCommand(start.startupCommand)
  if !spinUntil(20_000_000, { read(.online) == 1 }) {
    x64SendInterruptCommand(start.startupCommand)
    guard spinUntil(patience, { read(.online) == 1 }) else { return 0x07 }
  }

  // Every piece of evidence was published before the online edge. The stack
  // word additionally excludes a correct-looking flag produced without the
  // published stack handoff.
  let stack = read(.stack)
  guard read(.evidence) == 0x1f,
    read(.trampolineStatus) == X64APTrampoline.statusReady,
    stack > secondaryStackBase(), stack <= secondaryStackTop()
  else { return 0x08 }
  return 0
}
