// Runs Tarwin's rv64 translation code on a hardware page-table walker.
//
// `probe_boot` runs at physical addresses with satp = 0, as section 6.6
// hands the kernel a hart. It builds the kernel root (image pages, a direct
// map of 2 MiB and 1 GiB leaves, alias pages) and the transition root with
// the package's table writers and enters the kernel's tables. `probe_high`
// then runs at the image's linked upper-half address and checks what the
// walker makes of those tables: the direct map reaches the frames it names,
// W^X holds, the identity map is gone once retired, and live edits of a
// user root take effect exactly when their invalidation completes.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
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
@_extern(c, "probe_last_fault") func lastFault() -> UInt64

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000
let aliasBase: UInt64 = 0xffff_a000_0000_0000

// run.sh gives the machine 2 GiB of RAM from 0x8000_0000. The image is in
// the first 16 MiB; the tables the direct map must not cover follow it. The
// direct map runs from 32 MiB into RAM to its end: 2 MiB leaves up to
// 0xc000_0000, then one 1 GiB leaf.
let kernelTables: UInt64 = 0x8100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x8110_0000
let transitionTablePages = 8
let directMapStart: UInt64 = 0x8200_0000
let directMapEnd: UInt64 = 0x1_0000_0000
let userTables: UInt64 = 0x8400_0000
let userTablePages = 8
let frameA: UInt64 = 0x8600_0000
let frameB: UInt64 = 0x8600_1000
let userVA: UInt64 = 0x1_0000_0000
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
      physical: kernelTables),
    var transition = unsafe RvTransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(
        start: transitionBase, count: transitionTablePages * 4096),
      physical: transitionTables)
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
      physical: userTables),
    user.insert(virtual: userVA, physical: frameA, write: true, execute: false),
    user.usedPages == 4, user.importKernelHalf(kernel), user.finish() != nil
  else { return 12 }
  guard let finishedKernel = kernel.finish(), let finishedTransition = transition.finish()
  else { return 9 }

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
      old: old, new: new, virtual: virtual, level: 0, global: false, sv57: false,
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
        ? invalidateRv64GlobalTranslations(va: page)
        : invalidateRv64Translations(va: page, asid: userASID)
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
    let transitionSatp = rvKernelSatp(rootPhysical: transitionTables, sv57: false),
    let kernelSatp = rvKernelSatp(rootPhysical: kernelRoot, sv57: false),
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
      transitionRoot: transitionTables + 4096, kernelRoot: kernelRoot),
    rv64Satp() == transitionSatp
  else { return 20 }
  guard unsafe retireRv64TransitionRoot(transitionRoot: transitionTables, kernelRoot: kernelRoot),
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
  guard unsafe activateRv64UserRoot(rootPhysical: userTables, asid: userASID),
    rv64Satp() == Rv64Satp.sv48(rootPhysical: userTables, asid: userASID)
  else { return 28 }
  // The leaf is entry 0 of the fourth table page (root and three levels in
  // allocation order), reached through the direct map.
  let entry = directMapOffset + userTables + 3 * 4096
  let writable = rvUserPage(frameA, write: true, execute: false)
  guard read(entry) == writable else { return 29 }

  let markA: UInt64 = 0x4141_4141_4141_4141
  let markB: UInt64 = 0x4242_4242_4242_4242
  guard tryWrite(directMapOffset + frameA, markA) == 1,
    tryWrite(directMapOffset + frameB, markB) == 1,
    read(userVA) == markA, tryWrite(userVA, markA) == 1
  else { return 30 }
  // The walker set accessed and dirty in the live entry; an edit starts
  // from what the entry holds now.
  guard let touched = read(entry), touched & ~0xc0 == writable, touched & 0xc0 == 0xc0 else {
    return 35
  }

  // Permission downgrade: one store, then invalidate. The cached writable
  // translation is gone when the sequence ends.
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
  return 0
}
