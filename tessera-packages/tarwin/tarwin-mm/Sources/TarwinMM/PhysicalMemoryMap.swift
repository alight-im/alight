import KCore

/// Appendix A.1 memory-map kinds in their wire order. The attributes word is
/// preserved by the boot layer but is not ownership evidence for the memory
/// manager: only an explicit usable kind can feed the page allocator.
public enum PhysicalMemoryMapKind: UInt32, Equatable, Sendable {
  case usable = 0
  case reserved = 1
  case firmwareRuntimeCode = 2
  case firmwareRuntimeData = 3
  case acpiReclaimable = 4
  case acpiNVS = 5
  case persistent = 6
  case bootSet = 7
  case bootInformation = 8
  case panicRecord = 9
  case unusable = 10
}

/// One validated-memory-map descriptor after boot composition. This is the
/// memory manager's ownership input, independent of the TBIB byte encoding.
public struct PhysicalMemoryMapEntry: Equatable, Sendable {
  public internal(set) var base: UInt64
  public internal(set) var length: UInt64
  public internal(set) var kindValue: UInt32
  public internal(set) var attributes: UInt32

  public init(base: UInt64, length: UInt64, kind: PhysicalMemoryMapKind, attributes: UInt32 = 0) {
    self.base = base
    self.length = length
    kindValue = kind.rawValue
    self.attributes = attributes
  }

  public init?(base: UInt64, length: UInt64, kindValue: UInt32, attributes: UInt32 = 0) {
    guard PhysicalMemoryMapKind(rawValue: kindValue) != nil else { return nil }
    self.base = base
    self.length = length
    self.kindValue = kindValue
    self.attributes = attributes
  }

  public borrowing func kind() -> PhysicalMemoryMapKind? {
    PhysicalMemoryMapKind(rawValue: kindValue)
  }
}

public struct PhysicalMemoryInventory: Equatable, Sendable {
  public internal(set) var arenaCount: Int
  public internal(set) var usablePages: UInt64
  public internal(set) var usableBytes: UInt64

  public init(arenaCount: Int, usablePages: UInt64, usableBytes: UInt64) {
    self.arenaCount = arenaCount
    self.usablePages = usablePages
    self.usableBytes = usableBytes
  }
}

/// §32 bounds physical memory at 2^52 bytes. The bound also makes every
/// end-of-range computation here exact in UInt64.
public let physicalMemoryAddressLimit = UInt64(1) << 52

private func validMemoryEntry(_ entry: PhysicalMemoryMapEntry) -> Bool {
  guard entry.kind() != nil, validExtent(entry.base, length: entry.length) else { return false }
  return entry.base + entry.length <= physicalMemoryAddressLimit
}

/// The canonical TBIB map has already been ordered and made disjoint by the
/// boot-chain validator. The memory manager enforces the same ownership
/// invariant instead of guessing how overlapping firmware claims compose.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
public func validPhysicalMemoryMap(_ entries: UnsafeBufferPointer<PhysicalMemoryMapEntry>) -> Bool {
  guard !entries.isEmpty else { return false }
  var end: UInt64 = 0
  for i in entries.indices {
    let entry = unsafe entries[i]
    guard validMemoryEntry(entry) else { return false }
    if i != 0 && entry.base < end { return false }
    end = entry.base + entry.length
  }
  return true
}

private func usableKind(_ kind: PhysicalMemoryMapKind, reclaimACPI: Bool) -> Bool {
  if kind == .usable { return true }
  return reclaimACPI && kind == .acpiReclaimable
}

/// Visit maximal adjacent runs of memory whose ownership may pass to the
/// page allocator. ACPI-reclaimable memory remains excluded until the caller
/// states that the platform has finished reading the ACPI tables.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
private func forEachUsableRun(
  _ entries: UnsafeBufferPointer<PhysicalMemoryMapEntry>, reclaimACPI: Bool,
  emit: (UInt64, UInt64) -> Bool
) -> Bool {
  guard unsafe validPhysicalMemoryMap(entries) else { return false }
  var open = false
  var start: UInt64 = 0
  var end: UInt64 = 0

  for unsafe entry in unsafe entries {
    guard let kind = entry.kind() else { return false }
    let entryEnd = entry.base + entry.length
    if usableKind(kind, reclaimACPI: reclaimACPI) {
      if open && entry.base == end {
        end = entryEnd
      } else {
        if open && !emit(start, end) { return false }
        open = true
        start = entry.base
        end = entryEnd
      }
    } else if open {
      open = false
      if !emit(start, end) { return false }
    }
  }
  return !open || emit(start, end)
}

