// Runs the tagged kernel heap (Tarwin section 14.3) on a processor that
// enforces memory tags.
//
// `probe_boot` runs at physical addresses with the MMU off, as section 6.6
// hands the kernel a CPU. It builds the kernel root with the architecture
// package's table writers (the image as small pages, a direct map of tagged
// 32 MiB blocks) and turns translation on with the tagged memory attributes
// and translation control. `probe_high` then runs in the upper half: it
// starts kernel tag checking through `armStartKernelHeapTagging`, builds the
// small-object arena and the large-object allocator of TarwinMM over
// direct-map memory with `armHeapTagPlatform`, and makes real accesses
// through the pointers they return. The processor, not the heap, decides
// each one: a live pointer reaches its object, the tag on the memory is the
// pointer's, and a freed pointer takes a synchronous tag check fault at its
// next use.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchAarch64
import TarwinMM
import TarwinMMPorts

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_memory_features") func memoryFeatures() -> UInt64
@_extern(c, "probe_tagging_features") func taggingFeatures() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_last_syndrome") func lastSyndrome() -> UInt64

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000

// QEMU's virt machine has RAM from 1 GiB; run.sh gives it 128 MiB. The image
// is in the first 32 MiB block with the page tables, which the direct map
// must not cover; the other three blocks are direct-mapped, tagged.
let kernelTables: UInt64 = 0x4100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x4110_0000
let emptyRoot: UInt64 = 0x4120_0000
let directMapStart: UInt64 = 0x4200_0000
let directMapBytes: UInt64 = 3 * 32 * 1024 * 1024
/// The heap's memory, all in the direct map.
let arenaStorage: UInt64 = 0x4200_0000
let arenaBytes = 64 * 1024
let arenaSlabs: UInt64 = 0x4300_0000
let arenaSlabCount = 8
let largeMemory: UInt64 = 0x4400_0000
let largeBytes = 1024 * 1024
let largeSlots: UInt64 = 0x4500_0000
let largeSlotCount = 4

/// Memory tagging as section 5 admits it: FEAT_MTE2 or FEAT_MTE3 in
/// ID_AA64PFR1_EL1.MTE.
func features() -> ArmOptionalProcessorFeatures {
  let field = (taggingFeatures() >> 8) & 0xf
  var found = ArmOptionalProcessorFeatures(rawValue: 0)
  if field >= 2 { found.insert(.mte2) }
  if field >= 3 { found.insert(.mte3) }
  return found
}

func configuration() -> ArmEL2TranslationConfiguration? {
  let memory = memoryFeatures()
  let bits: UInt8
  switch memory & 0xf {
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
    physicalAddressBits: bits, asidBits: (memory >> 4) & 0xf == 2 ? 16 : 8, layout: .direct,
    machineWideFeatures: features())
}

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  // run.sh's machine has memory tagging; without it nothing here is proved.
  guard features().contains(.mte2) else { return 1 }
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

  // The image at its linked addresses, W^X and untagged; the direct map
  // tagged, which is where the heap's memory is.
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
      byteCount: directMapBytes, tagged: true)
  else { return 5 }
  guard armMapEnableTrampoline(into: &transition) else { return 8 }
  guard let builtKernel = kernel.finish(), let finishedTransition = transition.finish(),
    let configuration = configuration()
  else { return 9 }

  // M, C and I on; WXN.
  let control = armReadEL2SystemControl() | 1 | (1 << 2) | (1 << 12) | (1 << 19)
  _ = armEnableTranslation(
    transition: finishedTransition, kernel: builtKernel,
    configuration: configuration, systemControl: control,
    continuation: highEntry() + imageOffset, stackTop: bootStackTop() + imageOffset,
    argument: builtKernel.physical)
  return 11
}

/// Read the word at `pointer`, tag and all, or nil when the access faults.
func read(_ pointer: UInt64) -> UInt64? {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) { unsafe tryRead(pointer, $0) }
  return completed == 1 ? value : nil
}

/// Whether the last recovered fault was a synchronous tag check fault taken
/// by the kernel's own access: a data abort from the current exception level
/// (ESR_EL2.EC 0x25) whose fault status is 0b010001.
func lastFaultIsTagCheck() -> Bool {
  let syndrome = lastSyndrome()
  return (syndrome >> 26) & 0x3f == 0x25 && syndrome & 0x3f == 0x11
}

/// A read through `pointer` is refused by the processor's tag check.
func readFaultsOnTag(_ pointer: UInt64) -> Bool {
  read(pointer) == nil && lastFaultIsTagCheck()
}

