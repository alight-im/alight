// A small two-CPU kernel that proves Tarwin's x64 cross-CPU translation
// invalidation (Tarwin section 18.3) on QEMU.
//
// Most x64 processors have no instruction that reaches another CPU's cached
// translations, so an edit of live tables is complete only when every CPU
// that may hold the translation has run the invalidation itself: the editing
// CPU posts a kcore remote call (KC-024), sends the remote-call IPI and waits
// for the call to finish (`x64SendShootdown`, `x64ServeShootdown`). Where
// CPUID reports INVLPGB and TLBSYNC, the probe also edits behind CPU 1's
// back and completes the same invalidation through `x64BroadcastShootdown`
// without posting that remote call.
//
// The kernel root, a direct map and two user roots are built with the
// package's table writers; both CPUs run the first user root, under one
// PCID of the generation allocator where the processor has PCIDs (an
// emulated one may not; the host's does). CPU 0 edits leaves; CPU 1 reports what each
// address reads, or which fault it takes. The probe checks:
//
// 1. the control: an edit invalidated on CPU 0 only is read as the new
//    frame by CPU 0 and still as the old one by CPU 1, and the shootdown
//    alone then brings CPU 1 current;
// 2. a frame change through `X64LiveEditSequence` (break-before-make) is
//    read by CPU 1 when the sequence ends;
// 3. two pages changed behind CPU 1's back are both current after one
//    shootdown that names the two, and after one for the whole address
//    space;
// 4. on a CPU with INVLPGB and TLBSYNC, the page-list, whole-address-space
//    and everything forms of `x64BroadcastShootdown` reach CPU 1 with no
//    remote-call IPI, both with an architectural stride and split into one
//    INVLPGB per address where the stride has no architectural form;
// 5. a permission downgrade makes CPU 1's next store fault on protection;
// 6. an unmap makes CPU 1's next access fault on a missing translation;
// 7. a map from not-present is one store and no IPI;
// With PCIDs:
//
// 8. an edit made while CPU 1 runs another address space reaches the
//    translations it keeps under the first one's PCID with INVPCID, so its
//    switch back keeps the PCID and reads the new frame;
// 9. the same on a CPU treated as having no INVPCID is left to the switch:
//    the CPU does not acknowledge the edit, and switching back drops the
//    PCID.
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
@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_install_trampoline") func installTrampoline() -> UInt64
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_cpu_block_address") func cpuBlockAddress(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_queue_address") func queueAddress() -> UInt64
@_extern(c, "probe_calls_address") func callsAddress() -> UInt64
@_extern(c, "probe_request_address") func requestAddress() -> UInt64
@_extern(c, "probe_small_address") func smallAddress() -> UInt64
@_extern(c, "probe_bitmap_address") func bitmapAddress() -> UInt64
@_extern(c, "probe_records_address") func recordsAddress() -> UInt64
@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_note_pcids") func notePCIDs()
@_extern(c, "probe_note_invlpgb") func noteInvlpgb()
@_extern(c, "probe_try_read") func tryRead(
  _ address: UInt64, _ out: UnsafeMutablePointer<UInt64>, _ slot: UInt64
) -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64, _ slot: UInt64)
  -> UInt64

let spuriousVector: UInt8 = 0xff
let pageFaultVector: UInt64 = 14
let stackBytes: UInt64 = 32768
let patience: UInt64 = 400_000_000

// Offsets inside a CPU's block (Boot.S, probe_cpu_block_address).
let gdtOffset: UInt64 = 128
let tssOffset: UInt64 = 192
let pointerOffset: UInt64 = 320
let cpuidOffset: UInt64 = 384

/// Upper-half address of physical address `pa` of the image, and on Boot.S's
/// tables of the first 128 MiB.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the kernel root's direct
/// map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000

// run.sh gives the machine 256 MiB of RAM from address 0. The image is in
// the first 16 MiB; the kernel root's tables follow it, outside the direct
// map, which runs from 32 MiB to 128 MiB in 2 MiB leaves.
let kernelTables: UInt64 = 0x100_0000
let kernelTablePages = 16
let directMapStart: UInt64 = 0x200_0000
let directMapEnd: UInt64 = 0x800_0000
let userTablePages = 8
func userTables(_ space: Int) -> UInt64 { 0x400_0000 + UInt64(space) * 0x10_0000 }
func frame(_ index: UInt64) -> UInt64 { 0x600_0000 + index * 4096 }
func mark(_ index: UInt64) -> UInt64 { (0x41 + index) &* 0x0101_0101_0101_0101 }
let userVA: UInt64 = 0x1_0000_0000
let page0 = userVA
let page1 = userVA + 4096
let page2 = userVA + 8192

/// The remote-call routine word of a shootdown.
let shootdownRoutine: UInt64 = 1

/// The words both CPUs share; each is a kcore atomic.
enum Word: UInt64 {
  case online
  // The mailbox CPU 0 commands CPU 1 through.
  case command, reply, operation, argument, value, status
  // Each CPU's recovery address for an access that may fault, and the
  // error code of the last fault recovered (bit 32 set).
  case recover0, recover1, fault0, fault1
  // Shootdowns CPU 1 served, what the last one executed, and whether CPU 1
  // serves as a CPU with INVPCID.
  case served, lastAction, serveInvpcid
}

