// A small two-hart kernel that proves Tarwin's rv64 cross-hart translation
// invalidation (Tarwin section 18.3) on QEMU.
//
// rv64 has no instruction that invalidates on another hart: a fence, with
// Svinval or without, reaches the hart that executes it. The package
// carries an invalidation to the other harts as a kcore remote call sent as
// the remote-call IPI (`rv64SendShootdown`, `rv64ServeShootdown`). Here the
// kernel half, a direct map and two user roots are built with the
// package's table writers; both harts run the first user root under one
// ASID of the generation allocator. Hart 0 edits leaves through the direct
// map and hart 1, asked through a mailbox, reports what each address reads
// or which fault it takes. Hart 0 checks:
//
// 1. the control: after an edit fenced on hart 0 only, hart 0 reads the new
//    frame and hart 1 still the old one; the shootdown alone then brings
//    hart 1 current, and both harts' records hold the edit's epoch;
// 2. a frame change in the order `RvLiveEditSequence` gives, every
//    invalidation sent to both harts;
// 3. two pages changed, then one request for the whole address space;
// 4. a permission downgrade: hart 1's store faults afterwards;
// 5. an unmap: hart 1's read faults afterwards;
// 6. a mapping made from invalid, with the fence a hart without Svvptc
//    needs;
// 7. an edit made while hart 1 runs another address space: hart 1 fences
//    the ASID it does not have installed and has seen the epoch before it
//    switches back;
// 8. an edit hart 1 is not sent: its record stays behind, and the switch
//    back drops the ASID and brings the record current.
//
// The image is built twice: single leaves are invalidated with SFENCE.VMA,
// or with SINVAL.VMA when compiled with SVINVAL.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchRv64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_trap_entry_address") func trapEntryAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress(_ hart: UInt64) -> UInt64
@_extern(c, "probe_this_hart") func thisHart() -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ hart: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ hart: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_pointer") func shadowStackPointer(_ index: UInt64) -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_queue_address") func queueAddress() -> UInt64
@_extern(c, "probe_calls_address") func callsAddress() -> UInt64
@_extern(c, "probe_request_address") func requestAddress() -> UInt64
@_extern(c, "probe_small_address") func smallAddress() -> UInt64
@_extern(c, "probe_bitmap_address") func bitmapAddress() -> UInt64
@_extern(c, "probe_records_address") func recordsAddress() -> UInt64
@_extern(c, "probe_boot_block_address") func bootBlockAddress() -> UInt64
@_extern(c, "probe_secondary_start_address") func secondaryStartAddress() -> UInt64
@_extern(c, "probe_secondary_entry_address") func secondaryEntryAddress() -> UInt64
@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_physical") func physical(_ address: UInt64) -> UInt64
@_extern(c, "probe_device_address") func deviceAddress(_ physical: UInt64) -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_try_read")
func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>, _ slot: UInt64) -> UInt64
@_extern(c, "probe_try_write")
func tryWrite(_ address: UInt64, _ value: UInt64, _ slot: UInt64) -> UInt64

#if SVINVAL
  let svinval = true
#else
  let svinval = false
#endif

let externalCause = RvTrapCause.supervisorExternalInterrupt.rawValue
let loadPageFault: UInt64 = 13
let storePageFault: UInt64 = 15
let stackBytes: UInt64 = 32768
let patience: UInt64 = 200_000_000
/// The machine's supervisor interrupt files: one page a hart, from here.
let interruptFilesBase: UInt64 = 0x2800_0000

/// Upper-half address of physical address `pa` of the image (Boot.S's
/// PROBE_OFFSET) and of the direct map.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
let directMapOffset: UInt64 = 0xffff_9000_0000_0000

