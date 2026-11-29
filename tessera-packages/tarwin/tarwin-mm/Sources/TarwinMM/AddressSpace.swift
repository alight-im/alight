import KCore

public enum MemoryProtection: UInt8, Equatable, Sendable {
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
  fileprivate var guardBefore: UInt64 = 0
  fileprivate var guardAfter: UInt64 = 0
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
    size: UInt64, protection: MemoryProtection, executeRight: Bool
  ) -> Bool {
    // One architecture has exactly one page size: object and address space
    // must agree, or offset and alignment arithmetic diverges silently.
    guard space.pageSize == Int(pageSize),
      let info = space.info(object), alignedTo(offset, alignment: pageSize),
      alignedTo(size, alignment: pageSize), offset <= UInt64(info.pages * space.pageSize),
      size <= UInt64(info.pages * space.pageSize) - offset
    else { return false }
    switch protection {
    case .read:
      return true
    case .readWrite:
      return !info.sealed
    case .readExecute:
      return executeRight && info.kind == .code && info.sealed
    }
  }

  /// Map an object range. A fixed base is valid only inside a reservation;
  /// dynamic placement never uses reservations. Guard extents are part of the
  /// collision check but are never represented as accessible mappings.
  public borrowing func map(
    space: borrowing MemoryObjectSpace, object: MemoryObjectHandle, objectOffset: UInt64,
    size: UInt64, fixedBase: UInt64?, dynamicBase: UInt64, protection: MemoryProtection,
    executeRight: Bool, guardBefore: UInt64 = 0, guardAfter: UInt64 = 0
  ) -> UInt64? {
    guard size != 0, alignedTo(dynamicBase, alignment: pageSize),
      alignedTo(guardBefore, alignment: pageSize), alignedTo(guardAfter, alignment: pageSize),
      validateObject(
        space, object: object, offset: objectOffset, size: size, protection: protection,
        executeRight: executeRight),
      let slot = mappings.indices.first(where: { !mappings[$0].active })
    else { return nil }
    let base: UInt64
    if let fixed = fixedBase {
      guard alignedTo(fixed, alignment: pageSize), reservationContains(fixed, length: size),
        fixed >= guardBefore, validExtent(fixed - guardBefore, length: size + guardBefore + guardAfter),
        !occupied(fixed - guardBefore, length: size + guardBefore + guardAfter)
      else { return nil }
      base = fixed
    } else {
      guard dynamicBase >= guardBefore,
        validExtent(dynamicBase - guardBefore, length: size + guardBefore + guardAfter),
        userRegion(dynamicBase, length: size, pageSize: pageSize, userBits: userBits) != 0,
        !occupied(dynamicBase - guardBefore, length: size + guardBefore + guardAfter),
        !reservationContains(dynamicBase, length: size), !reserved(dynamicBase, length: size)
      else { return nil }
      base = dynamicBase
    }
    mappings[slot].active = true
    mappings[slot].base = base
    mappings[slot].size = size
    mappings[slot].object = object
    mappings[slot].objectOffset = objectOffset
    mappings[slot].protection = protection
    mappings[slot].guardBefore = guardBefore
    mappings[slot].guardAfter = guardAfter
    return base
  }

  public borrowing func lookup(_ address: UInt64, write: Bool, execute: Bool) -> MappingInfo? {
    for i in mappings.indices where mappings[i].active {
      if address >= mappings[i].base && address < mappings[i].base + mappings[i].size {
        let offset = address - mappings[i].base
        let protection = mappings[i].protection
        if execute && protection != .readExecute { return nil }
        if write && protection != .readWrite { return nil }
        if !execute && protection == .readExecute && write { return nil }
        return MappingInfo(
          base: mappings[i].base, size: mappings[i].size,
          objectOffset: mappings[i].objectOffset + offset, protection: protection,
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