// Invariant: Boot.S reserves 32 zeroed 8-byte-aligned words at
// `probe_words`, never used as anything but `KernelAtomicUInt64`, whose
// layout is one such word; `Word` has fewer than 32 cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(wordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }
func count(_ which: Word) { _ = unsafe word(which).pointee.wrappingAddSeqCst(1) }

// Invariant: Boot.S reserves 64 zeroed 64-byte-aligned bytes at
// `probe_queue`, initialized as CPU 1's queue by the boot CPU before CPU 1
// starts and never moved.
func secondaryQueue() -> UnsafeMutablePointer<KernelRemoteCallQueue> {
  unsafe UnsafeMutablePointer<KernelRemoteCallQueue>(bitPattern: UInt(queueAddress()))!
}

// Invariant: Boot.S reserves 512 zeroed bytes at `probe_calls`; the boot
// CPU initializes one request there.
func call() -> UnsafeMutablePointer<KernelRemoteCall> {
  unsafe UnsafeMutablePointer<KernelRemoteCall>(bitPattern: UInt(callsAddress()))!
}

// Invariant: Boot.S reserves 64 zeroed 64-byte-aligned bytes at
// `probe_request`; `layoutFits` checked that a request fits. CPU 0 writes
// it only while `call()` is idle.
func request() -> UnsafeMutablePointer<X64Shootdown> {
  unsafe UnsafeMutablePointer<X64Shootdown>(bitPattern: UInt(requestAddress()))!
}

// Invariant (for the five accessors below): Boot.S reserves one zeroed page
// at `probe_small`; each object has its own extent there, which
// `layoutFits` checked against the object's size and alignment, and is
// initialized by the boot CPU before either CPU uses it. `cpu` and `space`
// are below two.
func processorStates() -> UnsafeMutablePointer<ContextIDProcessorState> {
  unsafe UnsafeMutablePointer<ContextIDProcessorState>(bitPattern: UInt(smallAddress()))!
}
func allocator() -> UnsafeMutablePointer<ContextIDGenerations> {
  unsafe UnsafeMutablePointer<ContextIDGenerations>(bitPattern: UInt(smallAddress() + 1024))!
}
func epoch(_ space: Int) -> UnsafeMutablePointer<X64TranslationEpoch> {
  unsafe UnsafeMutablePointer<X64TranslationEpoch>(
    bitPattern: UInt(smallAddress() + 2048 + UInt64(space) * 64))!
}
func context(_ space: Int) -> UnsafeMutablePointer<KernelContextID> {
  unsafe UnsafeMutablePointer<KernelContextID>(
    bitPattern: UInt(smallAddress() + 2304 + UInt64(space) * 64))!
}
func record(_ cpu: UInt64) -> UnsafeMutablePointer<X64ProcessorPCIDs> {
  unsafe UnsafeMutablePointer<X64ProcessorPCIDs>(bitPattern: UInt(smallAddress() + 3072 + cpu * 128))!
}

func layoutFits() -> Bool {
  MemoryLayout<ContextIDProcessorState>.stride * 2 <= 1024
    && MemoryLayout<ContextIDGenerations>.size <= 1024
    && MemoryLayout<X64TranslationEpoch>.size <= 64 && MemoryLayout<KernelContextID>.size <= 64
    && MemoryLayout<X64ProcessorPCIDs>.size <= 128 && MemoryLayout<X64Shootdown>.size <= 64
    && MemoryLayout<ContextIDProcessorState>.alignment <= 64
    && MemoryLayout<ContextIDGenerations>.alignment <= 64
    && MemoryLayout<X64TranslationEpoch>.alignment <= 64
    && MemoryLayout<KernelContextID>.alignment <= 64
    && MemoryLayout<X64ProcessorPCIDs>.alignment <= 64
    && MemoryLayout<X64Shootdown>.alignment <= 64
    && ContextIDGenerations.bitmapWords(capacity: x64PCIDCapacity) <= 512
    && X64ProcessorPCIDs.words == 4096
}

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves, or a trap
// frame the entry assembly made, and `offset` a word offset inside it.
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

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    x64SpinPause()
  }
  return true
}

func thisCPU() -> UInt64 { UInt64(x64LocalAPICID()) }