// run.sh gives the machine 256 MiB of RAM from 0x8000_0000, which Boot.S's
// tables map at its physical addresses and at `imageOffset`. The image is in
// the first 16 MiB; the tables follow it; the direct map covers the rest
// from 32 MiB in 2 MiB leaves.
let kernelTables: UInt64 = 0x8100_0000
let kernelTablePages = 32
let directMapStart: UInt64 = 0x8200_0000
let directMapEnd: UInt64 = 0x9000_0000
let userTablePages = 8
func userTables(_ space: Int) -> UInt64 { 0x8400_0000 + UInt64(space) * 0x10_0000 }
func frame(_ index: UInt64) -> UInt64 { 0x8600_0000 + index * 4096 }
func mark(_ index: UInt64) -> UInt64 { (0x41 + index) &* 0x0101_0101_0101_0101 }
let userVA: UInt64 = 0x1_0000_0000
let page0 = userVA
let page1 = userVA + 4096
/// The largest allocator the reserved storage holds: sixteen ASID bits.
let largestCapacity = 65536

/// The remote-call routine word of a shootdown.
let shootdownRoutine: UInt64 = 1

/// The words both harts share; each is a kcore atomic.
enum Word: UInt64 {
  case online
  // The mailbox hart 0 commands hart 1 through.
  case command, reply, operation, argument, value, status
  // Each hart's recovery address for an access that may fault, and the
  // cause of the last fault recovered (bit 32 set).
  case recover0, recover1, fault0, fault1
  // Shootdowns hart 1 served and what the last one executed.
  case served, lastAction
  // The ASID bits hart 1 found.
  case secondaryBits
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
// `probe_queue`, initialized as hart 1's queue by hart 0 before hart 1
// starts and never moved.
func secondaryQueue() -> UnsafeMutablePointer<KernelRemoteCallQueue> {
  unsafe UnsafeMutablePointer<KernelRemoteCallQueue>(bitPattern: UInt(queueAddress()))!
}

// Invariant: Boot.S reserves 512 zeroed bytes at `probe_calls`; hart 0
// initializes one request there.
func call() -> UnsafeMutablePointer<KernelRemoteCall> {
  unsafe UnsafeMutablePointer<KernelRemoteCall>(bitPattern: UInt(callsAddress()))!
}

// Invariant: Boot.S reserves 64 zeroed 64-byte-aligned bytes at
// `probe_request`; `layoutFits` checked that a request fits. Hart 0 writes
// it only while `call()` is idle.
func request() -> UnsafeMutablePointer<RvShootdown> {
  unsafe UnsafeMutablePointer<RvShootdown>(bitPattern: UInt(requestAddress()))!
}

// Invariant (for the five accessors below): Boot.S reserves one zeroed page
// at `probe_small`; each object has its own extent there, which
// `layoutFits` checked against the object's size and alignment, and is
// initialized by hart 0 before either hart uses it. `hart` and `space` are
// below two.
func processorStates() -> UnsafeMutablePointer<ContextIDProcessorState> {
  unsafe UnsafeMutablePointer<ContextIDProcessorState>(bitPattern: UInt(smallAddress()))!
}
func allocator() -> UnsafeMutablePointer<ContextIDGenerations> {
  unsafe UnsafeMutablePointer<ContextIDGenerations>(bitPattern: UInt(smallAddress() + 1024))!
}
func epoch(_ space: Int) -> UnsafeMutablePointer<RvTranslationEpoch> {
  unsafe UnsafeMutablePointer<RvTranslationEpoch>(
    bitPattern: UInt(smallAddress() + 2048 + UInt64(space) * 64))!
}
func context(_ space: Int) -> UnsafeMutablePointer<KernelContextID> {
  unsafe UnsafeMutablePointer<KernelContextID>(
    bitPattern: UInt(smallAddress() + 2304 + UInt64(space) * 64))!
}
func record(_ hart: UInt64) -> UnsafeMutablePointer<RvProcessorASIDs> {
  unsafe UnsafeMutablePointer<RvProcessorASIDs>(bitPattern: UInt(smallAddress() + 3072 + hart * 128))!
}

func layoutFits() -> Bool {
  MemoryLayout<ContextIDProcessorState>.stride * 2 <= 1024
    && MemoryLayout<ContextIDGenerations>.size <= 1024
    && MemoryLayout<RvTranslationEpoch>.size <= 64 && MemoryLayout<KernelContextID>.size <= 64
    && MemoryLayout<RvProcessorASIDs>.size <= 128 && MemoryLayout<RvShootdown>.size <= 64
    && MemoryLayout<ContextIDProcessorState>.alignment <= 64
    && MemoryLayout<ContextIDGenerations>.alignment <= 64
    && MemoryLayout<RvTranslationEpoch>.alignment <= 64
    && MemoryLayout<KernelContextID>.alignment <= 64
    && MemoryLayout<RvProcessorASIDs>.alignment <= 64
    && MemoryLayout<RvShootdown>.alignment <= 64
    && ContextIDGenerations.bitmapWords(capacity: largestCapacity) * 8 <= 16384
}

// Invariant: `address` is a trap frame the entry assembly made and `offset`
// a word offset inside it.
func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    rv64SpinPause()
  }
  return true
}

