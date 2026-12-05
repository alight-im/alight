// A small kernel that takes the x64 hard-lockup counter's overflow as an
// NMI on one CPU (Tarwin section 30.2 rule 2; decision AX-060).
//
// The probe uses the package's production CPUID choice, MSR programming and
// NMI claim path. It masks ordinary interrupts, arms the counter for a short
// period and requires two real overflows: the first proves delivery, the
// second proves `claim` re-armed the counter and reopened the local-APIC
// performance entry. Both events interrupt the spinning kernel with RFLAGS.IF
// clear, exactly the hard-lockup case a neighbour's maskable timer cannot
// cover.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_absent") func reportAbsent()
func absent() -> Never {
  reportAbsent()
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_stack_top") func stackTop() -> UInt64
@_extern(c, "probe_gdt_address") func gdtAddress() -> UInt64
@_extern(c, "probe_tss_address") func tssAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_pointer_address") func pointerAddress() -> UInt64

let nmiVector: UInt64 = 2
let spuriousVector: UInt8 = 0xff
let period: UInt64 = 100_000
let patience: UInt64 = 200_000_000

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves and
// `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

// Invariant: Boot.S reserves `count` writable bytes at `address`.
func bytes(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer {
  unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: count)
}

// One CPU runs this image; the NMI handler is the only other writer, and the
// main path reads these only while it is the running thread.
nonisolated(unsafe) var activeSource: X64HardLockupSource? = nil
nonisolated(unsafe) var heartbeats: UInt64 = 0
nonisolated(unsafe) var foreignNMIs: UInt64 = 0
nonisolated(unsafe) var badFrames: UInt64 = 0
nonisolated(unsafe) var badEntries: UInt64 = 0

func cpuid(_ leaf: UInt32) -> (eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32) {
  var words: (eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32) = (0, 0, 0, 0)
  // Invariant: the tuple is four contiguous aligned UInt32 on this frame.
  withUnsafeMutableBytes(of: &words) { raw in
    _ = unsafe x64ReadCPUID(leaf: leaf, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
  }
  return words
}

/// The counter's architectural MSR, from the public counter kind. This lets
/// the probe distinguish a virtual machine that never advances an otherwise
/// accepted counter (NOT RUN) from one whose counter advances but whose
/// overflow interrupt does not arrive (a real interrupt-path failure).
func performanceCounterMSR(_ counter: X64LockupCounter) -> UInt32 {
  switch counter.kind {
  case .intelReferenceCycles: return X64PerformanceMSR.intelFixedCounter0 + 2
  case .intelCoreCycles: return X64PerformanceMSR.intelFixedCounter0 + 1
  case .amdCoreCycles: return X64PerformanceMSR.amdCounter0
  }
}

/// What a kernel's NMI handler does with the hard-lockup source: claim the
/// overflow, leave a foreign NMI to its other causes and otherwise return to
/// the interrupted kernel. `claim` reloads the next whole period itself.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  guard vector == nmiVector else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
  guard let source = activeSource else { fail(0x20) }
  if load(frame, X64TrapLayout.fromUser) != 0
    || load(frame, X64TrapLayout.rflags) & x64InterruptFlag != 0
  {
    badFrames &+= 1
  }
  var registers = X64LocalPerformanceRegisters()
  guard source.claim(&registers) else {
    foreignNMIs &+= 1
    return
  }
  if x64MSR(X64X2APICMSR.lvtPerformance) & 0x1_07ff != X64HardLockupSource.performanceEntry {
    badEntries &+= 1
  }
  heartbeats &+= 1
}

/// No probe step requests thread work.
@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x2f) }

