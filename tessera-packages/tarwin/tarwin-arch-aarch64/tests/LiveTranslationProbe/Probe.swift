// Runs Tarwin's aarch64 translation code on a hardware page-table walker.
//
// `probe_boot` runs at physical addresses with the MMU off, as section 6.6
// hands the kernel a CPU. It builds the kernel root (image pages, 32 MiB
// direct-map blocks, alias pages) and the transition root with the package's
// table writers and turns translation on. `probe_high` then runs at the
// image's linked upper-half address and checks what the walker makes of
// those tables: the direct map reaches the frames it names, W^X holds, the
// identity map is gone once retired, and live edits of a lower-half root
// take effect exactly when their invalidation completes.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import TarwinArchAarch64

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_trampoline_address") func trampolineAddress() -> UInt64
@_extern(c, "probe_memory_features") func memoryFeatures() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_try_call") func tryCall(_ address: UInt64) -> UInt64
@_extern(c, "probe_last_syndrome") func lastSyndrome() -> UInt64

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000
let aliasBase: UInt64 = 0xffff_a000_0000_0000

// QEMU's virt machine has RAM from 1 GiB; run.sh gives it 128 MiB. The image
// is in the first 32 MiB block with the page tables that the direct map must
// not cover; the other three blocks are direct-mapped.
let kernelTables: UInt64 = 0x4100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x4110_0000
let emptyRoot: UInt64 = 0x4120_0000
let directMapStart: UInt64 = 0x4200_0000
let directMapBytes: UInt64 = 3 * 32 * 1024 * 1024
let userTables: UInt64 = 0x4400_0000
let userTablePages = 8
let frameA: UInt64 = 0x4600_0000
let frameB: UInt64 = 0x4600_4000
let userVA: UInt64 = 0x1_0000_0000

/// Frames given a second, small-page mapping to prove which frame a
/// direct-map address reaches: one in each 32 MiB block.
func aliasFrame(_ index: UInt64) -> UInt64 {
  switch index {
  case 0: return 0x4200_4000
  case 1: return 0x4510_8000
  default: return 0x47ff_c000
  }
}

func configuration() -> ArmEL2TranslationConfiguration? {
  let features = memoryFeatures()
  let bits: UInt8
  switch features & 0xf {
  case 0: bits = 32
  case 1: bits = 36
  case 2: bits = 40
  case 3: bits = 42
  case 4: bits = 44
  case 5: bits = 48
  case 6: bits = 52
  default: return nil
  }
  return ArmEL2TranslationConfiguration(
    physicalAddressBits: bits, asidBits: asidBits(), layout: .direct, machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0))
}