/// The kernel address of a hart's supervisor interrupt file, from the
/// platform's layout: no guest files, one hart-index bit, one group.
func interruptFile(_ hart: UInt64) -> UInt64 {
  guard
    let file = RvIMSIC.interruptFileAddress(
      base: interruptFilesBase, guestIndexBits: 0, hartIndexBits: 1, groupIndexBits: 0,
      groupIndexShift: 24, hartIndex: UInt32(hart))
  else { fail(0x27) }
  return deviceAddress(file)
}

/// A hart's control block, made by hart 0 for both: hart 1 is entered with
/// tp already naming its own.
func makeControlBlock(_ hart: UInt64) -> Bool {
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPUAddress(hart))), count: 16)
  return unsafe initializeRv64PerCPUControlBlock(
    words, exceptionStackTop: exceptionStackTop(hart), kernelSSP: shadowStackPointer(2 + hart),
    processor: hart)
}

/// What every hart does for itself. Returns zero, or the step that failed.
func bringUpThisHart(_ hart: UInt64) -> UInt64 {
  guard thisHart() == hart else { return 1 }
  guard unsafe installRv64TrapVector(address: trapEntryAddress()),
    unsafe rv64PublishThreadStackTop(threadStackTop(hart)),
    rv64WriteShadowStackPointer(shadowStackPointer(hart))
  else { return 2 }
  guard rvInstallKernelIPIs() else { return 3 }
  rv64EnableInterruptSources(Rv64InterruptEnable.external)
  return 0
}

/// What one access made of an address.
enum Answer: Equatable {
  case value(UInt64)
  /// A load page fault.
  case loadFault
  /// A store page fault.
  case storeFault
  case other
}

func faultAnswer(_ hart: UInt64) -> Answer {
  let fault = read(hart == 0 ? .fault0 : .fault1)
  guard fault >> 32 == 1 else { return .other }
  switch fault & 0xffff_ffff {
  case loadPageFault: return .loadFault
  case storePageFault: return .storeFault
  default: return .other
  }
}

func recoverySlot(_ hart: UInt64) -> UInt64 {
  wordsAddress() + (hart == 0 ? Word.recover0 : Word.recover1).rawValue * 8
}

/// Read `address` on this hart.
func access(_ hart: UInt64, _ address: UInt64) -> Answer {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) {
    unsafe tryRead(address, $0, recoverySlot(hart))
  }
  return completed == 1 ? .value(value) : faultAnswer(hart)
}

/// Store `value` at `address` on this hart.
func access(_ hart: UInt64, _ address: UInt64, storing value: UInt64) -> Answer {
  tryWrite(address, value, recoverySlot(hart)) == 1 ? .value(value) : faultAnswer(hart)
}

func encode(_ action: RvLocalInvalidation) -> UInt64 {
  switch action {
  case .leaf: return 1
  case .page: return 2
  case .pageEverywhere: return 3
  case .addressSpace: return 4
  case .everything: return 5
  }
}

