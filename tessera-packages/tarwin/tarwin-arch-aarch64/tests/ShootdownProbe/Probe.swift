// Section 18.3 on two CPUs: "TLB invalidation uses broadcast instructions
// where the architecture has them (`tlbi … is` on aarch64)".
//
// CPU 0 builds the kernel root and one lower-half root with the package's
// table writers, turns translation on and starts CPU 1 through PSCI and
// `tarwin_aarch64_secondary_entry`; CPU 1 turns translation on over the same
// roots. Both then run the same address space, under the one ASID the
// generation allocator gives it. CPU 0 edits live leaf entries with
// `ArmLiveEditSequence` and `armInvalidateStage1Plan`; after each sequence
// CPU 1, which holds the old translation in its TLB, is asked what the
// address reads or whether it faults.
//
// The control makes the result mean something: the same edit followed by an
// invalidation on CPU 0 alone leaves CPU 1 reading through the old
// translation. A walker that kept no stale entry would fail the control, not
// pass the probe.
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
@_extern(c, "probe_secondary_stack_top_address") func secondaryStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_secondary_high_entry_address") func secondaryHighEntry() -> UInt64
@_extern(c, "probe_secondary_entry_address") func secondaryEntryAddress() -> UInt64
@_extern(c, "probe_handoff_address") func handoffAddress() -> UInt64
@_extern(c, "probe_keys_address") func keysAddress() -> UInt64
@_extern(c, "probe_memory_features") func memoryFeatures() -> UInt64
@_extern(c, "probe_instruction_features") func instructionFeatures() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_last_syndrome") func lastSyndrome() -> UInt64
@_extern(c, "probe_set_pan") func setPAN(_ value: UInt64)
@_extern(c, "probe_set_cpu_block") func setCPUBlock(_ index: UInt64)
@_extern(c, "probe_word_load") func wordLoad(_ index: UInt64) -> UInt64
@_extern(c, "probe_word_store") func wordStore(_ index: UInt64, _ value: UInt64)
@_extern(c, "probe_local_invalidate") func localInvalidate(_ operand: UInt64)
@_extern(c, "probe_relax") func relax()
@_extern(c, "tarwin_psci_smc")
func firmwareCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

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
let directMapStart: UInt64 = 0x4200_0000
let directMapBytes: UInt64 = 3 * 32 * 1024 * 1024
let userTables: UInt64 = 0x4400_0000
let userTablePages = 8
/// Four data frames: the two user pages start on A and C and are moved to B
/// and D.
let frameA: UInt64 = 0x4600_0000
let frameB: UInt64 = 0x4600_4000
let frameC: UInt64 = 0x4600_8000
let frameD: UInt64 = 0x4600_c000
let userVA: UInt64 = 0x1_0000_0000
let pageBytes: UInt64 = 16384
/// What both CPUs need of the tables, kept in frames of the direct map
/// (addressed physically while a CPU's MMU is off): the finished roots and
/// the ASID allocator's storage.
let keptKernelRoot: UInt64 = 0x4700_0000
let keptTransitionRoot: UInt64 = 0x4700_1000
let keptUserRoot: UInt64 = 0x4700_2000
let asidProcessors: UInt64 = 0x4700_4000
let asidBitmap: UInt64 = 0x4700_8000
let asidAllocator: UInt64 = 0x4701_0000
let asidContext: UInt64 = 0x4701_4000

let markA: UInt64 = 0x4141_4141_4141_4141
let markB: UInt64 = 0x4242_4242_4242_4242
let markC: UInt64 = 0x4343_4343_4343_4343
let markD: UInt64 = 0x4444_4444_4444_4444

let secondaryContext: UInt64 = 0x53
let patience: UInt64 = 400_000_000

// The words the CPUs talk through (Boot.S `probe_words`). CPU 0 stores an
// argument and then a command, `sequence << 8 | operation`; CPU 1 stores a
// value and then a reply, `sequence << 8 | status`.
let commandWord: UInt64 = 0
let argumentWord: UInt64 = 1
let replyWord: UInt64 = 2
let valueWord: UInt64 = 3