/// One CPUID register of this CPU: 0 is eax, 1 ebx, 2 ecx, 3 edx.
func cpuid(_ cpu: UInt64, leaf: UInt32, register: Int) -> UInt32 {
  // Invariant: Boot.S reserves 512 bytes for each CPU's block, of which the
  // sixteen at `cpuidOffset` are used for nothing else and only by that CPU.
  let words = unsafe UnsafeMutableBufferPointer<UInt32>(
    start: UnsafeMutablePointer<UInt32>(bitPattern: UInt(cpuBlockAddress(cpu) + cpuidOffset)),
    count: 4)
  guard unsafe x64ReadCPUID(leaf: leaf, subleaf: 0, into: words) else { return 0 }
  return unsafe words[register]
}
func physicalBits(_ cpu: UInt64) -> UInt8 {
  UInt8(truncatingIfNeeded: cpuid(cpu, leaf: 0x8000_0008, register: 0))
}
func hasPCIDs(_ cpu: UInt64) -> Bool {
  x64PCIDSupported(cpuid1ECX: cpuid(cpu, leaf: 1, register: 2))
}
func hasInvpcid(_ cpu: UInt64) -> Bool {
  x64InvpcidSupported(cpuid7EBX: cpuid(cpu, leaf: 7, register: 1))
}
func hasInvlpgb(_ cpu: UInt64) -> Bool {
  guard cpuid(cpu, leaf: 0x8000_0000, register: 0) >= 0x8000_0008 else { return false }
  return x64InvlpgbSupported(cpuid80000008EBX: cpuid(cpu, leaf: 0x8000_0008, register: 1))
}
func invlpgbMaximumPages(_ cpu: UInt64) -> UInt32 {
  x64InvlpgbMaximumPages(cpuid80000008EDX: cpuid(cpu, leaf: 0x8000_0008, register: 3))
}

/// What every CPU does for itself: its control block, descriptor tables and
/// local APIC. Returns zero, or the step that failed.
func bringUpThisCPU(_ cpu: UInt64) -> UInt64 {
  let block = cpuBlockAddress(cpu)
  let tss = block + tssOffset
  let gdt = block + gdtOffset
  let pointer = block + pointerOffset
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(block)), count: 16)
  let exceptionTop = exceptionStackTop(cpu)
  guard
    unsafe initializeX64PerCPUControlBlock(
      words, exceptionStackTop: exceptionTop, syscallStackTop: threadStackTop(cpu),
      speculation: .none),
    x64InstallPerCPUBase(block, bytes: 128)
  else { return 1 }
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: threadStackTop(cpu),
      ist: (
        exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop,
        exceptionTop
      )),
    x64WriteGDT(into: bytes(gdt, X64GDTLayout.byteCount), tssBase: tss)
  else { return 2 }
  // The pseudo-descriptor LGDT reads: a 16-bit limit, then the base.
  unsafe bytes(pointer, 10).storeBytes(
    of: UInt16(X64GDTLayout.byteCount - 1), toByteOffset: 0, as: UInt16.self)
  unsafe bytes(pointer, 10).storeBytes(of: gdt, toByteOffset: 2, as: UInt64.self)
  guard
    unsafe x64InstallSegmentation(
      gdtPointer: UnsafeRawBufferPointer(bytes(pointer, 10)),
      tssSelector: X64GDTLayout.tssSelector),
    // Reloading GS with a selector cleared its base.
    x64InstallPerCPUBase(block, bytes: 128)
  else { return 3 }
  // One IDT for both CPUs, written by the boot CPU before the other starts.
  let idt = idtAddress()
  if cpu == 0 {
    for vector in 0..<256 {
      guard
        let gate = X64InterruptDescriptor(offset: vectorStubsAddress() + UInt64(vector) * 16)
      else { return 4 }
      store(idt, vector * 16, gate.low)
      store(idt, vector * 16 + 8, gate.high)
    }
  }
  guard x64WriteIDTPointer(into: bytes(pointer, 10), base: idt, entries: 256),
    unsafe x64InstallIDT(pointer: UnsafeRawBufferPointer(bytes(pointer, 10))),
    unsafe x64PublishThreadStack(
      top: threadStackTop(cpu), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 5 }
  guard x64EnableX2APIC(), thisCPU() == cpu else { return 6 }
  // No I/O APIC interrupt is in use here, so nothing depends on whether
  // this APIC broadcasts its EOIs; not every model can suppress that.
  guard x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false) else { return 7 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  return 0
}

/// What one access made of an address.
enum Answer: Equatable {
  case value(UInt64)
  /// A page fault on a missing translation.
  case missing
  /// A page fault on a protection violation by a store.
  case protectedStore
  case other
}

func faultAnswer(_ cpu: UInt64) -> Answer {
  let fault = read(cpu == 0 ? .fault0 : .fault1)
  guard fault >> 32 == 1 else { return .other }
  if fault & 1 == 0 { return .missing }
  return fault & 2 != 0 ? .protectedStore : .other
}

func recoverySlot(_ cpu: UInt64) -> UInt64 {
  wordsAddress() + (cpu == 0 ? Word.recover0 : Word.recover1).rawValue * 8
}

/// Read `address` on this CPU.
func access(_ cpu: UInt64, _ address: UInt64) -> Answer {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) {
    unsafe tryRead(address, $0, recoverySlot(cpu))
  }
  return completed == 1 ? .value(value) : faultAnswer(cpu)
}

/// Store `value` at `address` on this CPU; `.value(value)` when it
/// completed.
func access(_ cpu: UInt64, _ address: UInt64, storing value: UInt64) -> Answer {
  tryWrite(address, value, recoverySlot(cpu)) == 1 ? .value(value) : faultAnswer(cpu)
}

func encode(_ action: X64LocalInvalidation) -> UInt64 {
  switch action {
  case .pages: return 1
  case .pagesOfContext: return 2
  case .reloadRoot: return 3
  case .context: return 4
  case .everything: return 5
  case .toggleGlobal: return 6
  case .deferredToSwitch: return 7
  }
}

