// Runs the kernel's large allocations (Tarwin section 14.4) over the rv64
// large range of TarwinMMPorts, with the hart deciding every access.
//
// `probe_boot` runs at physical addresses, as section 6.6 hands the kernel
// a hart. It builds the kernel root with the architecture package's table
// writers: the image as 4 KiB pages, a direct map for the allocator's
// records, the large range as 4 KiB pages at an address of its own, and a
// window of pages which the probe then points at the root's own table
// pages. `probe_high` runs in the upper half. It finds the range's page
// leaves (`KernelLargeRangeTables`), gives TarwinMM's large-object
// allocator the range's `LargeMappingPlatform` (`rvLargeMappingPlatform`), and makes
// real accesses: a live payload is reached, and the guard pages around it,
// a freed payload and every page never allocated take a page fault,
// including pages the hart had cached a translation for.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchRv64
import TarwinMM
import TarwinMMPorts

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_last_cause") func lastCause() -> UInt64
@_extern(c, "probe_last_value") func lastValue() -> UInt64

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Upper-half address of physical address `pa` in the direct map.
let directMapOffset: UInt64 = 0xffff_9000_0000_0000
/// Where the large range is mapped.
let largeVirtual: UInt64 = 0xffff_a000_0000_0000
/// Where the kernel's own table pages are mapped, in order.
let tableWindow: UInt64 = 0xffff_b000_0000_0000

// run.sh gives the machine 256 MiB of RAM from `ram`. The image is in the
// first 16 MiB; the kernel's tables follow it.
let ram: UInt64 = 0x8000_0000
let kernelTables: UInt64 = ram + 0x100_0000
let kernelTablePages = 32
let transitionTables: UInt64 = ram + 0x110_0000
let transitionTablePages = 8
let directMapStart: UInt64 = ram + 0x200_0000
let directMapBytes: UInt64 = 32 * 1024 * 1024
let rangeRecord: UInt64 = directMapStart
let carrierRecord: UInt64 = directMapStart + 0x8_0000
let largeSlots: UInt64 = directMapStart + 0x10_0000
let largeSlotCount = 16
/// The large range's frames: 1024 pages, more than one change invalidates
/// page by page, mapped nowhere else.
let largePhysical: UInt64 = ram + 0x800_0000
let largeBytes: UInt64 = 4 * 1024 * 1024
let page: UInt64 = 4096

let format = Rv64KernelLeafFormat(sv57: false)

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < imageOffset, text & 4095 == 0, rodata & 4095 == 0, data & 4095 == 0,
    end & 4095 == 0, end <= kernelTables, rv64Satp() == 0
  else { return 2 }

  // Invariant: Before the kernel's tables are in force these integers are
  // physical addresses of RAM that run.sh's machine has and that nothing
  // else uses: they lie above the image (checked against `end`) and below
  // the direct-mapped frames, are 4 KiB aligned, and each extent is the
  // page count given.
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

  var address = text
  while address < end {
    guard
      kernel.insert(
        virtual: address + imageOffset, physical: address, write: address >= data,
        execute: address < rodata, global: true)
    else { return 4 }
    address += page
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapBytes)
  else { return 5 }
  // The large range, in page leaves, before the allocator exists (MM-218).
  var offset: UInt64 = 0
  while offset < largeBytes {
    guard
      kernel.insert(
        virtual: largeVirtual + offset, physical: largePhysical + offset, write: true,
        execute: false, global: true)
    else { return 6 }
    offset += page
  }
  // The window on the kernel's own table pages, where the large range
  // reads and stores its leaves. The architecture package's builder maps no
  // table page (a linked kernel reaches them through its gated writer), so
  // the window is built over other frames and each leaf is then pointed at
  // its table page, here where the tables are at their physical addresses.
  var number: UInt64 = 0
  while number < UInt64(kernelTablePages) {
    guard
      kernel.insert(
        virtual: tableWindow + number * page, physical: directMapStart + number * page,
        write: true, execute: false, global: true)
    else { return 7 }
    number += 1
  }
  var table = kernelTables
  var depth = format.levels - 1
  while depth > 0 {
    let index = Int((tableWindow >> UInt64(12 + 9 * depth)) & 511)
    // Invariant: `table` is the root or a table the builder linked under
    // it, inside the backing given above, and `index` is inside the table.
    guard let entries = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(table)),
      let next = format.tablePhysical(unsafe entries[index], depth: depth),
      next >= kernelTables, next < kernelTables + UInt64(kernelTablePages) * page
    else { return 7 }
    table = next
    depth -= 1
  }
  // Invariant: `table` is the builder's last-level table for the window,
  // whose first `kernelTablePages` entries are the leaves inserted above.
  guard let leaves = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(table)) else { return 7 }
  number = 0
  while number < UInt64(kernelTablePages) {
    let old = directMapStart + number * page
    let new = kernelTables + number * page
    let leaf = unsafe leaves[Int(number)]
    guard format.pageReachable(leaf) == true, ((leaf >> 10) & ((UInt64(1) << 44) - 1)) << 12 == old else { return 7 }
    unsafe leaves[Int(number)] = leaf & ~(((UInt64(1) << 44) - 1) << 10) | (new >> 12) << 10
    number += 1
  }
  guard kernel.freezeTemplate(), transition.importKernelHalf(kernel),
    rvMapEnterTrampoline(into: &transition)
  else { return 8 }
  guard let finishedKernel = kernel.finish(), let finishedTransition = transition.finish()
  else { return 9 }

  // Invariant: The kernel half built above maps the image, with the
  // continuation executable and the boot stack writable, at `imageOffset`.
  _ = unsafe enterRv64KernelTranslation(
    transition: finishedTransition, continuation: highEntry() + imageOffset,
    stackTop: bootStackTop() + imageOffset, argument: finishedKernel.physical)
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

