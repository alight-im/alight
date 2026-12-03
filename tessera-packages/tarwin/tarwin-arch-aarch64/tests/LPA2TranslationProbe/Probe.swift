// Runs Tarwin's FEAT_LPA2 translation regime on a hardware page-table walker
// (Tarwin sections 13.1 and 13.2, decision AA-059).
//
// `probe_boot` runs at physical addresses with the MMU off. It builds, in
// the 52-bit descriptor format, a kernel root with the image, one 64 GiB
// level-one direct-map block at the bottom of the 2^52 kernel half and a
// small-page alias, a lower-half root, and the transition root, and turns
// translation on with TCR_EL2.DS set. `probe_high` then checks what the
// walker makes of them:
//
//   - addresses below 0xffff_0000_0000_0000 translate, which only a 52-bit
//     kernel half has, and the address just below the half does not;
//   - the level-one entry is a block of 64 GiB reaching the frames it names;
//   - a leaf in the 48-bit format, whose bits [9:8] are a shareability
//     field, does not reach its frame, because the walker reads those bits
//     as output address bits [51:50]; the 52-bit-format leaf does;
//   - a range invalidation starting off a 64 KiB boundary removes exactly
//     the stale translations of the range.
//
// QEMU's virt machine has no RAM at or above 2^48, so output-address bits
// [51:48] and a root above 2^48 are covered by the package's host tests.
//
// A nonzero return is a failure number, printed by the harness as two
// letters ('a' is 0): the high and low four bits of the number. 1 ("ab")
// means the CPU has no FEAT_LPA2 for the 16 KiB granule.
import KCore
import TarwinArchAarch64

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_memory_features") func memoryFeatures() -> UInt64
@_extern(c, "probe_instruction_features") func instructionFeatures() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_try_call") func tryCall(_ address: UInt64) -> UInt64
@_extern(c, "probe_last_syndrome") func lastSyndrome() -> UInt64
@_extern(c, "probe_set_pan") func setPAN(_ value: UInt64)

let format = ArmDescriptorFormat.bits52
/// The image keeps its linked addresses in the top 2^47.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// The direct map starts at the bottom of the 2^52 kernel half.
let wideBase: UInt64 = 0xfff0_0000_0000_0000
let block = armBlock64GiBSize
/// A small-page alias in another root entry of the wide half.
let aliasVA: UInt64 = wideBase + (1 << 49) + 0x4000

// run.sh's machine has RAM from 1 GiB to 66 GiB. The image and the kernel
// and transition tables are in the first 64 GiB, which the direct map does
// not cover; everything the upper half reaches through the direct map is in
// the second.
let kernelTables: UInt64 = 0x4100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x4110_0000
let userTables: UInt64 = block + 0x0100_0000
let userTablePages = 8
let nearFrame: UInt64 = block + 0x8000
/// 896 MiB into the block: beyond any 32 MiB block of the same entry.
let farFrame: UInt64 = block + 0x3800_0000
let controlFrame: UInt64 = block + 0x0300_0000
func frameA(_ index: UInt64) -> UInt64 { block + 0x0200_0000 + index * 16384 }
func frameB(_ index: UInt64) -> UInt64 { block + 0x0210_0000 + index * 16384 }

/// Six user pages starting one page above a 64 KiB boundary.
let userPages: UInt64 = 6
func userVA(_ index: UInt64) -> UInt64 { 0x1_0000_0000 + (1 + index) * 16384 }
let controlVA: UInt64 = 0x1_0010_0000

let nearMark: UInt64 = 0x51a7_0000_0000_0001
let farMark: UInt64 = 0x0fa5_0000_0000_0002
let controlMark: UInt64 = 0xc0de_0000_0000_0003
func markA(_ index: UInt64) -> UInt64 { 0xa000_0000_0000_0000 | index }
func markB(_ index: UInt64) -> UInt64 { 0xb000_0000_0000_0000 | index }

func asidBits() -> UInt8 { (memoryFeatures() >> 4) & 0xf == 2 ? 16 : 8 }

/// Direct-map address of the user root's leaf cell for `va`: the fourth
/// table page (root, level one, level two, level three in allocation order).
func userLeafCell(_ va: UInt64) -> UInt64 {
  wideBase + userTables + 3 * 16384 + armWalkIndex(va, level: 3) * 8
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
  // ID_AA64MMFR0_EL1.TGran16 of 2 is the 16 KiB granule with 52-bit
  // addresses: FEAT_LPA2 at stage one.
  var machine = ArmOptionalProcessorFeatures(rawValue: 0)
  if (features >> 20) & 0xf == 2 { machine.insert(.lpa2Stage1) }
  return ArmEL2TranslationConfiguration(
    physicalAddressBits: bits, asidBits: asidBits(), layout: .direct,
    machineWideFeatures: machine, format: format)
}

