public enum KernelCategory: UInt8, Sendable {
  case boot, sched, vm, alloc, ipc, loader, security, device, block, trfs, net, gpu, hypervisor,
    power, thermal, probe, panic
}
public enum TraceKind: UInt8, Sendable {
  case contextSwitch = 1
  case wake = 2
  case interrupt = 3
  case syscall = 4
  case fault = 5
  case block = 6
  case network = 7
  case fence = 8
  case power = 9
  case userBegin = 10
  case userEnd = 11
  case userInstant = 12
  case userCounter = 13
}
public struct TraceRecord {
  public let monotonicNanos: UInt64
  public let kind: TraceKind
  public let subject: UInt64
  public let value: UInt64

  public init(monotonicNanos: UInt64, kind: TraceKind, subject: UInt64, value: UInt64) {
    self.monotonicNanos = monotonicNanos
    self.kind = kind
    self.subject = subject
    self.value = value
  }
}

// Canonical bytes of one kernel trace-ring slot. The ring shared with the
// trace service is not a Swift object graph: version:u8, kind:u8, six zero
// bytes, then little-endian Monotonic nanoseconds, subject and value. User
// events have their own per-thread record format and are invalid here.
public enum KernelTraceWireLayout {
  public static let recordBytes: UInt64 = 32
}

func kernelTraceWireByte(_ record: TraceRecord, _ index: UInt64) -> UInt8 {
  if index == 0 { return 1 }
  if index == 1 { return record.kind.rawValue }
  if index < 8 { return 0 }
  if index < 16 { return littleEndian(record.monotonicNanos, index - 8, 8) }
  if index < 24 { return littleEndian(record.subject, index - 16, 8) }
  return littleEndian(record.value, index - 24, 8)
}

func kernelWireKind(_ kind: TraceKind) -> Bool {
  switch kind {
  case .contextSwitch, .wake, .interrupt, .syscall, .fault, .block, .network,
    .fence, .power:
    return true
  case .userBegin, .userEnd, .userInstant, .userCounter:
    return false
  }
}

public func encodeKernelTraceRecord(
  _ record: TraceRecord, _ put: (UInt64, UInt8) -> Void
) -> Bool {
  if !kernelWireKind(record.kind) { return false }
  var index: UInt64 = 0
  while index < KernelTraceWireLayout.recordBytes {
    put(index, kernelTraceWireByte(record, index))
    index += 1
  }
  return true
}

public func parseKernelTraceRecord(_ get: (UInt64) -> UInt8) -> TraceRecord? {
  if get(0) != 1 { return nil }
  guard let kind = TraceKind(rawValue: get(1)), kernelWireKind(kind) else { return nil }
  var index: UInt64 = 2
  while index < 8 {
    if get(index) != 0 { return nil }
    index += 1
  }
  var monotonic: UInt64 = 0
  var subject: UInt64 = 0
  var value: UInt64 = 0
  index = 0
  while index < 8 {
    monotonic |= UInt64(get(8 + index)) << (index * 8)
    subject |= UInt64(get(16 + index)) << (index * 8)
    value |= UInt64(get(24 + index)) << (index * 8)
    index += 1
  }
  return TraceRecord(monotonicNanos: monotonic, kind: kind, subject: subject, value: value)
}

public func logEnabled(_ level: UInt64, _ minimum: UInt64) -> Bool { return level >= minimum }

// One writer per ring (kernel CPU or user thread). The ring owner keeps 'produced'
// private. Accessors supply acquire/release and write the whole record before publication.
// The reader's ticket is untrusted: invalid cursors must not yield a writable pointer.
// Capacity is immutable and valid by construction at the public producer boundary,
// so the hit path below checks only cursor fullness, never repeating geometry work.
struct RingCursor {
  let capacity: UInt64
  var produced: UInt64 = 0
  var dropped: UInt64 = 0