/// Runs on the receiving hart's exception stack with interrupts off.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frame: UInt64) {
  let hart = thisHart()
  let top = exceptionStackTop(hart)
  let sp = stackPointer()
  guard hart < 2, sp < top, sp >= top - stackBytes else { fail(0x20) }
  let cause = load(frame, Rv64TrapLayout.scause)
  if cause == loadPageFault || cause == storePageFault {
    // An access that named where to resume: record the cause and go there.
    let slot = hart == 0 ? Word.recover0 : Word.recover1
    let resume = read(slot)
    guard resume != 0 else {
      reportUnexpected(cause, load(frame, Rv64TrapLayout.sepc))
      while true {}
    }
    write(hart == 0 ? .fault0 : .fault1, 1 << 32 | cause)
    store(frame, Rv64TrapLayout.sepc, resume)
    return
  }
  guard cause == externalCause, hart == 1 else {
    reportUnexpected(cause, load(frame, Rv64TrapLayout.sepc))
    while true {}
  }
  var claimed = 0
  while let identity = rvClaimExternalInterrupt() {
    claimed += 1
    guard RvKernelIPI(acknowledged: identity) == .remoteCall else { fail(0x21) }
    // Already claimed: a post during the drain below finds the queue empty
    // and its IPI is a new interrupt.
    _ = unsafe secondaryQueue().pointee.drain { routine, argument in
      guard routine == shootdownRoutine,
        // Invariant: the argument is the one hart 0 posted with
        // `rv64SendShootdown`, which waits for this call before it changes
        // the request; `record(1)` is this hart's and interrupts are off.
        let action = unsafe rv64ServeShootdown(argument: argument, processor: &record(1).pointee)
      else { fail(0x22) }
      write(.lastAction, encode(action))
      count(.served)
    }
  }
  // An external interrupt is taken only when the file has one to claim.
  guard claimed != 0 else { fail(0x24) }
}

/// No probe step requests thread work.
@_cdecl("tarwin_rv64_thread_work")
func threadWork(_ frame: UInt64) { fail(0x26) }

/// Switch this hart, with interrupts masked, to address space `space`.
func enter(_ hart: UInt64, space: Int, bits: UInt8) -> Bool {
  let token = rv64MaskInterrupts()
  // Invariant: both roots were finished by hart 0 with the kernel half this
  // code runs in; `record(hart)` is this hart's and interrupts are masked;
  // each identifier word and epoch belongs to one root; `bits` is what both
  // harts found. Hart 0 sends every shootdown but the one of step 8 to
  // hart 1 whatever it runs.
  let switched = unsafe switchRv64UserRoot(
    rootPhysical: userTables(space), sv57: false, context: context(space).pointee,
    identifiers: allocator().pointee, cpu: Int(hart), epoch: epoch(space).pointee,
    processor: &record(hart).pointee, asidBits: bits)
  rv64RestoreInterrupts(token)
  return switched
}

enum Operation: UInt64 {
  case read = 1
  case write, enter
  /// The epoch hart 1's record holds for address space `argument`.
  case seen
}

/// Hart 1, on its own stack, from `tarwin_rv64_secondary_entry`.
@_cdecl("probe_secondary_main")
func secondaryMain(_ hart: UInt64) {
  guard hart == 1, !rv64InterruptsUnmasked() else { fail(0x80) }
  let step = bringUpThisHart(1)
  guard step == 0 else { fail(0x80 + step) }
  let bits = rv64ProbeASIDBits()
  write(.secondaryBits, UInt64(bits) + 1)
  // Hart 0 makes the allocator for this width, or stops the probe.
  guard spinUntil(patience, { read(.online) == 1 }) else { fail(0x87) }
  guard enter(1, space: 0, bits: bits) else { fail(0x88) }
  rv64UnmaskInterrupts()
  write(.online, 2)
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
        guard argument < 2, enter(1, space: Int(argument), bits: bits) else { fail(0x89) }
        answer = .value(rv64Satp())
      case .seen:
        guard argument < 2, let id = unsafe context(Int(argument)).pointee.assigned() else {
          fail(0x8a)
        }
        let token = rv64MaskInterrupts()
        answer = .value(unsafe record(1).pointee.lastSeen(identifier: id.identifier) ?? 0)
        rv64RestoreInterrupts(token)
      case nil: fail(0x8b)
      }
      switch answer {
      case .value(let value):
        write(.value, value)
        write(.status, 0)
      case .loadFault: write(.status, 1)
      case .storeFault: write(.status, 2)
      case .other: write(.status, 3)
      }
      done = command
      write(.reply, command)
    }
    rv64SpinPause()
  }
}

