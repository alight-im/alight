import TarwinDebugImage
import TarwinPanic

// Tarwin §28.4 rule 3: a debug image "writes full kernel memory dumps to a
// dump partition". `TarwinDebugImage` owns the commit-last partition format
// and the polled storage writer; this file owns the other half every kernel
// composition otherwise repeats: which entries of tarboot's memory map are
// kernel memory evidence, how they become the sorted disjoint extent table
// the writer requires, and how an already declared contiguous direct map
// turns one physical extent into the address the writer copies from.
//
// The memory map is boot-chain input and the machine is panicking, so this
// inventory is built without allocation in caller-pinned storage. Input is
// checked completely before any dump can start: an overlapping, wrapping,
// empty or excessive map is no dump plan. The dump itself still preflights
// every mapping before the first block is written.

/// Appendix A.1 memory-map types whose memory is ordinary volatile RAM the
/// kernel may own or whose boot-chain contents are kernel evidence.
///
/// Usable memory is the memory manager's backing. ACPI-reclaimable memory is
/// ordinary RAM after the boot tables have been consumed. Boot-set,
/// boot-information and panic-record extents are reserved for handoff
/// evidence and are exactly the memory a post-mortem debugger may need.
/// Reserved memory, firmware runtime memory, ACPI NVS, persistent memory and
/// unusable memory are not included: they are firmware-owned, device-like or
/// not ordinary readable RAM, and dumping them can read the wrong memory or
/// nothing at all.
@_semantics("tarwin.context.any")
public func memoryMapTypeIsKernelDumpEvidence(_ type: UInt32) -> Bool {
  switch type {
  case 0, 4, 7, 8, 9: return true
  default: return false
  }
}

/// One validated dump plan: sorted, disjoint extents in caller-pinned
/// storage and the direct-map extent through which they can be copied.
///
/// The composition's direct-map invariant is deliberate and strong: every
/// byte from `directMapPhysicalBase` for `directMapPhysicalBytes` must be
/// ordinary readable memory at
/// `directMapVirtualBase + (physical - directMapPhysicalBase)` while the
/// dump is written. The inventory does not infer that fact from the memory
/// map and never widens it. An extent outside the declared map remains in
/// the inventory as evidence of a composition mismatch; the writer refuses
/// before touching the dump device because `map` answers nil.
///
/// `storage` is initialized by the inventory, must be exclusively owned and
/// must stay pinned for the inventory's life. It must hold at least twice
/// the memory-map entry count: the first half receives extents and the
/// second is transient parallel type metadata while sorting, so compaction
/// stays linear rather than rereading boot-chain input. It is then compacted
/// in place to the dumpable extent table. Copying the inventory copies only
/// references to that pinned storage; it does not copy ownership.
@safe public struct KernelDumpMemoryInventory: @unchecked Sendable {
  private let extents: UnsafeMutableBufferPointer<DumpExtent>
  public let extentCount: UInt64
  public let directMapPhysicalBase: UInt64
  public let directMapPhysicalBytes: UInt64
  public let directMapVirtualBase: UInt64

  // Invariant: index was validated against the initialized prefix of the
  // caller-pinned storage before use.
  @_semantics("tarwin.context.any")
  private static func swap(
    _ extents: UnsafeMutableBufferPointer<DumpExtent>, _ a: Int, _ b: Int
  ) {
    guard a != b else { return }
    let value = unsafe extents[a]
    unsafe extents[a] = extents[b]
    unsafe extents[b] = value
  }

  // Invariant: `count` is no more than the initialized storage count and
  // root/child indices are bounded by the heap size passed in. The type
  // element at each index belongs to the extent at that index and moves with
  // it, so sorting never discards the association.
  @_semantics("tarwin.context.any")
  private static func siftDown(
    _ extents: UnsafeMutableBufferPointer<DumpExtent>,
    _ types: UnsafeMutableBufferPointer<DumpExtent>, root initial: Int, count: Int
  ) {
    var root = initial
    while true {
      let left = root * 2 + 1
      guard left < count else { return }
      var largest = root
      let rootBase = unsafe extents[largest].base
      let leftBase = unsafe extents[left].base
      if leftBase > rootBase { largest = left }
      let right = left + 1
      if right < count {
        let largestBase = unsafe extents[largest].base
        let rightBase = unsafe extents[right].base
        if rightBase > largestBase { largest = right }
      }
      guard largest != root else { return }
      unsafe swap(extents, root, largest)
      unsafe swap(types, root, largest)
      root = largest
    }
  }

