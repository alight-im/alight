// Runs Tarwin's rv64 translation code on a hardware page-table walker.
//
// `probe_boot` runs at physical addresses with satp = 0, as section 6.6
// hands the kernel a hart. It builds the kernel root (image pages, a direct
// map of 2 MiB and 1 GiB leaves, alias pages) and the transition root with
// the package's table writers and enters the kernel's tables. `probe_high`
// then runs at the image's linked upper-half address and checks what the
// walker makes of those tables: the direct map reaches the frames it names,
// W^X holds, the identity map is gone once retired, hardware dirty update
// observes a re-armed tracked leaf on exactly a later write, and live edits
// of a user root take effect exactly when their invalidation completes.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchRv64

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_trampoline_address") func trampolineAddress() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_try_call") func tryCall(_ address: UInt64) -> UInt64
@_extern(c, "probe_note_asids") func noteASIDs()
@_extern(c, "probe_last_fault") func lastFault() -> UInt64

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000
let aliasBase: UInt64 = 0xffff_a000_0000_0000

#if RV64_SV57_PROBE
// The five-level form must prove an address Sv48 cannot name. This low-half
// Sv57 address has a nonzero index at every walk level, so its translation
// cannot accidentally pass through a mostly-zero root spine.
let translationSv57 = true
let userVA: UInt64 = 0x0001_2345_6789_a000
#else
let translationSv57 = false
let userVA: UInt64 = 0x1_0000_0000
#endif
let userLeafTablePage: UInt64 = translationSv57 ? 4 : 3

/// satp for one finished user root in the translation regime this image runs.
func satpForRoot(rootPhysical: UInt64, asid: UInt16) -> UInt64? {
  translationSv57
    ? Rv64Satp.sv57(rootPhysical: rootPhysical, asid: asid)
    : Rv64Satp.sv48(rootPhysical: rootPhysical, asid: asid)
}

/// Direct-map address of the final-level entry translating `userVA` in
/// `root`. The first insertion allocates one table chain in allocation order,
/// so the final table is page 3 of an Sv48 root and page 4 of an Sv57 root.
func userLeafEntry(_ root: UInt64) -> UInt64 {
  directMapOffset + root + userLeafTablePage * 4096
    + rvWalkIndex(userVA, levelFromLeaf: 0, sv57: translationSv57) * 8
}

// run.sh gives the machine 2 GiB of RAM from 0x8000_0000. The image is in
// the first 16 MiB; the tables the direct map must not cover follow it. The
// direct map runs from 32 MiB into RAM to its end: 2 MiB leaves up to
// 0xc000_0000, then one 1 GiB leaf.
let kernelTables: UInt64 = 0x8100_0000
let kernelTablePages = 24
let transitionTables: UInt64 = 0x8110_0000
let transitionTablePages = 8
let directMapStart: UInt64 = 0x8200_0000
let directMapEnd: UInt64 = 0x1_0000_0000
// One word at the start of the direct-mapped RAM extent records the ASID
// width discovered before translation was first enabled. It is width + 1,
// so zero can only mean the physical-mode measurement never ran.
let bootASIDEvidence: UInt64 = directMapStart
let userTables: UInt64 = 0x8400_0000
let userTablePages = 8
let secondUserTables: UInt64 = 0x8410_0000
// Storage of the ASID allocator, reached through the direct map: one hart
// state, the allocator, two epochs and this hart's record, then the bitmap
// (16 KiB at most), the record's words (512 KiB at most) and the address
// spaces' identifier words (under 1 MiB).
let asidProcessors: UInt64 = 0x8700_0000
let asidAllocator: UInt64 = 0x8700_1000
let asidEpochs: UInt64 = 0x8700_2000
let asidRecord: UInt64 = 0x8700_3000
let asidBitmap: UInt64 = 0x8701_0000
let asidRecordStorage: UInt64 = 0x8710_0000
let asidContexts: UInt64 = 0x8720_0000
let frameA: UInt64 = 0x8600_0000
let frameB: UInt64 = 0x8600_1000
// A naturally aligned 64 KiB frame extent, clear of every table, ASID word
// and base-page frame above. It is the physical half of the Svnapot probe.
let napotFrame: UInt64 = 0x8640_0000
// The first 64 KiB-aligned virtual block after the ordinary user page. For
// both probe addresses this remains inside the same final-level table, so
// NAPOT insertion replicates sixteen entries without consuming another
// table page.
let userNapotVA: UInt64 = (userVA + 0x1_0000) & 0xffff_ffff_ffff_0000
let userASID: UInt16 = 1

