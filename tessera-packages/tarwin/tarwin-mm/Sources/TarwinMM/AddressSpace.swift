import KCore

public enum MemoryProtection: UInt8, Equatable, Sendable {
  case none = 0
  case read = 1
  case readWrite = 3
  case readExecute = 5
}

public enum MemoryArchitecture: UInt8, Equatable, Sendable {
  case aarch64 = 0
  case x64 = 1
  case rv64 = 2
}

/// §13.1 user-address widths. x64 uses 47 bits without LA57 and 56 bits with
/// it; rv64 uses 47 bits for Sv48 and 56 bits for Sv57. The 16 KiB aarch64
/// granule profile in the spec is four-level/47-bit only.
public func validUserAddressWidth(_ architecture: MemoryArchitecture, userBits: UInt8) -> Bool {
  switch architecture {
  case .aarch64:
    return userBits == 47
  case .x64, .rv64:
    return userBits == 47 || userBits == 56
  }
}

/// Page-table depth implied by the §13.1 translation mode.
public func addressTranslationLevels(_ architecture: MemoryArchitecture, userBits: UInt8) -> UInt8? {
  guard validUserAddressWidth(architecture, userBits: userBits) else { return nil }
  if architecture == .aarch64 || userBits == 47 { return 4 }
  return 5
}

/// Canonical high-half kernel range for a translation width. User addresses
/// occupy the low `2^userBits` bytes; the kernel range is the equally sized
/// high canonical half. The architecture package performs sign-bit details;
/// this predicate only accepts addresses wholly inside that kernel half.
public func kernelAddressRangeContains(
  _ architecture: MemoryArchitecture, userBits: UInt8, address: UInt64, length: UInt64
) -> Bool {
  guard validUserAddressWidth(architecture, userBits: userBits), length != 0 else { return false }
  let lower = UInt64(0) &- (UInt64(1) << UInt64(userBits))
  return address >= lower && length <= UInt64.max - address + 1
}

public struct MappingRecord {
  fileprivate var active = false
  fileprivate var base: UInt64 = 0
  fileprivate var size: UInt64 = 0
  fileprivate var object = MemoryObjectHandle(slot: -1, generation: 0)
  fileprivate var objectOffset: UInt64 = 0
  fileprivate var protection = MemoryProtection.read
  fileprivate var options: UInt32 = 0
  fileprivate var readRight = false
  fileprivate var writeRight = false
  fileprivate var executeRight = false
  fileprivate var guardBefore: UInt64 = 0
  fileprivate var guardAfter: UInt64 = 0
  /// Serialized range-operation scratch. Zero outside the operation; the
  /// fixed record itself carries the mark so range splitting never allocates.
  fileprivate var rangeMark: UInt8 = 0
  public init() {}
}

public struct ReservationRecord {
  fileprivate var active = false
  fileprivate var base: UInt64 = 0
  fileprivate var size: UInt64 = 0
  public init() {}
}

public struct MappingInfo: Equatable, Sendable {
  public let base: UInt64
  public let size: UInt64
  public let objectOffset: UInt64
  public let protection: MemoryProtection
  public let options: UInt32
  public let readRight: Bool
  public let writeRight: Bool
  public let executeRight: Bool
  public let object: MemoryObjectHandle
}

/// Fixed-capacity user address-space map. The records are policy and fault
/// routing metadata; architecture packages own the page-table writes and TLB
/// invalidation after a successful decision here.
public struct UserAddressSpace: ~Copyable {
  private let mappings: UnsafeMutableBufferPointer<MappingRecord>
  private let reservations: UnsafeMutableBufferPointer<ReservationRecord>
  public let architecture: MemoryArchitecture
  public let pageSize: UInt64
  public let userBits: UInt8

  public init?(
    mappings: UnsafeMutableBufferPointer<MappingRecord>,
    reservations: UnsafeMutableBufferPointer<ReservationRecord>,
    architecture: MemoryArchitecture, userBits: UInt8
  ) {
    guard !mappings.isEmpty, !reservations.isEmpty,
      validUserAddressWidth(architecture, userBits: userBits)
    else { return nil }
    let pageSize: UInt64 = architecture == .aarch64 ? 16384 : 4096
    for i in mappings.indices { mappings[i] = MappingRecord() }
    for i in reservations.indices { reservations[i] = ReservationRecord() }
    self.mappings = mappings
    self.reservations = reservations
    self.architecture = architecture
    self.pageSize = pageSize
    self.userBits = userBits
  }

