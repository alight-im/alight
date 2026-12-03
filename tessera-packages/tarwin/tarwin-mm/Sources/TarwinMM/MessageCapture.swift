/// One captured message: the memory object that holds its bytes from page 0.
public struct MessageCaptureRecord {
  fileprivate var object: MemoryObjectHandle?
  fileprivate var byteCount = 0
  fileprivate var generation: UInt32 = 1
  fileprivate var state = MessageCaptureState.free
  fileprivate var next = -1
  public init() {}
}

private enum MessageCaptureState: UInt8 {
  case free, reserved, live, retiring
}

/// The captures of large channel messages (§16.1): which memory object holds
/// each queued message's pages until its one release. The storage is the
/// composition's, so the number of messages that can be queued as pages at
/// once is the storage it gives. Every operation is constant time.
///
/// A token names a slot and the generation of its use, so a token that was
/// released never names the slot's next capture. Tokens are never zero.
///
/// A release whose object cannot be destroyed yet keeps its slot until
/// `nextRetiring` hands it out again and `finishRetiring` frees it; nothing
/// is dropped unowned.
public struct MessageCaptureTable: ~Copyable {
  private let records: RecordTable<MessageCaptureRecord>
  private var freeHead = -1
  private var retiringHead = -1
  /// Captures that hold an object: published, or released and not yet
  /// destroyed.
  public private(set) var held = 0

  /// `storage` is pinned for the table's life and is rewritten here.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(storage: UnsafeMutableBufferPointer<MessageCaptureRecord>) {
    guard !storage.isEmpty, storage.count < Int(UInt32.max) else { return nil }
    records = unsafe RecordTable(storage)
    for slot in storage.indices.reversed() {
      unsafe storage[slot] = MessageCaptureRecord()
      unsafe storage[slot].next = freeHead
      freeHead = slot
    }
  }

  private func slot(of token: UInt64) -> Int? {
    let slot = Int(token & 0xffff_ffff) - 1
    guard records.indices.contains(slot), records[slot].state == .live,
      UInt64(records[slot].generation) == token >> 32
    else { return nil }
    return slot
  }

  /// Take a slot before the object exists, so a full table is known before
  /// any page is captured. nil when every slot is in use.
  public mutating func reserve() -> Int? {
    guard freeHead >= 0 else { return nil }
    let slot = freeHead
    freeHead = records[slot].next
    records[slot].next = -1
    records[slot].state = .reserved
    return slot
  }

  /// Return a reserved slot whose capture did not happen.
  public mutating func cancel(_ slot: Int) {
    guard records.indices.contains(slot), records[slot].state == .reserved else { return }
    free(slot)
  }

  /// Record the object of a reserved slot and name the capture.
  public mutating func publish(
    _ slot: Int, object: MemoryObjectHandle, byteCount: Int
  ) -> UInt64? {
    guard records.indices.contains(slot), records[slot].state == .reserved, byteCount > 0
    else { return nil }
    records[slot].object = object
    records[slot].byteCount = byteCount
    records[slot].state = .live
    held += 1
    return UInt64(records[slot].generation) << 32 | UInt64(slot + 1)
  }

  /// The object and length of a live capture.
  public func capture(_ token: UInt64) -> (object: MemoryObjectHandle, byteCount: Int)? {
    guard let slot = slot(of: token), let object = records[slot].object else { return nil }
    return (object, records[slot].byteCount)
  }

  /// End a capture. Its token stops naming it at once; its object is the
  /// next `nextRetiring` until `finishRetiring`. False for a token that names
  /// no live capture, including one already released.
  public mutating func release(_ token: UInt64) -> Bool {
    guard let slot = slot(of: token) else { return false }
    records[slot].state = .retiring
    records[slot].next = retiringHead
    retiringHead = slot
    return true
  }

  /// The object of the released capture to destroy next.
  public func nextRetiring() -> MemoryObjectHandle? {
    retiringHead >= 0 ? records[retiringHead].object : nil
  }

  /// The object `nextRetiring` returned was destroyed: free its slot.
  public mutating func finishRetiring() {
    guard retiringHead >= 0 else { return }
    let slot = retiringHead
    retiringHead = records[slot].next
    held -= 1
    free(slot)
  }

  private mutating func free(_ slot: Int) {
    records[slot].object = nil
    records[slot].byteCount = 0
    records[slot].generation = records[slot].generation == .max ? 1 : records[slot].generation + 1
    records[slot].state = .free
    records[slot].next = freeHead
    freeHead = slot
  }
}
