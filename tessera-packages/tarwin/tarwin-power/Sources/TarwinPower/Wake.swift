public enum WakeScope: Equatable, Sendable {
  case system
  case device(UInt64)
}

/// LibTessera §18.1 wake-lock kinds. The power service resolves the
/// front-most/automatic-stream policy before asking the kernel to create the
/// object; `entitled` in this file is already that resolved authority.
public enum WakeLockKind: UInt32, Equatable {
  case cpu = 0
  case display = 1
  case audio = 2
  case network = 3
}

/// The bounded audit reason supplied to WakeLock.acquire. It is copied into
/// the object at acquisition: later mutation or destruction of the caller's
/// reason buffer cannot rewrite the battery-view/audit record, and kernel
/// expiry never follows user memory.
public struct WakeLockReason: Equatable {
  public static let maximumBytes = 64
  public private(set) var count: Int
  private var bytes: InlineArray<64, UInt8>

  public init() {
    count = 0
    bytes = InlineArray<64, UInt8>(repeating: 0)
  }

  public init?(_ source: UnsafeBufferPointer<UInt8>) {
    guard source.count <= Self.maximumBytes else { return nil }
    count = source.count
    bytes = InlineArray<64, UInt8>(repeating: 0)
    for i in 0..<source.count { bytes[i] = source[i] }
  }

  public init?(_ source: [UInt8]) {
    guard let value = source.withUnsafeBufferPointer({ Self($0) }) else { return nil }
    self = value
  }

  public func byte(at index: Int) -> UInt8? {
    guard index >= 0, index < count else { return nil }
    return bytes[index]
  }

  /// Copy the significant bytes and return the full reason length, following
  /// the same truncation-reporting convention as other fixed kernel buffers.
  public func copyBytes(into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
    let copied = min(output.count, count)
    for i in 0..<copied { output[i] = bytes[i] }
    return count
  }

  public static func == (_ lhs: WakeLockReason, _ rhs: WakeLockReason) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for i in 0..<lhs.count where lhs.bytes[i] != rhs.bytes[i] { return false }
    return true
  }
}

/// The object-lifetime state of a WakeLock. Expiry and policy revocation end
/// the power assertion immediately, but the kernel object remains until its
/// last handle closes; this is what lets the handle assert PEER_CLOSED and
/// Object.info report the terminal state instead of the object vanishing under
/// live references.
public enum WakeLockState: UInt32, Equatable {
  case active
  case expired
  case revoked
}

public struct WakeHolder: Equatable {
  public let process: UInt64
  public let id: UInt64
  public let scope: WakeScope
  public let kind: WakeLockKind
  public let reason: WakeLockReason
  /// Absolute Boot-time expiry, after the power service has applied the
  /// caller's timeout and the system default. CPU locks may not be unlimited.
  public let deadline: UInt64?

  public init(
    process: UInt64, id: UInt64, scope: WakeScope, kind: WakeLockKind = .cpu,
    reason: WakeLockReason = WakeLockReason(), deadline: UInt64? = nil
  ) {
    self.process = process
    self.id = id
    self.scope = scope
    self.kind = kind
    self.reason = reason
    self.deadline = deadline
  }
}