/// Have hart 1 perform `operation` and return what came of it.
func ask(_ operation: Operation, _ argument: UInt64, storing value: UInt64 = 0) -> Answer {
  let command = read(.command) + 1
  write(.operation, operation.rawValue)
  write(.argument, argument)
  write(.value, value)
  write(.command, command)
  guard spinUntil(patience, { read(.reply) == command }) else { fail(0x2f) }
  switch read(.status) {
  case 0: return .value(read(.value))
  case 1: return .loadFault
  case 2: return .storeFault
  default: return .other
  }
}

/// The direct-map address of leaf `index` of address space `space`: the
/// fourth table page (root and three levels in allocation order).
func leaf(_ space: Int, _ index: UInt64) -> UInt64 {
  directMapOffset + userTables(space) + 3 * 4096 + index * 8
}

/// A user leaf with accessed and dirty set, as the fault path leaves one,
/// so no hart depends on the walker setting them.
func userPage(_ frameIndex: UInt64, write: Bool = true) -> UInt64 {
  rvUserPage(frame(frameIndex), write: write, execute: false) | 0xc0
}

/// Complete `invalidation` of address space `space` on both harts: a new
/// epoch, this hart's own fence, then the request to hart 1 and the wait
/// for it.
func shootDown(_ invalidation: RvLiveEditInvalidation, space: Int) -> Bool {
  let started = unsafe epoch(space).pointee.advance()
  guard let id = unsafe context(space).pointee.assigned(),
    let addressSpace = RvShootdownAddressSpace(
      asid: id.identifier, generation: id.generation, epoch: started),
    let shootdown = RvShootdown(
      invalidation, addressSpace: addressSpace, sv57: false, svinval: svinval),
    unsafe call().pointee.isIdle()
  else { return false }
  // Invariant: the call is idle, so hart 1 is not reading the request.
  unsafe request().pointee = shootdown
  // Invariant: `record(0)` is this hart's, which runs with interrupts masked.
  _ = unsafe rv64RunShootdown(shootdown, processor: &record(0).pointee)
  // Invariant: the request and the call are Boot.S storage, unchanged until
  // the wait below sees the call idle; hart 1 drains the queue with
  // `rv64ServeShootdown` for this routine word.
  guard
    unsafe rv64SendShootdown(
      UnsafePointer(request()), call: call(), queue: secondaryQueue().pointee,
      routine: shootdownRoutine, mappedFileAddress: interruptFile(1))
  else { return false }
  return spinUntil(patience, { unsafe call().pointee.isIdle() })
}

