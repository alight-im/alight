// Runs Tarwin's x64 translation code on a hardware page-table walker.
//
// `probe_boot` runs at physical addresses on the boot loader's identity map,
// as section 6.6 hands the kernel a CPU. It builds the kernel root (image
// pages, a direct map of 2 MiB and 1 GiB leaves, alias pages) and the
// transition root with the package's table writers and enters the kernel's
// tables. `probe_high` then runs at the image's linked upper-half address
// and checks what the walker makes of those tables: the direct map reaches
// the frames it names, W^X holds, the identity map is gone once retired, and
// live edits of a user root take effect exactly when their invalidation
// completes.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchX64

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_trampoline_address") func trampolineAddress() -> UInt64
@_extern(c, "probe_features") func features() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_try_call") func tryCall(_ address: UInt64) -> UInt64
@_extern(c, "probe_note_pcids") func notePCIDs()
@_extern(c, "probe_last_fault") func lastFaultWord() -> UInt64

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000
let aliasBase: UInt64 = 0xffff_a000_0000_0000

// run.sh gives the machine 2 GiB of RAM from address 0. The image is in the
// first 16 MiB; the tables the direct map must not cover follow it. The
// direct map runs from 32 MiB to 2 GiB: 2 MiB leaves up to 1 GiB, then one
// 1 GiB leaf.
let kernelTables: UInt64 = 0x100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x110_0000
let transitionTablePages = 8
let directMapStart: UInt64 = 0x200_0000
let directMapEnd: UInt64 = 0x8000_0000
let userTables: UInt64 = 0x400_0000
let userTablePages = 8
let secondUserTables: UInt64 = 0x410_0000
// Storage of the PCID allocator, reached through the direct map: one CPU
// state, its bitmap, the allocator, this CPU's PCID record (32 KiB) and the
// address spaces' identifier words and epochs.
let pcidProcessors: UInt64 = 0x700_0000
let pcidBitmap: UInt64 = 0x700_1000
let pcidAllocator: UInt64 = 0x700_2000
let pcidEpochs: UInt64 = 0x700_3000
let pcidRecordStorage: UInt64 = 0x701_0000
let pcidRecord: UInt64 = 0x702_0000
let pcidContexts: UInt64 = 0x710_0000
let frameA: UInt64 = 0x600_0000
let frameB: UInt64 = 0x600_1000
let userVA: UInt64 = 0x1_0000_0000

/// Frames given a second, small-page mapping to prove which frame a
/// direct-map address reaches: in the first 2 MiB leaf, in the last one
/// below 1 GiB, and at the end of the 1 GiB leaf.
func aliasFrame(_ index: UInt64) -> UInt64 {
  switch index {
  case 0: return 0x200_1000
  case 1: return 0x3ff0_2000
  default: return 0x7fff_f000
  }
}

