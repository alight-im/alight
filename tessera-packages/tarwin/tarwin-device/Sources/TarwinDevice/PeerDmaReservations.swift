// Peer-to-peer DMA consent reservations (Tarwin.md section 19.4 item 4).
// DeviceKit decides whether a consent is live; this kernel-side ledger owns
// how many installed mappings still depend on the aperture reservation that
// consent represents. The distinction matters when several mappings in one or
// more target domains share the same consent: the underlying reservation is
// released exactly once, and only after consent revocation, either immediately
// when no mappings remain or after the last mapping completes the mandatory
// detachment and invalidation sequence.

private struct PeerDmaReservationRecord {
  var consent: UInt64
  var references: UInt64
  var closed: Bool

  static var vacant: Self { Self(consent: 0, references: 0, closed: true) }
}

public enum PeerDmaReservationClose: Equatable {
  /// The reservation is closed. When it had no references, its underlying
  /// release also completed and the record is gone.
  case closed
  /// The reservation is closed, but the underlying release of a reference-free
  /// reservation remained uncertain. Retry `revoke` with the same operation.
  case uncertain
  /// No such reservation exists. For an exact consent identifier this is also
  /// the state after a close whose underlying release already completed.
  case absent
}

/// Fixed-storage, serialized reference-count ledger for peer DMA consent
/// reservations. The registry/domain composition calls `acquire` before it
/// installs a mapping authenticated by a live consent, `revoke` when
/// DeviceKit revokes that consent, and `release` only after one mapping has
/// finished the synchronous retirement sequence. A reservation is continuing
/// consent authority: releasing the last mapping while the consent is live
/// drops the reference count to zero but does not release the aperture
/// reservation, because the same consent may validly be mapped again.
/// Revocation closes it to new references without erasing live ones. The
/// underlying aperture reservation is released exactly once when both sides
/// of that lifetime have ended: the consent is revoked and no mapping
/// reference remains.
///
/// No operation allocates or walks the consent inventory. Records are reused
/// through a free list and every consent lookup is one open-addressed probe,
/// so cost stays flat as unrelated peer transfers accumulate.
public struct PeerDmaReservationLedger: ~Copyable {
  public static let maximumCapacity = 4096

  private let records: UnsafeMutablePointer<PeerDmaReservationRecord>
  private let free: UnsafeMutablePointer<Int32>
  private let byConsent: IndexTable
  private var freeCount: Int
  public private(set) var reservationCount = 0
  private let ownedStorage: UnsafeMutableRawPointer?

  public static func storageBytes(capacity: Int) -> Int? {
    guard (1...maximumCapacity).contains(capacity) else { return nil }
    return StorageCarver.bytes(PeerDmaReservationRecord.self, capacity)
      + StorageCarver.bytes(Int32.self, StorageCarver.tableSlots(capacity))
      + StorageCarver.bytes(Int32.self, capacity)
  }

  /// `storage` is exclusively the ledger's from here on: at least
  /// `storageBytes(capacity:)` bytes at a 16-byte aligned address, kept
  /// mapped for as long as the ledger exists.
  public init?(capacity: Int, storage: UnsafeMutableRawBufferPointer) {
    self.init(capacity: capacity, storage: storage, owned: nil)
  }

  init?(
    capacity: Int, storage: UnsafeMutableRawBufferPointer,
    owned: UnsafeMutableRawPointer?
  ) {
    guard let bytes = Self.storageBytes(capacity: capacity),
      let base = storage.baseAddress, storage.count >= bytes,
      UInt(bitPattern: base) & 15 == 0
    else { return nil }
    var carver = StorageCarver(base: base)
    records = carver.carve(
      PeerDmaReservationRecord.self, capacity, PeerDmaReservationRecord.vacant)
    byConsent = carver.table(capacity)
    free = carver.carve(Int32.self, capacity, -1)
    freeCount = capacity
    for i in 0..<capacity {
      // The first pop takes record zero. Keeping the order deterministic is
      // useful evidence in fault-injection tests; reuse order is not policy.
      free[i] = Int32(capacity - 1 - i)
    }
    ownedStorage = owned
  }

  deinit {
    // Invariant: non-nil only for the hosted constructor, which allocated
    // exactly this region and gave it to no one else.
    ownedStorage?.deallocate()
  }

