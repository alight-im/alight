/// LibTessera §13.3 watch-mask bits. `recursive` is subscription scope, never
/// an event bit; event records carry only the five change bits.
public enum TrfsWatchMask {
  public static let created: UInt32 = 1 << 0
  public static let deleted: UInt32 = 1 << 1
  public static let modified: UInt32 = 1 << 2
  public static let renamed: UInt32 = 1 << 3
  public static let attributesChanged: UInt32 = 1 << 4
  public static let recursive: UInt32 = 1 << 8
  public static let eventBits: UInt32 = created | deleted | modified | renamed | attributesChanged
  public static let validBits: UInt32 = eventBits | recursive
}

public enum TrfsWatchRead: Equatable {
  case empty
  case bytes(Int)
  case overrun
}

/// A bounded packed WatchEvent byte queue. The object layer owns this fixed
/// storage for exactly as long as the Watch object; copying the queue would
/// split read positions over shared bytes, so the payload is move-only. Events
/// are appended in the kernel's canonical wire form and reads never return a
/// partial record. When capacity is exceeded the next read reports one overrun
/// and discards stale queued events: after a drop the only safe consumer action
/// is to rescan, not to reconstruct a partial ordering from survivors.
@safe
public struct TrfsWatchQueue: ~Copyable {
  private let storage: UnsafeMutableBufferPointer<UInt8>
  private var used = 0
  private var overrunPending = false

  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  @unsafe public init(storage: UnsafeMutableBufferPointer<UInt8>) {
    unsafe self.storage = storage
  }

  public var readable: Bool { used != 0 || overrunPending }
  public var overrun: Bool { overrunPending }
  public var queuedBytes: Int { used }

  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  private func put16(_ at: Int, _ value: UInt16) {
    unsafe storage[at] = UInt8(truncatingIfNeeded: value)
    unsafe storage[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
  }
  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  private func put64(_ at: Int, _ value: UInt64) {
    for i in 0..<8 { unsafe storage[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8)) }
  }
  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  private func load16(_ at: Int) -> Int {
    unsafe Int(storage[at]) | Int(storage[at + 1]) << 8
  }

  /// Append one canonical event. The subscription-only Recursive bit and all
  /// undefined bits are rejected rather than serialized. A rename event must
  /// carry a nonzero pairing cookie; no other event may carry one. False with
  /// valid input means capacity exhaustion and arms the one-shot overrun.
  @discardableResult
  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  public mutating func post(
    mask: UInt32, node: UInt64, cookie: UInt16, name: UnsafeBufferPointer<UInt8>
  ) -> Bool {
    guard node != 0, mask != 0, mask & ~TrfsWatchMask.eventBits == 0,
      name.count <= 255, (mask & TrfsWatchMask.renamed != 0) == (cookie != 0)
    else { return false }
    let size = (16 + name.count + 7) & ~7
    guard unsafe size <= storage.count - used else {
      overrunPending = true
      return false
    }
    let at = used
    put16(at, UInt16(size))
    put16(at + 2, UInt16(mask))
    put16(at + 4, UInt16(name.count))
    put16(at + 6, cookie)
    put64(at + 8, node)
    for i in 0..<name.count { unsafe storage[at + 16 + i] = name[i] }
    for i in 16 + name.count..<size { unsafe storage[at + i] = 0 }
    used += size
    return true
  }

  /// Arm the one-shot overrun for events lost before they reached the queue.
  public mutating func overflow() { overrunPending = true }

  /// Drain as many complete packed events as fit in `out`. Remaining bytes are
  /// compacted in place; cost is bounded by the fixed queue storage, never by
  /// event history. An overrun is reported once and takes precedence over any
  /// stale bytes so the consumer cannot mistake them for a complete stream.
  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  public mutating func read(into out: UnsafeMutableRawBufferPointer) -> TrfsWatchRead {
    if overrunPending {
      used = 0
      overrunPending = false
      return .overrun
    }
    if unsafe used == 0 || out.isEmpty { return .empty }
    var end = 0
    while end < used {
      guard end + 16 <= used else {
        used = 0
        overrunPending = true
        return .overrun
      }
      let size = load16(end)
      guard size >= 16, size & 7 == 0, size <= used - end else {
        used = 0
        overrunPending = true
        return .overrun
      }
      if size > out.count - end { break }
      end += size
    }
    if end == 0 { return .empty }
    for i in 0..<end { unsafe out[i] = storage[i] }
    let remaining = used - end
    for i in 0..<remaining { unsafe storage[i] = storage[end + i] }
    for i in remaining..<used { unsafe storage[i] = 0 }
    used = remaining
    return .bytes(end)
  }
}

/// Kernel payload of a Watch over one TRFS Node. Rights were proved when the
/// payload was minted; later deliveries check only subscription interest. The
/// fixed byte storage belongs to the object payload's owner, not user space.
public struct TrfsWatch: ~Copyable {
  public let volume: UInt64, mount: UInt64, object: UInt64
  public let mask: UInt32
  private var events: TrfsWatchQueue

  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  public init?(
    volume: UInt64, mount: UInt64, object: UInt64, mask: UInt32,
    storage: UnsafeMutableBufferPointer<UInt8>
  ) {
    guard volume != 0, mount != 0, object != 0, mask & ~TrfsWatchMask.validBits == 0,
      mask & TrfsWatchMask.eventBits != 0
    else { return nil }
    self.volume = volume
    self.mount = mount
    self.object = object
    self.mask = mask
    self.events = unsafe TrfsWatchQueue(storage: storage)
  }

  public var readable: Bool { events.readable }
  public var overrun: Bool { events.overrun }

  /// Deliver an event fact after interest has already been resolved by the
  /// namespace watcher registry. Event facts must already be canonical: the
  /// subscription-only Recursive bit is rejected rather than serialized.
  @discardableResult
  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  public mutating func post(
    event mask: UInt32, node: UInt64, cookie: UInt16, name: UnsafeBufferPointer<UInt8>
  ) -> Bool {
    guard self.mask & mask != 0 else { return true }
    return unsafe events.post(mask: mask, node: node, cookie: cookie, name: name)
  }

  // Invariant: watch queue storage is pinned and live; record and copy offsets stay within event size.
  public mutating func read(into out: UnsafeMutableRawBufferPointer) -> TrfsWatchRead {
    unsafe events.read(into: out)
  }

  /// Events for this watch were lost outside the queue (a delivery that
  /// could not be routed, or a drained batch that never reached the reader):
  /// the next read reports the overrun and the consumer rescans.
  public mutating func overflow() { events.overflow() }
}