func physicalBits() -> UInt8 { UInt8(truncatingIfNeeded: features() >> 8) }

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < imageOffset, text & 4095 == 0, rodata & 4095 == 0, data & 4095 == 0,
    end & 4095 == 0, end <= kernelTables
  else { return 2 }

  // Invariant: On the boot identity map these integers are physical
  // addresses of RAM that run.sh's machine has, that Boot.S's identity map
  // covers and that nothing else uses: they lie above the image (checked
  // against `end`) and below the direct-mapped frames the probe touches, are
  // 4 KiB aligned, and each extent is the page count given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables))
  else { return 3 }
  guard
    var kernel = unsafe X64KernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 4096),
      physical: kernelTables, paBits: physicalBits()),
    var transition = unsafe X64TransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(
        start: transitionBase, count: transitionTablePages * 4096),
      physical: transitionTables, paBits: physicalBits())
  else { return 3 }

  // The image at its linked addresses, W^X: text read-execute, constants
  // read-only, data and stacks read-write.
  var page = text
  while page < end {
    let write = page >= data
    let execute = page < rodata
    guard
      kernel.insert(
        virtual: page + imageOffset, physical: page, write: write, execute: execute,
        global: true)
    else { return 4 }
    page += 4096
  }
  // The last gigabyte is one leaf where the CPU has 1 GiB pages (QEMU's
  // emulated CPU does; a host CPU under another hypervisor may not).
  let gigabytePages = features() & 1 == 1
  // The direct map may not cover the tables that describe it, and a refusal
  // stores nothing: the same extent without the tables is accepted next.
  guard
    !kernel.insertDirectMap(
      virtual: directMapOffset + kernelTables, physical: kernelTables,
      byteCount: directMapEnd - kernelTables, gigabytePages: gigabytePages)
  else { return 6 }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapEnd - directMapStart, gigabytePages: gigabytePages)
  else { return 5 }
  var index: UInt64 = 0
  while index < 3 {
    guard
      kernel.insert(
        virtual: aliasBase + index * 4096, physical: aliasFrame(index), write: true,
        execute: false, global: true)
    else { return 7 }
    index += 1
  }
  // The transition root shares a frozen kernel half only.
  guard !transition.importKernelHalf(kernel), kernel.freezeTemplate(),
    transition.importKernelHalf(kernel), x64MapEnterTrampoline(into: &transition)
  else { return 8 }
  // A user root with the same kernel half (x64 has one root per address
  // space) and one page. It is built here, where the template's writer is,
  // and edited live through the direct map once the kernel's tables are in
  // force.
  // Invariant: As for the kernel tables above: identity-mapped RAM of
  // `userTablePages` pages that nothing else uses.
  guard
    let userBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(userTables)),
    var user = unsafe X64UserTranslation(
      backing: UnsafeMutableRawBufferPointer(start: userBase, count: userTablePages * 4096),
      physical: userTables, paBits: physicalBits()),
    user.insert(virtual: userVA, physical: frameA, write: true, execute: false),
    user.usedPages == 4, user.importKernelHalf(kernel), user.finish() != nil
  else { return 12 }
  // A second address space that maps the same address to the other frame,
  // for the PCID switches.
  // Invariant: As above: identity-mapped RAM of `userTablePages` pages that
  // nothing else uses.
  guard
    let secondBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(secondUserTables)),
    var second = unsafe X64UserTranslation(
      backing: UnsafeMutableRawBufferPointer(start: secondBase, count: userTablePages * 4096),
      physical: secondUserTables, paBits: physicalBits()),
    second.insert(virtual: userVA, physical: frameB, write: true, execute: false),
    second.importKernelHalf(kernel), second.finish() != nil
  else { return 13 }
  guard let finishedKernel = kernel.finish(), let finishedTransition = transition.finish()
  else { return 9 }

  let bootRoot = x64ReadControl3()
  // A refusal must leave the boot loader's root live: a continuation in the
  // lower half.
  // Invariant: The kernel half built above maps the image, with the
  // continuation executable and the boot stack writable, at `imageOffset`.
  guard
    unsafe !x64EnterKernelTranslation(
      transition: finishedTransition, continuation: highEntry(),
      stackTop: bootStackTop() + imageOffset, argument: 0),
    x64ReadControl3() == bootRoot
  else { return 10 }
  _ = unsafe x64EnterKernelTranslation(
    transition: finishedTransition, continuation: highEntry() + imageOffset,
    stackTop: bootStackTop() + imageOffset, argument: finishedKernel.physical)
  return 11
}

/// Read `address`, or nil when the access faults.
func read(_ address: UInt64) -> UInt64? {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) { unsafe tryRead(address, $0) }
  return completed == 1 ? value : nil
}

/// The last recovered exception: whether it was a page fault, and its error
/// code's present (a protection violation rather than a missing
/// translation), write and instruction-fetch bits.
func lastFault() -> (pageFault: Bool, protection: Bool, write: Bool, fetch: Bool) {
  let word = lastFaultWord()
  return (word >> 32 == 14, word & 1 != 0, word & 2 != 0, word & 16 != 0)
}

