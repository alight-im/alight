// The trusted slot supplies the aperture, designated offsets and client
// process. A platform that cannot enforce write-only MMIO returns false
// from mapWriteOnlyUcNx, rather than substituting a readable mapping.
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
public func grantDoorbell(
  _ designated: borrowing DoorbellPageSet, _ grant: DoorbellGrant,
  _ liveEpoch: UInt64,
  _ reserveAndMapWriteOnlyUcNx: (UInt64, UInt64, UInt64, UInt64) -> Bool
) -> Bool {
  guard liveEpoch != 0, grant.process != 0, grant.slotEpoch == liveEpoch,
    designated.contains(grant.page)
  else { return false }
  // Reservation includes the slot's revocation record, before exposure.
  return reserveAndMapWriteOnlyUcNx(
    grant.process, grant.page, designated.pageBytes, liveEpoch)
}
