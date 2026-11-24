// Runs the kernel's large allocations (Tarwin section 14.4) over the aarch64
// large range of TarwinMMPorts, with the processor deciding every access.
//
// `probe_boot` runs at physical addresses with the MMU off, as section 6.6
// hands the kernel a CPU. It builds the kernel root with the architecture
// package's table writers: the image as 16 KiB pages (to which the probe adds
// the root's own table pages), a direct map of one 32 MiB block for the allocator's
// records, and the large range as 16 KiB pages at an address of its own.
// `probe_high` then runs in the upper half. It finds the range's page
// leaves (`KernelLargeRangeTables`), gives TarwinMM's large-object
// allocator the range's `LargeMappingPlatform` (`armLargeMappingPlatform`),
// and makes real accesses: a live payload is reached, and the guard pages
// around it, a freed payload and every page never allocated take a
// translation fault, including pages the processor had cached a
// translation for.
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
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_last_syndrome") func lastSyndrome() -> UInt64

/// Upper-half address of physical address `pa` of the image and of the
/// kernel's table pages.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000
/// Where the large range is mapped.
let largeVirtual: UInt64 = 0xffff_a000_0000_0000

// QEMU's virt machine has RAM from 1 GiB; run.sh gives it 128 MiB.
let kernelTables: UInt64 = 0x4100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x4110_0000
let emptyRoot: UInt64 = 0x4120_0000
let directMapStart: UInt64 = 0x4200_0000
let directMapBytes: UInt64 = 32 * 1024 * 1024
let rangeRecord: UInt64 = 0x4200_0000
let largeSlots: UInt64 = 0x4210_0000
let largeSlotCount = 16
/// The large range's frames: 1024 pages, more than one change may
/// invalidate page by page, mapped nowhere else.
let largePhysical: UInt64 = 0x4400_0000
let largeBytes: UInt64 = 16 * 1024 * 1024
let page: UInt64 = 16384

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
    physicalAddressBits: bits, asidBits: asidBits(), layout: .direct,
    machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0))
}

func asidBits() -> UInt8 { (memoryFeatures() >> 4) & 0xf == 2 ? 16 : 8 }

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

  // The image at its linked addresses, W^X.
  var address = text
  while address < end {
    guard
      kernel.insert(
        virtual: address + imageOffset, physical: address, write: address >= data,
        execute: address < rodata)
    else { return 4 }
    address += page
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapBytes, tagged: false)
  else { return 6 }
  // The large range, in page leaves, before the allocator exists (MM-218).
  var offset: UInt64 = 0
  while offset < largeBytes {
    guard
      kernel.insert(
        virtual: largeVirtual + offset, physical: largePhysical + offset, write: true,
        execute: false)
    else { return 7 }
    offset += page
  }
  // The kernel's own table pages, where the large range reads and stores
  // its leaves. The architecture package's builder maps no table page (a
  // linked kernel reaches them through its gated writer), so the probe adds
  // the leaves itself, as copies of the leaf of the image's first data page
  // with the frame replaced. With the MMU off the tables are at their
  // physical addresses.
  let format = Aarch64KernelLeafFormat()
  var table = kernelTables
  var depth = 3
  while depth > 0 {
    let index = Int(((data + imageOffset) >> UInt64(14 + 11 * depth)) & (depth == 3 ? 1 : 2047))
    // Invariant: `table` is the root or a table the builder linked under
    // it, inside the backing given above, and `index` is inside the table.
    guard let entries = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(table)),
      let next = format.tablePhysical(unsafe entries[index], depth: depth),
      next >= kernelTables, next < kernelTables + UInt64(kernelTablePages) * page
    else { return 5 }
    table = next
    depth -= 1
  }
  // Invariant: `table` is the builder's last-level table for the image's
  // 32 MiB, which also holds the entries of the table pages' addresses;
  // every index is below 2048.
  guard let leaves = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(table)) else { return 5 }
  let template = unsafe leaves[Int((data >> 14) & 2047)]
  guard format.pageReachable(template) == true, template & 0x0000_ffff_ffff_c000 == data
  else { return 5 }
  address = kernelTables
  while address < kernelTables + UInt64(kernelTablePages) * page {
    let index = Int((address >> 14) & 2047)
    guard unsafe leaves[index] == 0 else { return 5 }
    unsafe leaves[index] = template & ~0x0000_ffff_ffff_c000 | address
    address += page
  }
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