/// Run one live edit of the page-table entry at `entry` (a direct-map
/// address) that translates `virtual` in the user half, in the order
/// `X64LiveEditSequence` gives. Returns the number of steps, or nil.
func liveEdit(entry: UInt64, virtual: UInt64, new: UInt64, expecting: X64LiveEdit) -> Int? {
  guard let old = read(entry),
    var sequence = X64LiveEditSequence(
      old: old, new: new, virtual: virtual, level: 0, global: false, la57: false),
    sequence.edit == expecting
  else { return nil }
  var steps = 0
  while let step = sequence.nextStep() {
    switch step {
    case .store(let value):
      guard tryWrite(entry, value) == 1 else { return nil }
    case .invalidate(.pages(let start, let end, let stride, _)):
      var page = start
      while page != end {
        guard x64InvalidatePage(page, la57: false) else { return nil }
        page &+= stride
      }
    case .invalidate:
      return nil
    }
    steps += 1
  }
  return steps
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  // Running at the linked address, translated by the transition root, with
  // execute-disable and global pages on.
  guard textStart() >= imageOffset, x64ReadControl3() & ~4095 == transitionTables,
    x64MSR(0xc000_0080) & (1 << 11) != 0, x64ReadControl4() & (1 << 7) != 0
  else { return 16 }

  // The trampoline's identity mapping is live until it is retired.
  let identity = (trampolineAddress() - imageOffset) & ~4095
  guard read(identity) != nil else { return 17 }
  // A root that is not the live transition root is refused.
  // Invariant: `kernelRoot` is the frozen template the transition root
  // imported; the probe runs wholly in the upper half with Boot.S's
  // upper-half descriptor tables.
  guard
    unsafe !x64RetireTransitionRoot(
      transitionRoot: transitionTables + 4096, kernelRoot: kernelRoot),
    x64ReadControl3() & ~4095 == transitionTables
  else { return 20 }
  guard unsafe x64RetireTransitionRoot(transitionRoot: transitionTables, kernelRoot: kernelRoot),
    x64ReadControl3() & ~4095 == kernelRoot, kernelRoot == kernelTables
  else { return 18 }
  guard read(identity) == nil, lastFault().pageFault, !lastFault().protection else { return 19 }

  // Each direct-map leaf reaches the frame its entry names: a store through
  // the large leaf is read back through a small-page alias of the frame and
  // the reverse.
  var index: UInt64 = 0
  while index < 3 {
    let frame = aliasFrame(index)
    let direct = directMapOffset + frame + 8 * index
    let alias = aliasBase + index * 4096 + 8 * index
    let pattern = 0x7461_7277_696e_0000 | index
    guard tryWrite(direct, pattern) == 1, read(alias) == pattern,
      tryWrite(alias, ~pattern) == 1, read(direct) == ~pattern
    else { return 21 }
    index += 1
  }
  // The whole extent is mapped, to its last word, and nothing beyond it.
  let lastWord = directMapOffset + directMapEnd - 8
  guard read(lastWord) != nil, read(directMapOffset + directMapStart) != nil,
    read(lastWord + 8) == nil, lastFault().pageFault, !lastFault().protection,
    read(directMapOffset + directMapStart - 8) == nil, !lastFault().protection
  else { return 23 }

  // W^X on the walker: text and constants refuse stores, and neither the
  // direct map nor data executes. 0xc3 is `ret`.
  guard tryWrite(textStart(), 0) == 0, lastFault().protection, lastFault().write,
    tryWrite(rodataStart(), 0) == 0, lastFault().protection, lastFault().write
  else { return 24 }
  let code = directMapOffset + frameA
  guard tryWrite(code, 0xc3) == 1, tryCall(code) == 0,
    lastFault().pageFault, lastFault().protection, lastFault().fetch
  else { return 25 }
  guard tryCall(dataStart()) == 0, lastFault().pageFault, lastFault().fetch else { return 26 }

  // The user root built by `probe_boot`: same kernel half, so the probe
  // keeps running, plus the user page.
  // Invariant: `userTables` is the finished user root `probe_boot` built,
  // which imported the frozen kernel template; PCIDs are off.
  guard
    unsafe activateX64UserRoot(
      rootPhysical: userTables, paBits: physicalBits(), pcid: 0, pcidEnabled: false,
      noFlush: false),
    x64ReadControl3() & ~4095 == userTables
  else { return 28 }
  // The leaf is entry 0 of the fourth table page (root and three levels in
  // allocation order), reached through the direct map.
  let entry = directMapOffset + userTables + 3 * 4096
  let writable = x64UserPage(frameA, paBits: physicalBits(), write: true, execute: false)
  guard read(entry) == writable else { return 29 }

  let markA: UInt64 = 0x4141_4141_4141_4141
  let markB: UInt64 = 0x4242_4242_4242_4242
  guard tryWrite(directMapOffset + frameA, markA) == 1,
    tryWrite(directMapOffset + frameB, markB) == 1,
    read(userVA) == markA, tryWrite(userVA, markA) == 1
  else { return 30 }
  // The walker set accessed and dirty in the live entry; an edit starts
  // from what the entry holds now.
  guard let touched = read(entry), touched & ~0x60 == writable, touched & 0x60 == 0x60 else {
    return 35
  }

  // Permission downgrade: one store, then invalidate. The cached writable
  // translation is gone when the sequence ends.
  let readOnly = x64UserPage(frameA, paBits: physicalBits(), write: false, execute: false)
  guard
    liveEdit(
      entry: entry, virtual: userVA, new: readOnly,
      expecting: .storeThenInvalidate(leafOnly: true)) == 2,
    read(userVA) == markA, tryWrite(userVA, 0) == 0, lastFault().protection, lastFault().write,
    read(directMapOffset + frameA) == markA
  else { return 31 }

  // A different frame: break-before-make. The address reads the new frame
  // afterwards and the old frame is untouched.
  let moved = x64UserPage(frameB, paBits: physicalBits(), write: true, execute: false)
  guard
    liveEdit(
      entry: entry, virtual: userVA, new: moved,
      expecting: .breakBeforeMake(leafOnly: true)) == 3,
    read(userVA) == markB, tryWrite(userVA, ~markB) == 1,
    read(directMapOffset + frameB) == ~markB, read(directMapOffset + frameA) == markA
  else { return 32 }

  // Unmap: store not-present, then invalidate. The address faults
  // afterwards.
  guard
    liveEdit(
      entry: entry, virtual: userVA, new: 0,
      expecting: .storeThenInvalidate(leafOnly: true)) == 2,
    read(userVA) == nil, lastFault().pageFault, !lastFault().protection
  else { return 33 }

  // Map again from not-present: a single store, no invalidation.
  guard liveEdit(entry: entry, virtual: userVA, new: writable, expecting: .store) == 1,
    read(userVA) == markA
  else { return 34 }
  return pcidSwitches(markA: markA, markB: ~markB)
}

