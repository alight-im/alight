// Runs a user address space whose translations TarwinMM maintains (Tarwin
// section 13) on a processor with translation on.
//
// `probe_boot` runs at physical addresses with the MMU off, as section 6.6
// hands the kernel a CPU, builds the kernel root (the image as small pages
// and a direct map) and turns translation on. `probe_high` then runs in the
// upper half. It builds a `MemoryObjectSpace` and a `UserAddressSpace` over
// direct-map memory and a `UserTranslations` whose tables are frames of a
// buddy leaf, read and written through the direct map by
// `DirectMapTableMemory` and invalidated by `ArmUserInvalidator`, and
// installs the root in TTBR0. A few instructions then run at EL0. Every
// fault they take is decoded by `armMemoryFault`, answered by
// `handlePageFault` and settled into the tables, as a trap handler does,
// and the instruction is run again. What the probe asserts is what EL0
// observes: the values its loads return, which accesses fault, and that an
// access the tables stopped allowing faults although the processor had the
// translation cached.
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
@_extern(c, "probe_isar0") func instructionFeatures() -> UInt64
@_extern(c, "probe_translation_control") func translationControl() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_last_syndrome") func lastSyndrome() -> UInt64
@_extern(c, "probe_last_fault_address") func lastFaultAddress() -> UInt64
@_extern(c, "probe_last_fault_link") func lastFaultLink() -> UInt64
@_extern(c, "probe_user_enter") func userEnter(_ frame: UnsafeMutablePointer<UInt64>)

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000

// QEMU's virt machine has RAM from 1 GiB; run.sh gives it 128 MiB. The image
// is in the first 32 MiB block with the kernel's page tables, which the
// direct map does not cover; the other three blocks are direct-mapped.
let kernelTables: UInt64 = 0x4100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x4110_0000
let emptyRoot: UInt64 = 0x4120_0000
let directMapStart: UInt64 = 0x4200_0000
let directMapBytes: UInt64 = 3 * 32 * 1024 * 1024
let directMapEnd: UInt64 = directMapStart + directMapBytes

let pageSize = 16384
let page = UInt64(pageSize)
/// The bookkeeping records of the object space and the address space.
let recordMemory: UInt64 = 0x4200_0000
/// The frames user memory is made of, from a 2 MiB boundary: the object
/// space places the frames of an extent a large translation can cover
/// together, and that placement is physical only if frame zero is aligned.
let frameCount = 384
let extentPages = 128
let frameMemory: UInt64 = 0x4400_0000
/// The buddy leaf the user address space's table pages come from.
let tableArena: UInt64 = 0x4600_0000

let asid: UInt16 = 1

func asidBits() -> UInt8 { (memoryFeatures() >> 4) & 0xf == 2 ? 16 : 8 }

/// FEAT_TLBIRANGE, from ID_AA64ISAR0_EL1.TLB, is the one optional feature
/// the probe uses.
func features() -> ArmOptionalProcessorFeatures {
  var found = ArmOptionalProcessorFeatures(rawValue: 0)
  if (instructionFeatures() >> 56) & 0xf >= 2 { found.insert(.tlbiRange) }
  return found
}