/// Read the word at `pointer`, or nil when the access faults.
func read(_ pointer: UInt64) -> UInt64? {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) { unsafe tryRead(pointer, $0) }
  return completed == 1 ? value : nil
}

/// Whether the last recovered fault was a translation fault at the last
/// level taken by the kernel's own access: a data abort from the current
/// exception level (ESR_EL2.EC 0x25) whose fault status is 0b000111.
func lastFaultIsTranslation() -> Bool {
  let syndrome = lastSyndrome()
  return (syndrome >> 26) & 0x3f == 0x25 && syndrome & 0x3f == 0x07
}

func unreachable(_ pointer: UInt64) -> Bool {
  read(pointer) == nil && lastFaultIsTranslation() && tryWrite(pointer, 0xdead) == 0
    && lastFaultIsTranslation()
}

func address(_ pointer: UnsafeMutableRawPointer) -> UInt64 { UInt64(UInt(bitPattern: pointer)) }

func tables(root: UInt64, base: UInt64, length: UInt64)
  -> KernelLargeRangeTables<Aarch64KernelLeafFormat>?
{
  // Invariant: `probe_boot` mapped the kernel's table pages read-write at
  // `imageOffset + pa`, `root` is the root it built, and nothing else
  // changes those tables.
  unsafe KernelLargeRangeTables(
    format: Aarch64KernelLeafFormat(), store: .direct, root: root,
    directMapBase: UInt(imageOffset + kernelTables), physicalBase: kernelTables,
    physicalEnd: kernelTables + UInt64(kernelTablePages) * page, base: base, length: length)
}