// scause of the three page faults.
let fetchFault: UInt64 = 12
let loadFault: UInt64 = 13
let storeFault: UInt64 = 15

/// Frames given a second, small-page mapping to prove which frame a
/// direct-map address reaches: in the first 2 MiB leaf, in the last one
/// below the 1 GiB leaf, and near the end of the 1 GiB leaf.
func aliasFrame(_ index: UInt64) -> UInt64 {
  switch index {
  case 0: return 0x8200_1000
  case 1: return 0xbff0_2000
  default: return 0xf7ff_f000
  }
}

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < imageOffset, text & 4095 == 0, rodata & 4095 == 0, data & 4095 == 0,
    end & 4095 == 0, end <= kernelTables, rv64Satp() == 0
  else { return 2 }

  // Invariant: With satp = 0 these integers are physical addresses of RAM
  // that run.sh's machine has and that nothing else uses: they lie above
  // the image (checked against `end`) and below the direct-mapped frames
  // the probe touches, are 4 KiB aligned, and each extent is the page count
  // given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables))
  else { return 3 }
  guard
    var kernel = unsafe RvKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 4096),
      physical: kernelTables, sv57: translationSv57),
    var transition = unsafe RvTransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(
        start: transitionBase, count: transitionTablePages * 4096),
      physical: transitionTables, sv57: translationSv57)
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
  // The direct map may not cover the tables that describe it, and a refusal
  // stores nothing: the same extent without the tables is accepted next.
  guard
    !kernel.insertDirectMap(
      virtual: directMapOffset + kernelTables, physical: kernelTables,
      byteCount: directMapEnd - kernelTables)
  else { return 6 }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapEnd - directMapStart)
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
    transition.importKernelHalf(kernel), rvMapEnterTrampoline(into: &transition)
  else { return 8 }
  // A user root with the same kernel half (rv64 has one root per address
  // space) and one page. It is built here, where the template's writer is,
  // and edited live through the direct map once the kernel's tables are in
  // force.
  // Invariant: As for the kernel tables above: RAM of `userTablePages`
  // pages that nothing else uses.
  guard
    let userBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(userTables)),
    var user = unsafe RvUserTranslation(
      backing: UnsafeMutableRawBufferPointer(start: userBase, count: userTablePages * 4096),
      physical: userTables, sv57: translationSv57),
    user.insertDirtyTracked(virtual: userVA, physical: frameA),
    user.insertNapot64KiB(
      virtual: userNapotVA, physical: napotFrame, write: true, execute: false),
    user.usedPages == (translationSv57 ? 5 : 4), user.importKernelHalf(kernel),
    user.finish() != nil
  else { return 12 }
  // A second address space that maps the same address to the other frame,
  // for the ASID switches.
  // Invariant: As above: RAM of `userTablePages` pages that nothing else
  // uses.
  guard
    let secondBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(secondUserTables)),
    var second = unsafe RvUserTranslation(
      backing: UnsafeMutableRawBufferPointer(start: secondBase, count: userTablePages * 4096),
      physical: secondUserTables, sv57: translationSv57),
    second.insert(virtual: userVA, physical: frameB, write: true, execute: false),
    second.importKernelHalf(kernel), second.finish() != nil
  else { return 13 }
  guard let finishedKernel = kernel.finish(), let finishedTransition = transition.finish()
  else { return 9 }

  // Discover ASIDLEN once at the exact state section 6.6 describes: satp is
  // Bare. The production primitive writes the all-ones ASID field into that
  // live word, reads what the hart keeps, restores zero and fences what the
  // trial may have cached; translation is still off here.
  // Invariant: `bootASIDEvidence` is one aligned word of RAM inside the
  // direct-mapped extent and outside every page-table, frame and alias word
  // the probe otherwise writes.
  guard let bootWidth = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(bootASIDEvidence))
  else { return 14 }
  unsafe bootWidth.initialize(to: UInt64(rv64ProbeASIDBits()) + 1)
  guard rv64Satp() == 0 else { return 15 }

  // A refusal must leave translation off: a continuation in the lower half.
  // Invariant: The kernel half built above maps the image, with the
  // continuation executable and the boot stack writable, at `imageOffset`.
  guard
    unsafe !enterRv64KernelTranslation(
      transition: finishedTransition, continuation: highEntry(),
      stackTop: bootStackTop() + imageOffset, argument: 0),
    rv64Satp() == 0
  else { return 10 }
  _ = unsafe enterRv64KernelTranslation(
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

/// Run one live edit of the page-table entry at `entry` (a direct-map
/// address) that translates `virtual` in the user half, in the order
/// `RvLiveEditSequence` gives for a hart without Svvptc. Returns the number
/// of steps, or nil.
func liveEdit(entry: UInt64, virtual: UInt64, new: UInt64, expecting: RvLiveEdit) -> Int? {
  guard let old = read(entry),
    var sequence = RvLiveEditSequence(
      old: old, new: new, virtual: virtual, level: 0, global: false, sv57: translationSv57,
      svvptc: false),
    sequence.edit == expecting
  else { return nil }
  var steps = 0
  while let step = sequence.nextStep() {
    switch step {
    case .store(let value):
      guard tryWrite(entry, value) == 1 else { return nil }
    case .invalidate(.page(let page, let everyASID)):
      // Invariant: The fence names a page of the address space this hart
      // runs and removes cached translations only.
      let done = unsafe everyASID
        ? invalidateRv64GlobalTranslations(va: page, sv57: translationSv57)
        : invalidateRv64Translations(va: page, asid: userASID, sv57: translationSv57)
      guard done, page != 0 else { return nil }
    case .invalidate:
      return nil
    }
    steps += 1
  }
  return steps
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  // Running at the linked address, translated by the transition root.
  guard textStart() >= imageOffset,
    let transitionSatp = rvKernelSatp(rootPhysical: transitionTables, sv57: translationSv57),
    let kernelSatp = rvKernelSatp(rootPhysical: kernelRoot, sv57: translationSv57),
    rv64Satp() == transitionSatp
  else { return 16 }

  // The trampoline's identity mapping is live until it is retired.
  let identity = (trampolineAddress() - imageOffset) & ~4095
  guard read(identity) != nil else { return 17 }
  // A root that is not the live transition root is refused.
  // Invariant: `kernelRoot` is the frozen template the transition root
  // imported; the probe runs wholly in the upper half with Boot.S's
  // upper-half trap vector.
  guard
    unsafe !retireRv64TransitionRoot(
      transitionRoot: transitionTables + 4096, kernelRoot: kernelRoot, sv57: translationSv57),
    rv64Satp() == transitionSatp
  else { return 20 }
  guard unsafe retireRv64TransitionRoot(
    transitionRoot: transitionTables, kernelRoot: kernelRoot, sv57: translationSv57),
    rv64Satp() == kernelSatp, kernelRoot == kernelTables
  else { return 18 }
  guard read(identity) == nil, lastFault() == loadFault else { return 19 }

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
    read(lastWord + 8) == nil, lastFault() == loadFault,
    read(directMapOffset + directMapStart - 8) == nil, lastFault() == loadFault
  else { return 23 }

  // W^X on the walker: text and constants refuse stores, and neither the
  // direct map nor data executes. 0x8067 is `ret`.
  guard tryWrite(textStart(), 0) == 0, lastFault() == storeFault,
    tryWrite(rodataStart(), 0) == 0, lastFault() == storeFault
  else { return 24 }
  let code = directMapOffset + frameA
  guard tryWrite(code, 0x8067) == 1, tryCall(code) == 0, lastFault() == fetchFault
  else { return 25 }
  guard tryCall(dataStart()) == 0, lastFault() == fetchFault else { return 26 }

  // The user root built by `probe_boot`: same kernel half, so the probe
  // keeps running, plus the user page, under an ASID nothing has used.
  // Invariant: `userTables` is the finished user root `probe_boot` built,
  // which imported the frozen kernel template.
  guard unsafe activateRv64UserRoot(rootPhysical: userTables, asid: userASID, sv57: translationSv57),
    rv64Satp() == satpForRoot(rootPhysical: userTables, asid: userASID)
  else { return 28 }

  // The Svnapot translation is exactly sixteen replicated final-level PTEs.
  // Prove that encoding before the walker's accessed/dirty updates, then make
  // every one of the sixteen 4 KiB virtual pages reach its own physical page.
  // The distinct pattern in each page catches an implementation that uses the
  // replicated PTE as one small-page frame number rather than substituting
  // the virtual page number's low bits as Svnapot requires.
  let napotLeaf = rvUserNapot64KiBPage(napotFrame, write: true, execute: false)
  let napotTable = directMapOffset + userTables + userLeafTablePage * 4096
  let napotIndex = rvWalkIndex(userNapotVA, levelFromLeaf: 0, sv57: translationSv57)
  guard napotLeaf != 0, napotIndex & 15 == 0 else { return 36 }
  var napotPage: UInt64 = 0
  while napotPage < 16 {
    guard read(napotTable + (napotIndex + napotPage) * 8) == napotLeaf else { return 36 }
    let pattern = 0x4e41_5000_0000_0000 | napotPage
    let physicalWord = directMapOffset + napotFrame + napotPage * 4096
    let virtualWord = userNapotVA + napotPage * 4096
    guard tryWrite(physicalWord, pattern) == 1, read(virtualWord) == pattern,
      tryWrite(virtualWord, ~pattern) == 1, read(physicalWord) == ~pattern
    else { return 37 }
    napotPage += 1
  }

  // The leaf is in the last table of the allocated walk chain, reached
  // through the direct map.
  let entry = userLeafEntry(userTables)
  let trackedWritable = rvUserDirtyTrackedPage(frameA, sv57: translationSv57)
  guard read(entry) == trackedWritable else { return 29 }

  let markA: UInt64 = 0x4141_4141_4141_4141
  let markB: UInt64 = 0x4242_4242_4242_4242
  guard tryWrite(directMapOffset + frameA, markA) == 1,
    tryWrite(directMapOffset + frameB, markB) == 1,
    read(userVA) == markA, tryWrite(userVA, markA) == 1
  else { return 30 }
  // The walker set dirty in the live entry (accessed was publication
  // state); an edit starts from what the entry holds now.
  guard let touched = read(entry), touched & ~0xc0 == trackedWritable, touched & 0xc0 == 0xc0 else {
    return 35
  }

  // Dirty tracking is the same architectural transition whether Svadu's
  // walker or Svade software performs it. Consume the evidence exactly as
  // the architecture package models it, invalidate the live re-arm, and
  // prove on this walker that a read leaves D clear while a later write
  // dirties the leaf again without a permission fault. The original write
  // above already completing through an A/D-clear leaf is what makes this
  // QEMU image hardware-update evidence; the probe has no Svade fault
  // handler that could have repaired it silently.
  let rearmed = rvDirtyRearmedEntry(touched, level: 0, sv57: translationSv57)
  guard rearmed != 0,
    liveEdit(entry: entry, virtual: userVA, new: rearmed, expecting: .storeThenInvalidate) == 2,
    read(entry) == rearmed, read(userVA) == markA, read(entry) == rearmed,
    tryWrite(userVA, markA) == 1,
    read(entry) == rearmed | 0x80
  else { return 38 }

  // Permission downgrade: one store, then invalidate. The cached writable
  // translation is gone when the sequence ends.
  let writable = rvUserPage(frameA, write: true, execute: false)
  let readOnly = rvUserPage(frameA, write: false, execute: false)
  guard
    liveEdit(entry: entry, virtual: userVA, new: readOnly, expecting: .storeThenInvalidate) == 2,
    read(userVA) == markA, tryWrite(userVA, 0) == 0, lastFault() == storeFault,
    read(directMapOffset + frameA) == markA
  else { return 31 }

  // A different frame: break-before-make, and a fence after the make
  // because this hart may have cached the break. The address reads the new
  // frame afterwards and the old frame is untouched.
  let moved = rvUserPage(frameB, write: true, execute: false)
  guard
    liveEdit(entry: entry, virtual: userVA, new: moved, expecting: .breakBeforeMake) == 4,
    read(userVA) == markB, tryWrite(userVA, ~markB) == 1,
    read(directMapOffset + frameB) == ~markB, read(directMapOffset + frameA) == markA
  else { return 32 }

  // Unmap: store invalid, then invalidate. The address faults afterwards.
  guard
    liveEdit(entry: entry, virtual: userVA, new: 0, expecting: .storeThenInvalidate) == 2,
    read(userVA) == nil, lastFault() == loadFault
  else { return 33 }

  // Map again from invalid: the store, then the fence a hart without
  // Svvptc needs before the address is sure to translate.
  guard
    liveEdit(entry: entry, virtual: userVA, new: writable, expecting: .storeThenInvalidate) == 2,
    read(userVA) == markA
  else { return 34 }
  return asidSwitches(markA: markA, markB: ~markB)
}

/// Section 18.3: two address spaces mapping the same address to different
/// frames are switched under ASIDs of the generation allocator; an edit
/// that was not sent to this hart makes its next switch drop the ASID; then
/// more address spaces than the machine has ASIDs run, which starts a new
/// generation. QEMU drops every translation on a satp write, so what is
/// proved on the walker is the values installed and that each address space
/// reads its own frame, not that a kept translation survives.
func asidSwitches(markA: UInt64, markB: UInt64) -> UInt64 {
  // Finding the width leaves satp as it was and the address space readable.
  let live = rv64Satp()
  let bits = rv64ProbeASIDBits()
  // The width measured at the Bare boot state must be the width measured
  // with translation live: boot admission may probe before the first root is
  // published, while scheduler setup may probe afterwards.
  guard rv64Satp() == live, read(userVA) == markA,
    read(directMapOffset + bootASIDEvidence) == UInt64(bits) + 1
  else { return 40 }

  // The form for a machine without ASIDs: each root is installed under
  // ASID 0 and reads its own frame.
  // Invariant: Both roots were finished by `probe_boot` with the kernel
  // half the probe runs in, mapped globally; the probe is the only hart and
  // runs with interrupts masked.
  guard unsafe !switchRv64UserRootUntagged(rootPhysical: secondUserTables + 1, sv57: translationSv57),
    rv64Satp() == live,
    unsafe switchRv64UserRootUntagged(rootPhysical: secondUserTables, sv57: translationSv57),
    rv64Satp() == satpForRoot(rootPhysical: secondUserTables, asid: 0), read(userVA) == markB,
    unsafe switchRv64UserRootUntagged(rootPhysical: userTables, sv57: translationSv57),
    rv64Satp() == satpForRoot(rootPhysical: userTables, asid: 0), read(userVA) == markA
  else { return 41 }
  guard let capacity = rvASIDCapacity(bits: bits), capacity > 2 else { return 0 }
  noteASIDs()

  let contextCount = capacity + 16
  // Invariant: The direct map maps these frames of RAM, which nothing else
  // uses, read-write at these addresses, each with room for what is put
  // there (the sizes are beside the addresses' declarations). Each is
  // initialized below before use.
  guard
    let processors = unsafe UnsafeMutablePointer<ContextIDProcessorState>(
      bitPattern: UInt(directMapOffset + asidProcessors)),
    let bitmap = unsafe UnsafeMutablePointer<UInt64>(
      bitPattern: UInt(directMapOffset + asidBitmap)),
    let allocator = unsafe UnsafeMutablePointer<ContextIDGenerations>(
      bitPattern: UInt(directMapOffset + asidAllocator)),
    let epochs = unsafe UnsafeMutablePointer<RvTranslationEpoch>(
      bitPattern: UInt(directMapOffset + asidEpochs)),
    let recordWords = unsafe UnsafeMutablePointer<UInt64>(
      bitPattern: UInt(directMapOffset + asidRecordStorage)),
    let record = unsafe UnsafeMutablePointer<RvProcessorASIDs>(
      bitPattern: UInt(directMapOffset + asidRecord)),
    let contexts = unsafe UnsafeMutablePointer<KernelContextID>(
      bitPattern: UInt(directMapOffset + asidContexts))
  else { return 42 }
  unsafe processors.initialize(to: ContextIDProcessorState())
  unsafe epochs.initialize(to: RvTranslationEpoch())
  unsafe (epochs + 1).initialize(to: RvTranslationEpoch())
  var index = 0
  while index < contextCount {
    unsafe (contexts + index).initialize(to: KernelContextID())
    index += 1
  }
  guard
    let made = unsafe ContextIDGenerations(
      bits: UnsafeMutableBufferPointer(
        start: bitmap, count: ContextIDGenerations.bitmapWords(capacity: capacity)),
      processors: processors, processorCount: 1, capacity: capacity,
      firstIdentifier: rvFirstUserASID),
    let madeRecord = unsafe RvProcessorASIDs(
      storage: UnsafeMutableBufferPointer(start: recordWords, count: capacity),
      capacity: capacity)
  else { return 43 }
  unsafe allocator.initialize(to: made)
  unsafe record.initialize(to: madeRecord)

  // Invariant (for every root switch below): as for the untagged switches
  // above, and only this hart edits the roots; each identifier word and
  // epoch is used for one root only; `record` is this hart's; `bits` is
  // what the hart reported. Everything cached under the ASID the live edits
  // above ran with was dropped when the width was found.
  // An allocator sized for another width, and a root satp cannot name, are
  // refused with nothing changed.
  let before = rv64Satp()
  guard
    unsafe !switchRv64UserRoot(
      rootPhysical: userTables, sv57: translationSv57, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, asidBits: bits - 1),
    unsafe !switchRv64UserRoot(
      rootPhysical: userTables + 1, sv57: translationSv57, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, asidBits: bits),
    rv64Satp() == before, unsafe contexts.pointee.assigned() == nil
  else { return 44 }

  // Each address space gets its own ASID in satp[59:44] and reads its own
  // frame; going back to the first one reuses its ASID.
  guard
    unsafe switchRv64UserRoot(
      rootPhysical: userTables, sv57: translationSv57, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, asidBits: bits),
    let firstID = unsafe contexts.pointee.assigned(), firstID.generation == 1,
    firstID.identifier != 0,
    rv64Satp() == satpForRoot(rootPhysical: userTables, asid: firstID.identifier),
    read(userVA) == markA
  else { return 46 }
  guard
    unsafe switchRv64UserRoot(
      rootPhysical: secondUserTables, sv57: translationSv57, context: (contexts + 1).pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: (epochs + 1).pointee,
      processor: &record.pointee, asidBits: bits),
    let secondID = unsafe (contexts + 1).pointee.assigned(), secondID.generation == 1,
    secondID.identifier != 0, secondID.identifier != firstID.identifier,
    rv64Satp() == satpForRoot(rootPhysical: secondUserTables, asid: secondID.identifier),
    read(userVA) == markB
  else { return 47 }
  // This hart has seen both address spaces at their current epochs.
  guard unsafe record.pointee.lastSeen(identifier: firstID.identifier) == epochs.pointee.current(),
    unsafe record.pointee.lastSeen(identifier: secondID.identifier)
      == (epochs + 1).pointee.current()
  else { return 48 }

  // The first address space is edited while this hart runs the second one:
  // the entry is stored through the direct map and the epoch advanced; no
  // invalidation is sent here. The address reads the new frame once the
  // first address space is switched back in, and the record has moved on.
  let entry = userLeafEntry(userTables)
  let moved = rvUserPage(frameB, write: true, execute: false)
  let original = rvUserPage(frameA, write: true, execute: false)
  guard tryWrite(entry, moved) == 1 else { return 49 }
  let edited = unsafe epochs.pointee.advance()
  guard unsafe record.pointee.lastSeen(identifier: firstID.identifier) != edited,
    unsafe switchRv64UserRoot(
      rootPhysical: userTables, sv57: translationSv57, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, asidBits: bits),
    rv64Satp() == satpForRoot(rootPhysical: userTables, asid: firstID.identifier),
    read(userVA) == markB,
    unsafe record.pointee.lastSeen(identifier: firstID.identifier) == edited,
    unsafe allocator.pointee.currentGeneration() == 1
  else { return 50 }
  // The edit is undone while the address space is installed: the hart
  // fences the page itself, under the allocator's ASID, and acknowledges the
  // new epoch, so its next switch to the address space keeps the ASID.
  guard tryWrite(entry, original) == 1,
    unsafe invalidateRv64Translations(va: userVA, asid: firstID.identifier, sv57: translationSv57)
  else { return 51 }
  let restored = unsafe epochs.pointee.advance()
  unsafe record.pointee.acknowledge(
    identifier: firstID.identifier, generation: firstID.generation, epoch: restored)
  guard read(userVA) == markA,
    unsafe record.pointee.lastSeen(identifier: firstID.identifier) == restored
  else { return 52 }

  // Dropping everything the hart cached leaves the kernel half and the
  // user page readable.
  rv64InvalidateLocalContexts()
  guard read(userVA) == markA else { return 53 }

  // More address spaces than ASIDs: every other identifier word is run once
  // on this hart, which exhausts the generation exactly once.
  index = 2
  while index < contextCount {
    _ = unsafe allocator.pointee.assign((contexts + index).pointee, cpu: 0, pause: {})
    index += 1
  }
  guard unsafe allocator.pointee.currentGeneration() == 2,
    let last = unsafe (contexts + (contextCount - 1)).pointee.assigned(), last.generation == 2
  else { return 55 }

  // Both address spaces hold ASIDs of the old generation; each is given a
  // new one, distinct from the other's, and reads its own frame. The record
  // follows the generation.
  guard
    unsafe switchRv64UserRoot(
      rootPhysical: secondUserTables, sv57: translationSv57, context: (contexts + 1).pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: (epochs + 1).pointee,
      processor: &record.pointee, asidBits: bits),
    let secondNew = unsafe (contexts + 1).pointee.assigned(), secondNew.generation == 2,
    rv64Satp() == satpForRoot(rootPhysical: secondUserTables, asid: secondNew.identifier),
    read(userVA) == markB, unsafe record.pointee.generation == 2
  else { return 56 }
  guard
    unsafe switchRv64UserRoot(
      rootPhysical: userTables, sv57: translationSv57, context: contexts.pointee,
      identifiers: allocator.pointee, cpu: 0, epoch: epochs.pointee,
      processor: &record.pointee, asidBits: bits),
    let firstNew = unsafe contexts.pointee.assigned(), firstNew.generation == 2,
    firstNew.identifier != secondNew.identifier, firstNew.identifier != 0,
    secondNew.identifier != 0,
    rv64Satp() == satpForRoot(rootPhysical: userTables, asid: firstNew.identifier),
    read(userVA) == markA
  else { return 57 }
  return 0
}
