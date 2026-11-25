// The trusted slot supplies the aperture, designated offsets and client
// process. A doorbell mapping is write-only, uncached and never executable
// (Tarwin.md section 22.3); a platform unable to enforce all three refuses
// the grant instead of substituting a readable mapping (Tarwin.md sections
// 22.3 and 22.8). `DoorbellEnforcement` is that decision; `grantDoorbell` reaches the
// platform's mapping hook only with a positive one.

/// What the client's own user translation can enforce for one device page
/// with no help from anything beneath it. The architecture port reports
/// these from the translation format it runs, never from a driver or client.
public struct DoorbellTranslationFacts: Equatable, Sendable {
  /// A user leaf that admits stores and faults loads, and that user code
  /// cannot widen by itself.
  public let writeWithoutRead: Bool
  /// A leaf with device-memory attributes: no caching, no gathering,
  /// reordering or speculative access.
  public let uncached: Bool
  /// A leaf user code cannot execute from.
  public let neverExecutable: Bool

  public init(writeWithoutRead: Bool, uncached: Bool, neverExecutable: Bool) {
    self.writeWithoutRead = writeWithoutRead
    self.uncached = uncached
    self.neverExecutable = neverExecutable
  }

  /// The stage-1 user translation of a native process on a supported
  /// instruction set. None of the three has a store-only user leaf the
  /// kernel controls:
  ///
  /// - aarch64: the access-permission bits and the indirect permission
  ///   encodings grant stores only together with loads. A permission overlay
  ///   can remove loads, but the overlay register is writable by user code.
  /// - x64: a writable page is readable; protection keys for user pages
  ///   are user-writable and cannot remove loads while keeping stores.
  /// - rv64: the W-without-R leaf is reserved, or a shadow-stack page that
  ///   ordinary stores cannot write.
  ///
  /// All three have uncached device attributes and a never-execute leaf.
  public static let nativeStageOne = DoorbellTranslationFacts(
    writeWithoutRead: false, uncached: true, neverExecutable: true)
}

/// What stands behind a designated doorbell page. This is trusted slot
/// state: the device registry derives it from how the device was enumerated,
/// never from the driver's request or the client.
public enum DoorbellBacking: Equatable, Sendable {
  /// Ordinary device memory: a load reaches the device, so only the
  /// client's translation can keep loads out.
  case memoryMapped
  /// Every access is delivered to a device model beneath this kernel (a
  /// paravirtual device of the hosting machine) instead of to memory. The
  /// flags are the model's enumerated contract for this page: it fails loads
  /// and instruction fetches back to the accessing processor as faults,
  /// returning no data and performing no device action.
  case trapped(loadsFault: Bool, fetchesFault: Bool)
}

/// Why a platform cannot enforce a doorbell mapping.
public enum DoorbellRefusal: Equatable, Sendable {
  /// Nothing keeps loads from succeeding.
  case readable
  /// The mapping could be cached or accessed speculatively.
  case cached
  /// Nothing keeps the page from being executed.
  case executable
}

/// Which mechanism makes a doorbell mapping write-only, or why none does.
public enum DoorbellEnforcement: Equatable, Sendable {
  /// The client's own translation is store-only.
  case translation
  /// The translation admits loads, and the device model beneath fails them.
  case deviceModel
  case refused(DoorbellRefusal)

  public var granted: Bool {
    if case .refused = self { return false }
    return true
  }

  /// Decide for one designated page. The client's leaf must be uncached and
  /// never executable in every case: a trapping device model does not make a
  /// cacheable or executable leaf safe. Loads are kept out by the leaf where
  /// the translation can, otherwise only by a device model that faults both
  /// loads and fetches.
  public static func decide(
    translation: DoorbellTranslationFacts, backing: DoorbellBacking
  ) -> DoorbellEnforcement {
    guard translation.uncached else { return .refused(.cached) }
    guard translation.neverExecutable else { return .refused(.executable) }
    if translation.writeWithoutRead { return .translation }
    switch backing {
    case .memoryMapped: return .refused(.readable)
    case .trapped(let loadsFault, let fetchesFault):
      guard loadsFault else { return .refused(.readable) }
      guard fetchesFault else { return .refused(.executable) }
      return .deviceModel
    }
  }
}

public struct DoorbellGrant: Equatable {
  public let process: UInt64
  public let page: UInt64
  public let slotEpoch: UInt64

  public init(process: UInt64, page: UInt64, slotEpoch: UInt64) {
    self.process = process
    self.page = page
    self.slotEpoch = slotEpoch
  }
}

/// Sorted caller-owned doorbell offset storage for one MMIO aperture.
/// Validation happens once while the slot is being bound; grants then use a
/// binary search rather than scanning every doorbell in the range. The buffer
/// is read-only slot metadata and must remain exclusively owned by that slot
/// until all grants are revoked.
public struct DoorbellPageSet: ~Copyable {
  public let apertureBytes: UInt64
  public let pageBytes: UInt64
  private let offsets: UnsafeBufferPointer<UInt64>

  public init?(
    storage: UnsafeBufferPointer<UInt64>, apertureBytes: UInt64, pageBytes: UInt64
  ) {
    guard pageBytes != 0, (pageBytes & (pageBytes - 1)) == 0, apertureBytes >= pageBytes
    else { return nil }
    var previous: UInt64? = nil
    for offset in storage {
      guard offset % pageBytes == 0, offset <= apertureBytes - pageBytes else { return nil }
      if let last = previous, last >= offset { return nil }
      previous = offset
    }
    self.apertureBytes = apertureBytes
    self.pageBytes = pageBytes
    offsets = storage
  }

  public func contains(_ offset: UInt64) -> Bool {
    var low = 0
    var high = offsets.count
    while low < high {
      let middle = low + (high - low) / 2
      if offsets[middle] < offset { low = middle + 1 } else { high = middle }
    }
    return low < offsets.count && offsets[low] == offset
  }
}

/// Reserve and install the write-only, uncached, never-executable page before
/// reporting success. `designated` is trusted slot state, not a client list.
/// A refused enforcement decision ends the grant before the mapping hook: no
/// reservation, revocation record or translation exists for it afterwards.
public func grantDoorbell(
  _ designated: borrowing DoorbellPageSet, _ grant: DoorbellGrant,
  _ liveEpoch: UInt64, enforcement: DoorbellEnforcement,
  _ reserveAndMapWriteOnlyUcNx: (UInt64, UInt64, UInt64, UInt64) -> Bool
) -> Bool {
  guard enforcement.granted, liveEpoch != 0, grant.process != 0,
    grant.slotEpoch == liveEpoch, designated.contains(grant.page)
  else { return false }
  // Reservation includes the slot's revocation record, before exposure.
  return reserveAndMapWriteOnlyUcNx(
    grant.process, grant.page, designated.pageBytes, liveEpoch)
}