/// A store through `pointer` is refused by the processor's tag check and
/// leaves the memory as it was.
func writeFaultsOnTag(_ pointer: UInt64, _ value: UInt64) -> Bool {
  tryWrite(pointer, value) == 0 && lastFaultIsTagCheck()
}

func address(_ pointer: UnsafeMutableRawPointer) -> UInt64 { UInt64(UInt(bitPattern: pointer)) }

/// The tag the memory at `pointer` carries, read back from the processor.
func memoryTag(_ pointer: UInt64, offset: UInt64 = 0) -> UInt8? {
  armMTELoadTagGranule(at: (armMTEUntaggedAddress(pointer) + offset) & ~15)
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  guard textStart() >= imageOffset, armReadEL2SystemControl() & 1 == 1,
    armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot)
  else { return 16 }

  // Kernel tag checking, synchronous (section 14.3). Refused without the
  // feature or without a seed; on with both.
  let machine = features()
  guard !armStartKernelHeapTagging(machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0), seed: 0x5eed),
    !armStartKernelHeapTagging(machineWideFeatures: machine, seed: 0),
    armMTEKernelTagCheckMode(of: armReadEL2SystemControl()) == .disabled
  else { return 17 }
  guard armStartKernelHeapTagging(machineWideFeatures: machine, seed: 0x5eed),
    armMTEKernelTagCheckMode(of: armReadEL2SystemControl()) == .synchronous,
    kernelHeapTagPolicy(memoryTaggingOnEveryProcessor: machine.contains(.mte2)) == .synchronousMTE
  else { return 18 }

  // The direct map is tagged memory whose tags start at zero: a pointer
  // carrying another tag is refused, and the untagged address, which is what
  // the heap itself uses, is not checked.
  let untouched = directMapOffset + arenaStorage + UInt64(arenaBytes)
  guard let forged = armMTETaggedAddress(untouched, tag: 5), memoryTag(untouched) == 0,
    tryWrite(untouched, 0x11) == 1, read(untouched) == 0x11, readFaultsOnTag(forged),
    writeFaultsOnTag(forged, 0x22), read(untouched) == 0x11
  else { return 19 }

  // Invariant: The direct map built by `probe_boot` maps these extents of
  // RAM read-write at these addresses, nothing else uses them, and each is
  // as long as the count given; the slab and slot records are initialized
  // here before the heap takes them.
  guard
    let storage = unsafe UnsafeMutableRawPointer(bitPattern: UInt(directMapOffset + arenaStorage)),
    let slabBase = unsafe UnsafeMutablePointer<HeapSlab>(bitPattern: UInt(directMapOffset + arenaSlabs)),
    let largeBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(directMapOffset + largeMemory)),
    let slotBase = unsafe UnsafeMutablePointer<LargeAllocationSlot>(
      bitPattern: UInt(directMapOffset + largeSlots))
  else { return 20 }
  unsafe slabBase.initialize(repeating: HeapSlab(), count: arenaSlabCount)
  unsafe slotBase.initialize(repeating: LargeAllocationSlot(), count: largeSlotCount)
  let tags = armHeapTagPlatform()

  // The small-object arena.
  guard
    var arena = unsafe HeapArena(
      storage: UnsafeMutableRawBufferPointer(start: storage, count: arenaBytes),
      metadata: UnsafeMutableBufferPointer(start: slabBase, count: arenaSlabCount),
      policy: .synchronousMTE, tags: tags),
    arena.provision(typeID: 77, sizeClass: 64, slots: 8),
    let first = unsafe arena.allocate(size: 48, alignment: 16, typeID: 77),
    let second = unsafe arena.allocate(size: 48, alignment: 16, typeID: 77)
  else { return 21 }
  let a = address(first)
  let b = address(second)
  let plainA = armMTEUntaggedAddress(a)
  // A pointer the heap returns is checked (its tag is not the kernel half's
  // match-all tag), and its memory carries its tag on every granule.
  guard a != plainA, b != armMTEUntaggedAddress(b), armMTETagOf(a) != 15, armMTETagOf(b) != 15,
    memoryTag(a) == armMTETagOf(a), memoryTag(a, offset: 48) == armMTETagOf(a),
    memoryTag(b) == armMTETagOf(b), memoryTag(b, offset: 48) == armMTETagOf(b)
  else { return 22 }
  // The processor lets the pointer reach all of its object, zero-filled.
  guard read(a) == 0, read(a + 56) == 0, tryWrite(a, 0xa1) == 1, tryWrite(a + 56, 0xa2) == 1,
    read(a) == 0xa1, read(a + 56) == 0xa2, tryWrite(b, 0xb1) == 1, read(b) == 0xb1
  else { return 23 }
  // The same address under any other tag is refused, for a read and a store.
  guard let wrong = armMTETaggedAddress(a, tag: armMTETagOf(a) ^ 1), readFaultsOnTag(wrong),
    writeFaultsOnTag(wrong, 0xdead), read(a) == 0xa1
  else { return 24 }
  // One object's pointer does not reach the other object, unless the two
  // random tags happen to be equal.
  if armMTETagOf(a) != armMTETagOf(b) {
    let reach = armMTEUntaggedAddress(b) &- plainA
    guard readFaultsOnTag(a &+ reach), writeFaultsOnTag(a &+ reach, 0xdead), read(b) == 0xb1
    else { return 25 }
  }

  // Freed: the next use of the pointer faults, before the slot is reused.
  guard unsafe arena.free(first), readFaultsOnTag(a), writeFaultsOnTag(a, 0xdead),
    let retagged = memoryTag(a), retagged != armMTETagOf(a), retagged != 15,
    memoryTag(a, offset: 48) == retagged, read(plainA) == 0, read(b) == 0xb1
  else { return 26 }
  // A second free through the stale pointer is refused by the heap too.
  guard unsafe !arena.free(first) else { return 27 }
  // Reused: the new pointer carries the tag stored at the free and works;
  // the stale one still faults.
  guard let again = unsafe arena.allocate(size: 48, alignment: 16, typeID: 77),
    armMTEUntaggedAddress(address(again)) == plainA, armMTETagOf(address(again)) == retagged,
    read(address(again)) == 0, tryWrite(address(again), 0xa3) == 1, read(address(again)) == 0xa3,
    readFaultsOnTag(a), read(b) == 0xb1
  else { return 28 }
  // Many generations of one slot: every pointer works while it is live, and
  // none of the earlier ones ever does again right after its free.
  var live = address(again)
  var round = 0
  while round < 64 {
    // Invariant: `live` is the pointer the arena returned for the slot and
    // has not been freed.
    guard let pointer = unsafe UnsafeMutableRawPointer(bitPattern: UInt(live)),
      unsafe arena.free(pointer), readFaultsOnTag(live),
      let next = unsafe arena.allocate(size: 48, alignment: 16, typeID: 77),
      armMTETagOf(address(next)) != armMTETagOf(live), armMTETagOf(address(next)) != 15,
      tryWrite(address(next), UInt64(round)) == 1, read(address(next)) == UInt64(round)
    else { return 29 }
    live = address(next)
    round += 1
  }

  // The large-object allocator: an individually guarded payload.
  let largeSize = 65537
  guard
    var large = unsafe LargeObjectAllocator(
      memory: UnsafeMutableRawBufferPointer(start: largeBase, count: largeBytes),
      slots: UnsafeMutableBufferPointer(start: slotBase, count: largeSlotCount),
      pageSize: 16384, policy: .synchronousMTE, tags: tags),
    let payload = unsafe large.allocate(size: largeSize, alignment: 16384, typeID: 91)
  else { return 30 }
  let p = address(payload)
  let plainP = armMTEUntaggedAddress(p)
  let lastWord = UInt64(largeSize - 1) & ~7
  // Tagged from its first granule to the end of its last page, and not
  // before it.
  guard p != plainP, armMTETagOf(p) != 15, memoryTag(p) == armMTETagOf(p),
    memoryTag(p, offset: lastWord) == armMTETagOf(p),
    memoryTag(p, offset: 5 * 16384 - 16) == armMTETagOf(p), memoryTag(plainP - 16) == 0
  else { return 31 }
  guard read(p) == 0, read(p + lastWord) == 0, tryWrite(p, 0xc1) == 1, tryWrite(p + lastWord, 0xc2) == 1,
    read(p) == 0xc1, read(p + lastWord) == 0xc2, readFaultsOnTag(p &- 16)
  else { return 32 }
  guard unsafe large.free(payload), readFaultsOnTag(p), readFaultsOnTag(p + lastWord),
    writeFaultsOnTag(p, 0xdead), let retaggedPayload = memoryTag(p),
    retaggedPayload != armMTETagOf(p), retaggedPayload != 15,
    memoryTag(p, offset: lastWord) == retaggedPayload
  else { return 33 }
  guard let payloadAgain = unsafe large.allocate(size: largeSize, alignment: 16384, typeID: 91),
    armMTEUntaggedAddress(address(payloadAgain)) == plainP,
    armMTETagOf(address(payloadAgain)) == retaggedPayload,
    read(address(payloadAgain)) == 0, read(address(payloadAgain) + lastWord) == 0,
    tryWrite(address(payloadAgain), 0xc3) == 1, readFaultsOnTag(p)
  else { return 34 }
  return 0
}