/// Run one live edit of leaf `index` of address space `space` in the order
/// `RvLiveEditSequence` gives for harts without Svvptc, every invalidation
/// as a shootdown. Returns the number of steps, or nil.
func liveEdit(space: Int, index: UInt64, new: UInt64, expecting: RvLiveEdit) -> Int? {
  let entry = leaf(space, index)
  guard case .value(let old) = access(0, entry),
    var sequence = RvLiveEditSequence(
      old: old, new: new, virtual: userVA + index * 4096, level: 0, global: false, sv57: false,
      svvptc: false),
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

/// Change leaf `index` of the first address space and fence it on this hart
/// only: what an edit that forgot the other hart would do.
func editLocally(index: UInt64, new: UInt64) -> Bool {
  let entry = leaf(0, index)
  guard let id = unsafe context(0).pointee.assigned() else { return false }
  // Invariant: the fences name a page of an address space this probe owns
  // and remove cached translations only.
  guard access(0, entry, storing: 0) == .value(0),
    unsafe invalidateRv64Translations(va: userVA + index * 4096, asid: id.identifier),
    access(0, entry, storing: new) == .value(new)
  else { return false }
  return unsafe invalidateRv64Translations(va: userVA + index * 4096, asid: id.identifier)
}

/// Build the kernel half (the image at its linked addresses, W^X, the
/// interrupt files and the direct map) and the two user roots on Boot.S's
/// tables. Returns zero, or the step that failed.
func buildTables() -> UInt64 {
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text >= imageOffset, text & 4095 == 0, rodata & 4095 == 0, data & 4095 == 0,
    end & 4095 == 0, end - imageOffset <= kernelTables
  else { return 1 }
  // Invariant (for the three backings below): Boot.S's tables map the RAM
  // at `imageOffset`; these extents lie above the image (checked against
  // `end`), are page aligned, of the page counts given, and used for
  // nothing else.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(imageOffset + kernelTables)),
    var kernel = unsafe RvKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 4096),
      physical: kernelTables)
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
  // Each hart's supervisor interrupt file, where Boot.S's tables have it.
  for hart in UInt64(0)..<2 {
    let file = interruptFilesBase + hart * 4096
    guard
      kernel.insert(
        virtual: deviceAddress(file), physical: file, write: true, execute: false, global: true)
    else { return 4 }
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapEnd - directMapStart),
    kernel.freezeTemplate()
  else { return 5 }
  // The first address space maps two pages, to frames 0 and 2; the second
  // maps the first of those addresses to frame 4.
  var space = 0
  while space < 2 {
    guard
      let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(imageOffset + userTables(space))),
      var user = unsafe RvUserTranslation(
        backing: UnsafeMutableRawBufferPointer(start: base, count: userTablePages * 4096),
        physical: userTables(space)),
      user.insert(
        virtual: page0, physical: frame(space == 0 ? 0 : 4), write: true, execute: false),
      space == 1 || user.insert(virtual: page1, physical: frame(2), write: true, execute: false),
      user.usedPages == 4, user.importKernelHalf(kernel), user.finish() != nil
    else { return 6 }
    space += 1
  }
  guard kernel.finish() != nil else { return 7 }
  return 0
}