enum Operation: UInt64 {
  /// Run the user address space on CPU 1; the value is its TTBR0_EL2.
  case enter = 1
  /// Read the user address in the argument; the value is what it holds.
  case read = 2
  /// Store at the user address in the argument.
  case write = 3
}
let completed: UInt64 = 1
/// The access faulted; the value is the syndrome.
let faulted: UInt64 = 2
let refused: UInt64 = 3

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
    physicalAddressBits: bits, asidBits: asidBits(), layout: .direct,
    machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0))
}

func asidBits() -> UInt8 { (memoryFeatures() >> 4) & 0xf == 2 ? 16 : 8 }
/// FEAT_TLBIRANGE: ID_AA64ISAR0_EL1.TLB is 2.
func rangeInstructions() -> Bool { (instructionFeatures() >> 56) & 0xf >= 2 }

/// M, C and I on; WXN makes any writable mapping non-executable whatever its
/// descriptor says.
func systemControl() -> UInt64 {
  armReadEL2SystemControl() | 1 | (1 << 2) | (1 << 12) | (1 << 19)
}

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < 0xffff_0000_0000_0000, text & 16383 == 0, rodata & 16383 == 0,
    data & 16383 == 0, end & 16383 == 0, end <= kernelTables
  else { return 2 }

  // Invariant: With the MMU off these integers are physical addresses of RAM
  // that run.sh's 128 MiB machine has and that nothing else uses: they lie
  // above the image (checked against `end`), are 16 KiB aligned (the kept
  // roots 4 KiB, more than either type needs), and each extent is the page
  // count given. CPU 1 is not running yet.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables)),
    let emptyBase = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(emptyRoot)),
    let keptKernel = unsafe UnsafeMutablePointer<ArmFinishedKernelRoot>(
      bitPattern: UInt(keptKernelRoot)),
    let keptTransition = unsafe UnsafeMutablePointer<ArmFinishedTransitionRoot>(
      bitPattern: UInt(keptTransitionRoot))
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
    guard
      kernel.insert(
        virtual: page + imageOffset, physical: page, write: page >= data, execute: page < rodata)
    else { return 4 }
    page += 16384
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapBytes)
  else { return 5 }
  guard armMapEnableTrampoline(into: &transition) else { return 8 }
  guard let builtKernel = kernel.finish(), let builtTransition = transition.finish(),
    let configuration = configuration()
  else { return 9 }
  // Both roots are needed again: by this CPU in the upper half and by CPU 1
  // when it turns its own translation on.
  unsafe keptKernel.initialize(to: builtKernel)
  unsafe keptTransition.initialize(to: builtTransition)

  _ = unsafe armEnableTranslation(
    transition: keptTransition.pointee, kernel: keptKernel.pointee,
    configuration: configuration, systemControl: systemControl(),
    continuation: highEntry() + imageOffset, stackTop: bootStackTop() + imageOffset,
    argument: keptKernel.pointee.physical)
  return 11
}

/// CPU 1, at physical addresses with the MMU off, from
/// `tarwin_aarch64_secondary_entry`: the same roots CPU 0 runs on.
@_cdecl("probe_secondary_boot")
public func probeSecondaryBoot(_ context: UInt64, _ mpidr: UInt64, _ handoff: UInt64) -> UInt64 {
  guard context == secondaryContext, mpidr & 0xff_ffff == 1, handoff == handoffAddress(),
    let configuration = configuration()
  else { return 0x60 }
  // Invariant: CPU 0 initialized both roots at these physical addresses
  // before it started this CPU, and nothing writes them afterwards.
  guard
    let keptKernel = unsafe UnsafeMutablePointer<ArmFinishedKernelRoot>(
      bitPattern: UInt(keptKernelRoot)),
    let keptTransition = unsafe UnsafeMutablePointer<ArmFinishedTransitionRoot>(
      bitPattern: UInt(keptTransitionRoot))
  else { return 0x61 }
  _ = unsafe armEnableTranslation(
    transition: keptTransition.pointee, kernel: keptKernel.pointee,
    configuration: configuration, systemControl: systemControl(),
    continuation: secondaryHighEntry() + imageOffset,
    stackTop: secondaryStackTop() + imageOffset, argument: keptKernel.pointee.physical)
  return 0x62
}