  /// Sort by physical base with an in-place heap sort. The boot map is
  /// boot-chain input and may be adversarially ordered; insertion sorting a
  /// large firmware map would make a panic-time preflight quadratic.
  // Invariant: count is the initialized prefix length adopted by `init`;
  // types is the parallel initialized type-metadata prefix.
  @_semantics("tarwin.context.any")
  private static func sort(
    _ extents: UnsafeMutableBufferPointer<DumpExtent>,
    _ types: UnsafeMutableBufferPointer<DumpExtent>, count: Int
  ) {
    var root = count / 2
    while root > 0 {
      root -= 1
      unsafe siftDown(extents, types, root: root, count: count)
    }
    var end = count
    while end > 1 {
      end -= 1
      unsafe swap(extents, 0, end)
      unsafe swap(types, 0, end)
      unsafe siftDown(extents, types, root: 0, count: end)
    }
  }

  /// Build the inventory from `entryCount` raw Appendix A.1 entries.
  /// `entry` must answer base, length, type and attributes for each index
  /// below the count; nil means the boot-chain input cannot be read and is
  /// treated as malformed. Zero-length entries, wrapping entries, overlapping
  /// entries, more entries than half `storage` can hold, a dump plan of more
  /// than `KernelDumpLayout.maxExtents`, and invalid direct-map declarations
  /// all produce nil. Attributes are carried by the input format but do not
  /// widen the type rule: a non-dumpable type never becomes memory evidence
  /// because firmware set cacheability bits.
  // Invariant: the caller hands `storage` over exclusively and keeps it
  // pinned; indices are checked against entryCount and the storage count.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    entryCount: UInt64,
    entry: (UInt64) -> (base: UInt64, length: UInt64, type: UInt32, attributes: UInt32)?,
    storage: UnsafeMutableBufferPointer<DumpExtent>,
    directMapPhysicalBase: UInt64,
    directMapPhysicalBytes: UInt64,
    directMapVirtualBase: UInt64
  ) {
    guard entryCount > 0, entryCount <= UInt64(storage.count / 2),
      entryCount <= UInt64(Int.max), directMapPhysicalBytes != 0,
      directMapPhysicalBytes - 1 <= UInt64.max - directMapPhysicalBase,
      directMapPhysicalBytes - 1 <= UInt64.max - directMapVirtualBase,
      let baseAddress = storage.baseAddress
    else { return nil }

    let count = Int(entryCount)
    // Initialize exactly the extent/type pairs construction can read. Spare
    // pinned storage is not part of the boot map, so panic-time cost must not
    // grow merely because a composition reserved a larger scratch arena.
    unsafe UnsafeMutableBufferPointer(start: baseAddress, count: count * 2)
      .initialize(repeating: DumpExtent(base: 0, bytes: 0))
    var index = 0
    while index < count {
      guard let raw = entry(UInt64(index)), raw.length != 0,
        raw.length <= UInt64.max - raw.base
      else { return nil }
      unsafe baseAddress.advanced(by: index).pointee = DumpExtent(base: raw.base, bytes: raw.length)
      // The second half of storage is one parallel metadata element per raw
      // entry. Its base carries the type so heap sorting extents carries the
      // association with no allocation and no bits stolen from an address.
      unsafe baseAddress.advanced(by: count + index).pointee = DumpExtent(
        base: UInt64(raw.type), bytes: 0)
      index += 1
    }
    let entries = unsafe UnsafeMutableBufferPointer(start: baseAddress, count: count)
    let types = unsafe UnsafeMutableBufferPointer(
      start: baseAddress.advanced(by: count), count: count)
    unsafe Self.sort(entries, types, count: count)

    var previousEnd: UInt64 = 0
    var sortedIndex = 0
    while sortedIndex < count {
      let item = unsafe entries[sortedIndex]
      guard sortedIndex == 0 || item.base >= previousEnd else { return nil }
      previousEnd = item.base + item.bytes
      sortedIndex += 1
    }

    // Rebuild as dumpable extents in sorted order. The type metadata moved
    // beside its extent through the heap sort, so this compaction is linear.
    var output = 0
    var currentBase: UInt64 = 0
    var currentBytes: UInt64 = 0
    var haveCurrent = false
    sortedIndex = 0
    while sortedIndex < count {
      let item = unsafe entries[sortedIndex]
      let type = UInt32(truncatingIfNeeded: unsafe types[sortedIndex].base)
      if memoryMapTypeIsKernelDumpEvidence(type) {
        if haveCurrent, item.base == currentBase + currentBytes {
          currentBytes += item.bytes
        } else {
          if haveCurrent {
            unsafe entries[output] = DumpExtent(base: currentBase, bytes: currentBytes)
            output += 1
          }
          currentBase = item.base
          currentBytes = item.bytes
          haveCurrent = true
        }
      }
      sortedIndex += 1
    }
    if haveCurrent {
      unsafe entries[output] = DumpExtent(base: currentBase, bytes: currentBytes)
      output += 1
    }
    guard output > 0, output <= Int(KernelDumpLayout.maxExtents) else { return nil }
    unsafe self.extents = UnsafeMutableBufferPointer(start: baseAddress, count: output)
    extentCount = UInt64(output)
    self.directMapPhysicalBase = directMapPhysicalBase
    self.directMapPhysicalBytes = directMapPhysicalBytes
    self.directMapVirtualBase = directMapVirtualBase
  }

  /// Extent `index` of the validated dump plan, or nil outside it.
  // Invariant: the index is checked against the initialized compacted prefix.
  @_semantics("tarwin.context.any")
  public func extent(_ index: UInt64) -> DumpExtent? {
    guard index < extentCount else { return nil }
    return unsafe extents[Int(index)]
  }

  /// The direct-map address of one whole extent, or nil when any byte lies
  /// outside the composition's declared readable physical map.
  @_semantics("tarwin.context.any")
  public func map(_ extent: DumpExtent) -> UnsafeRawPointer? {
    guard extent.bytes != 0, extent.base >= directMapPhysicalBase else { return nil }
    let offset = extent.base - directMapPhysicalBase
    guard offset <= directMapPhysicalBytes, extent.bytes <= directMapPhysicalBytes - offset
    else { return nil }
    let virtual = directMapVirtualBase + offset
    guard let bits = UInt(exactly: virtual) else { return nil }
    // Invariant: the caller's direct-map declaration, validated against the
    // extent above, is what makes this integer a readable mapped address;
    // the pointer is only returned, never dereferenced here.
    return unsafe UnsafeRawPointer(bitPattern: bits)
  }
}