func control3() -> UInt64 { x64ReadControl3() & ~(UInt64(1) << 63) }

/// Section 18.3: two address spaces mapping the same address to different
/// frames are switched under PCIDs of the generation allocator; an edit
/// that was not sent to this CPU makes its next switch drop the PCID; then
/// more address spaces than the machine has PCIDs run, which starts a new
/// generation. An emulated CPU may drop every translation on a CR3 load;
/// run.sh also runs the probe on the host's CPU when it can, where a PCID
/// that should have been dropped and was not reads the old frame.
func pcidSwitches(markA: UInt64, markB: UInt64) -> UInt64 {
  let contextCount = x64PCIDCapacity + 16
  // Invariant: The direct map maps these frames of RAM, which nothing else
  // uses, read-write at these addresses, each with room for what is put
  // there: one CPU state, the bitmap words `bitmapWords` asks for (128), the
  // allocator, two epochs, the record's 4096 words and the record, and
  // `contextCount` identifier words (33 KiB). Each is initialized below
  // before use.
  guard
    let processors = unsafe UnsafeMutablePointer<ContextIDProcessorState>(
      bitPattern: UInt(directMapOffset + pcidProcessors)),
    let bitmap = unsafe UnsafeMutablePointer<UInt64>(
      bitPattern: UInt(directMapOffset + pcidBitmap)),
    let allocator = unsafe UnsafeMutablePointer<ContextIDGenerations>(
      bitPattern: UInt(directMapOffset + pcidAllocator)),
    let epochs = unsafe UnsafeMutablePointer<X64TranslationEpoch>(
      bitPattern: UInt(directMapOffset + pcidEpochs)),
    let recordWords = unsafe UnsafeMutablePointer<UInt64>(
      bitPattern: UInt(directMapOffset + pcidRecordStorage)),
    let record = unsafe UnsafeMutablePointer<X64ProcessorPCIDs>(
      bitPattern: UInt(directMapOffset + pcidRecord)),
    let contexts = unsafe UnsafeMutablePointer<KernelContextID>(
      bitPattern: UInt(directMapOffset + pcidContexts))
  else { return 41 }
  unsafe processors.initialize(to: ContextIDProcessorState())
  unsafe epochs.initialize(to: X64TranslationEpoch())
  unsafe (epochs + 1).initialize(to: X64TranslationEpoch())
  var index = 0
  while index < contextCount {
    unsafe (contexts + index).initialize(to: KernelContextID())
    index += 1
  }
  guard
    let made = unsafe ContextIDGenerations(
      bits: UnsafeMutableBufferPointer(
        start: bitmap, count: ContextIDGenerations.bitmapWords(capacity: x64PCIDCapacity)),
      processors: processors, processorCount: 1, capacity: x64PCIDCapacity,
      firstIdentifier: x64FirstUserPCID),
    let madeRecord = unsafe X64ProcessorPCIDs(
      storage: UnsafeMutableBufferPointer(start: recordWords, count: X64ProcessorPCIDs.words))
  else { return 42 }
  unsafe allocator.initialize(to: made)
  unsafe record.initialize(to: madeRecord)
  let bits = physicalBits()

  // A CPU without PCIDs (QEMU's emulated one before version 9) keeps
  // CR4.PCIDE clear, and the switch changes nothing there.
  let invpcid = features() & 4 != 0
  guard features() & 2 != 0 else {
    let live = x64ReadControl3()
    // Invariant: As for the switches below; nothing is installed.
    guard !x64EnablePCIDs(cpuid1ECX: 0), !x64PCIDsEnabled(),
      unsafe !switchX64UserRoot(
        rootPhysical: userTables, paBits: bits, context: contexts.pointee,
        identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
        processor: &record.pointee, invpcid: false),
      x64ReadControl3() == live, unsafe contexts.pointee.assigned() == nil,
      read(userVA) == markA
    else { return 40 }
    return 0
  }
  notePCIDs()

  // Invariant (for every root switch below): the probe is the only CPU and
  // runs with interrupts masked; both roots were finished by `probe_boot`
  // with the kernel half the probe runs in and only this CPU edits them;
  // each identifier word and epoch is used for one root only; `record` is
  // this CPU's; `invpcid` is what CPUID reports.
  // The switch changes nothing while CR4.PCIDE is clear.
  let before = x64ReadControl3()
  guard
    unsafe !switchX64UserRoot(
      rootPhysical: userTables, paBits: bits, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, invpcid: invpcid),
    x64ReadControl3() == before, unsafe contexts.pointee.assigned() == nil, !x64PCIDsEnabled()
  else { return 43 }
  // PCIDs are refused on a CPU without them, and turned on with the live
  // root continuing as PCID 0.
  guard !x64EnablePCIDs(cpuid1ECX: 0), !x64PCIDsEnabled(),
    x64EnablePCIDs(cpuid1ECX: 1 << 17), x64PCIDsEnabled(), x64ReadControl3() == before,
    read(userVA) == markA
  else { return 44 }
  // A root address wider than the CPU's physical addresses is refused.
  guard
    unsafe !switchX64UserRoot(
      rootPhysical: UInt64(1) << UInt64(bits), paBits: bits, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, invpcid: invpcid),
    x64ReadControl3() == before
  else { return 45 }

  // Each address space gets its own PCID in CR3[11:0] and reads its own
  // frame; going back to the first one reuses its PCID.
  guard
    unsafe switchX64UserRoot(
      rootPhysical: userTables, paBits: bits, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, invpcid: invpcid),
    let firstID = unsafe contexts.pointee.assigned(), firstID.generation == 1,
    firstID.identifier != 0, control3() == userTables | UInt64(firstID.identifier),
    read(userVA) == markA
  else { return 46 }
  guard
    unsafe switchX64UserRoot(
      rootPhysical: secondUserTables, paBits: bits, context: (contexts + 1).pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: (epochs + 1).pointee,
      processor: &record.pointee, invpcid: invpcid),
    let secondID = unsafe (contexts + 1).pointee.assigned(), secondID.generation == 1,
    secondID.identifier != 0, secondID.identifier != firstID.identifier,
    control3() == secondUserTables | UInt64(secondID.identifier), read(userVA) == markB
  else { return 47 }
  // This CPU has seen both address spaces at their current epochs.
  guard unsafe record.pointee.lastSeen(identifier: firstID.identifier) == epochs.pointee.current(),
    unsafe record.pointee.lastSeen(identifier: secondID.identifier)
      == (epochs + 1).pointee.current()
  else { return 48 }

  // The first address space is edited while this CPU runs the second one:
  // the entry is stored through the direct map and the epoch advanced; no
  // invalidation is sent here. The address reads the new frame once the
  // first address space is switched back in, and the record has moved on.
  let entry = directMapOffset + userTables + 3 * 4096
  let moved = x64UserPage(frameB, paBits: bits, write: true, execute: false)
  let original = x64UserPage(frameA, paBits: bits, write: true, execute: false)
  guard tryWrite(entry, moved) == 1 else { return 49 }
  let edited = unsafe epochs.pointee.advance()
  guard unsafe record.pointee.lastSeen(identifier: firstID.identifier) != edited,
    unsafe switchX64UserRoot(
      rootPhysical: userTables, paBits: bits, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, invpcid: invpcid),
    control3() == userTables | UInt64(firstID.identifier), read(userVA) == markB,
    unsafe record.pointee.lastSeen(identifier: firstID.identifier) == edited,
    unsafe allocator.pointee.currentGeneration() == 1
  else { return 50 }
  // The edit is undone while the address space is installed: the CPU
  // invalidates the page itself and acknowledges the new epoch, so its next
  // switch to the address space keeps the PCID.
  guard tryWrite(entry, 0) == 1, x64InvalidatePage(userVA, la57: false),
    tryWrite(entry, original) == 1
  else { return 51 }
  let restored = unsafe epochs.pointee.advance()
  unsafe record.pointee.acknowledge(
    identifier: firstID.identifier, generation: firstID.generation, epoch: restored)
  guard read(userVA) == markA,
    unsafe record.pointee.lastSeen(identifier: firstID.identifier) == restored
  else { return 52 }

  // Dropping every PCID's translations by either means leaves the kernel
  // half and the user page readable.
  if invpcid { x64InvalidateLocalContexts(invpcid: true) }
  guard read(userVA) == markA, x64ReadControl4() & (1 << 7) != 0 else { return 53 }
  let control = x64ReadControl4()
  x64InvalidateLocalContexts(invpcid: false)
  guard read(userVA) == markA, x64ReadControl4() == control else { return 54 }

  // More address spaces than PCIDs: every other identifier word is run once
  // on this CPU, which exhausts the generation exactly once.
  index = 2
  while index < contextCount {
    _ = unsafe allocator.pointee.assign((contexts + index).pointee, cpu: 0, pause: {})
    index += 1
  }
  guard unsafe allocator.pointee.currentGeneration() == 2,
    let last = unsafe (contexts + (contextCount - 1)).pointee.assigned(), last.generation == 2
  else { return 55 }

  // Both address spaces hold PCIDs of the old generation; each is given a
  // new one, distinct from the other's, and reads its own frame. The record
  // follows the generation.
  guard
    unsafe switchX64UserRoot(
      rootPhysical: secondUserTables, paBits: bits, context: (contexts + 1).pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: (epochs + 1).pointee,
      processor: &record.pointee, invpcid: invpcid),
    let secondNew = unsafe (contexts + 1).pointee.assigned(), secondNew.generation == 2,
    control3() == secondUserTables | UInt64(secondNew.identifier), read(userVA) == markB,
    unsafe record.pointee.generation == 2
  else { return 56 }
  guard
    unsafe switchX64UserRoot(
      rootPhysical: userTables, paBits: bits, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, invpcid: invpcid),
    let firstNew = unsafe contexts.pointee.assigned(), firstNew.generation == 2,
    firstNew.identifier != secondNew.identifier, firstNew.identifier != 0,
    secondNew.identifier != 0, control3() == userTables | UInt64(firstNew.identifier),
    read(userVA) == markA
  else { return 57 }
  return 0
}