/// Read `address`, or nil when the access faults.
func read(_ address: UInt64) -> UInt64? {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) { unsafe tryRead(address, $0) }
  return completed == 1 ? value : nil
}

/// Read a user address from EL2, which PSTATE.PAN forbids while it is set.
func readUser(_ address: UInt64) -> UInt64? {
  setPAN(0)
  let value = read(address)
  setPAN(1)
  return value
}

/// The state both CPUs share, at its direct-map addresses.
struct Shared {
  let host: UnsafeMutablePointer<ArmFinishedKernelRoot>
  let user: UnsafeMutablePointer<ArmFinishedUserRoot>
  let processors: UnsafeMutablePointer<ContextIDProcessorState>
  let bitmap: UnsafeMutablePointer<UInt64>
  let allocator: UnsafeMutablePointer<ContextIDGenerations>
  let context: UnsafeMutablePointer<KernelContextID>

  init?() {
    // Invariant: The direct map maps these frames of RAM, which nothing
    // else uses, read-write at these addresses on both CPUs: one root each,
    // two CPU states, the bitmap words `bitmapWords` asks for (at most 2048,
    // 16 KiB), the allocator and one identifier word. CPU 0 initializes
    // each before it starts CPU 1 or sends it a command that reads them.
    guard
      let host = unsafe UnsafeMutablePointer<ArmFinishedKernelRoot>(
        bitPattern: UInt(directMapOffset + keptKernelRoot)),
      let user = unsafe UnsafeMutablePointer<ArmFinishedUserRoot>(
        bitPattern: UInt(directMapOffset + keptUserRoot)),
      let processors = unsafe UnsafeMutablePointer<ContextIDProcessorState>(
        bitPattern: UInt(directMapOffset + asidProcessors)),
      let bitmap = unsafe UnsafeMutablePointer<UInt64>(
        bitPattern: UInt(directMapOffset + asidBitmap)),
      let allocator = unsafe UnsafeMutablePointer<ContextIDGenerations>(
        bitPattern: UInt(directMapOffset + asidAllocator)),
      let context = unsafe UnsafeMutablePointer<KernelContextID>(
        bitPattern: UInt(directMapOffset + asidContext))
    else { return nil }
    unsafe self.host = host
    unsafe self.user = user
    unsafe self.processors = processors
    unsafe self.bitmap = bitmap
    unsafe self.allocator = allocator
    unsafe self.context = context
  }

  /// Run the user address space on the calling CPU, the scheduler's way.
  func enter(cpu: Int, configuration: ArmEL2TranslationConfiguration) -> Bool {
    // Invariant: both roots are finished; the calling CPU has interrupts
    // masked, PAN set and its per-CPU block in TPIDR_EL1; the identifier
    // word belongs to this one root; `cpu` is the caller's own index.
    unsafe switchArmUserRoot(
      user.pointee, host: host.pointee, context: context.pointee,
      identifiers: allocator.pointee, cpu: cpu, asidBits: asidBits(),
      configuration: configuration)
  }
}

/// CPU 1 in the upper half: serve CPU 0's commands until the machine exits.
@_cdecl("probe_secondary_high")
public func probeSecondaryHigh(_ kernelRoot: UInt64) -> UInt64 {
  setCPUBlock(1)
  guard armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot),
    let shared = Shared(), let configuration = configuration()
  else { return 0x63 }
  setPAN(1)
  var seen: UInt64 = 0
  while true {
    let command = wordLoad(commandWord)
    guard command != seen else {
      relax()
      continue
    }
    seen = command
    let argument = wordLoad(argumentWord)
    var status = refused
    var value: UInt64 = 0
    switch Operation(rawValue: command & 0xff) {
    case .enter:
      if shared.enter(cpu: 1, configuration: configuration) {
        status = completed
        value = armReadUserTranslationRootRegister()
      }
    case .read:
      if let word = readUser(argument) {
        status = completed
        value = word
      } else {
        status = faulted
        value = lastSyndrome()
      }
    case .write:
      setPAN(0)
      let stored = tryWrite(argument, wordLoad(valueWord))
      setPAN(1)
      if stored == 1 {
        status = completed
      } else {
        status = faulted
        value = lastSyndrome()
      }
    case nil:
      break
    }
    wordStore(valueWord, value)
    wordStore(replyWord, (command & ~0xff) | status)
  }
}