// Serialized with suspend admission. The process in WakeHolder is the
// acquisition's audit attribution, not close authority: WakeLock handles are
// ordinary transferable capability handles, so the kernel object layer owns
// references in every process and calls `release` exactly once when the last
// handle closes. A power assertion must never vanish early merely because the
// acquiring process exited while a transferred handle still exists.
//
// The table is caller-owned fixed storage: embedding a lock object never
// allocates, and lookup, final release and revocation are direct-index
// operations. The buffer must reference initialized zero-state slots pinned
// for the table's lifetime. IDs carry a per-slot generation, so a recycled
// slot can never validate a stale handle.
public struct WakeLockSlot {
  fileprivate var generation: UInt64 = 0
  fileprivate var nextFree: Int = 0
  fileprivate var holder: WakeHolder?
  fileprivate var state: WakeLockState = .active
  fileprivate var expiryPosition: Int = -1
  fileprivate var byExpiry: Int = 0
  /// Intrusive active-assertion list. The power service's who-holds-what
  /// snapshot follows only objects that still hold power, not terminal objects
  /// merely retained by user handles.
  fileprivate var powerPrevious: Int = -1, powerNext: Int = -1
  /// Intrusive hash-bucket chain for device/subsystem scopes. Bucket heads
  /// live in the caller-pinned `deviceBuckets` table rather than in heap
  /// allocation. System locks do not occupy a device chain; their counted
  /// bit is the system-admission index.
  fileprivate var scopePrevious: Int = -1, scopeNext: Int = -1
  public init() {}
}