  private func occupied(_ base: UInt64, length: UInt64) -> Bool {
    guard validExtent(base, length: length) else { return true }
    let end = base + length
    for i in mappings.indices where mappings[i].active {
      let first = mappings[i].base - mappings[i].guardBefore
      let last = mappings[i].base + mappings[i].size + mappings[i].guardAfter
      if base < last && end > first { return true }
    }
    return false
  }

  private func reserved(_ base: UInt64, length: UInt64) -> Bool {
    guard validExtent(base, length: length) else { return false }
    let end = base + length
    for i in reservations.indices where reservations[i].active {
      let rEnd = reservations[i].base + reservations[i].size
      if base < rEnd && end > reservations[i].base { return true }
    }
    return false
  }

  private func reservationContains(_ base: UInt64, length: UInt64) -> Bool {
    for i in reservations.indices where reservations[i].active {
      if fitsReservation(
        base, size: length, reservedBase: reservations[i].base,
        reservedSize: reservations[i].size)
      {
        return true
      }
    }
    return false
  }

  /// Reserve a fixed-address interval. The reservation itself owns no object;
  /// it only authorizes later fixed mappings inside it and excludes the range
  /// from dynamic placement.
  public borrowing func reserve(base: UInt64, size: UInt64) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      userRegion(base, length: size, pageSize: pageSize, userBits: userBits) != 0,
      !occupied(base, length: size), !reserved(base, length: size),
      let slot = reservations.indices.first(where: { !reservations[$0].active })
    else { return false }
    reservations[slot].active = true
    reservations[slot].base = base
    reservations[slot].size = size
    return true
  }

  public borrowing func unreserve(base: UInt64) -> Bool {
    guard let slot = reservations.indices.first(where: {
      reservations[$0].active && reservations[$0].base == base
    }) else { return false }
    for i in mappings.indices where mappings[i].active {
      if fitsReservation(
        mappings[i].base, size: mappings[i].size, reservedBase: reservations[slot].base,
        reservedSize: reservations[slot].size)
      {
        return false
      }
    }
    reservations[slot] = ReservationRecord()
    return true
  }

  private func validateObject(
    _ space: borrowing MemoryObjectSpace, object: MemoryObjectHandle, offset: UInt64,
    size: UInt64, protection: MemoryProtection, readRight: Bool, writeRight: Bool, executeRight: Bool
  ) -> Bool {
    // One architecture has exactly one page size: object and address space
    // must agree, or offset and alignment arithmetic diverges silently.
    guard space.pageSize == Int(pageSize),
      let info = space.info(object), alignedTo(offset, alignment: pageSize),
      alignedTo(size, alignment: pageSize), offset <= UInt64(info.pages * space.pageSize),
      size <= UInt64(info.pages * space.pageSize) - offset
    else { return false }
    switch protection {
    case .none:
      return true
    case .read:
      return readRight
    case .readWrite:
      return readRight && writeRight && space.permitsWriting(
        object, pageRange: Int(offset / pageSize)..<Int((offset + size) / pageSize))
    case .readExecute:
      return readRight && executeRight && info.kind == .code && info.sealed
    }
  }

  /// Map an object range. A fixed base is valid only inside a reservation;
  /// dynamic placement never uses reservations. Guard extents are part of the
  /// collision check but are never represented as accessible mappings.
  public borrowing func map(
    space: borrowing MemoryObjectSpace, object: MemoryObjectHandle, objectOffset: UInt64,
    size: UInt64, fixedBase: UInt64?, dynamicBase: UInt64, protection: MemoryProtection,
    writeRight: Bool, executeRight: Bool, readRight: Bool = true,
    guardBefore: UInt64 = 0, guardAfter: UInt64 = 0, options: UInt32 = 0
  ) -> UInt64? {
    let (sizeWithBefore, beforeOverflow) = size.addingReportingOverflow(guardBefore)
    let (guardedSize, afterOverflow) = sizeWithBefore.addingReportingOverflow(guardAfter)
    guard size != 0, options & ~UInt32(31) == 0, alignedTo(dynamicBase, alignment: pageSize),
      !beforeOverflow, !afterOverflow,
      alignedTo(guardBefore, alignment: pageSize), alignedTo(guardAfter, alignment: pageSize),
      validateObject(
        space, object: object, offset: objectOffset, size: size, protection: protection,
        readRight: readRight, writeRight: writeRight, executeRight: executeRight),
      let slot = mappings.indices.first(where: { !mappings[$0].active })
    else { return nil }
    let base: UInt64
    if let fixed = fixedBase {
      guard alignedTo(fixed, alignment: pageSize), reservationContains(fixed, length: size),
        fixed >= guardBefore, validExtent(fixed - guardBefore, length: guardedSize),
        !occupied(fixed - guardBefore, length: guardedSize)
      else { return nil }
      base = fixed
    } else {
      guard dynamicBase >= guardBefore,
        validExtent(dynamicBase - guardBefore, length: guardedSize),
        userRegion(dynamicBase - guardBefore, length: guardedSize,
          pageSize: pageSize, userBits: userBits) != 0,
        !occupied(dynamicBase - guardBefore, length: guardedSize),
        !reserved(dynamicBase - guardBefore, length: guardedSize)
      else { return nil }
      base = dynamicBase
    }
    mappings[slot].active = true
    mappings[slot].base = base
    mappings[slot].size = size
    mappings[slot].object = object
    mappings[slot].objectOffset = objectOffset
    mappings[slot].protection = protection
    mappings[slot].options = options & UInt32(
      MemoryCallConstants.mapPrivate | MemoryCallConstants.mapHugePages)
    if fixedBase != nil { mappings[slot].options |= UInt32(MemoryCallConstants.mapFixed) }
    if guardBefore != 0 { mappings[slot].options |= UInt32(MemoryCallConstants.mapGuardBelow) }
    if guardAfter != 0 { mappings[slot].options |= UInt32(MemoryCallConstants.mapGuardAbove) }
    mappings[slot].readRight = readRight
    mappings[slot].writeRight = writeRight
    mappings[slot].executeRight = executeRight
    mappings[slot].guardBefore = guardBefore
    mappings[slot].guardAfter = guardAfter
    return base
  }

  public borrowing func lookup(_ address: UInt64, write: Bool, execute: Bool) -> MappingInfo? {
    for i in mappings.indices where mappings[i].active {
      if address >= mappings[i].base && address < mappings[i].base + mappings[i].size {
        let offset = address - mappings[i].base
        let protection = mappings[i].protection
        if protection == .none { return nil }
        if execute && protection != .readExecute { return nil }
        if write && protection != .readWrite { return nil }
        if !execute && protection == .readExecute && write { return nil }
        return MappingInfo(
          base: mappings[i].base, size: mappings[i].size,
          objectOffset: mappings[i].objectOffset + offset, protection: protection,
          options: mappings[i].options,
          readRight: mappings[i].readRight, writeRight: mappings[i].writeRight,
          executeRight: mappings[i].executeRight,
          object: mappings[i].object)
      }
    }
    return nil
  }

  /// §13.5 end-to-end user fault composition: the architecture layer supplies
  /// the faulting address and access type; the mapping lookup validates the
  /// protection, the object fault driver restores compressed or swapped
  /// backing, and the result is exactly the translation permission that may
  /// be published. An unmapped or protection-violating access is an
  /// exception; no backing state ever falls back to zero-filled data.
  public borrowing func resolveFault(
    space: borrowing MemoryObjectSpace, address: UInt64, write: Bool, execute: Bool,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    fileReadAhead: FileReadAheadContext? = nil
  ) -> ObjectFaultResolution {
    guard space.pageSize == Int(pageSize),
      let info = lookup(address, write: write, execute: execute)
    else { return .exception }
    let page = Int(info.objectOffset / UInt64(space.pageSize))
    let writable = write && info.protection == .readWrite
    return space.resolveFault(
      info.object, page: page, writable: writable,
      frameScratch: frameScratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: swapInput,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
      upgradeFilePage: upgradeFilePage, fileReadAhead: fileReadAhead)
  }

  /// §13.2/§13.5 transparent large-page promotion decision for the faulting
  /// address. This is the mm-visible half of the predicate: the whole large
  /// page must lie inside one mapping (which is uniform in protection by
  /// construction) and every base page in the extent must be backed by a
  /// resident frame — holes, compressed pages and swapped pages are not
  /// populated. Physical contiguity of the frames is the allocator's
  /// property; copy-on-write frames count as populated because the large
  /// translation is split again before any private copy replaces part of the
  /// extent.
  public borrowing func largePagePromotion(
    space: borrowing MemoryObjectSpace, address: UInt64, kind: LargePageKind
  ) -> Bool {
    guard space.pageSize == Int(pageSize),
      let info = lookup(address, write: false, execute: false)
    else { return false }
    let size = largePageSize(architecture, kind: kind)
    guard size != 0, size % pageSize == 0 else { return false }
    let largeBase = address - address % size
    guard withinRange(largeBase, length: size, lower: info.base, upper: info.base + info.size)
    else { return false }
    let pagesPerLarge = Int(size / pageSize)
    // `info.objectOffset` is the object offset of the faulting address, so
    // the large extent's first byte is that offset minus the distance the
    // faulting address sits above the extent base.
    let firstPage = Int((info.objectOffset - (address - largeBase)) / UInt64(space.pageSize))
    var populated = 0
    for page in firstPage..<(firstPage + pagesPerLarge) {
      guard let backing = space.faultBacking(info.object, page: page),
        backing == .resident || backing == .copyOnWrite
      else { return false }
      populated += 1
    }
    // Population alone is insufficient: one transparent large translation is
    // one physical extent. The frame allocator normally supplies contiguous
    // runs, while reclaim, decommit and recommit may fragment them; in that
    // state the correct action is to retain base translations until a merge
    // can recreate contiguity.
    guard space.residentPhysicallyContiguous(
      info.object, pageRange: firstPage..<(firstPage + pagesPerLarge))
    else { return false }
    return canPromoteLargePage(
      architecture: architecture, kind: kind, mappingBase: info.base, mappingSize: info.size,
      largeBase: largeBase, populatedBytes: UInt64(populated) * pageSize,
      uniformPermissions: true)
  }

  /// Unmap a whole mapping. Partial unmap is rejected because it would split
  /// object-offset accounting and any transparent large-page state without an
  /// explicit spec operation.
  public borrowing func unmap(base: UInt64) -> Bool {
    guard let slot = mappings.indices.first(where: {
      mappings[$0].active && mappings[$0].base == base
    }) else { return false }
    mappings[slot] = MappingRecord()
    return true
  }

  /// The mapping record holding a bisected fragment, for range operations.
  private func freeMappingSlots() -> Int {
    var count = 0
    for i in mappings.indices where !mappings[i].active { count += 1 }
    return count
  }

  /// Mark every mapping overlapping [base, base+size) in its fixed record.
  /// The operation is serialized and clears each mark before transforming the
  /// record, so this supplies hit storage without a heap-allocated slot list.
  private func markOverlapping(_ base: UInt64, size: UInt64) -> Int {
    let end = base + size
    var count = 0
    for i in mappings.indices {
      mappings[i].rangeMark = 0
      guard mappings[i].active else { continue }
      if base < mappings[i].base + mappings[i].size && end > mappings[i].base {
        mappings[i].rangeMark = 1
        count += 1
      }
    }
    return count
  }

  private func clearRangeMarks() {
    for i in mappings.indices { mappings[i].rangeMark = 0 }
  }

  /// Bytes of [base, base+size) covered by mappings. Mappings cannot overlap
  /// one another, so a sum exact to `size` proves contiguous coverage without
  /// sorting their records by address.
  private func coveredBytes(_ base: UInt64, size: UInt64) -> UInt64? {
    let end = base + size
    var covered: UInt64 = 0
    for i in mappings.indices where mappings[i].active {
      let start = max(base, mappings[i].base)
      let finish = min(end, mappings[i].base + mappings[i].size)
      guard start < finish else { continue }
      let (sum, overflow) = covered.addingReportingOverflow(finish - start)
      guard !overflow else { return nil }
      covered = sum
    }
    return covered
  }

  /// Split the mapping in slot at the interior boundary `at`, keeping the
  /// head in place and moving the tail into a free slot. Returns the tail
  /// slot or nil when no capacity remains. No aliases: the tail's object
  /// offset advances exactly by the head length.
  private func splitMapping(_ slot: Int, at boundary: UInt64) -> Int? {
    let headLength = boundary - mappings[slot].base
    guard headLength != 0, headLength < mappings[slot].size,
      let tail = mappings.indices.first(where: { !mappings[$0].active })
    else { return nil }
    mappings[tail] = mappings[slot]
    mappings[tail].rangeMark = 0
    mappings[tail].base = boundary
    mappings[tail].size = mappings[slot].size - headLength
    mappings[tail].objectOffset = mappings[slot].objectOffset + headLength
    mappings[slot].size = headLength
    // Guards belong to the outer edges of the original extent only: the
    // interior boundary the split creates is never guarded.
    mappings[slot].guardAfter = 0
    mappings[tail].guardBefore = 0
    mappings[slot].options &= ~UInt32(MemoryCallConstants.mapGuardAbove)
    mappings[tail].options &= ~UInt32(MemoryCallConstants.mapGuardBelow)
    return tail
  }

  /// Unmap every page of [base, base+size), splitting partial edge mappings
  /// exactly once each. Atomic: capacity and alignment are validated before
  /// any record changes, so false leaves every record untouched. The page
  /// tables and TLB are the composition layer's concern after success. The
  /// removal callback is serialized foreign bookkeeping only; it must not
  /// reenter this address space.
  public borrowing func unmapRange(
    base: UInt64, size: UInt64,
    removedMapping: ((MemoryObjectHandle, UInt64) -> Void)? = nil
  ) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      validExtent(base, length: size)
    else { return false }
    let hitCount = markOverlapping(base, size: size)
    if hitCount == 0 { return true }
    let end = base + size
    // A straddling mapping (both edges inside) needs two records: the
    // existing slot plus two free slots. Interior-edge mappings need one.
    var extra = 0
    for slot in mappings.indices where mappings[slot].active && mappings[slot].rangeMark != 0 {
      let m = mappings[slot]
      let coversHead = m.base < base
      let coversTail = m.base + m.size > end
      if coversHead && coversTail { extra += 2 }
      else if coversHead || coversTail { extra += 1 }
    }
    guard extra <= freeMappingSlots() else {
      clearRangeMarks()
      return false
    }
    // Split straddlers and edge mappings first so removal is exact. Marks are
    // cleared before splitting because the new fragments must not be mistaken
    // for additional original hits when their slots appear later in the table.
    for slot in mappings.indices {
      guard mappings[slot].active, mappings[slot].rangeMark != 0 else { continue }
      let originalBase = mappings[slot].base
      let originalEnd = mappings[slot].base + mappings[slot].size
      mappings[slot].rangeMark = 0
      if originalBase < base && originalEnd > end {
        guard let tailSlot = splitMapping(slot, at: base),
          splitMapping(tailSlot, at: end) != nil
        else {
          clearRangeMarks()
          return false
        }
      } else if originalBase < base {
        guard splitMapping(slot, at: base) != nil else {
          clearRangeMarks()
          return false
        }
      } else if originalEnd > end {
        guard splitMapping(slot, at: end) != nil else {
          clearRangeMarks()
          return false
        }
      }
    }
    for slot in mappings.indices where mappings[slot].active {
      if mappings[slot].base >= base && mappings[slot].base + mappings[slot].size <= end {
        if let removedMapping { removedMapping(mappings[slot].object, mappings[slot].size) }
        mappings[slot] = MappingRecord()
      }
    }
    return true
  }

  /// Unmap and release exactly the requested portion of each reservation.
  /// Both mapping and reservation capacity are checked before mutation.
  public borrowing func unmapAndReleaseRange(
    base: UInt64, size: UInt64,
    removedMapping: ((MemoryObjectHandle, UInt64) -> Void)? = nil
  ) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      validExtent(base, length: size)
    else { return false }
    let end = base + size
    var inactive = 0
    var whole = 0
    var splits = 0
    for i in reservations.indices {
      let reservation = reservations[i]
      if !reservation.active {
        inactive += 1
        continue
      }
      let reservationEnd = reservation.base + reservation.size
      guard base < reservationEnd && end > reservation.base else { continue }
      if base <= reservation.base && end >= reservationEnd {
        whole += 1
      } else if reservation.base < base && reservationEnd > end {
        splits += 1
      }
    }
    // Split reservations need one fresh record each. Completely covered
    // reservations become fresh records before any split is consumed, so the
    // capacity check is exact regardless of their order in the fixed table.
    guard splits <= inactive + whole,
      unmapRange(base: base, size: size, removedMapping: removedMapping)
    else { return false }
    for i in reservations.indices where reservations[i].active {
      let reservationEnd = reservations[i].base + reservations[i].size
      if base <= reservations[i].base && end >= reservationEnd {
        reservations[i] = ReservationRecord()
      }
    }
    for i in reservations.indices {
      guard reservations[i].active else { continue }
      let reservationEnd = reservations[i].base + reservations[i].size
      guard base < reservationEnd && end > reservations[i].base else { continue }
      if reservations[i].base < base && reservationEnd > end {
        guard let tail = reservations.indices.first(where: { !reservations[$0].active })
        else { return false }
        reservations[tail].active = true
        reservations[tail].base = end
        reservations[tail].size = reservationEnd - end
        reservations[i].size = base - reservations[i].base
      } else if reservations[i].base < base {
        reservations[i].size = base - reservations[i].base
      } else {
        reservations[i].base = end
        reservations[i].size = reservationEnd - end
      }
    }
    return true
  }

  /// Visit the bytes actually mapped in a range, independent of reservations
  /// and holes. The visit occurs before any range transformation.
  public borrowing func forEachMappedOverlap(
    base: UInt64, size: UInt64, _ visit: (MemoryObjectHandle, UInt64) -> Void
  ) {
    guard size != 0, validExtent(base, length: size) else { return }
    let end = base + size
    for i in mappings.indices where mappings[i].active {
      let mappingEnd = mappings[i].base + mappings[i].size
      let start = max(base, mappings[i].base)
      let finish = min(end, mappingEnd)
      if start < finish { visit(mappings[i].object, finish - start) }
    }
  }

  /// Change protection on every page of [base, base+size), splitting partial
  /// edge mappings as unmapRange does. Every fragment must satisfy the same
  /// object-state validation as a fresh map with the new protection; any
  /// failure leaves all records unchanged.
  public borrowing func protectRange(
    base: UInt64, size: UInt64, protection: MemoryProtection,
    space: borrowing MemoryObjectSpace
  ) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      validExtent(base, length: size)
    else { return false }
    let end = base + size
    let hitCount = markOverlapping(base, size: size)
    // The whole range must be covered: protecting an unmapped page is never
    // a silent partial success. Non-overlapping mappings make the exact byte
    // sum equivalent to contiguous coverage, without sorting or allocating.
    guard hitCount != 0, coveredBytes(base, size: size) == size else {
      clearRangeMarks()
      return false
    }
    var extra = 0
    for slot in mappings.indices where mappings[slot].active && mappings[slot].rangeMark != 0 {
      let m = mappings[slot]
      let coversHead = m.base < base
      let coversTail = m.base + m.size > end
      if coversHead && coversTail { extra += 2 }
      else if coversHead || coversTail { extra += 1 }
      let overlapStart = max(base, m.base)
      let overlapEnd = min(end, m.base + m.size)
      guard validateObject(
        space, object: m.object, offset: m.objectOffset + overlapStart - m.base,
        size: overlapEnd - overlapStart,
        protection: protection, readRight: m.readRight,
        writeRight: m.writeRight, executeRight: m.executeRight)
      else {
        clearRangeMarks()
        return false
      }
    }
    guard extra <= freeMappingSlots() else {
      clearRangeMarks()
      return false
    }
    for slot in mappings.indices {
      guard mappings[slot].active, mappings[slot].rangeMark != 0 else { continue }
      let originalBase = mappings[slot].base
      let originalEnd = mappings[slot].base + mappings[slot].size
      mappings[slot].rangeMark = 0
      if originalBase < base && originalEnd > end {
        guard let tailSlot = splitMapping(slot, at: base),
          splitMapping(tailSlot, at: end) != nil
        else {
          clearRangeMarks()
          return false
        }
      } else if originalBase < base {
        guard splitMapping(slot, at: base) != nil else {
          clearRangeMarks()
          return false
        }
      } else if originalEnd > end {
        guard splitMapping(slot, at: end) != nil else {
          clearRangeMarks()
          return false
        }
      }
    }
    for slot in mappings.indices where mappings[slot].active {
      if mappings[slot].base >= base && mappings[slot].base + mappings[slot].size <= end {
        mappings[slot].protection = protection
      }
    }
    return true
  }

  /// Whether any live mapping of `object` covers part of the object byte
  /// range [offset, offset+length). Resize uses this exact object-interval
  /// test; virtual address layout and mapping splits are irrelevant.
  public borrowing func objectRangeIsMapped(
    _ object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> Bool {
    guard length != 0, offset <= UInt64.max - length else { return false }
    let end = offset + length
    for i in mappings.indices where mappings[i].active && mappings[i].object == object {
      let mappedEnd = mappings[i].objectOffset + mappings[i].size
      if offset < mappedEnd && end > mappings[i].objectOffset { return true }
    }
    return false
  }

  /// Describe the mapping or reservation containing `address` without
  /// access-type filtering: nil when nothing covers it.
  public borrowing func queryMapping(_ address: UInt64) -> MappingInfo? {
    for i in mappings.indices where mappings[i].active {
      if address >= mappings[i].base && address < mappings[i].base + mappings[i].size {
        return MappingInfo(
          base: mappings[i].base, size: mappings[i].size,
          objectOffset: mappings[i].objectOffset, protection: mappings[i].protection,
          options: mappings[i].options,
          readRight: mappings[i].readRight, writeRight: mappings[i].writeRight,
          executeRight: mappings[i].executeRight,
          object: mappings[i].object)
      }
    }
    return nil
  }

  /// Retire every mapping when its owning address space is torn down.
  public borrowing func drainMappings(_ visit: (MemoryObjectHandle, UInt64) -> Void) {
    for i in mappings.indices where mappings[i].active {
      visit(mappings[i].object, mappings[i].size)
      mappings[i] = MappingRecord()
    }
  }

  /// The reservation extent containing `address`, for query and release
  /// composition. nil when no active reservation covers it.
  public borrowing func queryReservation(_ address: UInt64) -> (base: UInt64, size: UInt64)? {
    for i in reservations.indices where reservations[i].active {
      if address >= reservations[i].base && address < reservations[i].base + reservations[i].size {
        return (reservations[i].base, reservations[i].size)
      }
    }
    return nil
  }

  /// §13.13 process memory accounting for ProcessInfo production. mapped is
  /// the sum of active mapping extents, excluding guard pages because they
  /// own no object bytes; reservations are unmapped address space and count
  /// in neither total. resident is private resident memory: clone-shared
  /// frames belong to the object, not to this process's private footprint,
  /// and duplicate mappings of one frame in this same address space are
  /// counted once rather than once per virtual alias.
  public borrowing func mappedAndResidentBytes(
    objects: borrowing MemoryObjectSpace
  ) -> (mapped: UInt64, resident: UInt64) {
    var mapped: UInt64 = 0
    var residentPages = 0
    for i in mappings.indices where mappings[i].active {
      mapped = addCharge(mapped, b: mappings[i].size)
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      for page in firstPage..<lastPage {
        if objects.claimPrivateResidentPageForFootprint(mappings[i].object, page: page) {
          residentPages += 1
        }
      }
    }
    for i in mappings.indices where mappings[i].active {
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      objects.clearFootprintMarks(mappings[i].object, pageRange: firstPage..<lastPage)
    }
    return (mapped, UInt64(residentPages) * pageSize)
  }

  /// Find a gap for the mapping and its guards at or above `floor`. The
  /// returned mapping base, rather than the lower guard, is aligned.
  public borrowing func firstFit(
    size: UInt64, floor: UInt64, guardBefore: UInt64 = 0, guardAfter: UInt64 = 0,
    alignment: UInt64? = nil
  ) -> UInt64? {
    let (sizeWithBefore, beforeOverflow) = size.addingReportingOverflow(guardBefore)
    let (guardedSize, afterOverflow) = sizeWithBefore.addingReportingOverflow(guardAfter)
    let alignment = alignment ?? pageSize
    guard size != 0, !beforeOverflow, !afterOverflow,
      alignment >= pageSize, alignment & (alignment - 1) == 0,
      alignedTo(floor, alignment: pageSize), alignedTo(size, alignment: pageSize),
      alignedTo(guardBefore, alignment: pageSize), alignedTo(guardAfter, alignment: pageSize),
      validExtent(floor, length: guardedSize),
      userRegion(floor, length: guardedSize, pageSize: pageSize, userBits: userBits) != 0
    else { return nil }
    func alignedCandidate(_ start: UInt64) -> UInt64? {
      let (mappingBase, baseOverflow) = start.addingReportingOverflow(guardBefore)
      guard !baseOverflow else { return nil }
      let remainder = mappingBase % alignment
      let increment = remainder == 0 ? 0 : alignment - remainder
      let (result, overflow) = start.addingReportingOverflow(increment)
      return overflow ? nil : result
    }
    guard var candidate = alignedCandidate(floor) else { return nil }
    while validExtent(candidate, length: guardedSize)
      && userRegion(candidate, length: guardedSize, pageSize: pageSize, userBits: userBits) != 0
    {
      var blocked = false
      var skip = candidate
      for i in mappings.indices where mappings[i].active {
        let first = mappings[i].base - mappings[i].guardBefore
        let last = mappings[i].base + mappings[i].size + mappings[i].guardAfter
        if candidate < last && candidate + guardedSize > first {
          blocked = true
          skip = max(skip, last)
        }
      }
      for i in reservations.indices where reservations[i].active {
        let rEnd = reservations[i].base + reservations[i].size
        if candidate < rEnd && candidate + guardedSize > reservations[i].base {
          blocked = true
          skip = max(skip, rEnd)
        }
      }
      if !blocked { return candidate + guardBefore }
      guard skip > candidate, let next = alignedCandidate(skip) else { return nil }
      candidate = next
    }
    return nil
  }
}

