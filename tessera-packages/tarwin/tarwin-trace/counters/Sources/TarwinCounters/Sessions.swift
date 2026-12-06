import Synchronization

// §28.3. The machine's started performance sessions, in one region every
// CPU reads. A context switch has to find the sessions of the thread coming
// in without looking at any other session, so the table is a hash table
// whose groups are one cache line of keys:
//
//   0                u64 capacity, u64 targeted (started thread and process
//                    sessions), u64 change (bumped by every start and stop)
//   64               capacity keys, eight to a group
//   64 + 8*capacity  capacity records of 64 bytes
//
// A key is zero (free), one (being written or stopping) or the session's
// scope in bits 62 and 63 over its target. A session lives in the group its
// key hashes to; a full group refuses the start. A lookup reads one group.
//
// A record's words: selection, raw event, period, total, samples, the
// number of CPUs it is scheduled on, the times no counter was free for it,
// and its generation.
//
// The table never frees a record a CPU still counts for: a CPU raises
// `scheduled` before it looks at the key again, and a stop writes the key
// before it reads `scheduled`, so one of the two sees the other.

/// What `CounterSessions.finish` found.
public enum CounterFinish: Sendable, Equatable {
  /// The session is gone; this is everything it counted.
  case finished(UInt64)
  /// Some CPU still counts for it. Run `reap` there, then finish again.
  case scheduled
  /// The token names no stopping session.
  case unknown
}

public struct CounterSessions: @unchecked Sendable {
  @usableFromInline let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  public static let groupKeys: UInt64 = 8
  static let headerBytes: UInt64 = 64
  static let recordBytes: UInt64 = 64
  static let stopping: UInt64 = 1
  // A record whose token exists but whose key no CPU may adopt yet. Every
  // real key has scope bits set far above this value.
  static let starting: UInt64 = 2