func isNil<T>(_ value: T?) -> Bool {
  switch value {
  case .some: return false
  case .none: return true
  }
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  guard textStart() >= imageOffset, armReadEL2SystemControl() & 1 == 1,
    armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot)
  else { return 16 }

  // A range is accepted only where every page has a page leaf: not one page
  // past the mapped range, not over the direct map's blocks, not from a
  // root outside the mapped tables.
  guard isNil(tables(root: kernelRoot, base: largeVirtual, length: largeBytes + page)),
    isNil(tables(root: kernelRoot, base: directMapOffset + directMapStart, length: 4 * page)),
    isNil(tables(root: emptyRoot, base: largeVirtual, length: largeBytes)),
    let found = tables(root: kernelRoot, base: largeVirtual, length: largeBytes)
  else { return 17 }

  // Every page is mapped, and the processor now holds a translation for
  // each one it can keep.
  var offset: UInt64 = 0
  while offset < largeBytes {
    guard tryWrite(largeVirtual + offset, offset | 1) == 1,
      read(largeVirtual + offset) == offset | 1, found.isReachable(largeVirtual + offset) == true
    else { return 18 }
    offset += page
  }

  // Invariant: The direct map built by `probe_boot` maps this RAM
  // read-write, nothing else uses it, and the records are initialized here
  // before anything reads them. The large range is the mapping `probe_boot`
  // made of frames nothing else maps.
  guard let range = ArmKernelLargeRange(tables: found, asidBits: asidBits()),
    isNil(ArmKernelLargeRange(tables: found, asidBits: 12)),
    let record = unsafe UnsafeMutablePointer<ArmKernelLargeRange>(
      bitPattern: UInt(directMapOffset + rangeRecord)),
    let slotBase = unsafe UnsafeMutablePointer<LargeAllocationSlot>(
      bitPattern: UInt(directMapOffset + largeSlots)),
    let memory = unsafe UnsafeMutableRawPointer(bitPattern: UInt(largeVirtual))
  else { return 19 }
  unsafe record.initialize(to: range)
  unsafe slotBase.initialize(repeating: LargeAllocationSlot(), count: largeSlotCount)
  // Invariant: `record` stays where it is and is reached only through the
  // platform while the allocator below is used.
  let platform = unsafe armLargeMappingPlatform(record)
  guard
    var large = unsafe LargeObjectAllocator(
      memory: UnsafeMutableRawBufferPointer(start: memory, count: Int(largeBytes)),
      slots: UnsafeMutableBufferPointer(start: slotBase, count: largeSlotCount),
      pageSize: Int(page), mapping: platform)
  else { return 20 }

  // The allocator withdrew the whole range, more pages than one change
  // names one by one: every cached translation is gone with the leaves.
  offset = 0
  while offset < largeBytes {
    guard unreachable(largeVirtual + offset),
      unsafe record.pointee.tables.isReachable(largeVirtual + offset) == false
    else { return 21 }
    offset += page
  }

  // A live payload: reachable from its first word to the end of its last
  // page, zero-filled, with an unreachable page on either side.
  let size = 65537
  let span = 5 * page
  guard let first = unsafe large.allocate(size: size, alignment: Int(page), typeID: 91),
    let second = unsafe large.allocate(size: size, alignment: Int(page), typeID: 91)
  else { return 22 }
  let a = address(first)
  let b = address(second)
  guard a >= largeVirtual + page, read(a) == 0, read(a + span - 8) == 0,
    tryWrite(a, 0xa1) == 1, tryWrite(a + span - 8, 0xa2) == 1, read(a) == 0xa1,
    read(a + span - 8) == 0xa2, read(b) == 0, tryWrite(b, 0xb1) == 1
  else { return 23 }
  guard unreachable(a - 8), unreachable(a + span), unreachable(b - 8), unreachable(b + span),
    unsafe large.guardsValidate(first)
  else { return 24 }

  // Freed: every page of the payload faults at its next use, although the
  // processor translated each of them a moment ago. The neighbour stays.
  guard unsafe large.free(first) else { return 25 }
  offset = 0
  while offset < span {
    guard unreachable(a + offset) else { return 26 }
    offset += page
  }
  guard unsafe !large.free(first), read(b) == 0xb1 else { return 27 }

  // Reused after its quarantine: reachable again over the same frames,
  // zero-filled.
  guard let batch = large.beginQuarantine(), large.completeQuarantine(batch),
    let again = unsafe large.allocate(size: size, alignment: Int(page), typeID: 91),
    address(again) == a, read(a) == 0, read(a + span - 8) == 0, tryWrite(a, 0xa3) == 1,
    read(a) == 0xa3, unreachable(a - 8), unreachable(a + span)
  else { return 28 }

  // Many generations, of several sizes, each size a type of its own (an
  // extent is reused only for its type and size): live is reachable, freed
  // is not.
  var round: UInt64 = 0
  while round < 200 {
    let pages = 5 + round % 3
    guard
      let pointer = unsafe large.allocate(
        size: Int(pages * page) - 100, alignment: Int(page), typeID: 100 + round % 3)
    else { return 29 }
    let p = address(pointer)
    guard read(p) == 0, tryWrite(p + pages * page - 8, round) == 1,
      read(p + pages * page - 8) == round, unreachable(p - 8), unreachable(p + pages * page)
    else { return 30 }
    guard unsafe large.free(pointer), unreachable(p), unreachable(p + pages * page - 8)
    else { return 31 }
    if round % 8 == 7 {
      guard let batch = large.beginQuarantine(), large.completeQuarantine(batch) else { return 32 }
    }
    round += 1
  }
  guard read(a) == 0xa3, read(b) == 0xb1,
    unsafe record.pointee.tables.refusedChanges == 0,
    unsafe record.pointee.refusedInvalidations == 0
  else { return 33 }
  platform.settle()
  return read(a) == 0xa3 ? 0 : 34
}