/// Random slide within the requested entropy, page aligned. The caller mixes
/// boot entropy separately for executable images, stacks and heap spans; this
/// function never derives one region's slide from another's.
public func randomSlide(_ entropyBits: UInt8, pageSize: UInt64, random: UInt64) -> UInt64? {
  guard entropyBits <= 32, pageSize == 4096 || pageSize == 16384 else { return nil }
  let quantum = pageSize << UInt64(entropyBits)
  guard quantum >= pageSize else { return nil }
  return (random % (UInt64(1) << UInt64(entropyBits))) * pageSize
}

public enum LargePageKind: UInt8, Equatable, Sendable {
  case none = 0
  case aarch64Contiguous2MiB = 1
  case aarch64Block32MiB = 2
  case aarch64Direct64GiB = 3
  case x64Page2MiB = 4
  case x64Page1GiB = 5
  case rv64Napot64KiB = 6
  case rv64Page2MiB = 7
  case rv64Page1GiB = 8
}

public func largePageSize(_ architecture: MemoryArchitecture, kind: LargePageKind) -> UInt64 {
  switch (architecture, kind) {
  case (.aarch64, .aarch64Contiguous2MiB): return 2 * 1024 * 1024
  case (.aarch64, .aarch64Block32MiB): return 32 * 1024 * 1024
  case (.aarch64, .aarch64Direct64GiB): return 64 * 1024 * 1024 * 1024
  case (.x64, .x64Page2MiB), (.rv64, .rv64Page2MiB): return 2 * 1024 * 1024
  case (.x64, .x64Page1GiB), (.rv64, .rv64Page1GiB): return 1024 * 1024 * 1024
  case (.rv64, .rv64Napot64KiB): return 64 * 1024
  default: return 0
  }
}