  mutating func reserve(_ consumed: UInt64) -> UInt64? {
    if consumed > produced || produced - consumed >= capacity
      || produced == 0xffff_ffff_ffff_ffff
    {
      if dropped < 0xffff_ffff_ffff_ffff { dropped += 1 }
      return nil
    }
    return produced & (capacity - 1)
  }
  mutating func commit(_ releaseHead: (UInt64) -> Void) {
    produced += 1
    releaseHead(produced)
  }
}

public struct TraceProducer: ~Copyable {
  private var cursor: RingCursor
  public var capacity: UInt64 { cursor.capacity }
  public var produced: UInt64 { cursor.produced }
  public var dropped: UInt64 { cursor.dropped }
  // Internal total constructor for producers that have already proven the
  // section 32 ring geometry. The public initializer performs that proof.
  init(validatedCapacity capacity: UInt64) {
    cursor = RingCursor(capacity: capacity)
  }

  public init?(capacity: UInt64) {
    guard capacity >= 64, capacity <= 65_536, (capacity & (capacity - 1)) == 0
    else { return nil }
    self.init(validatedCapacity: capacity)
  }

  public mutating func push(
    _ record: TraceRecord, _ consumed: UInt64,
    _ store: (UInt64, TraceRecord) -> Void, _ releaseHead: (UInt64) -> Void
  ) -> Bool {
    guard let slot = cursor.reserve(consumed) else { return false }
    store(slot, record)
    cursor.commit(releaseHead)
    return true
  }

  // Copy a canonical byte record into the reserved slot and publish it only
  // after every byte is present. The fixed shared-memory writer cannot fail;
  // validation happens before reservation in the owning producer.
  public mutating func pushBytes(
    _ length: UInt64, _ consumed: UInt64, _ byte: (UInt64) -> UInt8,
    _ write: (UInt64, UInt64, UInt8) -> Void, _ releaseHead: (UInt64) -> Void
  ) -> Bool {
    guard let slot = cursor.reserve(consumed) else { return false }
    var index: UInt64 = 0
    while index < length {
      write(slot, index, byte(index))
      index += 1
    }
    cursor.commit(releaseHead)
    return true
  }
}

public enum KernelTraceWriteResult {
  case wrongCPU, userRecord, nonMonotonic, full, stored
}

/// The single producer for one per-CPU kernel trace ring. Composition binds
/// this object to the architectural CPU that owns the ring; a hook running on
/// another CPU can therefore never become a second producer or corrupt the
/// ring's single-writer publication protocol. User records belong to their
/// per-thread rings, never to the kernel CPU ring.
public struct KernelTraceProducer: ~Copyable {
  public let cpu: UInt64
  private var producer: TraceProducer
  private var newest: UInt64 = 0

  public var capacity: UInt64 { producer.capacity }
  public var produced: UInt64 { producer.produced }
  public var dropped: UInt64 { producer.dropped }
  /// Monotonic time of the newest record this ring holds; zero before the
  /// first. No later record may carry an earlier time.
  public var newestMonotonicNanos: UInt64 { newest }

  public init?(cpu: UInt64, capacity: UInt64) {
    guard cpu < 4096, capacity >= 64, capacity <= 65_536,
      (capacity & (capacity - 1)) == 0
    else { return nil }
    self.cpu = cpu
    producer = TraceProducer(validatedCapacity: capacity)
  }

  private func rejection(currentCpu: UInt64, _ record: TraceRecord) -> KernelTraceWriteResult? {
    if currentCpu != cpu { return .wrongCPU }
    if !kernelWireKind(record.kind) { return .userRecord }
    if record.monotonicNanos < newest { return .nonMonotonic }
    return nil
  }

  public mutating func record(
    currentCpu: UInt64, _ record: TraceRecord, consumed: UInt64,
    store: (UInt64, TraceRecord) -> Void, releaseHead: (UInt64) -> Void
  ) -> KernelTraceWriteResult {
    if let reject = rejection(currentCpu: currentCpu, record) { return reject }
    if !producer.push(record, consumed, store, releaseHead) { return .full }
    newest = record.monotonicNanos
    return .stored
  }