/// The boot-time join of a validated memory inventory and the debug image's
/// writer-reservation memory plan.
///
/// The writer needs memory for its transfer buffer, queues and fixed panic
/// context. That memory is still ordinary kernel RAM in the raw boot map,
/// so dumping the inventory without subtraction would copy the very bytes
/// the writer is mutating while it writes them. This composition performs
/// both transformations while the boot services are still available: first
/// the boot memory map becomes the inventory's sorted kernel evidence, then
/// caller-supplied writer reservations are subtracted in the debug image's
/// fixed extent storage. Panic time only reads the result; it never sorts,
/// subtracts or allocates.
///
/// Reservation evidence follows `TarwinDebugImage.KernelDumpMemoryPlan`:
/// sorted by base, non-empty, non-overlapping and non-wrapping. A
/// reservation need not itself be marked as a memory-map entry because the
/// writer may reuse ordinary RAM; subtraction of any intersecting part of a
/// dumpable extent is the proof that the copied image cannot observe writer
/// mutation. Reservations outside kernel memory are conservatively invalid.
///
/// `inventoryStorage` and `planStorage` are separate pinned allocations with
/// the exact ownership rules of `KernelDumpMemoryInventory` and
/// `TarwinDebugImage.KernelDumpMemoryPlan`. The inventory buffer needs room
/// for raw input plus parallel sort metadata; the plan buffer needs sixteen
/// bytes for every post-subtraction extent, at most twice the inventory's
/// extent count plus one. Copying this composition copies no ownership of
/// either allocation.
@safe public struct KernelDumpBootMemoryPlan: ~Copyable, @unchecked Sendable {
  private let inventory: KernelDumpMemoryInventory
  private let memoryPlan: KernelDumpMemoryPlan