@_cdecl("probe_main")
func main() -> UInt64 {
  guard makeControlBlock(0), makeControlBlock(1),
    unsafe installRv64PerCPUBase(perCPUAddress(0))
  else { return 0x10 }
  let step = bringUpThisHart(0)
  guard step == 0 else { return 0x10 + step }
  guard layoutFits() else { return 0x18 }
  let built = buildTables()
  guard built == 0 else { return 0x18 + built }

  // Hart 1's queue and the request exist before it can be interrupted.
  // Invariant: the storage is reserved, zeroed and so far unused (see the
  // accessors).
  unsafe secondaryQueue().initialize(to: KernelRemoteCallQueue())
  unsafe call().initialize(to: KernelRemoteCall())

  // Start hart 1 where the kernel starts a secondary: the physical address
  // of the entry, with the boot block's physical address as its argument.
  // Invariant: Boot.S reserves 64 zeroed 64-byte-aligned bytes at
  // `probe_boot_block`, written here before hart 1 can read them.
  let block = unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(bootBlockAddress())),
    count: RvSecondaryBootBlock.bytes)
  guard
    unsafe RvSecondaryBootBlock.encode(
      into: block, satpValue: rv64Satp(), stackTop: threadStackTop(1),
      perCPUBase: perCPUAddress(1), entry: secondaryStartAddress(), expectedVLENB: 0,
      sv57: false)
  else { return 0x30 }
  guard spinUntil(patience, { rvHartIsStopped(1) }) else { return 0x31 }
  guard
    startStoppedRvHart(
      1, bootHart: 0, physicalEntry: physical(secondaryEntryAddress()),
      opaque: physical(bootBlockAddress()))
  else { return 0x32 }

  // The allocator is made for the ASID width both harts report. A machine
  // without ASIDs keeps nothing under an identifier and has no allocator;
  // QEMU's harts have sixteen bits.
  let bits = rv64ProbeASIDBits()
  guard spinUntil(patience, { read(.secondaryBits) != 0 }) else { return 0x33 }
  guard read(.secondaryBits) == UInt64(bits) + 1 else { return 0x34 }
  guard let capacity = rvASIDCapacity(bits: bits), capacity > 2, capacity <= largestCapacity
  else { return 0x35 }
  // Invariant: the storage is reserved, zeroed and so far unused (see the
  // accessors); the bitmap and the records are Boot.S's, sized for
  // `largestCapacity`.
  for hart in 0..<2 {
    unsafe (processorStates() + hart).initialize(to: ContextIDProcessorState())
    unsafe epoch(hart).initialize(to: RvTranslationEpoch())
    unsafe context(hart).initialize(to: KernelContextID())
    guard
      let made = unsafe RvProcessorASIDs(
        storage: UnsafeMutableBufferPointer(
          start: UnsafeMutablePointer<UInt64>(
            bitPattern: UInt(recordsAddress()) + UInt(hart) * 524288),
          count: capacity),
        capacity: capacity)
    else { return 0x28 }
    unsafe record(UInt64(hart)).initialize(to: made)
  }
  guard
    let identifiers = unsafe ContextIDGenerations(
      bits: UnsafeMutableBufferPointer(
        start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(bitmapAddress())),
        count: ContextIDGenerations.bitmapWords(capacity: capacity)),
      processors: processorStates(), processorCount: 2, capacity: capacity,
      firstIdentifier: rvFirstUserASID)
  else { return 0x29 }
  unsafe allocator().initialize(to: identifiers)
  write(.online, 1)
  guard spinUntil(patience, { read(.online) == 2 }) else { return 0x36 }
  // This hart keeps interrupts masked throughout: it takes none.
  guard enter(0, space: 0, bits: bits) else { return 0x37 }

  // Both harts run the first address space under the same ASID.
  guard let first = unsafe context(0).pointee.assigned(), first.identifier != 0,
    let live = Rv64Satp.sv48(rootPhysical: userTables(0), asid: first.identifier),
    rv64Satp() == live, ask(.enter, 0) == .value(live)
  else { return 0x38 }
  for index in UInt64(0)..<6 {
    guard access(0, directMapOffset + frame(index), storing: mark(index)) == .value(mark(index))
    else { return 0x39 }
  }
  // The leaves get accessed and dirty before any hart uses them.
  guard access(0, leaf(0, 0), storing: userPage(0)) == .value(userPage(0)),
    access(0, leaf(0, 1), storing: userPage(2)) == .value(userPage(2)),
    access(0, leaf(1, 0), storing: userPage(4)) == .value(userPage(4)),
    access(0, page0) == .value(mark(0)), access(0, page1) == .value(mark(2)),
    ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2))
  else { return 0x3a }

  // 1. The control. Page 0 is moved between frames 0 and 1 and fenced here
  // only: this hart reads the new frame, hart 1 the old one it has cached.
  // An emulated hart may lose its translations at any time, so the stale
  // read is looked for a few times; it must be seen.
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
  // The shootdown alone, with no store, brings hart 1 current.
  let servedBefore = read(.served)
  guard shootDown(.page(virtual: page0, everyASID: false), space: 0),
    read(.served) == servedBefore + 1, read(.lastAction) == (svinval ? 1 : 2),
    ask(.read, page0) == .value(mark(current))
  else { return 0x43 }
  // Both harts acknowledged the edit's epoch.
  guard unsafe record(0).pointee.lastSeen(identifier: first.identifier)
      == epoch(0).pointee.current(),
    unsafe ask(.seen, 0) == .value(epoch(0).pointee.current())
  else { return 0x44 }

  // 2. A frame change in the order the package gives: break, shootdown,
  // make, shootdown. Hart 1 has the old frame cached and reads the new one.
  let other = 1 - current
  guard ask(.read, page0) == .value(mark(current)),
    liveEdit(space: 0, index: 0, new: userPage(other), expecting: .breakBeforeMake) == 4,
    access(0, page0) == .value(mark(other)), ask(.read, page0) == .value(mark(other))
  else { return 0x50 }
  // Put page 0 on frame 0 for the steps that follow.
  if other != 0 {
    guard liveEdit(space: 0, index: 0, new: userPage(0), expecting: .breakBeforeMake) == 4
    else { return 0x51 }
  }
  guard ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2)) else {
    return 0x52
  }

  // 3. Both pages changed behind hart 1's back, then one shootdown for the
  // whole address space.
  guard editLocally(index: 0, new: userPage(1)), editLocally(index: 1, new: userPage(3)),
    shootDown(.addressSpace, space: 0), read(.lastAction) == 4,
    ask(.read, page0) == .value(mark(1)), ask(.read, page1) == .value(mark(3))
  else { return 0x58 }
  // And back, one page a request.
  guard editLocally(index: 0, new: userPage(0)), editLocally(index: 1, new: userPage(2)),
    shootDown(.page(virtual: page0, everyASID: false), space: 0),
    shootDown(.page(virtual: page1, everyASID: false), space: 0),
    ask(.read, page0) == .value(mark(0)), ask(.read, page1) == .value(mark(2))
  else { return 0x59 }

  // 4. Permission downgrade: hart 1 stores through the page, so it has the
  // writable translation cached; after the edit its store faults and the
  // frame is unchanged.
  guard ask(.write, page0, storing: mark(0)) == .value(mark(0)),
    liveEdit(
      space: 0, index: 0, new: userPage(0, write: false), expecting: .storeThenInvalidate) == 2,
    ask(.write, page0, storing: 0) == .storeFault,
    ask(.read, page0) == .value(mark(0)),
    access(0, directMapOffset + frame(0)) == .value(mark(0))
  else { return 0x60 }

  // 5. Unmap: hart 1's next access finds no translation.
  guard liveEdit(space: 0, index: 0, new: 0, expecting: .storeThenInvalidate) == 2,
    ask(.read, page0) == .loadFault, access(0, page0) == .loadFault
  else { return 0x68 }

  // 6. Map from invalid: the store, then the fence a hart without Svvptc
  // needs before the address is sure to translate.
  guard liveEdit(space: 0, index: 0, new: userPage(0), expecting: .storeThenInvalidate) == 2,
    ask(.read, page0) == .value(mark(0))
  else { return 0x70 }

  // 7. Hart 1 leaves for the second address space. An edit of the first is
  // fenced on hart 1 under the ASID it does not have installed; hart 1
  // acknowledges the epoch and reads the new frame after it switches back.
  guard let secondLive = Optional(ask(.enter, 1)), case .value(let satp) = secondLive,
    let second = unsafe context(1).pointee.assigned(), second.identifier != first.identifier,
    satp == Rv64Satp.sv48(rootPhysical: userTables(1), asid: second.identifier),
    ask(.read, page0) == .value(mark(4)),
    liveEdit(space: 0, index: 0, new: userPage(1), expecting: .breakBeforeMake) == 4,
    unsafe ask(.seen, 0) == .value(epoch(0).pointee.current()),
    // The second address space is untouched by it.
    ask(.read, page0) == .value(mark(4)),
    ask(.enter, 0) == .value(live), ask(.read, page0) == .value(mark(1))
  else { return 0x78 }

  // 8. An edit hart 1 is not sent while it runs the second address space:
  // its record stays behind, and its switch back drops the ASID and reads
  // the new frame.
  guard case .value = ask(.enter, 1), editLocally(index: 0, new: userPage(0)) else { return 0x79 }
  let unsent = unsafe epoch(0).pointee.advance()
  unsafe record(0).pointee.acknowledge(
    identifier: first.identifier, generation: first.generation, epoch: unsent)
  let servedAtUnsent = read(.served)
  guard ask(.seen, 0) != .value(unsent), ask(.enter, 0) == .value(live),
    ask(.read, page0) == .value(mark(0)), ask(.seen, 0) == .value(unsent),
    read(.served) == servedAtUnsent
  else { return 0x7a }
  // One generation of identifiers throughout: no switch dropped everything.
  guard unsafe allocator().pointee.currentGeneration() == first.generation else { return 0x7b }
  return 0
}
