public struct WaitAddress: Equatable, Sendable {
  public internal(set) var frame: UInt64
  public internal(set) var offset: UInt32

  // width isn't part of the wake key: Sync.wake takes only an address.
  @_semantics("tarwin.context.any")
  public func same(_ other: WaitAddress) -> Bool {
    return frame == other.frame && offset == other.offset
  }

  // Validate after translating and pinning the shared physical page.
  @_semantics("tarwin.context.any")
  public func valid(_ pageBytes: UInt32, _ width: UInt32) -> Bool {
    if pageBytes != 4096 && pageBytes != 16384 { return false }
    if width != 4 && width != 8 { return false }
    return offset <= pageBytes - width && (offset & (width - 1)) == 0
  }

  /// The 32-bit PI wait-word layout: low 31 bits hold the owner thread
  /// identifier and bit 31 is the waiters flag. The owner bits are meaningful
  /// whether or not the first waiter has already set the flag.
  @_semantics("tarwin.context.any")
  public static func owner32(_ word: UInt64) -> UInt64? {
    guard word <= UInt64(UInt32.max) else { return nil }
    let owner = word & 0x7fff_ffff
    return owner == 0 ? nil : owner
  }

  @_semantics("tarwin.context.any")
  public static func waiters32(_ word: UInt64) -> Bool {
    word <= UInt64(UInt32.max) && word & 0x8000_0000 != 0
  }

  @_semantics("tarwin.context.any")
  public func bucketHash() -> UInt64 {
    // Mix the word offset into low bits even for a power-of-two bucket count.
    var h = frame ^ (UInt64(offset) &* 0x9E37_79B9_7F4A_7C15)
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
  }

  @_semantics("tarwin.context.any")
  public init(frame: UInt64, offset: UInt32) {
    self.frame = frame
    self.offset = offset
  }
}

// One intrusive wait record. The hash bucket lock serializes register,
// requeue, wake, timeout and cancellation, including the final word load.
// The scheduler owns the block/wake transition and inherited context.
public struct AddressWait {
  public internal(set) var key: WaitAddress
  public internal(set) var queued: Bool
  public internal(set) var owner: UInt64

  @_semantics("tarwin.context.any")
  public mutating func arm(
    _ target: WaitAddress, _ pageBytes: UInt32, _ width: UInt32,
    _ observed: UInt64, _ expected: UInt64, _ ownerId: UInt64
  ) -> Bool {
    if queued || !target.valid(pageBytes, width) || observed != expected { return false }
    if width == 4 && (observed >> 32) != 0 { return false }
    if ownerId != 0 && (width != 4 || WaitAddress.owner32(observed) != ownerId) { return false }
    key.frame = target.frame
    key.offset = target.offset
    owner = ownerId
    queued = true
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func remove(_ from: WaitAddress) -> Bool {
    if !queued || !key.same(from) { return false }
    queued = false
    owner = 0
    return true
  }

  // Caller holds both bucket locks in increasing index order.
  @_semantics("tarwin.context.any")
  public mutating func requeue(
    _ from: WaitAddress, _ to: WaitAddress,
    _ pageBytes: UInt32, _ width: UInt32, _ newOwner: UInt64
  ) -> Bool {
    if !queued || !key.same(from) || !to.valid(pageBytes, width) { return false }
    key.frame = to.frame
    key.offset = to.offset
    owner = newOwner
    return true
  }

  @_semantics("tarwin.context.any")
  public init(key: WaitAddress, queued: Bool, owner: UInt64) {
    self.key = key
    self.queued = queued
    self.owner = owner
  }
}