  /// Build the complete boot-time dump-memory plan. Nil means either the
  /// memory inventory, the writer reservations or the fixed extent storage
  /// failed their exact evidence rules; no partial panic-time plan is kept.
  // Invariant: both caller-pinned buffers are handed over exclusively and
  // remain pinned for the composition's life; closures are nonescaping boot
  // input and copied extent snapshots only.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    entryCount: UInt64,
    entry: (UInt64) -> (base: UInt64, length: UInt64, type: UInt32, attributes: UInt32)?,
    reservationCount: UInt64,
    reservation: (UInt64) -> DumpExtent?,
    inventoryStorage: UnsafeMutableBufferPointer<DumpExtent>,
    planStorage: UnsafeMutableRawBufferPointer,
    directMapPhysicalBase: UInt64,
    directMapPhysicalBytes: UInt64,
    directMapVirtualBase: UInt64
  ) {
    guard let bootInventory = unsafe KernelDumpMemoryInventory(
      entryCount: entryCount,
      entry: entry,
      storage: inventoryStorage,
      directMapPhysicalBase: directMapPhysicalBase,
      directMapPhysicalBytes: directMapPhysicalBytes,
      directMapVirtualBase: directMapVirtualBase),
      let bootMemoryPlan = unsafe KernelDumpMemoryPlan(
        memoryCount: bootInventory.extentCount,
        memoryRegion: { bootInventory.extent($0) },
        reservedCount: reservationCount,
        reservedRegion: reservation,
        storage: planStorage)
    else { return nil }
    inventory = bootInventory
    memoryPlan = consume bootMemoryPlan
  }

  /// The number of writer-subtracted extents in the committed dump image.
  @_semantics("tarwin.context.any")
  public var extentCount: UInt64 { memoryPlan.extentCount }

  /// Extent `index` after writer reservations have been subtracted, or nil
  /// outside the validated extent table.
  @_semantics("tarwin.context.any")
  public func extent(_ index: UInt64) -> DumpExtent? {
    memoryPlan.extent(index)
  }

  /// The direct-map address of one whole writer-subtracted extent, or nil
  /// when any byte lies outside the composition's declared readable physical
  /// map.
  @_semantics("tarwin.context.any")
  public func map(_ extent: DumpExtent) -> UnsafeRawPointer? {
    unsafe inventory.map(extent)
  }
}

/// Write the debug image's kernel memory dump using one validated inventory.
/// The result is exactly `TarwinDebugImage.writeKernelDump`'s result: the
/// inventory adds provenance and mapping discipline but no second storage
/// format, buffering rule or failure policy.
@_semantics("tarwin.context.any")
public func writePanicKernelMemoryDump<Device: PolledBlockDevice & ~Copyable>(
  debugImage: Bool,
  device: inout Device,
  context: DumpContext,
  inventory: KernelDumpMemoryInventory
) -> KernelDumpResult {
  unsafe writeKernelDump(
    debugImage: debugImage,
    device: &device,
    context: context,
    extentCount: inventory.extentCount,
    extent: { inventory.extent($0) },
    map: { unsafe inventory.map($0) })
}

/// Write the debug image's kernel memory dump using the complete boot-time
/// writer-subtracted memory plan. This is the panic-time half of the same
/// fixed composition: it performs no memory-map interpretation, reservation
/// subtraction or allocation, and its result is exactly
/// `TarwinDebugImage.writeKernelDump`'s result.
@_semantics("tarwin.context.any")
public func writePanicKernelMemoryDump<Device: PolledBlockDevice & ~Copyable>(
  debugImage: Bool,
  device: inout Device,
  context: DumpContext,
  memoryPlan: borrowing KernelDumpBootMemoryPlan
) -> KernelDumpResult {
  unsafe writeKernelDump(
    debugImage: debugImage,
    device: &device,
    context: context,
    extentCount: memoryPlan.extentCount,
    extent: { memoryPlan.extent($0) },
    map: { unsafe memoryPlan.map($0) })
}
