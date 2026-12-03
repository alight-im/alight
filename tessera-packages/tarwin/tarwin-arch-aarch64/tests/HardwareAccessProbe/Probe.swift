// Runs Tarwin's aarch64 hardware access-flag update on a hardware walker.
//
// FEAT_HAFDBS lets the page-table walker set a descriptor's access flag
// itself instead of raising the access-flag fault software aging would
// otherwise answer. The probe builds the kernel root, the direct map and
// the transition root with the package's own table writers exactly as the
// live-translation probe does, but the translation configuration carries
// the machine-wide hardware-access evidence when ID_AA64MMFR1_EL1.HAFDBS
// reports it. Running translated in the upper half it then proves, on
// QEMU's walker:
//
//   - TCR_EL2 bit 39 (HA) is set and bit 40 (HD) is clear: the composition
//     programs exactly the access-flag contract and never the dirty-state
//     contract no descriptor encoding here admits;
//   - a valid user leaf whose access flag software then cleared in memory,
//     followed by the exact invalidation, is read without a fault, and the
//     descriptor in memory afterwards carries the access flag the walker
//     itself set;
//   - before that access the cleared flag stays clear in memory: the update
//     is access-driven, not speculative;
//   - a write access raises the same update.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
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
@_extern(c, "probe_last_syndrome") func lastSyndrome() -> UInt64
@_extern(c, "probe_set_pan") func setPAN(_ value: UInt64)
@_extern(c, "tarwin_aarch64_read_id_registers") func readIDRegisters(_ out: UInt64)

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000

// QEMU's virt machine has RAM from 1 GiB; run.sh gives it 128 MiB. The image
// is in the first 32 MiB block with the page tables that the direct map must
// not cover; the other three blocks are direct-mapped.
let kernelTables: UInt64 = 0x4100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x4110_0000
let emptyRoot: UInt64 = 0x4120_0000
/// Seventeen quadwords of identification-register readout, scratch RAM.
let idRegisters: UInt64 = 0x4120_4000
let directMapStart: UInt64 = 0x4200_0000
let directMapBytes: UInt64 = 3 * 32 * 1024 * 1024
let userTables: UInt64 = 0x4400_0000
let userTablePages = 8
let frameA: UInt64 = 0x4600_0000
let frameB: UInt64 = 0x4600_4000
/// Two adjacent pages of one lower-half root: the control at `userVA` keeps
/// its access flag; the evidence at `userVA2` has it cleared in memory.
let userVA: UInt64 = 0x1_0000_0000
let userVA2: UInt64 = 0x1_0000_4000
/// Where the finished kernel root is kept across the MMU enable.
let keptKernelRoot: UInt64 = 0x4700_0000

func configuration(hardwareAccess: Bool) -> ArmEL2TranslationConfiguration? {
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
  var optional = ArmOptionalProcessorFeatures(rawValue: 0)
  if hardwareAccess { optional.insert(.hardwareAccessFlag) }
  return ArmEL2TranslationConfiguration(
    physicalAddressBits: bits, asidBits: asidBits(), layout: .direct,
    machineWideFeatures: optional)
}

func asidBits() -> UInt8 { (memoryFeatures() >> 4) & 0xf == 2 ? 16 : 8 }

/// ID_AA64MMFR1_EL1, read through the package's own register primitive into
/// scratch RAM; valid only before translation is enabled, while physical
/// addresses reach RAM directly.
func mmfr1() -> UInt64 {
  readIDRegisters(idRegisters)
  guard let base = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(idRegisters))
  else { return 0 }
  return unsafe base[7]
}

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  // The machine this probe runs on must advertise the feature under test:
  // -cpu max implements FEAT_HAFDBS, so its absence is a harness failure,
  // not a machine the probe supports.
  guard mmfr1() & 0xf != 0 else { return 2 }
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < 0xffff_0000_0000_0000, text & 16383 == 0, rodata & 16383 == 0,
    data & 16383 == 0, end & 16383 == 0, end <= kernelTables
  else { return 3 }

  // Invariant: With the MMU off these integers are physical addresses of RAM
  // that run.sh's 128 MiB machine has and that nothing else uses: they lie
  // above the image (checked against `end`) and below the direct-mapped
  // frames, are 16 KiB aligned, and each extent is the page count given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables)),
    let emptyBase = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(emptyRoot))
  else { return 4 }
  guard
    var kernel = unsafe ArmKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 16384),
      physical: kernelTables),
    var transition = unsafe ArmTransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(start: transitionBase, count: 4 * 16384),
      physical: transitionTables)
  else { return 4 }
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
    else { return 5 }
    page += 16384
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapBytes)
  else { return 6 }
  guard armMapEnableTrampoline(into: &transition) else { return 7 }
  guard let builtKernel = kernel.finish(), let finishedTransition = transition.finish(),
    let configuration = configuration(hardwareAccess: true)
  else { return 8 }
  guard
    let keptRoot = unsafe UnsafeMutablePointer<ArmFinishedKernelRoot>(
      bitPattern: UInt(keptKernelRoot))
  else { return 8 }
  unsafe keptRoot.initialize(to: builtKernel)
  let finishedKernel = unsafe keptRoot

  // M, C and I on; WXN makes any writable mapping non-executable whatever its
  // descriptor says.
  let control = armReadEL2SystemControl() | 1 | (1 << 2) | (1 << 12) | (1 << 19)
  // A refusal must leave the MMU off: a continuation in the lower half.
  guard
    !armEnableTranslation(
      transition: finishedTransition, kernel: unsafe finishedKernel.pointee,
      configuration: configuration, systemControl: control, continuation: highEntry(),
      stackTop: bootStackTop() + imageOffset, argument: 0),
    armReadEL2SystemControl() & 1 == 0
  else { return 9 }
  _ = armEnableTranslation(
    transition: finishedTransition, kernel: unsafe finishedKernel.pointee,
    configuration: configuration, systemControl: control,
    continuation: highEntry() + imageOffset, stackTop: bootStackTop() + imageOffset,
    argument: unsafe finishedKernel.pointee.physical)
  return 10
}