/// Store `value` at physical address `pa` while the MMU is off.
func storePhysical(_ pa: UInt64, _ value: UInt64) -> Bool {
  // Invariant: With the MMU off `pa` is the address of a word of RAM that
  // run.sh's machine has and nothing else uses.
  guard let cell = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(pa)) else { return false }
  unsafe cell.pointee = value
  return true
}

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  guard let configuration = configuration() else { return 1 }
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < 0xffff_0000_0000_0000, text & 16383 == 0, rodata & 16383 == 0,
    data & 16383 == 0, end & 16383 == 0, end <= kernelTables
  else { return 2 }

  // Invariant: With the MMU off these integers are physical addresses of RAM
  // that run.sh's machine has and that nothing else uses: they lie above the
  // image (checked against `end`), are 16 KiB aligned, and each extent is
  // the page count given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables)),
    let userBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(userTables))
  else { return 3 }
  guard
    var kernel = unsafe ArmKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 16384),
      physical: kernelTables, format: format),
    var transition = unsafe ArmTransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(start: transitionBase, count: 4 * 16384),
      physical: transitionTables, format: format),
    var user = unsafe ArmUserTranslation(
      backing: UnsafeMutableRawBufferPointer(start: userBase, count: userTablePages * 16384),
      physical: userTables, format: format)
  else { return 3 }

  var page = text
  while page < end {
    guard
      kernel.insert(
        virtual: page + imageOffset, physical: page, write: page >= data, execute: page < rodata)
    else { return 4 }
    page += 16384
  }
  // The first 64 GiB hold this root's tables and are refused; the second
  // is one level-one block.
  guard !kernel.insertDirectMap64GiB(virtual: wideBase, physical: 0, byteCount: block),
    kernel.insertDirectMap64GiB(virtual: wideBase + block, physical: block, byteCount: block),
    kernel.mapsDirectMapBlock64GiB(wideBase + block, physical: block)
  else { return 5 }
  guard kernel.insert(virtual: aliasVA, physical: farFrame, write: true, execute: false)
  else { return 6 }

  var index: UInt64 = 0
  while index < userPages {
    guard user.insert(virtual: userVA(index), physical: frameA(index), write: true, execute: false),
      storePhysical(frameA(index), markA(index)), storePhysical(frameB(index), markB(index))
    else { return 7 }
    index += 1
  }
  guard user.insert(virtual: controlVA, physical: controlFrame, write: true, execute: false),
    user.usedPages == 4,
    storePhysical(controlFrame, controlMark), storePhysical(nearFrame, nearMark),
    storePhysical(farFrame, farMark)
  else { return 7 }

  guard armMapEnableTrampoline(into: &transition) else { return 8 }
  guard let finishedKernel = kernel.finish(), let finishedTransition = transition.finish(),
    let finishedUser = user.finish(), finishedUser.format == format
  else { return 9 }

  let control = armReadEL2SystemControl() | 1 | (1 << 2) | (1 << 12) | (1 << 19)
  // Tables of one format are refused by a regime of the other.
  let narrow = ArmEL2TranslationConfiguration(
    physicalAddressBits: 48, asidBits: asidBits(), layout: .direct,
    machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0))
  guard let narrow,
    !armEnableTranslation(
      transition: finishedTransition, kernel: finishedKernel, configuration: narrow,
      systemControl: control, continuation: highEntry() + imageOffset,
      stackTop: bootStackTop() + imageOffset, argument: 0),
    armReadEL2SystemControl() & 1 == 0
  else { return 10 }
  _ = armEnableTranslation(
    transition: finishedTransition, kernel: finishedKernel, configuration: configuration,
    systemControl: control, continuation: highEntry() + imageOffset,
    stackTop: bootStackTop() + imageOffset, argument: 0)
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

/// True when the last recovered fault was a translation fault.
func lastWasTranslationFault() -> Bool { lastSyndrome() & 0x3c == 0x04 }

/// Invalidate the lower-half pages [start, end) the way the regime's plan
/// says. Returns (single steps before the first range step, range steps),
/// or nil when the plan or an instruction is refused.
func invalidate(_ start: UInt64, _ end: UInt64, ranges: Bool) -> (leading: Int, ranges: Int)? {
  guard
    var counting = ArmTlbiInvalidationPlan(
      startVA: start, endVA: end, asid: 0, asidBits: asidBits(), leafOnly: true,
      rangeInstructionsAvailable: ranges, format: format)
  else { return nil }
  var plan = counting
  var leading = 0
  var rangeSteps = 0
  while let step = counting.nextStep() {
    switch step {
    case .single: if rangeSteps == 0 { leading += 1 }
    case .range: rangeSteps += 1
    }
  }
  guard armInvalidateStage1Plan(&plan) else { return nil }
  return (leading, rangeSteps)
}