/// Runs on the receiving CPU's exception stack with interrupts off.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  let cpu = thisCPU()
  let top = exceptionStackTop(cpu)
  let sp = stackPointer()
  guard cpu < 2, sp < top, sp >= top - stackBytes else { fail(0x20) }
  if vector == pageFaultVector {
    // Expected only inside an access that left its recovery address.
    let slot: Word = cpu == 0 ? .recover0 : .recover1
    let recovery = read(slot)
    guard recovery != 0 else {
      reportUnexpected(vector, load(frame, X64TrapLayout.rip))
      while true {}
    }
    write(slot, 0)
    write(cpu == 0 ? .fault0 : .fault1, 1 << 32 | load(frame, X64TrapLayout.error) & 0xffff_ffff)
    store(frame, X64TrapLayout.rip, recovery)
    return
  }
  guard let ipi = X64KernelIPI(acknowledgedVector: vector), ipi == .remoteCall, cpu == 1 else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
  // Ended first: a post during the drain below finds the queue empty and
  // its IPI must be a new interrupt.
  x64EndOfInterrupt()
  _ = unsafe secondaryQueue().pointee.drain { routine, argument in
    guard routine == shootdownRoutine else { fail(0x21) }
    // Invariant: the only poster is CPU 0's `x64SendShootdown`, which keeps
    // `request()` unchanged until the call is idle; `record(1)` is this
    // CPU's, touched elsewhere only with interrupts masked.
    guard
      let action = unsafe x64ServeShootdown(
        argument: argument, processor: &record(1).pointee, invpcid: read(.serveInvpcid) == 1)
    else { fail(0x22) }
    write(.lastAction, encode(action))
    count(.served)
  }
}

/// No probe step requests thread work.
@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x26) }

/// Move this CPU from Boot.S's tables to the kernel root, turn PCIDs on and
/// enter the first address space.
func enterKernelAndUser(_ cpu: UInt64) -> Bool {
  // The kernel root maps the image where Boot.S's tables do, so execution
  // continues; it is loaded as PCID 0 with CR4.PCIDE still clear.
  x64WriteControl3(kernelTables)
  if hasPCIDs(cpu) {
    guard x64EnablePCIDs(cpuid1ECX: cpuid(cpu, leaf: 1, register: 2)) else { return false }
  }
  return enter(cpu, space: 0)
}

/// Switch this CPU, with interrupts masked, to address space `space`.
func enter(_ cpu: UInt64, space: Int) -> Bool {
  let token = x64MaskInterrupts()
  guard x64PCIDsEnabled() else {
    // Invariant: the root was finished by the boot CPU with the kernel half
    // this code runs in. The CR3 load drops every non-global translation.
    let switched = unsafe activateX64UserRoot(
      rootPhysical: userTables(space), paBits: physicalBits(cpu), pcid: 0, pcidEnabled: false,
      noFlush: false)
    x64RestoreInterrupts(token)
    return switched
  }
  // Invariant: both roots were finished by the boot CPU with the kernel half
  // this code runs in; `record(cpu)` is this CPU's and interrupts are
  // masked; each identifier word and epoch belongs to one root. CPU 0 sends
  // every shootdown to CPU 1 whatever it runs, so no edit misses this CPU.
  let switched = unsafe switchX64UserRoot(
    rootPhysical: userTables(space), paBits: physicalBits(cpu), context: context(space).pointee,
    identifiers: allocator().pointee, cpu: Int(cpu), epoch: epoch(space).pointee,
    processor: &record(cpu).pointee, invpcid: hasInvpcid(cpu))
  x64RestoreInterrupts(token)
  return switched
}

enum Operation: UInt64 {
  case read = 1
  case write, enter
  /// The epoch CPU 1's record holds for address space `argument`.
  case seen
}

/// CPU 1, on its own stack, from Boot.S.
@_cdecl("probe_secondary_main")
func secondaryMain() {
  let step = bringUpThisCPU(1)
  guard step == 0 else { fail(0x80 + step) }
  guard enterKernelAndUser(1) else { fail(0x88) }
  x64UnmaskInterrupts()
  write(.online, 1)
  var done: UInt64 = 0
  while true {
    let command = read(.command)
    if command != done {
      let argument = read(.argument)
      var answer = Answer.value(0)
      switch Operation(rawValue: read(.operation)) {
      case .read: answer = access(1, argument)
      case .write: answer = access(1, argument, storing: read(.value))
      case .enter:
        guard enter(1, space: Int(argument)) else { fail(0x89) }
        answer = .value(x64ReadControl3() & ~(UInt64(1) << 63))
      case .seen:
        let token = x64MaskInterrupts()
        // Invariant: `record(1)` is this CPU's and interrupts are masked.
        if let id = unsafe context(Int(argument)).pointee.assigned() {
          answer = .value(unsafe record(1).pointee.lastSeen(identifier: id.identifier) ?? 0)
        }
        x64RestoreInterrupts(token)
      case nil: fail(0x8a)
      }
      switch answer {
      case .value(let value):
        write(.value, value)
        write(.status, 1)
      case .missing: write(.status, 2)
      case .protectedStore: write(.status, 3)
      case .other: write(.status, 4)
      }
      done = command
      write(.reply, command)
    }
    x64SpinPause()
  }
}