/// Read `address`, or nil when the access faults.
func read(_ address: UInt64) -> UInt64? {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) { unsafe tryRead(address, $0) }
  return completed == 1 ? value : nil
}

/// Read `address` from the lower half at EL2, which PSTATE.PAN forbids while
/// it is set.
func readUser(_ address: UInt64) -> UInt64? {
  setPAN(0)
  let value = read(address)
  setPAN(1)
  return value
}

/// Write the lower half at EL2 under the same PAN discipline.
func writeUser(_ address: UInt64, _ value: UInt64) -> Bool {
  setPAN(0)
  let completed = tryWrite(address, value)
  setPAN(1)
  return completed == 1
}

/// Invalidate exactly the page at `virtual` in the lower half so the walker
/// re-reads its descriptor.
func invalidateUserPage(_ virtual: UInt64) -> Bool {
  guard
    var plan = ArmTlbiInvalidationPlan(
      startVA: virtual, endVA: virtual + 16384, asid: 0, asidBits: asidBits(), leafOnly: true,
      rangeInstructionsAvailable: false)
  else { return false }
  return armInvalidateStage1Plan(&plan)
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  // Running at the linked address, translated by the kernel root.
  guard textStart() >= imageOffset, armReadEL2SystemControl() & 1 == 1,
    armReadKernelTranslationRootRegister() == kernelRoot
  else { return 16 }
  guard armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot) else { return 17 }

  // The live control register carries exactly the access-flag contract the
  // configuration admitted: HA set because the machine-wide evidence exists,
  // HD clear because no descriptor encoding here admits dirty-state update.
  let tcr = armReadEL2TranslationControl()
  guard tcr & ArmHardwareTranslationControl.accessFlagBit != 0,
    tcr & ArmHardwareTranslationControl.dirtyStateBit == 0
  else { return 18 }

  // A lower-half root whose tables are reached through the direct map,
  // mapping the control page and the evidence page to their own frames.
  // Invariant: The direct map built in probeBoot maps `userTables` for
  // `userTablePages` pages of RAM nothing else uses, read-write, at this
  // address; the kernel root's own tables are outside it.
  guard
    let userBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(directMapOffset + userTables)),
    var user = unsafe ArmUserTranslation(
      backing: UnsafeMutableRawBufferPointer(start: userBase, count: userTablePages * 16384),
      physical: userTables),
    user.insert(virtual: userVA, physical: frameA, write: true, execute: false),
    user.insert(virtual: userVA2, physical: frameB, write: true, execute: false),
    user.usedPages == 4
  else { return 19 }
  guard let finishedUser = user.finish(),
    armRetireTransitionRoot(lowerRoot: finishedUser.physical, kernelRoot: kernelRoot)
  else { return 20 }

  // The leaves are entries 0 and 1 of the fourth table page (root, level 1,
  // level 2, level 3 in allocation order; both addresses share one 32 MiB
  // level-two span).
  let entryA = directMapOffset + userTables + 3 * 16384
  let entryB = entryA + 8
  let leafA = armUserPage(frameA, write: true, execute: false, lpa2: false)
  let leafB = armUserPage(frameB, write: true, execute: false, lpa2: false)
  guard leafA != 0, leafB != 0, read(entryA) == leafA, read(entryB) == leafB else { return 21 }

  let markA: UInt64 = 0x4141_4141_4141_4141
  let markB: UInt64 = 0x4242_4242_4242_4242
  guard tryWrite(directMapOffset + frameA, markA) == 1,
    tryWrite(directMapOffset + frameB, markB) == 1
  else { return 22 }

  // Control: the untouched leaf already carries the access flag software
  // set at insertion, and the control page reads its frame.
  guard leafA & 0x400 != 0, readUser(userVA) == markA else { return 23 }

  // Clear the evidence leaf's access flag in memory, exactly what an aging
  // scan does, then invalidate so the walker must re-read the descriptor.
  let accessFlag = UInt64(1) << 10
  guard tryWrite(entryB, leafB & ~accessFlag) == 1, invalidateUserPage(userVA2) else { return 24 }

  // Before any access the flag stays clear: hardware does not update the
  // descriptor speculatively.
  guard read(entryB) == leafB & ~accessFlag else { return 25 }

  // One read through the walker completes without a fault and answers the
  // frame's data.
  guard readUser(userVA2) == markB else { return 26 }

  // The descriptor in memory now carries the access flag the walker itself
  // set, every other bit exactly as software left it.
  guard read(entryB) == leafB else { return 27 }

  // The same update follows a write access: clear the flag once more,
  // invalidate, write through the walker, and the memory image of the leaf
  // is whole again.
  guard tryWrite(entryB, leafB & ~accessFlag) == 1, invalidateUserPage(userVA2),
    read(entryB) == leafB & ~accessFlag
  else { return 28 }
  guard writeUser(userVA2, ~markB), read(entryB) == leafB,
    read(directMapOffset + frameB) == ~markB
  else { return 29 }
  return 0
}