private func alignUp(_ value: UInt64, alignment: UInt64) -> UInt64 {
  value + (alignment - 1) - ((value + (alignment - 1)) & (alignment - 1))
}

private func alignDown(_ value: UInt64, alignment: UInt64) -> UInt64 {
  value & ~(alignment - 1)
}

/// Visit aligned 64-page leaf windows and the exact whole-page usable bitmap
/// inside each. Partial edge pages never become allocatable; bytes outside
/// the memory map or in non-usable kinds remain zero bits in the leaf mask.
// Invariant: the unsafe values are the caller's pointers and buffers, valid
// for this call by its contract, or this structure's own storage and
// addresses inside it. They are formed, compared or handed on here, with any
// count attached no larger than the storage it describes; the callees answer
// for their own accesses.
private func forEachUsableLeaf(
  _ entries: UnsafeBufferPointer<PhysicalMemoryMapEntry>, pageSize: UInt64,
  reclaimACPI: Bool,
  emit: (UInt64, UInt64) -> Bool
) -> Bool {
  guard pageSize == 4096 || pageSize == 16384 else { return false }
  let leafSpan = pageSize * 64
  return unsafe forEachUsableRun(entries, reclaimACPI: reclaimACPI) { rawStart, rawEnd in
    let pageStart = alignUp(rawStart, alignment: pageSize)
    let pageEnd = alignDown(rawEnd, alignment: pageSize)
    guard pageStart < pageEnd else { return true }

    var leafBase = alignDown(pageStart, alignment: leafSpan)
    while leafBase < pageEnd {
      let leafEnd = leafBase + leafSpan
      let firstByte = max(pageStart, leafBase)
      let endByte = min(pageEnd, leafEnd)
      let firstPage = (firstByte - leafBase) / pageSize
      let pages = (endByte - firstByte) / pageSize
      guard firstPage < 64, pages > 0, pages <= 64 - firstPage else { return false }
      let mask = pageMask(pages) << firstPage
      if !emit(leafBase, mask) { return false }
      leafBase = leafEnd
    }
    return true
  }
}

/// Compose the validated boot memory map into buddy leaves. The operation is
/// linear in map entries plus emitted leaves, uses no allocation, and uses a
/// counting pass so insufficient caller storage publishes no partial leaf.
/// `acpiReclaimable` is ownership evidence, not a heuristic: it may be true
/// only after the platform owner has finished using the ACPI tables.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
public func carvePhysicalMemoryArenas(
  _ entries: UnsafeBufferPointer<PhysicalMemoryMapEntry>, pageSize: UInt64,
  into arenas: UnsafeMutableBufferPointer<PageArena>, reclaimACPI: Bool = false
) -> PhysicalMemoryInventory? {
  var leafCount = 0
  var usablePages: UInt64 = 0
  var havePreviousLeaf = false
  var previousLeaf: UInt64 = 0
  guard
    unsafe forEachUsableLeaf(entries, pageSize: pageSize, reclaimACPI: reclaimACPI, emit: { leaf, mask in
      usablePages += UInt64(mask.nonzeroBitCount)
      if !havePreviousLeaf || leaf != previousLeaf {
        guard leafCount < Int.max else { return false }
        leafCount += 1
        previousLeaf = leaf
        havePreviousLeaf = true
      }
      return true
    }), leafCount <= arenas.count
  else { return nil }

  var arenaIndex = 0
  var writingCurrent = false
  var currentLeaf: UInt64 = 0
  guard
    unsafe forEachUsableLeaf(entries, pageSize: pageSize, reclaimACPI: reclaimACPI, emit: { leaf, mask in
      if writingCurrent && leaf == currentLeaf {
        guard unsafe arenas[arenaIndex - 1].usable & mask == 0 else { return false }
        unsafe arenas[arenaIndex - 1].usable |= mask
      } else {
        guard arenaIndex < arenas.count else { return false }
        unsafe arenas[arenaIndex] = makeArena(leaf, pageSize: pageSize, usable: mask)
        arenaIndex += 1
        currentLeaf = leaf
        writingCurrent = true
      }
      return true
    }), arenaIndex == leafCount
  else { return nil }

  return PhysicalMemoryInventory(
    arenaCount: leafCount, usablePages: usablePages, usableBytes: usablePages * pageSize)
}