/// Have CPU 1 run one operation and report.
func ask(_ operation: Operation, _ argument: UInt64, storing value: UInt64 = 0) -> Answer {
  let command = read(.command) &+ 1
  write(.operation, operation.rawValue)
  write(.argument, argument)
  write(.value, value)
  write(.command, command)
  guard spinUntil(patience, { read(.reply) == command }) else { fail(0x2f) }
  switch read(.status) {
  case 1: return .value(read(.value))
  case 2: return .missing
  case 3: return .protectedStore
  default: return .other
  }
}

/// The leaf entry that translates page `index` of address space `space`:
/// entry `index` of the fourth table page (root and three levels in
/// allocation order), reached through the direct map.
func leaf(_ space: Int, _ index: UInt64) -> UInt64 {
  directMapOffset + userTables(space) + 3 * 4096 + index * 8
}

func userPage(_ frameIndex: UInt64, write: Bool = true) -> UInt64 {
  x64UserPage(frame(frameIndex), paBits: physicalBits(0), write: write, execute: false)
}

/// Complete `invalidation` of address space `space` on both CPUs: a new
/// epoch, this CPU's own instructions, then the request to CPU 1 and the
/// wait for it.
func shootDown(_ invalidation: X64LiveEditInvalidation, space: Int) -> Bool {
  var addressSpace: X64ShootdownAddressSpace? = nil
  if x64PCIDsEnabled() {
    let started = unsafe epoch(space).pointee.advance()
    guard let id = unsafe context(space).pointee.assigned(),
      let named = X64ShootdownAddressSpace(
        pcid: id.identifier, generation: id.generation, epoch: started)
    else { return false }
    addressSpace = named
  }
  guard let shootdown = X64Shootdown(invalidation, addressSpace: addressSpace, la57: false),
    unsafe call().pointee.isIdle()
  else { return false }
  // Invariant: the call is idle, so CPU 1 is not reading the request.
  unsafe request().pointee = shootdown
  // Invariant: `record(0)` is this CPU's, which runs with interrupts masked.
  _ = unsafe x64RunShootdown(shootdown, processor: &record(0).pointee, invpcid: hasInvpcid(0))
  // Invariant: the request and the call are Boot.S storage, unchanged until
  // the wait below sees the call idle; CPU 1 drains the queue with
  // `x64ServeShootdown` for this routine word.
  guard
    unsafe x64SendShootdown(
      UnsafePointer(request()), call: call(), queue: secondaryQueue().pointee,
      routine: shootdownRoutine, apicID: 1)
  else { return false }
  return spinUntil(patience, { unsafe call().pointee.isIdle() })
}

/// Complete `invalidation` of address space `space` through INVLPGB and
/// TLBSYNC rather than the remote-call IPI. The epoch still advances: even
/// though the architectural broadcast reaches every CPU, software records
/// must never treat the edit as belonging to the old table generation.
func broadcastShootDown(_ invalidation: X64LiveEditInvalidation, space: Int) -> Bool {
  var addressSpace: X64ShootdownAddressSpace? = nil
  if x64PCIDsEnabled() {
    let started = unsafe epoch(space).pointee.advance()
    guard let id = unsafe context(space).pointee.assigned(),
      let named = X64ShootdownAddressSpace(
        pcid: id.identifier, generation: id.generation, epoch: started)
    else { return false }
    addressSpace = named
  }
  guard let shootdown = X64Shootdown(invalidation, addressSpace: addressSpace, la57: false)
  else { return false }
  return x64BroadcastShootdown(shootdown, maximumPages: invlpgbMaximumPages(0))
}

/// Run one live edit of leaf `index` of address space `space` in the order
/// `X64LiveEditSequence` gives, every invalidation as a shootdown. Returns
/// the number of steps, or nil.
func liveEdit(space: Int, index: UInt64, new: UInt64, expecting: X64LiveEdit) -> Int? {
  let entry = leaf(space, index)
  guard case .value(let old) = access(0, entry),
    var sequence = X64LiveEditSequence(
      old: old, new: new, virtual: userVA + index * 4096, level: 0, global: false, la57: false),
    sequence.edit == expecting
  else { return nil }
  var steps = 0
  while let step = sequence.nextStep() {
    switch step {
    case .store(let value):
      guard access(0, entry, storing: value) == .value(value) else { return nil }
    case .invalidate(let invalidation):
      guard shootDown(invalidation, space: space) else { return nil }
    }
    steps += 1
  }
  return steps
}

/// Change leaf `index` of the first address space and invalidate it on this
/// CPU only: what an edit that forgot the other CPU would do.
func editLocally(index: UInt64, new: UInt64) -> Bool {
  let entry = leaf(0, index)
  return access(0, entry, storing: 0) == .value(0)
    && x64InvalidatePage(userVA + index * 4096, la57: false)
    && access(0, entry, storing: new) == .value(new)
}