/// What CPU 1 answered.
enum Answer: Equatable {
  case value(UInt64)
  case translationFault
  case permissionFault
  case other
}

var sequence: UInt64 = 0

/// Have CPU 1 perform `operation` and wait for its answer.
func ask(_ operation: Operation, _ argument: UInt64 = 0, storing: UInt64 = 0) -> Answer {
  sequence += 1
  wordStore(argumentWord, argument)
  wordStore(valueWord, storing)
  wordStore(commandWord, sequence << 8 | operation.rawValue)
  var waited: UInt64 = 0
  while wordLoad(replyWord) >> 8 != sequence {
    guard waited < patience else { return .other }
    waited += 1
    relax()
  }
  let value = wordLoad(valueWord)
  switch wordLoad(replyWord) & 0xff {
  case completed: return .value(value)
  case faulted:
    // A data abort from the current exception level, by fault status.
    guard (value >> 26) & 0x3f == 0x25 else { return .other }
    switch value & 0x3c {
    case 0x04: return .translationFault
    case 0x0c: return .permissionFault
    default: return .other
    }
  default: return .other
  }
}

/// Start CPU 1. Tarwin's `ArmPSCIClient` admits PSCI 1.1 or later; where the
/// emulator's firmware is older (QEMU before 7.0 implements PSCI 0.2) the
/// harness makes the same call, whose number and result PSCI 0.2 already
/// defines, through the package's conduit. Power control is how the probe
/// gets a second CPU, not what it proves.
func startSecondary(entry: UInt64, handoff: UInt64) -> Bool {
  if let firmware = ArmPSCIClient() {
    return firmware.startCPU(affinity: 1, bootAffinity: 0, physicalEntry: entry, context: handoff)
  }
  return firmwareCall(0xc400_0003, 1, entry, handoff) == 0
}

/// The broadcast invalidation of `[start, end)` for `asid`, as the package
/// performs it.
func broadcast(start: UInt64, end: UInt64, asid: UInt16, leafOnly: Bool, range: Bool) -> Bool {
  guard
    var plan = ArmTlbiInvalidationPlan(
      startVA: start, endVA: end, asid: asid, asidBits: asidBits(), leafOnly: leafOnly,
      rangeInstructionsAvailable: range)
  else { return false }
  return armInvalidateStage1Plan(&plan)
}

/// Run one live edit of the level-three entry at `entry` (a direct-map
/// address) that translates `virtual`, in the order `ArmLiveEditSequence`
/// gives. Returns the number of steps, or nil.
func liveEdit(
  entry: UInt64, virtual: UInt64, new: UInt64, asid: UInt16, expecting: ArmLiveEdit
) -> Int? {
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
      guard broadcast(start: start, end: end, asid: asid, leafOnly: leafOnly, range: false)
      else { return nil }
    case .invalidate:
      return nil
    }
    steps += 1
  }
  return steps
}