  /// Bytes a table of `capacity` sessions occupies: a power of two from 8
  /// to 65,536.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard capacity >= groupKeys, capacity <= 65_536, capacity & (capacity - 1) == 0 else {
      return nil
    }
    return headerBytes + capacity * (8 + recordBytes)
  }

  /// Take `region`, zeroed here, as the machine's table.
  public init?(region: UnsafeMutableRawBufferPointer, capacity: UInt64) {
    guard let bytes = CounterSessions.regionBytes(capacity: capacity),
      let base = region.baseAddress, UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & 63 == 0
    else { return nil }
    var index = 0
    while index < Int(bytes) {
      base.storeBytes(of: 0, toByteOffset: index, as: UInt64.self)
      index += 8
    }
    self.base = base
    self.capacity = capacity
    word(0).pointee.store(capacity, ordering: .releasing)
  }

  @inlinable @inline(__always)
  func word(_ offset: UInt64) -> UnsafeMutablePointer<Atomic<UInt64>> {
    (base + Int(offset)).assumingMemoryBound(to: Atomic<UInt64>.self)
  }
  @inlinable @inline(__always)
  func key(_ index: UInt64) -> UnsafeMutablePointer<Atomic<UInt64>> {
    word(64 + index * 8)
  }
  @inlinable @inline(__always)
  func field(_ index: UInt64, _ field: UInt64) -> UnsafeMutablePointer<Atomic<UInt64>> {
    word(64 + capacity * 8 + index * 64 + field * 8)
  }

  enum Field {
    static let selection: UInt64 = 0
    static let raw: UInt64 = 1
    static let period: UInt64 = 2
    static let total: UInt64 = 3
    static let samples: UInt64 = 4
    static let scheduled: UInt64 = 5
    static let unscheduled: UInt64 = 6
    static let generation: UInt64 = 7
  }

  /// Started thread and process sessions. Zero lets a context switch skip
  /// the table.
  @inlinable public var targeted: UInt64 { word(8).pointee.load(ordering: .acquiring) }
  /// Changes on every start and stop; a CPU that saw another value has
  /// sessions to adopt or to let go.
  @inlinable public var change: UInt64 { word(16).pointee.load(ordering: .acquiring) }

  /// The key of a session on `target`. A target is a kernel object
  /// identifier and fits 62 bits; the system scope has the one target zero.
  public static func key(_ scope: CounterTargetScope, _ target: UInt64) -> UInt64? {
    guard target < 1 << 62, (scope == .system) == (target == 0) else { return nil }
    return UInt64(scope.rawValue) << 62 | target
  }

  @inlinable
  func group(_ key: UInt64) -> UInt64 {
    let mixed = key &* 0x9e37_79b9_7f4a_7c15
    return (mixed >> 32) & (capacity - 1) & ~(CounterSessions.groupKeys - 1)
  }

  static func token(index: UInt64, generation: UInt64) -> UInt64 {
    generation << 17 | (index + 1)
  }
  /// The record a token names, when its generation is still the record's.
  func index(of token: UInt64) -> UInt64? {
    let number = token & 0x1_ffff
    guard number != 0, number <= capacity else { return nil }
    let index = number - 1
    guard field(index, Field.generation).pointee.load(ordering: .acquiring) == token >> 17 else {
      return nil
    }
    return index
  }

  /// Start a session: a nonzero token, or zero when the selection is not
  /// allowed in the scope or the target's group is full. The session is
  /// visible to context-switch adoption before this function returns.
  public func open(
    _ scope: CounterTargetScope, target: UInt64, _ selection: CounterSelection
  ) -> UInt64 {
    let token = openUnpublished(scope, target: target, selection)
    guard token != 0 else { return 0 }
    guard publish(token, scope: scope, target: target) else {
      _ = discardUnpublished(token)
      return 0
    }
    return token
  }

  /// Start a session in the table without making it visible to any CPU's
  /// adoption scan. The caller completes its own reverse association and
  /// then calls `publish` before any counter may count the token; this is
  /// the only ordering that closes the cross-CPU adoption race. The token
  /// is local evidence until publication: `close` does not treat it as a
  /// started session and `discardUnpublished` rolls it back.
  public func openUnpublished(
    _ scope: CounterTargetScope, target: UInt64, _ selection: CounterSelection
  ) -> UInt64 {
    guard selection.allowed(in: scope), let key = CounterSessions.key(scope, target) else {
      return 0
    }
    let first = group(key)
    var offset: UInt64 = 0
    while offset < CounterSessions.groupKeys {
      let index = first + offset
      let (claimed, _) = self.key(index).pointee.compareExchange(
        expected: 0, desired: CounterSessions.starting, ordering: .sequentiallyConsistent)
      if claimed {
        let generation =
          (field(index, Field.generation).pointee.load(ordering: .relaxed) &+ 1) & 0x7fff_ffff_ffff
        field(index, Field.selection).pointee.store(selection.word, ordering: .relaxed)
        field(index, Field.raw).pointee.store(selection.raw, ordering: .relaxed)
        field(index, Field.period).pointee.store(selection.period, ordering: .relaxed)
        field(index, Field.total).pointee.store(0, ordering: .relaxed)
        field(index, Field.samples).pointee.store(0, ordering: .relaxed)
        field(index, Field.unscheduled).pointee.store(0, ordering: .relaxed)
        field(index, Field.scheduled).pointee.store(0, ordering: .relaxed)
        field(index, Field.generation).pointee.store(generation, ordering: .releasing)
        return CounterSessions.token(index: index, generation: generation)
      }
      offset += 1
    }
    return 0
  }

  /// Make one unpublished token visible to every CPU's next adoption scan.
  /// False when the token is not in the starting state, which is a lifecycle
  /// error rather than a race the caller may ignore.
  public func publish(_ token: UInt64, scope: CounterTargetScope, target: UInt64) -> Bool {
    guard let keyValue = CounterSessions.key(scope, target), let index = index(of: token) else {
      return false
    }
    guard key(index).pointee.compareExchange(
      expected: CounterSessions.starting, desired: keyValue, ordering: .sequentiallyConsistent
    ).exchanged else { return false }
    if scope != .system { word(8).pointee.add(1, ordering: .sequentiallyConsistent) }
    word(16).pointee.add(1, ordering: .sequentiallyConsistent)
    return true
  }

  /// Roll back one token that was never published. The next generation is
  /// installed before the key becomes free, as in `finish`, so the dead
  /// token cannot be accepted while its record is reused.
  public func discardUnpublished(_ token: UInt64) -> Bool {
    guard let index = index(of: token),
      key(index).pointee.load(ordering: .sequentiallyConsistent) == CounterSessions.starting
    else { return false }
    let generation = token >> 17
    guard field(index, Field.generation).pointee.compareExchange(
      expected: generation, desired: (generation &+ 1) & 0x7fff_ffff_ffff,
      ordering: .sequentiallyConsistent
    ).exchanged else { return false }
    key(index).pointee.store(0, ordering: .sequentiallyConsistent)
    return true
  }

  /// Stop matching the session: no CPU schedules it from now on. False when
  /// the token names no started session.
  public func close(_ token: UInt64) -> Bool {
    guard let index = index(of: token) else { return false }
    let current = key(index).pointee.load(ordering: .sequentiallyConsistent)
    guard current > CounterSessions.starting else { return false }
    let (closed, _) = key(index).pointee.compareExchange(
      expected: current, desired: CounterSessions.stopping, ordering: .sequentiallyConsistent)
    guard closed else { return false }
    if current >> 62 != UInt64(CounterTargetScope.system.rawValue) {
      word(8).pointee.subtract(1, ordering: .sequentiallyConsistent)
    }
    word(16).pointee.add(1, ordering: .sequentiallyConsistent)
    return true
  }

  /// Free a closed session once no CPU counts for it, and answer its total.
  public func finish(_ token: UInt64) -> CounterFinish {
    guard let index = index(of: token),
      key(index).pointee.load(ordering: .sequentiallyConsistent) == CounterSessions.stopping
    else { return .unknown }
    if field(index, Field.scheduled).pointee.load(ordering: .sequentiallyConsistent) != 0 {
      return .scheduled
    }
    let total = field(index, Field.total).pointee.load(ordering: .acquiring)
    // A new generation first, so the token is dead before the record can be
    // taken again.
    let (mine, _) = field(index, Field.generation).pointee.compareExchange(
      expected: token >> 17, desired: ((token >> 17) &+ 1) & 0x7fff_ffff_ffff,
      ordering: .sequentiallyConsistent)
    guard mine else { return .unknown }
    key(index).pointee.store(0, ordering: .sequentiallyConsistent)
    return .finished(total)
  }

  /// Events counted and folded so far; a CPU still counting adds its part
  /// when it next folds.
  public func total(_ token: UInt64) -> UInt64? {
    guard let index = index(of: token) else { return nil }
    return field(index, Field.total).pointee.load(ordering: .acquiring)
  }
  /// Samples taken (overflows of a session with a period).
  public func samples(_ token: UInt64) -> UInt64? {
    guard let index = index(of: token) else { return nil }
    return field(index, Field.samples).pointee.load(ordering: .acquiring)
  }
  /// Times the target ran on a CPU with no counter free for the session:
  /// when nonzero the total is a lower bound.
  public func unscheduled(_ token: UInt64) -> UInt64? {
    guard let index = index(of: token) else { return nil }
    return field(index, Field.unscheduled).pointee.load(ordering: .acquiring)
  }
  /// Whether some CPU has the session on a counter.
  public func isScheduled(_ token: UInt64) -> Bool {
    guard let index = index(of: token) else { return false }
    return field(index, Field.scheduled).pointee.load(ordering: .sequentiallyConsistent) != 0
  }

  /// Whether the session was closed and not finished yet.
  public func isStopping(_ token: UInt64) -> Bool {
    guard let index = index(of: token) else { return false }
    return key(index).pointee.load(ordering: .sequentiallyConsistent) == CounterSessions.stopping
  }

  /// A session a CPU has taken a reference on.
  struct Held {
    let index: UInt64
    let token: UInt64
    let selection: CounterSelection
  }

  /// Visit the started sessions under `key`, each held: `scheduled` is
  /// already raised for it, and the visitor either keeps that reference or
  /// gives it back with `unhold`. One group of keys is read.
  func each(_ key: UInt64, _ visit: (Held) -> Void) {
    let first = group(key)
    var offset: UInt64 = 0
    while offset < CounterSessions.groupKeys {
      let index = first + offset
      offset += 1
      if self.key(index).pointee.load(ordering: .acquiring) != key { continue }
      field(index, Field.scheduled).pointee.add(1, ordering: .sequentiallyConsistent)
      // With the reference taken, a key that still matches cannot be freed
      // underneath: `finish` reads `scheduled` after the key was cleared.
      guard self.key(index).pointee.load(ordering: .sequentiallyConsistent) == key,
        let selection = CounterSelection(
          word: field(index, Field.selection).pointee.load(ordering: .relaxed),
          raw: field(index, Field.raw).pointee.load(ordering: .relaxed),
          period: field(index, Field.period).pointee.load(ordering: .relaxed))
      else {
        field(index, Field.scheduled).pointee.subtract(1, ordering: .sequentiallyConsistent)
        continue
      }
      let generation = field(index, Field.generation).pointee.load(ordering: .acquiring)
      visit(
        Held(
          index: index, token: CounterSessions.token(index: index, generation: generation),
          selection: selection))
    }
  }
  func unhold(_ index: UInt64) {
    field(index, Field.scheduled).pointee.subtract(1, ordering: .sequentiallyConsistent)
  }
  func fold(_ index: UInt64, _ events: UInt64) {
    if events != 0 { field(index, Field.total).pointee.add(events, ordering: .releasing) }
  }
  /// Events folded into record `index` so far.
  func counted(_ index: UInt64) -> UInt64 {
    field(index, Field.total).pointee.load(ordering: .acquiring)
  }
  func sampled(_ index: UInt64) {
    field(index, Field.samples).pointee.add(1, ordering: .releasing)
  }
  func missed(_ index: UInt64) {
    field(index, Field.unscheduled).pointee.add(1, ordering: .releasing)
  }
  /// Whether record `index` is still the started session `key`.
  func matches(_ index: UInt64, _ key: UInt64) -> Bool {
    self.key(index).pointee.load(ordering: .acquiring) == key
  }
}