public struct WakeLocks: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<WakeLockSlot>
  private let deviceBuckets: UnsafeMutableBufferPointer<Int>
  private let stride: UInt64
  private var freeHead: Int = -1
  private var powerHead: Int = -1, powerTail: Int = -1
  private var expiryCount: Int = 0
  private var systemCount: Int = 0
  /// Occupied WakeLock object slots, including expired/revoked objects that
  /// still have handles. This is the capacity/accounting count. `activeCount`
  /// counts only objects currently holding power.
  public private(set) var count: Int = 0
  public private(set) var activeCount: Int = 0
  public var limit: Int { slots.count }

  /// `deviceBuckets` is caller-pinned fixed storage initialized to -1. Its
  /// count must be a power of two; sizing it to the lock-table capacity keeps
  /// the expected device-scope chain length bounded as the table grows.
  public init?(
    slots: UnsafeMutableBufferPointer<WakeLockSlot>,
    deviceBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard deviceBuckets.count > 0, deviceBuckets.count & (deviceBuckets.count - 1) == 0
    else { return nil }
    for i in 0..<deviceBuckets.count where deviceBuckets[i] != -1 { return nil }
    for i in 0..<slots.count {
      guard slots[i].generation == 0, slots[i].nextFree == 0, slots[i].holder == nil,
        slots[i].state == .active,
        slots[i].expiryPosition == -1, slots[i].byExpiry == 0,
        slots[i].powerPrevious == -1, slots[i].powerNext == -1,
        slots[i].scopePrevious == -1, slots[i].scopeNext == -1
      else { return nil }
    }
    for i in 0..<slots.count {
      slots[i].generation = 1
      slots[i].nextFree = i + 1 < slots.count ? i + 1 : -1
    }
    if slots.count > 0 { freeHead = 0 }
    self.slots = slots
    self.deviceBuckets = deviceBuckets
    stride = UInt64(slots.count)
  }

  private func makeID(slot: Int, generation: UInt64) -> UInt64? {
    let (base, overflow) = (generation - 1).multipliedReportingOverflow(by: stride)
    if overflow { return nil }
    let (id, addingOverflow) = base.addingReportingOverflow(UInt64(slot) + 1)
    return addingOverflow || id == 0 ? nil : id
  }

  private func decode(_ id: UInt64) -> (slot: Int, generation: UInt64)? {
    guard id != 0, stride != 0 else { return nil }
    let value = id - 1
    return (Int(value % stride), value / stride + 1)
  }

  /// The table slot a lock identifier names in a table of `limit` slots, for
  /// an owner that keeps its own per-lock storage beside the table. It says
  /// nothing about whether the lock is live. Nil for zero or an empty table.
  public static func slot(of id: UInt64, limit: Int) -> Int? {
    guard id != 0, limit > 0 else { return nil }
    return Int((id - 1) % UInt64(limit))
  }

  private func liveSlot(_ id: UInt64) -> Int? {
    guard let decoded = decode(id), slots[decoded.slot].generation == decoded.generation,
      slots[decoded.slot].holder?.id == id
    else { return nil }
    return decoded.slot
  }

  private func expiryAt(_ position: Int) -> Int {
    slots[position].byExpiry
  }

  private func placeExpiry(_ index: Int, at position: Int) {
    slots[position].byExpiry = index
    slots[index].expiryPosition = position
  }

  private func beforeExpiry(_ lhs: Int, _ rhs: Int) -> Bool {
    let a = slots[lhs].holder!, b = slots[rhs].holder!
    let x = a.deadline!, y = b.deadline!
    return x == y ? lhs < rhs : x < y
  }

  private func repairExpiry(_ index: Int, from start: Int, size: Int) {
    var position = start
    while position > 0 {
      let parent = (position - 1) / 2
      let other = expiryAt(parent)
      guard beforeExpiry(index, other) else { break }
      placeExpiry(other, at: position)
      position = parent
    }
    while position * 2 + 1 < size {
      var child = position * 2 + 1
      if child + 1 < size && beforeExpiry(expiryAt(child + 1), expiryAt(child)) {
        child += 1
      }
      let other = expiryAt(child)
      guard beforeExpiry(other, index) else { break }
      placeExpiry(other, at: position)
      position = child
    }
    placeExpiry(index, at: position)
  }

  private mutating func insertExpiry(_ index: Int) {
    repairExpiry(index, from: expiryCount, size: expiryCount + 1)
    expiryCount += 1
  }

  private mutating func removeExpiry(_ index: Int) {
    expiryCount -= 1
    let position = slots[index].expiryPosition
    if position < expiryCount {
      repairExpiry(expiryAt(expiryCount), from: position, size: expiryCount)
    }
    slots[index].expiryPosition = -1
  }

  private mutating func linkPower(_ slot: Int) {
    slots[slot].powerPrevious = powerTail
    slots[slot].powerNext = -1
    if powerTail >= 0 {
      slots[powerTail].powerNext = slot
    } else {
      powerHead = slot
    }
    powerTail = slot
  }

  private mutating func unlinkPower(_ slot: Int) {
    let previous = slots[slot].powerPrevious
    let next = slots[slot].powerNext
    if previous >= 0 {
      slots[previous].powerNext = next
    } else {
      powerHead = next
    }
    if next >= 0 {
      slots[next].powerPrevious = previous
    } else {
      powerTail = previous
    }
    slots[slot].powerPrevious = -1
    slots[slot].powerNext = -1
  }

  /// SplitMix64-style final avalanche. DeviceKit scope identifiers are not
  /// trusted to be dense or low-bit-random; mixing before the power-of-two
  /// mask keeps sequential object numbers from clustering in one bucket.
  private func scopeBucket(_ device: UInt64) -> Int {
    var x = device
    x ^= x >> 30
    x &*= 0xbf58_476d_1ce4_e5b9
    x ^= x >> 27
    x &*= 0x94d0_49bb_1331_11eb
    x ^= x >> 31
    return Int(x & UInt64(deviceBuckets.count - 1))
  }

  private mutating func linkScope(_ slot: Int, device: UInt64) {
    let bucket = scopeBucket(device)
    let head = deviceBuckets[bucket]
    slots[slot].scopePrevious = -1
    slots[slot].scopeNext = head
    if head >= 0 { slots[head].scopePrevious = slot }
    deviceBuckets[bucket] = slot
  }

  private mutating func unlinkScope(_ slot: Int, device: UInt64) {
    let bucket = scopeBucket(device)
    let previous = slots[slot].scopePrevious
    let next = slots[slot].scopeNext
    if previous >= 0 {
      slots[previous].scopeNext = next
    } else {
      deviceBuckets[bucket] = next
    }
    if next >= 0 { slots[next].scopePrevious = previous }
    slots[slot].scopePrevious = -1
    slots[slot].scopeNext = -1
  }

  /// Remove every power-holding index for an active object. Expiry and
  /// revocation end the assertion, not the kernel object's lifetime; only the
  /// object layer's final close may recycle the slot.
  private mutating func deactivateIndexes(_ slot: Int) {
    unlinkPower(slot)
    if slots[slot].holder?.deadline != nil { removeExpiry(slot) }
    if let scope = slots[slot].holder?.scope {
      switch scope {
      case .system:
        systemCount -= 1
      case .device(let device):
        unlinkScope(slot, device: device)
      }
    }
    activeCount -= 1
  }

  private mutating func retireSlot(_ slot: Int) {
    if slots[slot].state == .active { deactivateIndexes(slot) }
    slots[slot].holder = nil
    slots[slot].state = .active
    if slots[slot].generation == UInt64.max {
      // Never reuse a generation that cannot be advanced. This is a permanent
      // loss of one slot after 2^64 uses, not a handle aliasing hazard.
      slots[slot].generation = 0
      slots[slot].nextFree = -1
    } else {
      slots[slot].generation += 1
      slots[slot].nextFree = freeHead
      freeHead = slot
    }
    count -= 1
  }

  public mutating func acquire(
    _ process: UInt64, _ scope: WakeScope, _ entitled: Bool,
    kind: WakeLockKind, reason: WakeLockReason = WakeLockReason(), deadline: UInt64?
  ) -> UInt64 {
    if !entitled || process == 0 || freeHead < 0 { return 0 }
    if kind == .cpu && deadline == nil { return 0 }
    if let deadline, deadline == 0 { return 0 }
    while freeHead >= 0 {
      let slot = freeHead
      let generation = slots[slot].generation
      guard generation != 0, let id = makeID(slot: slot, generation: generation) else {
        slots[slot].generation = 0
        freeHead = slots[slot].nextFree
        slots[slot].nextFree = -1
        continue
      }
      freeHead = slots[slot].nextFree
      slots[slot].nextFree = -1
      slots[slot].holder = WakeHolder(
        process: process, id: id, scope: scope, kind: kind, reason: reason, deadline: deadline)
      slots[slot].state = .active
      linkPower(slot)
      if case .device(let device) = scope { linkScope(slot, device: device) }
      if deadline != nil { insertExpiry(slot) }
      if scope == .system { systemCount += 1 }
      count += 1
      activeCount += 1
      return id
    }
    return 0
  }

  /// Destroy the object after its last handle in every process has closed.
  /// The object layer, not this table, authenticates the closing handle and
  /// counts transferred/duplicate references. Active, expired and revoked
  /// objects all use this same final-release path; only then may the fixed
  /// slot and its generation be recycled.
  public mutating func release(_ id: UInt64) -> Bool {
    guard let slot = liveSlot(id) else { return false }
    retireSlot(slot)
    return true
  }

  /// Power-service revocation under thermal or battery policy. The returned
  /// holder is the audit and PEER_CLOSED attribution. The object remains as a
  /// revoked terminal object until close so Object.info can report that state
  /// and existing handles can assert PEER_CLOSED rather than dangling.
  public mutating func revoke(_ id: UInt64) -> WakeHolder? {
    guard let slot = liveSlot(id), slots[slot].state == .active,
      let holder = slots[slot].holder
    else { return nil }
    deactivateIndexes(slot)
    slots[slot].state = .revoked
    return holder
  }

  /// The earliest finite lock deadline, for programming the power service's
  /// expiry timer. Locks without deadlines do not occupy the expiry index.
  public var nextExpiry: UInt64? {
    guard expiryCount > 0, let deadline = slots[expiryAt(0)].holder?.deadline else { return nil }
    return deadline
  }

  /// Expire every lock whose Boot-time deadline has been reached, in deadline
  /// order. The power service performs this serialized with admission and
  /// before testing `preventsSleep`; returned holders are exactly the expiry
  /// notifications it owes their processes. The intrusive deadline heap keeps
  /// this proportional to due locks rather than table capacity. Expiry ends
  /// power holding before notification but keeps the object as `.expired`
  /// until its last handle closes, as kernel object lifetime requires.
  public mutating func expire(now: UInt64, yield: (WakeHolder) -> Void) {
    while expiryCount > 0 {
      let slot = expiryAt(0)
      guard slots[slot].state == .active, let holder = slots[slot].holder,
        let deadline = holder.deadline, deadline <= now
      else { break }
      deactivateIndexes(slot)
      slots[slot].state = .expired
      yield(holder)
    }
  }

  /// The power service's attributed who-holds-what view required by Tarwin
  /// §26.2. It publishes only active power assertions; expired and revoked
  /// objects remain queryable through `holder`/`state` for handle lifetime and
  /// Object.info, but they no longer hold power. Empty slots are never visited.
  public func forEachHolder(_ yield: (WakeHolder) -> Void) {
    var slot = powerHead
    while slot >= 0 {
      if slots[slot].state == .active, let holder = slots[slot].holder { yield(holder) }
      slot = slots[slot].powerNext
    }
  }

  /// One page of that view: at most `limit` holders after the lock `cursor`
  /// names, or from the oldest assertion when `cursor` is zero, oldest
  /// first. The answer is the cursor of the next page (zero when the list
  /// ended with this one), or nil when `cursor` names a lock that no longer
  /// holds power, so its place in the list is gone and the reader starts
  /// again. A page follows the links of what it yields and of nothing else:
  /// its cost is its own length whatever the table holds (PW-109).
  public func holders(after cursor: UInt64, limit: Int, _ yield: (WakeHolder) -> Void) -> UInt64? {
    var slot = powerHead
    if cursor != 0 {
      guard let at = liveSlot(cursor), slots[at].state == .active else { return nil }
      slot = slots[at].powerNext
    }
    var last = cursor
    var yielded = 0
    while slot >= 0, yielded < limit {
      guard let holder = slots[slot].holder else { break }
      yield(holder)
      last = holder.id
      yielded += 1
      slot = slots[slot].powerNext
    }
    return slot >= 0 ? last : 0
  }

  public func holder(id: UInt64) -> WakeHolder? {
    guard let slot = liveSlot(id) else { return nil }
    return slots[slot].holder
  }

  /// Terminal object state for Object.info and PEER_CLOSED publication. The
  /// power table does not fabricate object signals itself; the object layer
  /// observes this transition atomically with its own observer lock.
  public func state(id: UInt64) -> WakeLockState? {
    guard let slot = liveSlot(id) else { return nil }
    return slots[slot].state
  }

  /// System-suspend admission is the power hot path and must not scan the
  /// object table as capacity grows. Device transitions are answered through
  /// the fixed scope hash index instead: unrelated locks and empty slots are
  /// never visited, while colliding scopes in the selected bucket still compare
  /// exactly before a transition is refused.
  public func preventsSystemSleep() -> Bool {
    systemCount > 0
  }

  public func preventsSleep(_ target: WakeScope) -> Bool {
    if systemCount > 0 { return true }
    guard case .device(let device) = target else { return false }
    var slot = deviceBuckets[scopeBucket(device)]
    var visited = 0
    while slot >= 0 {
      // The chain is an internal invariant. If memory corruption or an
      // implementation error ever creates a cycle, fail closed and bounded
      // rather than making DeviceKit's transition loop forever.
      guard slots.indices.contains(slot), visited < activeCount else { return true }
      visited += 1
      // A lock's scope is exact: a subsystem lock keeps that subsystem awake
      // (including through a system suspend that leaves it wake-capable), but
      // is not by itself a system-wide refusal. A system lock holds every
      // subsystem awake as well; that case is already answered by systemCount.
      if slots[slot].holder?.scope == target { return true }
      slot = slots[slot].scopeNext
    }
    return false
  }
}