  /// Write one canonical 32-byte kernel record. This is the shared-memory
  /// production path used by the kernel composition; the service can validate
  /// the bytes with `parseKernelTraceRecord` without relying on Swift layout.
  public mutating func recordBytes(
    currentCpu: UInt64, _ record: TraceRecord, consumed: UInt64,
    writeByte: (UInt64, UInt64, UInt8) -> Void, releaseHead: (UInt64) -> Void
  ) -> KernelTraceWriteResult {
    if let reject = rejection(currentCpu: currentCpu, record) { return reject }
    if !producer.pushBytes(
      KernelTraceWireLayout.recordBytes, consumed,
      { kernelTraceWireByte(record, $0) }, writeByte, releaseHead)
    {
      return .full
    }
    newest = record.monotonicNanos
    return .stored
  }
}

public enum CounterScope { case thread, process, system }
public func counterAccess(
  _ scope: CounterScope, _ targetOwner: UInt64, _ caller: UInt64, _ debugResource: Bool
) -> Bool {
  if scope == .system { return debugResource }
  return targetOwner != 0 && targetOwner == caller
}

struct CounterSession {
  let target: UInt64
  var hardware: UInt64 = 0
  var total: UInt64 = 0

  init(target: UInt64) {
    self.target = target
  }

  mutating func start(_ program: (UInt64) -> UInt64) -> Bool {
    if hardware != 0 { return false }
    hardware = program(target)
    return hardware != 0
  }
  mutating func stop(_ disableReadAndRelease: (UInt64) -> UInt64) -> Bool {
    if hardware == 0 { return false }
    let delta = disableReadAndRelease(hardware)
    total = delta > 0xffff_ffff_ffff_ffff - total ? UInt64(0xffff_ffff_ffff_ffff) : total + delta
    hardware = 0
    return true
  }
}

/// The kernel object named by §28.3. Creation authority is not enough: the
/// object retains its scope, target and creating owner so a transferred or
/// forged handle cannot widen a thread/process session into another owner's
/// counters. Closing the object is also a hardware-counter release operation;
/// the final count is folded into the same saturating total exactly once.
public struct PerformanceSession: ~Copyable {
  public let target: UInt64
  public let scope: CounterScope
  public let owner: UInt64
  private var counter: CounterSession
  public private(set) var closed: Bool = false

  public var hardware: UInt64 { counter.hardware }
  public var total: UInt64 { counter.total }

  public init?(target: UInt64, scope: CounterScope, owner: UInt64) {
    guard owner != 0, scope == .system || target != 0 else { return nil }
    self.target = target
    self.scope = scope
    self.owner = owner
    counter = CounterSession(target: target)
  }

  public func usable(by caller: UInt64) -> Bool {
    return !closed && caller == owner
  }

  public mutating func start(caller: UInt64, _ program: (UInt64) -> UInt64) -> Bool {
    guard usable(by: caller) else { return false }
    return counter.start(program)
  }

  public func read(caller: UInt64, _ read: (UInt64) -> UInt64) -> UInt64? {
    guard usable(by: caller) else { return nil }
    let delta = counter.hardware == 0 ? UInt64(0) : read(counter.hardware)
    return delta > 0xffff_ffff_ffff_ffff - counter.total
      ? UInt64(0xffff_ffff_ffff_ffff) : counter.total + delta
  }

  public mutating func stop(caller: UInt64, _ disableReadAndRelease: (UInt64) -> UInt64) -> Bool {
    guard usable(by: caller) else { return false }
    return counter.stop(disableReadAndRelease)
  }

  /// Object-destruction path. Destruction is kernel authority, not an
  /// operation performed through a handle: the closing process may be a
  /// transferee that never had access to the creator's counters. Once the
  /// last object reference is gone there is no capability left to confused-
  /// deputy protect, so destruction releases active hardware unconditionally
  /// and seals the payload exactly once.
  public mutating func closeForObjectDestruction(
    _ disableReadAndRelease: (UInt64) -> UInt64
  ) -> Bool {
    guard !closed else { return false }
    if counter.hardware != 0 && !counter.stop(disableReadAndRelease) { return false }
    closed = true
    return true
  }
}