  @inline(__always)
  private static func hash(_ consent: UInt64) -> UInt64 {
    mix(consent ^ 0x50e5_2a11_9c4d_7a3b)
  }

  private func index(of consent: UInt64) -> Int32? {
    guard consent != 0 else { return nil }
    let hash = Self.hash(consent)
    return byConsent.find(hash) { candidate in
      records[Int(candidate)].consent == consent
    }
  }

  private mutating func remove(_ index: Int32, consent: UInt64) {
    byConsent.remove(Self.hash(consent), index) { candidate in
      Self.hash(records[Int(candidate)].consent)
    }
    records[Int(index)] = .vacant
    free[freeCount] = index
    freeCount += 1
    reservationCount -= 1
  }

  /// Add one mapping's reference to a live consent reservation. False means
  /// the consent identifier is malformed, the ledger is full, the reservation
  /// is closed, or its reference count cannot be represented; the caller must
  /// not install the mapping. A reference-free unclosed reservation may be
  /// acquired again: it is still the same continuing consent authority.
  @discardableResult
  public mutating func acquire(consent: UInt64) -> Bool {
    guard consent != 0 else { return false }
    if let existing = index(of: consent) {
      let at = Int(existing)
      guard !records[at].closed, records[at].references < UInt64.max else { return false }
      records[at].references += 1
      return true
    }
    guard freeCount > 0 else { return false }
    freeCount -= 1
    let at = Int(free[freeCount])
    records[at] = PeerDmaReservationRecord(consent: consent, references: 1, closed: false)
    byConsent.insert(Self.hash(consent), Int32(at))
    reservationCount += 1
    return true
  }

  /// Close the consent to further mappings. Existing references remain owned
  /// by their mappings until `release`. If no references remain, this is also
  /// the moment the underlying reservation release runs. An uncertain release
  /// leaves the closed record in place and is retried by calling `revoke`
  /// again with the same idempotent operation; `.absent` means either that no
  /// such reservation was ever acquired or that this close already finished.
  @discardableResult
  public mutating func revoke(
    consent: UInt64, releaseReservation: () -> Bool
  ) -> PeerDmaReservationClose {
    guard let existing = index(of: consent) else { return .absent }
    let at = Int(existing)
    records[at].closed = true
    guard records[at].references == 0 else { return .closed }
    guard releaseReservation() else { return .uncertain }
    remove(existing, consent: consent)
    return .closed
  }

  /// Drop one retired mapping's reference. While the consent remains live,
  /// reaching zero releases nothing: the reservation is continuing authority
  /// and may be acquired again. Once the consent is closed, the final
  /// reference runs the underlying release. If that platform operation is
  /// uncertain, the reference remains at one so the same final release is
  /// retried; it is never skipped and never performed twice. False means the
  /// consent was unknown, had no reference for this mapping, or final release
  /// remained uncertain.
  @discardableResult
  public mutating func release(
    consent: UInt64, releaseReservation: () -> Bool
  ) -> Bool {
    guard let existing = index(of: consent) else { return false }
    let at = Int(existing)
    guard records[at].references != 0 else { return false }
    if records[at].references > 1 {
      records[at].references -= 1
      return true
    }
    if !records[at].closed {
      records[at].references = 0
      return true
    }
    guard releaseReservation() else { return false }
    records[at].references = 0
    remove(existing, consent: consent)
    return true
  }

  /// Current mapping references for one consent, nil when none is reserved.
  /// Zero is a live reservation with no currently installed mapping.
  public func references(for consent: UInt64) -> UInt64? {
    guard let existing = index(of: consent) else { return nil }
    return records[Int(existing)].references
  }

  /// Whether the consent has been closed to new mappings. Nil when the
  /// consent has no reservation in this ledger.
  public func isClosed(_ consent: UInt64) -> Bool? {
    guard let existing = index(of: consent) else { return nil }
    return records[Int(existing)].closed
  }
}

#if !hasFeature(Embedded)
  extension PeerDmaReservationLedger {
    /// Hosted convenience: a ledger over storage it allocates and frees.
    public init?(capacity: Int) {
      guard let bytes = Self.storageBytes(capacity: capacity) else { return nil }
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16)
      self.init(capacity: capacity, storage: storage, owned: storage.baseAddress)
    }
  }
#endif