/// Transparent promotion is legal only when the whole large page is inside
/// one mapping, aligned, fully populated and uniform in permission. Otherwise
/// the kernel keeps or reinstalls base pages; faults use the same predicate
/// for merge and COW/decommit use it negatively for split.
public func canPromoteLargePage(
  architecture: MemoryArchitecture, kind: LargePageKind, mappingBase: UInt64,
  mappingSize: UInt64, largeBase: UInt64, populatedBytes: UInt64, uniformPermissions: Bool
) -> Bool {
  let size = largePageSize(architecture, kind: kind)
  guard size != 0, uniformPermissions, alignedTo(largeBase, alignment: size),
    validExtent(largeBase, length: size), populatedBytes == size,
    withinRange(largeBase, length: size, lower: mappingBase, upper: mappingBase + mappingSize)
  else { return false }
  return true
}

public enum MemoryRandomizationRegion: UInt8, Equatable, Sendable {
  case executableImage = 0
  case frameworkImage = 1
  case stack = 2
  case heapSpan = 3
  case gpuAddressSpace = 4
  case kernelImage = 5
}

public func requiredRandomEntropy(_ region: MemoryRandomizationRegion) -> UInt8 {
  switch region {
  case .executableImage, .frameworkImage: return 28
  case .stack, .heapSpan: return 30
  case .gpuAddressSpace: return 24
  case .kernelImage: return 18
  }
}

/// The architecture tables give the same entropy on all three reference ISAs.
/// A slide may be zero; entropy is a property of the draw width, not of the
/// resulting displacement.
public func validRandomDraw(
  _ region: MemoryRandomizationRegion, entropyBits: UInt8, draw: UInt64
) -> Bool {
  let required = requiredRandomEntropy(region)
  return entropyBits == required && required < 64 && draw < (UInt64(1) << UInt64(required))
}