/// Build the kernel root (the image at its linked addresses, W^X, and the
/// direct map) and the two user roots on Boot.S's tables. Returns zero, or
/// the step that failed.
func buildTables() -> UInt64 {
  let bits = physicalBits(0)
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text >= imageOffset, text & 4095 == 0, rodata & 4095 == 0, data & 4095 == 0,
    end & 4095 == 0, end - imageOffset <= kernelTables
  else { return 1 }
  // Invariant (for the three backings below): Boot.S's tables map the first
  // 128 MiB of RAM at `imageOffset`; these extents lie above the image
  // (checked against `end`), are page aligned, of the page counts given,
  // and used for nothing else.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(imageOffset + kernelTables)),
    var kernel = unsafe X64KernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 4096),
      physical: kernelTables, paBits: bits)
  else { return 2 }
  var page = text
  while page < end {
    guard
      kernel.insert(
        virtual: page, physical: page - imageOffset, write: page >= data, execute: page < rodata,
        global: true)
    else { return 3 }
    page += 4096
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapEnd - directMapStart, gigabytePages: false),
    kernel.freezeTemplate()
  else { return 4 }
  // The first address space maps three pages, to frames 0, 2 and 5; the
  // second maps the first of those addresses to frame 4.
  var space = 0
  while space < 2 {
    guard
      let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(imageOffset + userTables(space))),
      var user = unsafe X64UserTranslation(
        backing: UnsafeMutableRawBufferPointer(start: base, count: userTablePages * 4096),
        physical: userTables(space), paBits: bits),
      user.insert(
        virtual: page0, physical: frame(space == 0 ? 0 : 4), write: true, execute: false),
      space == 1 || user.insert(virtual: page1, physical: frame(2), write: true, execute: false),
      space == 1 || user.insert(virtual: page2, physical: frame(5), write: true, execute: false),
      user.usedPages == 4, user.importKernelHalf(kernel), user.finish() != nil
    else { return 5 }
    space += 1
  }
  guard kernel.finish() != nil else { return 6 }
  return 0
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let step = bringUpThisCPU(0)
  guard step == 0 else { return 0x10 + step }
  guard layoutFits() else { return 0x18 }
  let built = buildTables()
  guard built == 0 else { return 0x1a + built }

  // The allocator, the epochs, both CPUs' records, CPU 1's queue and the
  // request exist before CPU 1 starts.
  // Invariant: the storage is reserved, zeroed and so far unused (see the
  // accessors); the bitmap and the records are whole pages of Boot.S's.
  for cpu in 0..<2 {
    unsafe (processorStates() + cpu).initialize(to: ContextIDProcessorState())
    unsafe epoch(cpu).initialize(to: X64TranslationEpoch())
    unsafe context(cpu).initialize(to: KernelContextID())
    guard
      let made = unsafe X64ProcessorPCIDs(
        storage: UnsafeMutableBufferPointer(
          start: UnsafeMutablePointer<UInt64>(
            bitPattern: UInt(recordsAddress()) + UInt(cpu) * 32768),
          count: X64ProcessorPCIDs.words))
    else { return 0x28 }
    unsafe record(UInt64(cpu)).initialize(to: made)
  }
  guard
    let identifiers = unsafe ContextIDGenerations(
      bits: UnsafeMutableBufferPointer(
        start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(bitmapAddress())),
        count: ContextIDGenerations.bitmapWords(capacity: x64PCIDCapacity)),
      processors: processorStates(), processorCount: 2, capacity: x64PCIDCapacity,
      firstIdentifier: x64FirstUserPCID)
  else { return 0x29 }
  unsafe allocator().initialize(to: identifiers)
  unsafe secondaryQueue().initialize(to: KernelRemoteCallQueue())
  unsafe call().initialize(to: KernelRemoteCall())
  write(.serveInvpcid, hasInvpcid(0) ? 1 : 0)

  // Start CPU 1: INIT, then the startup IPI, a second one if the first was
  // not taken. The trampoline page is reached through Boot.S's tables.
  guard let start = X64StartupIPIs(trampolinePhysical: installTrampoline(), destination: 1)
  else { return 0x30 }
  x64SendInterruptCommand(start.initAssertCommand)
  _ = spinUntil(1_000_000, { false })
  x64SendInterruptCommand(start.startupCommand)
  if !spinUntil(10_000_000, { read(.online) == 1 }) {
    x64SendInterruptCommand(start.startupCommand)
    guard spinUntil(patience, { read(.online) == 1 }) else { return 0x31 }
  }
  // This CPU keeps interrupts masked throughout: it takes none.
  guard enterKernelAndUser(0) else { return 0x32 }

  // Both CPUs run the first address space, under the same PCID where there
  // are PCIDs.
  let pcids = x64PCIDsEnabled()
  let first = unsafe context(0).pointee.assigned() ?? (identifier: 0, generation: 0)
  guard pcids == (first.identifier != 0),
    x64ReadControl3() & ~(UInt64(1) << 63) == userTables(0) | UInt64(first.identifier),
    ask(.enter, 0) == .value(userTables(0) | UInt64(first.identifier))
  else { return 0x33 }
  for index in UInt64(0)..<6 {
    guard access(0, directMapOffset + frame(index), storing: mark(index)) == .value(mark(index))
    else { return 0x34 }
  }
  guard access(0, leaf(0, 0)) == .value(userPage(0)),
    access(0, leaf(0, 1)) == .value(userPage(2)), access(0, leaf(0, 2)) == .value(userPage(5)),
    access(0, page0) == .value(mark(0)), access(0, page1) == .value(mark(2)),
    access(0, page2) == .value(mark(5)),
    ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2))
  else { return 0x35 }

  // 1. The control. Page 0 is moved between frames 0 and 1 and invalidated
  // here only: this CPU reads the new frame, CPU 1 the old one it has
  // cached. A virtual CPU may lose its translations to its host at any
  // time, so the stale read is looked for a few times; it must be seen.
  var current: UInt64 = 0
  var stale = false
  var attempts = 0
  while !stale, attempts < 16 {
    let next = 1 - current
    guard ask(.read, page0) == .value(mark(current)), editLocally(index: 0, new: userPage(next)),
      access(0, page0) == .value(mark(next))
    else { return 0x40 }
    let seen = ask(.read, page0)
    guard seen == .value(mark(current)) || seen == .value(mark(next)) else { return 0x41 }
    stale = seen == .value(mark(current))
    current = next
    attempts += 1
  }
  guard stale else { return 0x42 }
  // The shootdown alone, with no store, brings CPU 1 current.
  let servedBefore = read(.served)
  guard
    shootDown(
      .pages(start: page0, end: page0 + 4096, stride: 4096, leafOnly: true), space: 0),
    read(.served) == servedBefore + 1, read(.lastAction) == 1,
    ask(.read, page0) == .value(mark(current))
  else { return 0x43 }
  // Both CPUs acknowledged the edit's epoch.
  if pcids {
    guard unsafe record(0).pointee.lastSeen(identifier: first.identifier)
        == epoch(0).pointee.current(),
      unsafe ask(.seen, 0) == .value(epoch(0).pointee.current())
    else { return 0x44 }
  }

  // 2. A frame change in the order the package gives: break, shootdown,
  // make. CPU 1 has the old frame cached and reads the new one.
  let other = 1 - current
  guard ask(.read, page0) == .value(mark(current)),
    liveEdit(
      space: 0, index: 0, new: userPage(other), expecting: .breakBeforeMake(leafOnly: true)) == 3,
    access(0, page0) == .value(mark(other)), ask(.read, page0) == .value(mark(other))
  else { return 0x50 }
  // Put page 0 on frame 0 for the steps that follow.
  if other != 0 {
    guard
      liveEdit(
        space: 0, index: 0, new: userPage(0), expecting: .breakBeforeMake(leafOnly: true)) == 3
    else { return 0x51 }
  }
  guard ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2)) else {
    return 0x52
  }

  // 3. Both pages changed behind CPU 1's back, then one shootdown naming
  // the two pages.
  guard editLocally(index: 0, new: userPage(1)), editLocally(index: 1, new: userPage(3)),
    shootDown(.pages(start: page0, end: page1 + 4096, stride: 4096, leafOnly: true), space: 0),
    ask(.read, page0) == .value(mark(1)), ask(.read, page1) == .value(mark(3))
  else { return 0x58 }
  // And back, with one shootdown for the whole address space: the CPU that
  // has it installed loads its root again.
  guard ask(.read, page0) == .value(mark(1)), ask(.read, page1) == .value(mark(3)),
    editLocally(index: 0, new: userPage(0)), editLocally(index: 1, new: userPage(2)),
    shootDown(.addressSpace, space: 0), read(.lastAction) == 3,
    ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2))
  else { return 0x59 }

  // On a processor with broadcast invalidation, the same two-page edit must
  // reach CPU 1 without the remote call at all. CPU 1 first reads both old
  // frames so they are the translations it can hold; the local edits below
  // invalidate only CPU 0. INVLPGB/TLBSYNC is the sole mechanism that can
  // make CPU 1 read the new frames, and the served count proves no IPI form
  // accidentally supplied the evidence. Repetition in the opposite direction
  // proves that TLBSYNC completes one generation before the next is issued.
  // The first broadcast shape is exact page-list invalidation, first with a
  // stride INVLPGB has no form for so the plan must issue one instruction for
  // each of two non-adjacent addresses, then with adjacent pages the count
  // field can name them together where the CPU allows two. The whole-PCID
  // and all-translation forms follow; the last leaves the fixture on its
  // original frames.
  if hasInvlpgb(0) {
    let broadcastServed = read(.served)
    guard ask(.read, page0) == .value(mark(0)), ask(.read, page2) == .value(mark(5)),
      editLocally(index: 0, new: userPage(1)), editLocally(index: 2, new: userPage(4)),
      broadcastShootDown(
        .pages(start: page0, end: page0 + 2 * 8192, stride: 8192, leafOnly: true), space: 0),
      read(.served) == broadcastServed,
      ask(.read, page0) == .value(mark(1)), ask(.read, page2) == .value(mark(4)),
      editLocally(index: 0, new: userPage(0)), editLocally(index: 2, new: userPage(5)),
      broadcastShootDown(
        .pages(start: page0, end: page0 + 2 * 8192, stride: 8192, leafOnly: true), space: 0),
      read(.served) == broadcastServed,
      ask(.read, page0) == .value(mark(0)), ask(.read, page2) == .value(mark(5))
    else { return 0x5d }
    guard ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2)),
      editLocally(index: 0, new: userPage(1)), editLocally(index: 1, new: userPage(3)),
      broadcastShootDown(
        .pages(start: page0, end: page1 + 4096, stride: 4096, leafOnly: true), space: 0),
      read(.served) == broadcastServed,
      ask(.read, page0) == .value(mark(1)), ask(.read, page1) == .value(mark(3))
    else { return 0x5a }
    guard editLocally(index: 0, new: userPage(0)), editLocally(index: 1, new: userPage(2)),
      broadcastShootDown(.addressSpace, space: 0),
      read(.served) == broadcastServed,
      ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2))
    else { return 0x5b }
    guard editLocally(index: 0, new: userPage(1)), editLocally(index: 1, new: userPage(3)),
      broadcastShootDown(.everything, space: 0),
      read(.served) == broadcastServed,
      ask(.read, page0) == .value(mark(1)), ask(.read, page1) == .value(mark(3)),
      editLocally(index: 0, new: userPage(0)), editLocally(index: 1, new: userPage(2)),
      broadcastShootDown(.everything, space: 0),
      read(.served) == broadcastServed,
      ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2))
    else { return 0x5c }
    noteInvlpgb()
  }

  // 5. Permission downgrade: CPU 1 stores through the page, so it has the
  // writable translation cached; after the edit its store faults on
  // protection and the frame is unchanged.
  guard ask(.write, page0, storing: mark(0)) == .value(mark(0)),
    liveEdit(
      space: 0, index: 0, new: userPage(0, write: false),
      expecting: .storeThenInvalidate(leafOnly: true)) == 2,
    ask(.write, page0, storing: 0) == .protectedStore,
    ask(.read, page0) == .value(mark(0)),
    access(0, directMapOffset + frame(0)) == .value(mark(0))
  else { return 0x60 }

  // 6. Unmap: CPU 1's next access finds no translation.
  guard
    liveEdit(
      space: 0, index: 0, new: 0, expecting: .storeThenInvalidate(leafOnly: true)) == 2,
    ask(.read, page0) == .missing, access(0, page0) == .missing
  else { return 0x68 }

  // 7. Map from not-present: one store and no IPI. No CPU caches a missing
  // translation, so CPU 1 reads the page at once.
  let servedAtMap = read(.served)
  guard liveEdit(space: 0, index: 0, new: userPage(0), expecting: .store) == 1,
    ask(.read, page0) == .value(mark(0)), read(.served) == servedAtMap
  else { return 0x70 }

  // Without PCIDs a CPU keeps nothing of an address space it left.
  guard pcids else { return 0 }
  notePCIDs()

  // 8. CPU 1 leaves for the second address space with the first one's
  // translations cached under its PCID. An edit of the first then reaches
  // them with INVPCID, CPU 1 acknowledges the epoch, and its switch back
  // keeps the PCID and reads the new frame.
  if hasInvpcid(0) {
    guard ask(.read, page0) == .value(mark(0)),
      case .value(let control) = ask(.enter, 1), control & ~4095 == userTables(1),
      control & 0xfff != UInt64(first.identifier), ask(.read, page0) == .value(mark(4)),
      liveEdit(
        space: 0, index: 0, new: userPage(1), expecting: .breakBeforeMake(leafOnly: true)) == 3,
      read(.lastAction) == 2,
      unsafe ask(.seen, 0) == .value(epoch(0).pointee.current()),
      // The second address space is untouched by it.
      ask(.read, page0) == .value(mark(4)),
      ask(.enter, 0) == .value(userTables(0) | UInt64(first.identifier)),
      ask(.read, page0) == .value(mark(1))
    else { return 0x78 }
    guard
      liveEdit(
        space: 0, index: 0, new: userPage(0), expecting: .breakBeforeMake(leafOnly: true)) == 3,
      ask(.read, page0) == .value(mark(0))
    else { return 0x79 }
  }

  // 9. The same with CPU 1 serving as a CPU without INVPCID: nothing it can
  // execute reaches the other PCID, so it does not acknowledge the edit and
  // its switch back drops the PCID.
  write(.serveInvpcid, 0)
  guard ask(.read, page0) == .value(mark(0)),
    case .value = ask(.enter, 1), ask(.read, page0) == .value(mark(4)),
    liveEdit(
      space: 0, index: 0, new: userPage(1), expecting: .breakBeforeMake(leafOnly: true)) == 3,
    read(.lastAction) == 7,
    unsafe ask(.seen, 0) != .value(epoch(0).pointee.current()),
    ask(.enter, 0) == .value(userTables(0) | UInt64(first.identifier)),
    ask(.read, page0) == .value(mark(1)),
    unsafe ask(.seen, 0) == .value(epoch(0).pointee.current())
  else { return 0x7a }
  // One generation of identifiers throughout: no switch dropped everything.
  guard unsafe allocator().pointee.currentGeneration() == first.generation else { return 0x7b }
  return 0
}