func asidBits() -> UInt8 { (memoryFeatures() >> 4) & 0xf == 2 ? 16 : 8 }

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  // ID_AA64MMFR0_EL1.TGran16 is not consulted: QEMU before 7.1 walks 16 KiB
  // tables without advertising the granule. Section 5's admission check is
  // ArmProcessorFeatures, not this probe; a walker without the granule would
  // read these tables as 4 KiB ones and fail the checks below.
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < 0xffff_0000_0000_0000, text & 16383 == 0, rodata & 16383 == 0,
    data & 16383 == 0, end & 16383 == 0, end <= kernelTables
  else { return 2 }

  // Invariant: With the MMU off these integers are physical addresses of RAM
  // that run.sh's 128 MiB machine has and that nothing else uses: they lie
  // above the image (checked against `end`) and below the direct-mapped
  // frames, are 16 KiB aligned, and each extent is the page count given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables)),
    let emptyBase = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(emptyRoot))
  else { return 3 }
  guard
    var kernel = unsafe ArmKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 16384),
      physical: kernelTables),
    var transition = unsafe ArmTransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(start: transitionBase, count: 4 * 16384),
      physical: transitionTables)
  else { return 3 }
  unsafe emptyBase.initialize(repeating: 0, count: 2048)

  // The image at its linked addresses, W^X: text read-execute, constants
  // read-only, data and stacks read-write.
  var page = text
  while page < end {
    let write = page >= data
    let execute = page < rodata
    guard
      kernel.insert(
        virtual: page + imageOffset, physical: page, write: write, execute: execute)
    else { return 4 }
    page += 16384
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapBytes)
  else { return 5 }
  // The direct map may not cover the tables that describe it.
  guard
    !kernel.insertDirectMap(
      virtual: directMapOffset + 0x4000_0000, physical: 0x4000_0000,
      byteCount: 32 * 1024 * 1024)
  else { return 6 }
  var index: UInt64 = 0
  while index < 3 {
    guard
      kernel.insert(
        virtual: aliasBase + index * 16384, physical: aliasFrame(index), write: true,
        execute: false)
    else { return 7 }
    index += 1
  }
  guard armMapEnableTrampoline(into: &transition) else { return 8 }
  guard let finishedKernel = kernel.finish(), let finishedTransition = transition.finish(),
    let configuration = configuration()
  else { return 9 }

  // M, C and I on; WXN makes any writable mapping non-executable whatever its
  // descriptor says.
  let control = armReadEL2SystemControl() | 1 | (1 << 2) | (1 << 12) | (1 << 19)
  // A refusal must leave the MMU off: a continuation in the lower half.
  guard
    !armEnableTranslation(
      transition: finishedTransition, kernel: finishedKernel, configuration: configuration,
      systemControl: control, continuation: highEntry(), stackTop: bootStackTop() + imageOffset,
      argument: 0),
    armReadEL2SystemControl() & 1 == 0
  else { return 10 }
  _ = armEnableTranslation(
    transition: finishedTransition, kernel: finishedKernel, configuration: configuration,
    systemControl: control, continuation: highEntry() + imageOffset,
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

/// Exception class of the last recovered fault (ESR_EL2.EC) and whether its
/// fault status is a translation or a permission fault.
func lastFault() -> (kind: UInt64, translation: Bool, permission: Bool) {
  let syndrome = lastSyndrome()
  let status = syndrome & 0x3c
  return ((syndrome >> 26) & 0x3f, status == 0x04, status == 0x0c)
}

/// Run one live edit of the level-three entry at `entry` (a direct-map
/// address) that translates `virtual` in the lower half, in the order
/// `ArmLiveEditSequence` gives. Returns the number of steps, or nil.
func liveEdit(entry: UInt64, virtual: UInt64, new: UInt64, expecting: ArmLiveEdit) -> Int? {
  guard let old = read(entry),
    var sequence = ArmLiveEditSequence(
      old: old, new: new, virtual: virtual, level: 3, global: false,
      rangeInstructionsAvailable: false),
    sequence.edit == expecting
  else { return nil }
  var steps = 0
  while let step = sequence.nextStep() {
    switch step {
    case .store(let value):
      guard tryWrite(entry, value) == 1 else { return nil }
    case .invalidate(.pages(let start, let end, let leafOnly)):
      guard
        var plan = ArmTlbiInvalidationPlan(
          startVA: start, endVA: end, asid: 0, asidBits: asidBits(), leafOnly: leafOnly,
          rangeInstructionsAvailable: false),
        armInvalidateStage1Plan(&plan)
      else { return nil }
    case .invalidate:
      return nil
    }
    steps += 1
  }
  return steps
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  // Running at the linked address, translated by the kernel root.
  guard textStart() >= imageOffset, armReadEL2SystemControl() & 1 == 1,
    armReadKernelTranslationRootRegister() == kernelRoot
  else { return 16 }

  // The trampoline's identity mapping is live until it is retired.
  let trampoline = (trampolineAddress() - imageOffset) & ~16383
  guard read(trampoline) != nil else { return 17 }
  guard armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot) else { return 18 }
  guard read(trampoline) == nil, lastFault().translation else { return 19 }
  // A kernel root that is not the live one is refused.
  guard !armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot + 16384) else {
    return 20
  }

  // Each direct-map block reaches the frame its descriptor names: a store
  // through the block is read back through a small-page alias of the frame
  // and the reverse.
  var index: UInt64 = 0
  while index < 3 {
    let frame = aliasFrame(index)
    let direct = directMapOffset + frame + 8 * index
    let alias = aliasBase + index * 16384 + 8 * index
    let pattern = 0x7461_7277_696e_0000 | index
    guard tryWrite(direct, pattern) == 1, read(alias) == pattern,
      tryWrite(alias, ~pattern) == 1, read(direct) == ~pattern
    else { return 21 }
    index += 1
  }
  // The whole extent is mapped, to its last word, and nothing beyond it.
  let lastWord = directMapOffset + directMapStart + directMapBytes - 8
  guard read(lastWord) != nil, read(directMapOffset + directMapStart) != nil,
    read(lastWord + 8) == nil, lastFault().translation,
    read(directMapOffset + directMapStart - 8) == nil, lastFault().translation
  else { return 23 }

  // W^X on the walker: text and constants refuse stores, and neither the
  // direct map nor data executes. 0xd65f03c0 is `ret`.
  guard tryWrite(textStart(), 0) == 0, lastFault().permission,
    tryWrite(rodataStart(), 0) == 0, lastFault().permission
  else { return 24 }
  let code = directMapOffset + frameA
  guard tryWrite(code, 0xd65f_03c0) == 1, tryCall(code) == 0,
    lastFault().kind == 0x21, lastFault().permission
  else { return 25 }
  guard tryCall(dataStart()) == 0, lastFault().kind == 0x21 else { return 26 }

  // A lower-half root whose tables are reached through the direct map.
  // Invariant: The direct map built above maps `userTables` for
  // `userTablePages` pages of RAM nothing else uses, read-write, at this
  // address; the kernel root's own tables are outside it.
  guard
    let userBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(directMapOffset + userTables)),
    var user = unsafe ArmUserTranslation(
      backing: UnsafeMutableRawBufferPointer(start: userBase, count: userTablePages * 16384),
      physical: userTables),
    user.insert(virtual: userVA, physical: frameA, write: true, execute: false),
    user.usedPages == 4
  else { return 27 }
  guard let finishedUser = user.finish(),
    armRetireTransitionRoot(lowerRoot: finishedUser.physical, kernelRoot: kernelRoot)
  else { return 28 }
  // The leaf is entry 0 of the fourth table page (root, level 1, level 2,
  // level 3 in allocation order).
  let entry = directMapOffset + userTables + 3 * 16384
  let writable = armUserPage(frameA, write: true, execute: false, lpa2: false)
  guard read(entry) == writable else { return 29 }

  let markA: UInt64 = 0x4141_4141_4141_4141
  let markB: UInt64 = 0x4242_4242_4242_4242
  guard tryWrite(directMapOffset + frameA, markA) == 1,
    tryWrite(directMapOffset + frameB, markB) == 1,
    read(userVA) == markA, tryWrite(userVA, markA) == 1
  else { return 30 }

  // Permission downgrade: one store, then invalidate. The cached writable
  // translation is gone when the sequence ends.
  let readOnly = armUserPage(frameA, write: false, execute: false, lpa2: false)
  guard
    liveEdit(
      entry: entry, virtual: userVA, new: readOnly,
      expecting: .storeThenInvalidate(leafOnly: true)) == 2,
    read(userVA) == markA, tryWrite(userVA, 0) == 0, lastFault().permission,
    read(directMapOffset + frameA) == markA
  else { return 31 }

  // A different frame: break-before-make. The address reads the new frame
  // afterwards and the old frame is untouched.
  let moved = armUserPage(frameB, write: true, execute: false, lpa2: false)
  guard
    liveEdit(
      entry: entry, virtual: userVA, new: moved,
      expecting: .breakBeforeMake(leafOnly: true)) == 3,
    read(userVA) == markB, tryWrite(userVA, ~markB) == 1,
    read(directMapOffset + frameB) == ~markB, read(directMapOffset + frameA) == markA
  else { return 32 }

  // Unmap: store invalid, then invalidate. The address faults afterwards.
  guard
    liveEdit(
      entry: entry, virtual: userVA, new: 0,
      expecting: .storeThenInvalidate(leafOnly: true)) == 2,
    read(userVA) == nil, lastFault().translation
  else { return 33 }

  // Map again from invalid: a single store, no invalidation.
  guard liveEdit(entry: entry, virtual: userVA, new: writable, expecting: .store) == 1,
    read(userVA) == markA
  else { return 34 }
  return 0
}