/// A read of `pointer` takes the fault of a page that is not mapped, at
/// that address.
func unreachable(_ pointer: UInt64) -> Bool {
  read(pointer) == nil && lastCause() == 13 && lastValue() == pointer
}

/// Store through an address the probe expects to be mapped; a fault here
/// ends the probe as an unexpected trap.
// Invariant: The caller passes an aligned address inside the large range or
// the direct map that `probe_boot` mapped read-write.
func write(_ pointer: UInt64, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(pointer))?.pointee = value
}

func address(_ pointer: UnsafeMutableRawPointer) -> UInt64 { UInt64(UInt(bitPattern: pointer)) }

func tables(root: UInt64, base: UInt64, length: UInt64) -> KernelLargeRangeTables<Rv64KernelLeafFormat>? {
  // Invariant: `probe_boot` mapped the kernel's table pages read-write, in
  // order, at `tableWindow`, `root` is the root it built, and nothing else
  // changes those tables.
  unsafe KernelLargeRangeTables(
    format: format, store: .direct, root: root, directMapBase: UInt(tableWindow),
    physicalBase: kernelTables, physicalEnd: kernelTables + UInt64(kernelTablePages) * page,
    base: base, length: length)
}

func isNil<T>(_ value: T?) -> Bool {
  switch value {
  case .some: return false
  case .none: return true
  }
}

/// What the probe's carrier was last asked for, and how often.
struct CarrierRecord {
  var runs: UInt64 = 0
  var start: UInt64 = 0
  var end: UInt64 = 0
}