@_cdecl("probe_main")
func main() -> UInt64 {
  // This CPU's control block, descriptor tables and interrupt entry.
  let perCPU = perCPUAddress()
  let tss = tssAddress()
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeX64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(), syscallStackTop: stackTop(),
      speculation: .none),
    x64InstallPerCPUBase(perCPU, bytes: 128)
  else { return 0x01 }
  let exceptionTop = exceptionStackTop()
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: stackTop(),
      ist: (
        exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop,
        exceptionTop
      )),
    x64WriteGDT(into: bytes(gdtAddress(), X64GDTLayout.byteCount), tssBase: tss)
  else { return 0x02 }
  let pointer = pointerAddress()
  // The pseudo-descriptor LGDT reads: a 16-bit limit, then the base.
  unsafe bytes(pointer, 10).storeBytes(
    of: UInt16(X64GDTLayout.byteCount - 1), toByteOffset: 0, as: UInt16.self)
  unsafe bytes(pointer, 10).storeBytes(of: gdtAddress(), toByteOffset: 2, as: UInt64.self)
  guard
    unsafe x64InstallSegmentation(
      gdtPointer: UnsafeRawBufferPointer(bytes(pointer, 10)),
      tssSelector: X64GDTLayout.tssSelector)
  else { return 0x03 }
  // Reloading GS with a selector cleared its base.
  guard x64InstallPerCPUBase(perCPU, bytes: 128) else { return 0x03 }
  let idt = idtAddress()
  for vector in 0..<256 {
    guard
      let gate = X64InterruptDescriptor(offset: vectorStubsAddress() + UInt64(vector) * 16)
    else { return 0x04 }
    store(idt, vector * 16, gate.low)
    store(idt, vector * 16 + 8, gate.high)
  }
  guard x64WriteIDTPointer(into: bytes(pointer, 10), base: idt, entries: 256),
    unsafe x64InstallIDT(pointer: UnsafeRawBufferPointer(bytes(pointer, 10))),
    unsafe x64PublishThreadStack(
      top: stackTop(), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 0x05 }

  // Choose exactly the counter the production port chooses. A processor or
  // hypervisor with no usable performance counter, or without the mandatory
  // x2APIC interrupt path, cannot run this probe and is not a failure.
  let leaf0 = cpuid(0)
  let leaf1 = cpuid(1)
  var leafA: (eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32) = (0, 0, 0, 0)
  if leaf0.eax >= 0xa { leafA = cpuid(0xa) }
  var extendedFeaturesECX: UInt32 = 0
  var perfMonV2EAX: UInt32 = 0
  let extendedMaximum = cpuid(0x8000_0000).eax
  if extendedMaximum >= 0x8000_0001 { extendedFeaturesECX = cpuid(0x8000_0001).ecx }
  if extendedMaximum >= 0x8000_0022 { perfMonV2EAX = cpuid(0x8000_0022).eax }

  let intel = leaf0.ebx == 0x756e_6547 && leaf0.edx == 0x4965_6e69 && leaf0.ecx == 0x6c65_746e
  let amd = leaf0.ebx == 0x6874_7541 && leaf0.edx == 0x6974_6e65 && leaf0.ecx == 0x444d_4163
  guard intel || amd, leaf1.ecx & (1 << 21) != 0 else { absent() }
  guard let counter = X64LockupCounter(
    vendor: intel ? .intel : .amd, leafA: leafA, hypervisor: leaf1.ecx & (1 << 31) != 0,
    extendedFeaturesECX: extendedFeaturesECX, perfMonV2EAX: perfMonV2EAX),
    let source = X64HardLockupSource(counter: counter, period: period)
  else { absent() }

  // x2APIC mode is mandatory. Mask every local input before software-enable;
  // `arm` opens only the performance entry, as NMI, after proving the counter
  // accepted its first period.
  guard x64EnableX2APIC() else { absent() }
  x64WriteMSR(X64X2APICMSR.lvtTimer, 1 << 16)
  x64WriteMSR(X64X2APICMSR.lvtThermal, 1 << 16)
  x64WriteMSR(X64X2APICMSR.lvtPerformance, 1 << 16)
  x64WriteMSR(X64X2APICMSR.lvtLINT0, 1 << 16)
  x64WriteMSR(X64X2APICMSR.lvtLINT1, 1 << 16)
  x64WriteMSR(X64X2APICMSR.lvtError, 1 << 16)
  guard x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false) else { return 0x10 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)

  // The lockup case: ordinary interrupts remain masked for the whole measured
  // interval. A hypervisor that enumerates counters but drops their writes is
  // absent rather than a failure of the production fail-closed arming path.
  _ = x64MaskInterrupts()
  guard !x64InterruptsUnmasked() else { return 0x11 }
  activeSource = source
  var registers = X64LocalPerformanceRegisters()
  guard source.arm(&registers) else { absent() }

  // A hypervisor may accept every control write yet never advance the
  // counter. That machine cannot exercise the interrupt path; distinguish it
  // from a counter that advances but never raises its overflow NMI.
  let counterMSR = performanceCounterMSR(counter)
  let firstCount = x64MSR(counterMSR)
  var advanceSpins: UInt64 = 0
  while advanceSpins < 10_000 {
    advanceSpins &+= 1
    x64SpinPause()
  }
  if heartbeats == 0, x64MSR(counterMSR) == firstCount { absent() }

  var spins: UInt64 = 0
  while heartbeats < 2 {
    spins &+= 1
    if spins > patience { return 0x30 }
    x64SpinPause()
  }
  source.disarm(&registers)

  guard badFrames == 0 else { return 0x31 }
  guard badEntries == 0 else { return 0x32 }
  guard foreignNMIs == 0 else { return 0x33 }
  guard !source.claim(&registers) else { return 0x34 }
  guard load(perCPU, X64PerCPULayout.exceptionNesting) == 0 else { return 0x35 }
  return 0
}