func configuration() -> ArmEL2TranslationConfiguration? {
  let bits: UInt8
  switch memoryFeatures() & 0xf {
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

  var imagePage = text
  while imagePage < end {
    guard
      kernel.insert(
        virtual: imagePage + imageOffset, physical: imagePage, write: imagePage >= data,
        execute: imagePage < rodata)
    else { return 4 }
    imagePage += 16384
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapBytes, tagged: false)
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

/// Hands out the record memory, zero-filled, in order.
struct Carver {
  var next = directMapOffset + recordMemory
  let end = directMapOffset + frameMemory

  mutating func take<T>(_ type: T.Type, count: Int, repeating value: T)
    -> UnsafeMutableBufferPointer<T>?
  {
    let alignment = UInt64(MemoryLayout<T>.alignment)
    let start = (next + alignment - 1) & ~(alignment - 1)
    let bytes = UInt64(MemoryLayout<T>.stride * count)
    guard bytes <= end - start else { return nil }
    // Invariant: `start ..< start + bytes` is direct-mapped RAM below the
    // user frames that this carver has not handed out before, aligned for
    // `T`; it is initialized here before anything reads it.
    guard let base = unsafe UnsafeMutablePointer<T>(bitPattern: UInt(start)) else { return nil }
    unsafe base.initialize(repeating: value, count: count)
    next = start + bytes
    return unsafe UnsafeMutableBufferPointer(start: base, count: count)
  }
}

typealias Tables = DirectMapTableMemory<PageArena, DirectMapEntryWriter, ArmUserInvalidator>
typealias Translations = UserTranslations<Aarch64TranslationFormat>

/// What a fault needs besides the address space: the compressor's and the
/// swap's working memory.
struct FaultMemory {
  let scratch: UnsafeMutableBufferPointer<UInt8>
  let secondScratch: UnsafeMutableBufferPointer<UInt8>
  let nonce: UnsafeMutableBufferPointer<UInt8>
  let key: UnsafeMutableBufferPointer<UInt8>
  let swapSlots: UnsafeMutableBufferPointer<SwapSlot>
  /// The EL0 register frame of Boot.S.
  let frame: UnsafeMutableBufferPointer<UInt64>
}

/// Answer one memory fault the way the trap handler does.
func answer(
  _ fault: ArmMemoryFault, _ user: borrowing UserAddressSpace,
  _ objects: borrowing MemoryObjectSpace, _ translations: inout Translations,
  _ tables: inout Tables, _ pool: inout CompressedSegment, _ working: FaultMemory
) -> PageFaultDisposition {
  guard let access = PageFaultAccess(rawValue: fault.access.rawValue),
    let origin = PageFaultOrigin(rawValue: fault.origin.rawValue),
    let cause = PageFaultCause(rawValue: fault.cause.rawValue),
    let key = unsafe BootSwapKey(key: working.key)
  else { return .tablesRefused }
  var ledger = unsafe SwapLedger(slots: working.swapSlots)
  let outcome = unsafe user.handlePageFault(
    PageFault(address: fault.address, access: access, origin: origin, cause: cause),
    space: objects, frameScratch: working.scratch, compressedPool: &pool, ledger: &ledger,
    key: key, swapInput: { _ in nil }, compressedScratch: working.secondScratch,
    nonceScratch: working.nonce)
  return translations.settle(outcome, objects: objects, memory: &tables)
}

/// How a run at EL0 ended: with its system call (`stopped` nil), `value`
/// being what it loaded, or at a fault that was not resolved.
struct UserRun {
  var faults = 0
  var value: UInt64 = 0
  var stopped: PageFaultDisposition? = nil
  /// The run ended in something that is neither.
  var broken = false

  func returned(_ expected: UInt64, faults count: Int) -> Bool {
    !broken && stopped == nil && value == expected && faults == count
  }
  func returned(_ expected: UInt64, faultsAtLeast count: Int) -> Bool {
    !broken && stopped == nil && value == expected && faults >= count
  }
}

/// Run the program at `entry` at EL0 with `address` and `value` in its
/// first two registers, answering its faults, until it makes its system
/// call or takes a fault that is not resolved.
func run(
  entry: UInt64, address: UInt64, value: UInt64, _ user: borrowing UserAddressSpace,
  _ objects: borrowing MemoryObjectSpace, _ translations: inout Translations,
  _ tables: inout Tables, _ pool: inout CompressedSegment, _ working: FaultMemory
) -> UserRun {
  var result = UserRun()
  // Invariant: `working.frame` is the 34-word frame Boot.S reads and writes;
  // every index below is inside it.
  guard let frame = unsafe working.frame.baseAddress, unsafe working.frame.count == 34 else {
    result.broken = true
    return result
  }
  unsafe frame.update(repeating: 0, count: 34)
  unsafe frame[0] = address
  unsafe frame[1] = value
  unsafe frame[31] = entry
  while result.faults < 8 {
    unsafe userEnter(frame)
    let syndrome = unsafe ArmExceptionSyndrome(rawValue: frame[32])
    if syndrome.exceptionClass == .svc64 {
      result.value = unsafe frame[1]
      return result
    }
    guard
      let fault = unsafe armMemoryFault(
        slot: .lowerA64Sync, syndrome: syndrome, faultAddress: frame[33],
        exceptionLink: frame[31], copyFaults: ArmExpectedUserCopyFaults(),
        translationControl: translationControl()), fault.origin == .user
    else { break }
    result.faults += 1
    let disposition = answer(fault, user, objects, &translations, &tables, &pool, working)
    if disposition != .resume {
      result.stopped = disposition
      return result
    }
  }
  result.broken = true
  return result
}

func exception(_ kind: PageFaultExceptionKind, _ address: UInt64) -> PageFaultDisposition {
  .exception(PageFaultException(kind: kind, address: address))
}

func writeWord(_ objects: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, offset: Int, _ value: UInt64)
  -> Bool
{
  var word = value
  return unsafe withUnsafeBytes(of: &word) { unsafe objects.write(object, offset: offset, from: $0) }
}

func readWord(_ objects: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, offset: Int) -> UInt64? {
  var word: UInt64 = 0
  let read = unsafe withUnsafeMutableBytes(of: &word) {
    unsafe objects.read(object, offset: offset, into: $0)
  }
  return read ? word : nil
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  guard textStart() >= imageOffset, armReadEL2SystemControl() & 1 == 1,
    armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot)
  else { return 16 }

  // The object space, the address space and the fault's working memory.
  var carver = Carver()
  let objectCount = 8
  guard
    let objectRecords = carver.take(MemoryObjectRecord.self, count: objectCount, repeating: .init()),
    let entries = carver.take(
      MemoryObjectPage.self, count: objectCount * frameCount, repeating: .init()),
    let pages = carver.take(MemoryPageSlot.self, count: frameCount, repeating: .init()),
    let objectIndex = carver.take(MemoryObjectSpaceIndex.self, count: 1, repeating: .init()),
    let mappings = carver.take(MappingRecord.self, count: 16, repeating: .init()),
    let reservations = carver.take(ReservationRecord.self, count: 2, repeating: .init()),
    let addressIndex = carver.take(UserAddressSpaceIndex.self, count: 1, repeating: .init()),
    let poolBytes = carver.take(UInt8.self, count: pageSize, repeating: 0),
    let poolSlots = carver.take(CompressedSlot.self, count: 64, repeating: .init()),
    let swapSlots = carver.take(SwapSlot.self, count: 1, repeating: .init()),
    let key = carver.take(UInt8.self, count: 32, repeating: 0x5a),
    let scratch = carver.take(UInt8.self, count: pageSize + pageSize / 32, repeating: 0),
    let secondScratch = carver.take(UInt8.self, count: pageSize + pageSize / 32, repeating: 0),
    let nonce = carver.take(UInt8.self, count: 24, repeating: 0),
    let largeSlots = carver.take(LargePageTranslationSlot.self, count: 4, repeating: .init()),
    let frame = carver.take(UInt64.self, count: 34, repeating: 0)
  else { return 17 }
  let working = unsafe FaultMemory(
    scratch: scratch, secondScratch: secondScratch, nonce: nonce, key: key, swapSlots: swapSlots,
    frame: frame)
  // Invariant: The direct map built by `probe_boot` maps this extent of RAM
  // read-write at this address and nothing else uses it.
  guard
    let frameBytes = unsafe UnsafeMutableRawPointer(
      bitPattern: UInt(directMapOffset + frameMemory)),
    let objectIndexPointer = unsafe objectIndex.baseAddress,
    let addressIndexPointer = unsafe addressIndex.baseAddress
  else { return 17 }
  let format = Aarch64TranslationFormat(layout: .direct, tagging: false)
  guard
    let objects = unsafe MemoryObjectSpace(
      objects: objectRecords, entries: entries, pages: pages,
      bytes: UnsafeMutableRawBufferPointer(start: frameBytes, count: frameCount * pageSize),
      index: objectIndexPointer, pageCapacity: frameCount, pageSize: pageSize),
    let user = unsafe UserAddressSpace(
      mappings: mappings, reservations: reservations, index: addressIndexPointer,
      architecture: .aarch64, userBits: UInt8(format.userBits)),
    var pool = unsafe CompressedSegment(identity: 9, storage: poolBytes, slots: poolSlots)
  else { return 18 }

  // The tables: frames of a buddy leaf in the direct map, invalidated by
  // this address space's ASID.
  guard
    let invalidator = ArmUserInvalidator(
      asid: asid, asidBits: asidBits(), machineWideFeatures: features()),
    // Invariant: `directMapOffset + p` is the mapped, writable address of
    // every physical address `p` of the direct-mapped extent, for the rest
    // of the run, and the arena's frames lie inside it.
    var tables = unsafe Tables(
      frames: makeArena(tableArena, pageSize: page, usable: .max), writer: DirectMapEntryWriter(),
      invalidator: invalidator, directMapBase: UInt(directMapOffset + directMapStart),
      physicalBase: directMapStart, physicalEnd: directMapEnd, pageShift: format.pageShift,
      indexBits: format.indexBits),
    var translations = unsafe Translations(
      format: format, largePages: largeSlots, frameBase: frameMemory, memoryTagging: false,
      memory: &tables),
    let root = armUserRootTTBR0Value(
      physicalRoot: translations.root, asid: asid, asidBits: asidBits())
  else { return 19 }
  armWriteUserTranslationRootRegister(root)

  // The program: `ldr x1, [x0]; svc #0` and `str x1, [x0]; svc #0`. It is
  // a sealed code object, the only kind that maps read-execute, paged in by
  // its first instruction fetch.
  let extentBytes = UInt64(extentPages) * page
  guard let program = objects.create(kind: .code, pages: 1),
    writeWord(objects, program, offset: 0, 0xd400_0001_f940_0001),
    writeWord(objects, program, offset: 8, 0xd400_0001_f900_0001),
    objects.seal(program),
    let code = user.map(
      space: objects, object: program, objectOffset: 0, size: page, fixedBase: nil,
      dynamicBase: 1 << 36, protection: .readExecute, writeRight: false, executeRight: true),
    let extentObject = objects.create(kind: .anonymous, pages: extentPages),
    let extent = user.map(
      space: objects, object: extentObject, objectOffset: 0, size: extentBytes, fixedBase: nil,
      dynamicBase: 1 << 40, protection: .readWrite, writeRight: true, executeRight: false),
    extent & (extentBytes - 1) == 0
  else { return 20 }
  let load = code
  let store = code + 8

  // A large extent, touched page by page: each first store faults once or
  // twice and is resumed; the fault that completes the extent merges it.
  var index = 0
  while index < extentPages {
    let address = extent + UInt64(index) * page
    guard
      run(
        entry: store, address: address + 8, value: UInt64(index + 1), user, objects, &translations,
        &tables, &pool, working
      ).returned(UInt64(index + 1), faultsAtLeast: index == 0 ? 2 : 1)
    else { return 21 }
    index += 1
  }
  guard translations.merges >= 1, translations.largeTranslations() == 1,
    translations.lookup(extent, memory: &tables)?.size == extentBytes
  else { return 22 }
  // Through the large translation EL0 reads what it stored and the kernel
  // sees the same bytes in the object; nothing faults.
  index = 0
  while index < extentPages {
    let address = extent + UInt64(index) * page
    guard
      run(
        entry: load, address: address + 8, value: 0, user, objects, &translations, &tables,
        &pool, working
      ).returned(UInt64(index + 1), faults: 0),
      readWord(objects, extentObject, offset: index * pageSize + 8) == UInt64(index + 1)
    else { return 23 }
    index += 1
  }
  guard tables.invalidator.intact else { return 24 }

  // Write taken away from one page inside it: the large translation is
  // split, and the processor, which had the page cached writable, faults on
  // the next store. The mapping still allows it, so the fault gives write
  // back; the pages beside it never fault.
  let fifth = extent + 5 * page
  guard translations.revokeWrite(base: fifth, size: page, memory: &tables) == .done,
    translations.splits >= 1, translations.largeTranslations() == 0,
    translations.lookup(fifth, memory: &tables)?.leaf.writable == false,
    run(
      entry: load, address: fifth + 8, value: 0, user, objects, &translations, &tables, &pool,
      working
    ).returned(6, faults: 0),
    run(
      entry: store, address: fifth + 8, value: 0x66, user, objects, &translations, &tables, &pool,
      working
    ).returned(0x66, faults: 1),
    run(
      entry: store, address: fifth + page + 8, value: 0x77, user, objects, &translations, &tables,
      &pool, working
    ).returned(0x77, faults: 0),
    readWord(objects, extentObject, offset: 5 * pageSize + 8) == 0x66,
    readWord(objects, extentObject, offset: 6 * pageSize + 8) == 0x77
  else { return 25 }

  // A translation removed: the next access faults, although it was cached,
  // and finds the same page of the object again.
  let ninth = extent + 9 * page
  guard translations.remove(base: ninth, size: page, memory: &tables) == .done,
    translations.lookup(ninth, memory: &tables) == nil,
    run(
      entry: load, address: ninth + 8, value: 0, user, objects, &translations, &tables, &pool,
      working
    ).returned(10, faults: 1)
  else { return 26 }

  // Memory never written reads as zero.
  guard let zeroObject = objects.create(kind: .anonymous, pages: 2),
    let zero = user.map(
      space: objects, object: zeroObject, objectOffset: 0, size: 2 * page, fixedBase: nil,
      dynamicBase: 2 << 40, protection: .readWrite, writeRight: true, executeRight: false),
    run(
      entry: load, address: zero + page, value: 0xdead, user, objects, &translations, &tables,
      &pool, working
    ).returned(0, faults: 1)
  else { return 27 }

  // A read-only mapping: reads see what the kernel put in the object, a
  // store is the thread's permission exception and changes nothing.
  guard let constantObject = objects.create(kind: .anonymous, pages: 1),
    writeWord(objects, constantObject, offset: 16, 0x1234_5678),
    let constant = user.map(
      space: objects, object: constantObject, objectOffset: 0, size: page, fixedBase: nil,
      dynamicBase: 3 << 40, protection: .read, writeRight: false, executeRight: false),
    run(
      entry: load, address: constant + 16, value: 0, user, objects, &translations, &tables, &pool,
      working
    ).returned(0x1234_5678, faults: 1)
  else { return 28 }
  let refused = run(
    entry: store, address: constant + 16, value: 1, user, objects, &translations, &tables, &pool,
    working)
  guard !refused.broken, refused.faults == 1,
    refused.stopped == exception(.permission, constant + 16),
    readWord(objects, constantObject, offset: 16) == 0x1234_5678
  else { return 29 }
  // Data is not executable: entering the program at a data address is a
  // permission exception at the fetch.
  let fetched = run(
    entry: zero + page, address: 0, value: 0, user, objects, &translations, &tables, &pool,
    working)
  guard !fetched.broken, fetched.stopped == exception(.permission, zero + page) else { return 30 }

  // An address nothing is mapped at.
  let nowhere: UInt64 = 5 << 40
  let unmapped = run(
    entry: load, address: nowhere, value: 0, user, objects, &translations, &tables, &pool,
    working)
  guard !unmapped.broken, unmapped.stopped == exception(.pageNotMapped, nowhere) else { return 31 }

  // An unmap: the cached translation is gone with the mapping.
  guard user.unmap(base: constant),
    translations.remove(base: constant, size: page, memory: &tables) == .done
  else { return 32 }
  let gone = run(
    entry: load, address: constant + 16, value: 0, user, objects, &translations, &tables, &pool,
    working)
  guard !gone.broken, gone.faults == 1, gone.stopped == exception(.pageNotMapped, constant + 16)
  else { return 33 }

  // Copy on write. The clone shares the extent's frames; write is revoked
  // from the parent's translations as the clone is made. The parent's next
  // store faults and gets its own frame; the clone still reads the old
  // value, and its own store does not reach the parent.
  guard let clone = objects.clone(extentObject),
    translations.revoke(
      .write, of: extentObject, pageRange: 0..<extentPages, objects: objects, addressSpace: user,
      memory: &tables),
    let copy = user.map(
      space: objects, object: clone, objectOffset: 0, size: extentBytes, fixedBase: nil,
      dynamicBase: 6 << 40, protection: .readWrite, writeRight: true, executeRight: false)
  else { return 34 }
  let twelfth = 12 * page + 8
  guard
    run(
      entry: store, address: extent + twelfth, value: 0xaaaa, user, objects, &translations,
      &tables, &pool, working
    ).returned(0xaaaa, faults: 1),
    run(
      entry: load, address: copy + twelfth, value: 0, user, objects, &translations, &tables,
      &pool, working
    ).returned(13, faults: 1),
    run(
      entry: store, address: copy + twelfth + page, value: 0xbbbb, user, objects, &translations,
      &tables, &pool, working
    ).returned(0xbbbb, faultsAtLeast: 1),
    run(
      entry: load, address: extent + twelfth + page, value: 0, user, objects, &translations,
      &tables, &pool, working
    ).returned(14, faults: 0),
    run(
      entry: load, address: extent + twelfth, value: 0, user, objects, &translations, &tables,
      &pool, working
    ).returned(0xaaaa, faults: 0)
  else { return 35 }

  // The kernel's own access to a user address outside a copy routine is
  // never resolved: it is a kernel bug.
  var word: UInt64 = 0
  // Invariant: `word` is a live local for the whole call.
  guard unsafe withUnsafeMutablePointer(to: &word, { unsafe tryRead(nowhere, $0) }) == 0,
    let kernelFault = armMemoryFault(
      slot: .currentSPxSync, syndrome: ArmExceptionSyndrome(rawValue: lastSyndrome()),
      faultAddress: lastFaultAddress(), exceptionLink: lastFaultLink(),
      copyFaults: ArmExpectedUserCopyFaults(), translationControl: translationControl()),
    kernelFault.origin == .kernel, kernelFault.address == nowhere
  else { return 36 }
  if case .kernelPanic = answer(kernelFault, user, objects, &translations, &tables, &pool, working) {
  } else {
    return 37
  }

  // Teardown: every table page goes back to the allocator.
  guard tables.invalidator.intact, tables.liveTables > 1 else { return 38 }
  tables.invalidate(base: 0, size: UInt64(1) << 47, tables: true)
  armWriteUserTranslationRootRegister(emptyRoot)
  guard translations.destroy(memory: &tables), tables.liveTables == 0,
    tables.frames.occupied == 0, tables.invalidator.intact
  else { return 39 }
  return 0
}