/// The control: store `new` in the entry and drop the old translation from
/// this CPU only.
func editLocally(entry: UInt64, virtual: UInt64, new: UInt64, asid: UInt16) -> Bool {
  guard tryWrite(entry, new) == 1,
    let operand = armTlbiOperandForASIDWidth(
      .vale1is, va: virtual, asid: asid, asidBits: asidBits())
  else { return false }
  localInvalidate(operand)
  return true
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  setCPUBlock(0)
  guard textStart() >= imageOffset, armReadEL2SystemControl() & 1 == 1,
    armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot),
    let shared = Shared(), let configuration = configuration(),
    let capacity = armASIDCapacity(bits: asidBits())
  else { return 16 }

  // One address space of two pages, on frames A and C.
  let second = userVA + pageBytes
  // Invariant: The direct map maps `userTables` for `userTablePages` pages
  // of RAM nothing else uses, read-write, at this address.
  guard
    let userBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(directMapOffset + userTables)),
    var user = unsafe ArmUserTranslation(
      backing: UnsafeMutableRawBufferPointer(start: userBase, count: userTablePages * 16384),
      physical: userTables),
    user.insert(virtual: userVA, physical: frameA, write: true, execute: false),
    user.insert(virtual: second, physical: frameC, write: true, execute: false),
    user.usedPages == 4, let finishedUser = user.finish()
  else { return 17 }
  unsafe shared.user.initialize(to: finishedUser)
  // The leaves are entries 0 and 1 of the fourth table page (root, level 1,
  // level 2, level 3 in allocation order).
  let entry = directMapOffset + userTables + 3 * 16384
  let secondEntry = entry + 8
  let onA = armUserPage(frameA, write: true, execute: false, lpa2: false)
  let onB = armUserPage(frameB, write: true, execute: false, lpa2: false)
  let onC = armUserPage(frameC, write: true, execute: false, lpa2: false)
  let onD = armUserPage(frameD, write: true, execute: false, lpa2: false)
  guard read(entry) == onA, read(secondEntry) == onC,
    tryWrite(directMapOffset + frameA, markA) == 1,
    tryWrite(directMapOffset + frameB, markB) == 1,
    tryWrite(directMapOffset + frameC, markC) == 1,
    tryWrite(directMapOffset + frameD, markD) == 1
  else { return 18 }

  // The machine's ASID allocator, for two CPUs. ASID 0 stays with the
  // untagged roots installed before this point.
  unsafe shared.processors.initialize(to: ContextIDProcessorState())
  unsafe (shared.processors + 1).initialize(to: ContextIDProcessorState())
  unsafe shared.context.initialize(to: KernelContextID())
  guard
    let made = unsafe ContextIDGenerations(
      bits: UnsafeMutableBufferPointer(
        start: shared.bitmap, count: ContextIDGenerations.bitmapWords(capacity: capacity)),
      processors: shared.processors, processorCount: 2, capacity: capacity, firstIdentifier: 1)
  else { return 19 }
  unsafe shared.allocator.initialize(to: made)

  // Start CPU 1. Its handoff names physical addresses; the image is linked
  // `imageOffset` above where it is loaded.
  let handoff = handoffAddress()
  let stack = secondaryStackTop() - imageOffset
  let keys = keysAddress() - imageOffset
  guard
    ArmSecondaryEntryLayout.validate(
      handoffPhysical: handoff - imageOffset, stackTopPhysical: stack, keysPhysical: keys,
      format: .bits48),
    tryWrite(handoff + UInt64(ArmSecondaryEntryLayout.stackTop), stack) == 1,
    tryWrite(handoff + UInt64(ArmSecondaryEntryLayout.context), secondaryContext) == 1,
    tryWrite(handoff + UInt64(ArmSecondaryEntryLayout.keys), keys) == 1,
    tryWrite(handoff + UInt64(ArmSecondaryEntryLayout.reserved1), 0) == 1,
    startSecondary(entry: secondaryEntryAddress() - imageOffset, handoff: handoff - imageOffset)
  else { return 20 }

  // Both CPUs run the address space: one identifier word, so one ASID, in
  // TTBR0_EL2[63:48] of each.
  setPAN(1)
  guard shared.enter(cpu: 0, configuration: configuration),
    let identifier = unsafe shared.context.pointee.assigned(), identifier.identifier != 0
  else { return 21 }
  let asid = identifier.identifier
  let tagged = unsafe shared.user.pointee.physical | UInt64(asid) << 48
  guard armReadUserTranslationRootRegister() == tagged else { return 22 }
  guard ask(.enter) == .value(tagged) else { return 23 }
  guard unsafe shared.allocator.pointee.currentGeneration() == 1 else { return 24 }

  // Both CPUs hold both translations.
  guard readUser(userVA) == markA, readUser(second) == markC,
    ask(.read, userVA) == .value(markA), ask(.read, second) == .value(markC)
  else { return 25 }

  // 1. A different frame, by break-before-make with the package's broadcast
  // invalidation: CPU 1 reads the new frame as soon as the sequence ends.
  guard
    liveEdit(
      entry: entry, virtual: userVA, new: onB, asid: asid,
      expecting: .breakBeforeMake(leafOnly: true)) == 3
  else { return 32 }
  guard ask(.read, userVA) == .value(markB), readUser(userVA) == markB else { return 33 }

  // 2. The control. The same kind of edit, invalidated on this CPU alone:
  // this CPU reads the new frame, CPU 1 still reads the old one.
  guard editLocally(entry: entry, virtual: userVA, new: onA, asid: asid),
    readUser(userVA) == markA
  else { return 34 }
  guard ask(.read, userVA) == .value(markB) else { return 35 }
  // The broadcast alone then brings CPU 1 to the entry as stored.
  guard
    broadcast(start: userVA, end: second, asid: asid, leafOnly: true, range: false),
    ask(.read, userVA) == .value(markA)
  else { return 36 }

  // 3. Two pages at once: the range form where the machine has it, single
  // pages otherwise. Both go stale on CPU 1 first.
  let range = rangeInstructions()
  // CPU 1 holds both translations before the edits: an earlier invalidation
  // may have dropped more than the page it named, which is allowed.
  guard ask(.read, userVA) == .value(markA), ask(.read, second) == .value(markC)
  else { return 40 }
  guard editLocally(entry: entry, virtual: userVA, new: onB, asid: asid),
    editLocally(entry: secondEntry, virtual: second, new: onD, asid: asid),
    readUser(userVA) == markB, readUser(second) == markD,
    ask(.read, userVA) == .value(markA), ask(.read, second) == .value(markC)
  else { return 37 }
  if range {
    // The plan really is one range instruction for both pages.
    guard
      var plan = ArmTlbiInvalidationPlan(
        startVA: userVA, endVA: second + pageBytes, asid: asid, asidBits: asidBits(),
        leafOnly: true, rangeInstructionsAvailable: true),
      case .range(.rvale1is, userVA, 2, _, _, _) = plan.nextStep(), plan.isFinished
    else { return 38 }
  }
  guard
    broadcast(start: userVA, end: second + pageBytes, asid: asid, leafOnly: true, range: range),
    ask(.read, userVA) == .value(markB), ask(.read, second) == .value(markD)
  else { return 39 }

  // 4. Permission downgrade. CPU 1 stores through the page, so it holds a
  // writable translation; after the sequence its store faults on
  // permission and the frame keeps what it held.
  let readOnly = armUserPage(frameB, write: false, execute: false, lpa2: false)
  guard ask(.write, userVA, storing: ~markB) == .value(0) else { return 48 }
  guard
    liveEdit(
      entry: entry, virtual: userVA, new: readOnly, asid: asid,
      expecting: .storeThenInvalidate(leafOnly: true)) == 2
  else { return 49 }
  guard ask(.write, userVA, storing: markB) == .permissionFault,
    ask(.read, userVA) == .value(~markB), read(directMapOffset + frameB) == ~markB
  else { return 50 }

  // 5. Unmap: CPU 1 takes a translation fault afterwards.
  guard
    liveEdit(
      entry: secondEntry, virtual: second, new: 0, asid: asid,
      expecting: .storeThenInvalidate(leafOnly: true)) == 2
  else { return 51 }
  guard ask(.read, second) == .translationFault, readUser(second) == nil else { return 52 }

  // 6. Map again from invalid: a single store and no invalidation, since no
  // CPU can hold a translation of an invalid entry.
  guard
    liveEdit(entry: secondEntry, virtual: second, new: onC, asid: asid, expecting: .store) == 1,
    ask(.read, second) == .value(markC)
  else { return 53 }
  return 0
}