@_cdecl("probe_high")
public func probeHigh(_ kernelRoot: UInt64) -> UInt64 {
  // Invariant: `kernelRoot` is the finished kernel root this code runs in
  // through the transition root, which shares its half.
  guard textStart() >= imageOffset,
    unsafe retireRv64TransitionRoot(transitionRoot: transitionTables, kernelRoot: kernelRoot)
  else { return 16 }

  // A range is accepted only where every page has a page leaf: not one page
  // past the mapped range, not over the direct map's large leaves, not from
  // a root outside the mapped tables.
  guard isNil(tables(root: kernelRoot, base: largeVirtual, length: largeBytes + page)),
    isNil(tables(root: kernelRoot, base: directMapOffset + directMapStart, length: 4 * page)),
    isNil(tables(root: transitionTables, base: largeVirtual, length: largeBytes)),
    let found = tables(root: kernelRoot, base: largeVirtual, length: largeBytes)
  else { return 17 }

  // Every page is mapped, and the hart now holds a translation for each
  // one it can keep.
  var offset: UInt64 = 0
  while offset < largeBytes {
    write(largeVirtual + offset, offset | 1)
    guard read(largeVirtual + offset) == offset | 1, found.isReachable(largeVirtual + offset) == true
    else { return 18 }
    offset += page
  }

  // Invariant: The direct map built by `probe_boot` maps this RAM
  // read-write, nothing else uses it, and the records are initialized here
  // before anything reads them. The large range is the mapping `probe_boot`
  // made of frames nothing else maps.
  guard
    let record = unsafe UnsafeMutablePointer<RvKernelLargeRange>(
      bitPattern: UInt(directMapOffset + rangeRecord)),
    let carried = unsafe UnsafeMutablePointer<CarrierRecord>(
      bitPattern: UInt(directMapOffset + carrierRecord)),
    let slotBase = unsafe UnsafeMutablePointer<LargeAllocationSlot>(
      bitPattern: UInt(directMapOffset + largeSlots)),
    let memory = unsafe UnsafeMutableRawPointer(bitPattern: UInt(largeVirtual))
  else { return 19 }
  unsafe carried.initialize(to: CarrierRecord())
  // The carrier of a machine with one hart: what every hart would run,
  // run here.
  // Invariant: `carried` is the record initialized above, which stays
  // where it is; the callback is its only other user.
  let carrier = unsafe KernelRangeCarrier(
    context: UnsafeRawPointer(carried),
    run: { context, start, end in
      guard let context = unsafe context,
        let shootdown = rvKernelRangeShootdown(start: start, end: end, sv57: false, svinval: false)
      else { return false }
      _ = rv64InvalidateLocally(shootdown)
      let record = unsafe UnsafeMutablePointer(
        mutating: context.assumingMemoryBound(to: CarrierRecord.self))
      unsafe record.pointee.runs += 1
      unsafe record.pointee.start = start
      unsafe record.pointee.end = end
      return true
    })
  unsafe record.initialize(to: RvKernelLargeRange(tables: found, carrier: carrier, svinval: false, svvptc: false))
  unsafe slotBase.initialize(repeating: LargeAllocationSlot(), count: largeSlotCount)
  // Invariant: `record` stays where it is and is reached only through the
  // platform and `resolvesFault` while the allocator below is used.
  let platform = unsafe rvLargeMappingPlatform(record)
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
  // Settling it asks every hart for everything, once; with nothing
  // withdrawn since, settling again asks for nothing.
  platform.settle()
  guard unsafe carried.pointee.runs == 1, unsafe carried.pointee.start == carried.pointee.end
  else { return 35 }
  platform.settle()
  guard unsafe carried.pointee.runs == 1 else { return 36 }

  // A live payload: reachable from its first word to the end of its last
  // page, zero-filled, with an unreachable page on either side.
  let size = 65537
  let span = 17 * page
  guard let first = unsafe large.allocate(size: size, alignment: Int(page), typeID: 91),
    let second = unsafe large.allocate(size: size, alignment: Int(page), typeID: 91)
  else { return 22 }
  let a = address(first)
  let b = address(second)
  guard a >= largeVirtual + page, read(a) == 0, read(a + span - 8) == 0 else { return 23 }
  write(a, 0xa1)
  write(a + span - 8, 0xa2)
  write(b, 0xb1)
  guard read(a) == 0xa1, read(a + span - 8) == 0xa2, read(b) == 0xb1 else { return 23 }
  guard unreachable(a - 8), unreachable(a + span), unreachable(b - 8), unreachable(b + span),
    unsafe large.guardsValidate(first)
  else { return 24 }
  // What a hart's trap handler asks about a fault in the range: a live
  // payload's page is a translation the hart only remembered as absent, to
  // be retried; a guard page and an address outside the range are faults.
  guard unsafe record.pointee.resolvesFault(at: a + 8),
    unsafe record.pointee.resolvesFault(at: a + span - 8),
    unsafe !record.pointee.resolvesFault(at: a - 8),
    unsafe !record.pointee.resolvesFault(at: a + span),
    unsafe !record.pointee.resolvesFault(at: largeVirtual + largeBytes),
    unsafe !record.pointee.resolvesFault(at: directMapOffset + directMapStart), read(a) == 0xa1
  else { return 34 }

  // Freed: every page of the payload faults at its next use, although the
  // hart translated each of them a moment ago. The neighbour stays.
  guard unsafe large.free(first) else { return 25 }
  offset = 0
  while offset < span {
    guard unreachable(a + offset) else { return 26 }
    offset += page
  }
  guard unsafe !large.free(first), read(b) == 0xb1 else { return 27 }
  // Settling covers the freed payload on every hart.
  platform.settle()
  guard unsafe carried.pointee.runs == 2,
    unsafe carried.pointee.start == carried.pointee.end
      || (carried.pointee.start <= a && carried.pointee.end >= a + span)
  else { return 37 }

  // Reused after its quarantine: reachable again over the same frames,
  // zero-filled.
  guard let batch = large.beginQuarantine(), large.completeQuarantine(batch),
    let again = unsafe large.allocate(size: size, alignment: Int(page), typeID: 91),
    address(again) == a, read(a) == 0, read(a + span - 8) == 0, unreachable(a - 8),
    unreachable(a + span)
  else { return 28 }
  write(a, 0xa3)

  // Many generations, of several sizes, each size a type of its own (an
  // extent is reused only for its type and size): live is reachable, freed
  // is not.
  var round: UInt64 = 0
  while round < 200 {
    let pages = 17 + round % 3
    guard
      let pointer = unsafe large.allocate(
        size: Int(pages * page) - 100, alignment: Int(page), typeID: 100 + round % 3)
    else { return 29 }
    let p = address(pointer)
    guard read(p) == 0 else { return 30 }
    write(p + pages * page - 8, round)
    guard read(p + pages * page - 8) == round, unreachable(p - 8), unreachable(p + pages * page)
    else { return 30 }
    guard unsafe large.free(pointer), unreachable(p), unreachable(p + pages * page - 8)
    else { return 31 }
    if round % 8 == 7 {
      platform.settle()
      guard let batch = large.beginQuarantine(), large.completeQuarantine(batch) else { return 32 }
    }
    round += 1
  }
  guard read(a) == 0xa3, read(b) == 0xb1,
    unsafe record.pointee.tables.refusedChanges == 0, unsafe record.pointee.intact,
    unsafe carried.pointee.runs == 2 + 25
  else { return 33 }
  return 0
}