/// Replace the lower-half leaf of `va` break-before-make.
func replaceLeaf(_ va: UInt64, with leaf: UInt64) -> Bool {
  let cell = userLeafCell(va)
  return tryWrite(cell, 0) == 1 && invalidate(va, va + 16384, ranges: false) != nil
    && tryWrite(cell, leaf) == 1
}

@_cdecl("probe_high")
public func probeHigh(_ argument: UInt64) -> UInt64 {
  guard textStart() >= imageOffset, armReadEL2SystemControl() & 1 == 1,
    armReadKernelTranslationRootRegister() == kernelTables
  else { return 16 }
  // The lower half becomes the user root, under ASID 0.
  guard armRetireTransitionRoot(lowerRoot: userTables, kernelRoot: kernelTables) else { return 17 }

  // A 52-bit kernel half: these addresses are below 0xffff_0000_0000_0000.
  // The one level-one entry reaches frames 32 KiB and 896 MiB into its
  // 64 GiB.
  guard read(wideBase + nearFrame) == nearMark, read(wideBase + farFrame) == farMark
  else { return 18 }
  // The block and a small page of another root entry reach the same frame.
  guard read(aliasVA) == farMark, tryWrite(aliasVA, ~farMark) == 1,
    read(wideBase + farFrame) == ~farMark, tryWrite(wideBase + farFrame, farMark) == 1,
    read(aliasVA) == farMark
  else { return 19 }
  // The whole 64 GiB extent is one mapping and nothing around it is: the
  // block's last word translates (to RAM the machine does not have, which
  // is not a translation fault), the entries beside it do not.
  guard read(wideBase + 2 * block) == nil, lastWasTranslationFault(),
    read(wideBase + block - 8) == nil, lastWasTranslationFault(),
    read(wideBase - 8) == nil, lastWasTranslationFault()
  else { return 20 }
  if read(wideBase + 2 * block - 8) == nil, lastWasTranslationFault() { return 21 }
  // The direct map is data: stores complete, calls do not. 0xd65f03c0 is
  // `ret`.
  let code = wideBase + frameB(7)
  guard tryWrite(code, 0xd65f_03c0) == 1, tryCall(code) == 0, lastSyndrome() >> 26 == 0x21,
    lastSyndrome() & 0x3c == 0x0c
  else { return 22 }

  // The user root's 52-bit-format leaves reach their frames.
  setPAN(0)
  var index: UInt64 = 0
  while index < userPages {
    let leaf = armUserPage(frameA(index), write: true, execute: false, lpa2: true)
    guard read(userLeafCell(userVA(index))) == leaf, read(userVA(index)) == markA(index)
    else { return 23 }
    index += 1
  }
  guard read(controlVA) == controlMark else { return 24 }

  // The same frame named by a 48-bit-format leaf: its shareability bits
  // [9:8] are output address bits [51:50] to this walker, so the access
  // goes elsewhere and never reads the frame.
  let wide = armUserPage(controlFrame, write: true, execute: false, lpa2: true)
  let narrow = armUserPage(controlFrame, write: true, execute: false, lpa2: false)
  guard narrow != wide, replaceLeaf(controlVA, with: narrow) else { return 25 }
  if read(controlVA) == controlMark { return 26 }
  guard replaceLeaf(controlVA, with: wide), read(controlVA) == controlMark else { return 27 }

  // Move all six pages to other frames. Each is read first so its
  // translation is cached; the stores alone leave the cached translations
  // in place, and the plan's instructions remove them.
  index = 0
  while index < userPages {
    guard read(userVA(index)) == markA(index) else { return 28 }
    index += 1
  }
  index = 0
  while index < userPages {
    let moved = armUserPage(frameB(index), write: true, execute: false, lpa2: true)
    guard tryWrite(userLeafCell(userVA(index)), moved) == 1 else { return 28 }
    index += 1
  }
  index = 0
  while index < userPages {
    guard read(userVA(index)) == markA(index) else { return 29 }
    index += 1
  }
  // FEAT_TLBIRANGE: ID_AA64ISAR0_EL1.TLB of 2.
  let ranges = (instructionFeatures() >> 56) & 0xf == 2
  guard let steps = invalidate(userVA(0), userVA(userPages), ranges: ranges) else { return 30 }
  // The range starts one page above a 64 KiB boundary: three single pages
  // reach the next boundary before any range instruction.
  if ranges { guard steps.leading == 3, steps.ranges >= 1 else { return 31 } }
  index = 0
  while index < userPages {
    guard read(userVA(index)) == markB(index) else { return 32 }
    index += 1
  }
  return 0
}
