/// Fixed-capacity probe hash-table backing. One slot is 24 canonical
/// little-endian bytes: state:u8, seven zero bytes, key:u64 and value:u64.
/// Probe code reaches the table only through this helper; it never receives
/// the backing address or a writable cursor. The map owner serializes helper
/// calls and pins this exact fixed storage for the attachment's lifetime.
public struct ProbeHashMap: ~Copyable {
  public static let entryBytes: UInt64 = 24

  public let capacity: UInt64
  public let shape: ProbeMapShape
  private let slots: UnsafeMutableRawBufferPointer

  public init?(capacity: UInt64, byteQuota: UInt64, slots: UnsafeMutableRawBufferPointer) {
    let shape = ProbeMapShape(kind: .hashTable, capacity: capacity, elementSize: Self.entryBytes)
    guard let plan = ProbeMapBackingPlan(shape: shape, cpus: 1, byteQuota: byteQuota),
      slots.baseAddress != nil, UInt64(slots.count) == plan.bytes
    else { return nil }
    self.capacity = capacity
    self.shape = shape
    self.slots = slots
    for index in slots.indices { slots[index] = 0 }
  }

  private func entry(at index: UInt64) -> HashEntry {
    let base = Int(index * Self.entryBytes)
    let stateByte = slots[base]
    var key: UInt64 = 0
    var value: UInt64 = 0
    var offset: UInt64 = 0
    while offset < 8 {
      key |= UInt64(slots[base + 8 + Int(offset)]) << (offset * 8)
      value |= UInt64(slots[base + 16 + Int(offset)]) << (offset * 8)
      offset += 1
    }
    let state: HashState
    if stateByte == 1 {
      state = .present
    } else if stateByte == 2 {
      state = .removed
    } else {
      state = .empty
    }
    return HashEntry(state: state, key: key, value: value)
  }

  private mutating func putEntry(at index: UInt64, _ entry: HashEntry) {
    let base = Int(index * Self.entryBytes)
    slots[base] = entry.state == .present ? 1 : entry.state == .removed ? 2 : 0
    var offset: UInt64 = 0
    while offset < 7 {
      slots[base + 1 + Int(offset)] = 0
      offset += 1
    }
    offset = 0
    while offset < 8 {
      slots[base + 8 + Int(offset)] = UInt8((entry.key >> (offset * 8)) & 255)
      slots[base + 16 + Int(offset)] = UInt8((entry.value >> (offset * 8)) & 255)
      offset += 1
    }
  }

  /// Run one bounded key operation. `hash` is the keyed hash computed by the
  /// kernel map owner, not a probe-chosen memory or table parameter. Invalid
  /// hook effects are rejected before a byte of table state is read or written.
  public mutating func operate(
    hook: ProbeHook, key: UInt64, value: UInt64, hash: UInt64, operation: HashOp
  ) -> HashReply {
    let effect: ProbeEffect
    switch operation {
    case .lookup: effect = .mapRead
    case .insert, .erase: effect = .mapAccess
    }
    guard effectAllowed(hook, effect) else { return HashReply(status: .absent, value: 0) }
    return hashOperation(
      capacity, key, value, hash, operation,
      { index in entry(at: index) },
      { index, item in putEntry(at: index, item) })
  }

  /// Validate that every occupied slot uses the canonical representation.
  /// This is object-lifetime evidence for attach/detach and test/debug paths;
  /// the bounded helper itself never scans the table on a probe hit beyond its
  /// fixed collision window.
  public func canonicallyEncoded() -> Bool {
    var index: UInt64 = 0
    while index < capacity {
      let base = Int(index * Self.entryBytes)
      if slots[base] > 2 { return false }
      var offset: UInt64 = 0
      while offset < 7 {
        if slots[base + 1 + Int(offset)] != 0 { return false }
        offset += 1
      }
      if slots[base] == 0 {
        offset = 0
        while offset < 16 {
          if slots[base + 8 + Int(offset)] != 0 { return false }
          offset += 1
        }
      }
      index += 1
    }
    return true
  }
}
