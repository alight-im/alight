import Synchronization

// §28.1 "Kernel log entries reach the logger service through a ring". The
// ring is one page-aligned region the kernel maps into the logger service as
// a Memory object. All fields are little-endian:
//
//   0     u32 magic 54 4B 4C 47 ("TKLG"), u16 version 1, u16 record bytes (288)
//   8     u32 record capacity (a power of two, 64 to 65,536), u32 zero
//   64    u64 producer head: records published since the ring was created
//   128   u64 consumer tail: records the service has taken
//   192   u64 entries lost (ring full, or the log was busy)
//   256   u64 waiting: the logger service stores 1 before it sleeps; the
//         kernel clears it when it publishes an entry so the composition
//         can wake the service
//   4096  capacity records of `KernelLogWireLayout.recordBytes` bytes
//
// The rules are those of the trace rings (`KernelTraceRingLayout`): head and
// tail count records without wrapping, the head is published after the
// record's bytes, and the kernel keeps its own head and treats the tail as
// untrusted.
public enum KernelLogRingLayout {
  public static let magic: UInt32 = 0x474C_4B54
  public static let version: UInt16 = 1
  public static let pageBytes: UInt64 = 4096
  public static let headOffset: UInt64 = 64
  public static let tailOffset: UInt64 = 128
  public static let lostOffset: UInt64 = 192
  public static let waitingOffset: UInt64 = 256
  public static let recordsOffset: UInt64 = 4096

  /// §32 ring geometry.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    capacity >= 64 && capacity <= 65_536 && capacity & (capacity - 1) == 0
  }

  /// Whole pages a ring of `capacity` records occupies.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = recordsOffset + capacity * KernelLogWireLayout.recordBytes
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }
}

/// The logger service's side of the mapped log ring. Nothing in the region
/// is trusted beyond what `init` checked: `KernelLogDrain` validates the head
/// against its own position and every record before it is delivered.
public struct KernelLogRingView: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  /// Nil unless `mapping` starts with a version-1 log ring header whose
  /// geometry fits inside the mapping.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress,
      UInt64(mapping.count) >= KernelLogRingLayout.recordsOffset,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    var first: UInt64 = 0
    var second: UInt64 = 0
    var index = 0
    while index < 8 {
      first |= UInt64(base.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
      second |= UInt64(base.load(fromByteOffset: 8 + index, as: UInt8.self)) << UInt64(index * 8)
      index += 1
    }
    guard first & 0xffff_ffff == UInt64(KernelLogRingLayout.magic),
      (first >> 32) & 0xffff == UInt64(KernelLogRingLayout.version),
      first >> 48 == KernelLogWireLayout.recordBytes, second >> 32 == 0,
      let bytes = KernelLogRingLayout.regionBytes(capacity: second),
      UInt64(mapping.count) >= bytes
    else { return nil }
    self.base = base
    capacity = second
  }

  /// Records the kernel has published.
  public func head() -> UInt64 {
    ringWord(base, KernelLogRingLayout.headOffset).pointee.load(ordering: .acquiring)
  }

  /// Byte `index` of record slot `slot`; nil outside the ring.
  public func copyByte(_ slot: UInt64, _ index: UInt64) -> UInt8? {
    guard slot < capacity, index < KernelLogWireLayout.recordBytes else { return nil }
    return base.load(
      fromByteOffset: Int(
        KernelLogRingLayout.recordsOffset + slot * KernelLogWireLayout.recordBytes + index),
      as: UInt8.self)
  }

  /// Records already taken from the ring. A service that starts reading a
  /// ring the kernel kept unattended begins here: the records before it are
  /// overwritten.
  public func tail() -> UInt64 {
    ringWord(base, KernelLogRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Give the kernel back every slot before `consumed`.
  public func releaseTail(_ consumed: UInt64) {
    ringWord(base, KernelLogRingLayout.tailOffset).pointee.store(consumed, ordering: .releasing)
  }

  /// Entries the kernel could not record.
  public var lost: UInt64 {
    ringWord(base, KernelLogRingLayout.lostOffset).pointee.load(ordering: .relaxed)
  }

  /// Say that the logger service is about to sleep. The service performs this
  /// store before one final empty scan; a publication after it clears the
  /// word and makes exactly one kernel-side wake indication.
  public func announceWaiting() {
    ringWord(base, KernelLogRingLayout.waitingOffset).pointee.store(
      1, ordering: .sequentiallyConsistent)
  }

  /// Whether the service's waiting indication remains published. This is
  /// scheduling state only, never part of log ordering or evidence validity.
  public var waiting: Bool {
    ringWord(base, KernelLogRingLayout.waitingOffset).pointee.load(
      ordering: .sequentiallyConsistent) != 0
  }
}

/// The logger service's composed end of the mapped canonical kernel log
/// ring. The value binds the untrusted shared view to the service cursor and
/// always resumes that cursor from the ring's published tail, so a
/// replacement logger does not replay entries its predecessor released. It
/// owns no mapping; the service keeps the Memory object mapping alive for
/// exactly the time it uses this value.
public struct KernelLogServiceRing: ~Copyable {
  public let view: KernelLogRingView
  public private(set) var drain: KernelLogDrain

  /// Take `mapping` as the canonical kernel log ring. Nil when its
  /// self-describing header or geometry is not a version-1 log ring.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let view = KernelLogRingView(mapping: mapping),
      let drain = KernelLogDrain(capacity: view.capacity, consumed: view.tail())
    else { return nil }
    self.view = view
    self.drain = drain
  }

  /// Take at most one entry. Validation and sink backpressure are completed
  /// before the shared tail moves, so malformed or undelivered evidence is
  /// never skipped silently.
  public mutating func step(sink: (borrowing KernelLogEntry) -> Bool) -> KernelLogDrainResult {
    drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: sink,
      releaseTail: { view.releaseTail($0) })
  }
}

/// The complete scheduling-relevant result of one kernel log write.
/// `wakeReader` is true only when a stored entry consumed the logger's
/// waiting indication. The kernel composition turns that bit into its one
/// logger-reader wake; filtering, loss accounting and entry order are
/// unaffected.
public struct KernelLogWrite: Equatable, Sendable {
  public let result: KernelLogWriteResult
  public let wakeReader: Bool

  public init(_ result: KernelLogWriteResult, wakeReader: Bool = false) {
    self.result = result
    self.wakeReader = wakeReader
  }
}

public enum KernelLogWriteResult: Equatable, Sendable {
  /// The log list does not record this category and level.
  case filtered
  /// The logger service has not taken enough records; counted as lost.
  case full
  /// The log was being written and did not become free: by this CPU (an
  /// interrupt taken inside a log write) or by a CPU that never left.
  /// Counted as lost.
  case busy
  case stored
}

/// What installing one canonical wire log list did.
public enum KernelLogListInstallResult: Equatable, Sendable {
  /// The whole list compiled and every later log admission uses it.
  case installed
  /// The input was not exactly one canonical `TKLL` list. Nothing changed.
  case malformed
  /// The log stayed write-busy for the bounded installation attempt. The
  /// previous list remains installed and the caller may retry the same input.
  case busy
}

/// What the log keeps outside the shared region: the producer, the installed
/// log list, the bits a disabled entry is tested against, and the writer.
@usableFromInline
struct KernelLogState: ~Copyable {
  var producer: KernelLogProducer
  var filter: KernelLogFilter
  // One bit per category and level the list can record (enabled or sampled).
  @usableFromInline let recordedLow = Atomic<UInt64>(0)
  @usableFromInline let recordedHigh = Atomic<UInt64>(0)
  // Zero when free, else the writing CPU plus one.
  let writer = Atomic<UInt32>(0)
  // No service reads the ring; changed only by the writer.
  var unattended = false

  init(producer: consuming KernelLogProducer, filter: KernelLogFilter) {
    self.producer = producer
    self.filter = filter
  }
}

/// The kernel log: the one object every kernel path logs through, in storage
/// reserved at boot. An entry the log list disables costs its site one load
/// and one test. An admitted entry is written by one CPU at a time; a write
/// never waits without bound and never sleeps, so any context may log.
public struct KernelLog: ~Copyable, @unchecked Sendable {
  public let capacity: UInt64
  @usableFromInline let state: UnsafeMutablePointer<KernelLogState>
  let ring: UnsafeMutableRawPointer
  let ringBytes: UInt64

  /// Attempts a writer makes to take the log from another CPU before the
  /// entry is counted as lost.
  static let writerAttempts: UInt32 = 65_536

  static func stateBytes() -> UInt64 {
    let bytes = UInt64(MemoryLayout<KernelLogState>.stride)
    return (bytes + KernelLogRingLayout.pageBytes - 1) & ~(KernelLogRingLayout.pageBytes - 1)
  }

  /// Bytes of page-aligned storage a log of `capacity` records needs.
  public static func storageBytes(capacity: UInt64) -> UInt64? {
    guard let ring = KernelLogRingLayout.regionBytes(capacity: capacity) else { return nil }
    return stateBytes() + ring
  }

  /// `storage` is pinned, page-aligned kernel memory that outlives every log
  /// site. The ring is a run of whole pages inside it, zeroed here, so it can
  /// be mapped into the logger service without exposing anything else.
  /// `filter` is the boot log list.
  public init?(storage: UnsafeMutableRawBufferPointer, capacity: UInt64, filter: KernelLogFilter) {
    guard let bytes = KernelLog.storageBytes(capacity: capacity),
      let ringBytes = KernelLogRingLayout.regionBytes(capacity: capacity),
      let producer = KernelLogProducer(capacity: capacity),
      let base = storage.baseAddress, UInt64(storage.count) >= bytes,
      UInt(bitPattern: base) & UInt(KernelLogRingLayout.pageBytes - 1) == 0
    else { return nil }
    let ring = base + Int(KernelLog.stateBytes())
    var index = 0
    while index < Int(ringBytes) {
      ring.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      index += 1
    }
    let header: (UInt64, UInt64) = (
      UInt64(KernelLogRingLayout.magic) | UInt64(KernelLogRingLayout.version) << 32
        | KernelLogWireLayout.recordBytes << 48,
      capacity
    )
    index = 0
    while index < 8 {
      ring.storeBytes(
        of: UInt8(truncatingIfNeeded: header.0 >> UInt64(index * 8)), toByteOffset: index,
        as: UInt8.self)
      ring.storeBytes(
        of: UInt8(truncatingIfNeeded: header.1 >> UInt64(index * 8)), toByteOffset: 8 + index,
        as: UInt8.self)
      index += 1
    }
    ringWord(ring, KernelLogRingLayout.headOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(ring, KernelLogRingLayout.tailOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(ring, KernelLogRingLayout.lostOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(ring, KernelLogRingLayout.waitingOffset).initialize(to: Atomic<UInt64>(0))
    let state = base.bindMemory(to: KernelLogState.self, capacity: 1)
    state.initialize(to: KernelLogState(producer: producer, filter: filter))
    self.state = state
    self.ring = ring
    self.ringBytes = ringBytes
    self.capacity = capacity
    publishRecorded(filter)
  }

  /// The ring's pages, for the Memory object the logger service maps.
  public var ringRegion: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: ring, count: Int(ringBytes))
  }

  @inlinable @inline(__always)
  static func bit(_ category: KernelCategory, _ level: KernelLogLevel) -> UInt64 {
    UInt64(category.rawValue) * 7 + UInt64(level.rawValue)
  }

  /// Whether the installed log list can record this category and level.
  @inlinable @inline(__always)
  public borrowing func records(_ category: KernelCategory, _ level: KernelLogLevel) -> Bool {
    let bit = KernelLog.bit(category, level)
    let word =
      bit < 64
      ? state.pointee.recordedLow.load(ordering: .relaxed)
      : state.pointee.recordedHigh.load(ordering: .relaxed)
    return word & (1 << (bit & 63)) != 0
  }

  private func publishRecorded(_ filter: KernelLogFilter) {
    var low: UInt64 = 0
    var high: UInt64 = 0
    var category: UInt8 = 0
    while let named = KernelCategory(rawValue: category) {
      var level: UInt8 = 0
      while let at = KernelLogLevel(rawValue: level) {
        if filter.records(named, at) {
          let bit = KernelLog.bit(named, at)
          if bit < 64 { low |= 1 << bit } else { high |= 1 << (bit - 64) }
        }
        level += 1
      }
      category += 1
    }
    state.pointee.recordedLow.store(low, ordering: .releasing)
    state.pointee.recordedHigh.store(high, ordering: .releasing)
  }

  private func countLost() {
    ringWord(ring, KernelLogRingLayout.lostOffset).pointee.wrappingAdd(1, ordering: .relaxed)
  }

  /// Become the writer. False when this CPU already is (it interrupted its
  /// own write) or another CPU kept the log for every attempt.
  private func acquire(cpu: UInt64) -> Bool {
    let mine = UInt32(truncatingIfNeeded: cpu) + 1
    var attempt: UInt32 = 0
    while attempt < KernelLog.writerAttempts {
      let (exchanged, holder) = state.pointee.writer.compareExchange(
        expected: 0, desired: mine, ordering: .acquiringAndReleasing)
      if exchanged { return true }
      if holder == mine { return false }
      attempt += 1
    }
    return false
  }

  private func release() {
    state.pointee.writer.store(0, ordering: .releasing)
  }

  /// Log `length` message bytes from `cpu` under `category` at `level`. `at`
  /// (the Monotonic clock) and `byte` run only for an entry the log list
  /// records. A message longer than a record's payload is cut and marked.
  @inlinable @inline(__always)
  public borrowing func log(
    _ category: KernelCategory, _ level: KernelLogLevel, cpu: UInt64, at: () -> UInt64,
    length: UInt64, byte: (UInt64) -> UInt8
  ) -> KernelLogWriteResult {
    if !records(category, level) { return .filtered }
    return write(category, level, cpu: cpu, at: at, length: length, byte: byte)
  }

  /// Log `length` message bytes and report whether this publication consumed
  /// the logger service's waiting indication. Filtered and unwritten entries
  /// never consume it; exactly one stored entry of a burst does.
  @inlinable @inline(__always)
  public borrowing func logDetailed(
    _ category: KernelCategory, _ level: KernelLogLevel, cpu: UInt64, at: () -> UInt64,
    length: UInt64, byte: (UInt64) -> UInt8
  ) -> KernelLogWrite {
    if !records(category, level) { return KernelLogWrite(.filtered) }
    return writeDetailed(category, level, cpu: cpu, at: at, length: length, byte: byte)
  }

  /// Log a message held in the kernel image.
  @inlinable @inline(__always)
  public borrowing func log(
    _ category: KernelCategory, _ level: KernelLogLevel, cpu: UInt64, at: () -> UInt64,
    _ message: StaticString
  ) -> KernelLogWriteResult {
    if !records(category, level) { return .filtered }
    let text = message.utf8Start
    return write(
      category, level, cpu: cpu, at: at, length: UInt64(message.utf8CodeUnitCount),
      byte: { text[Int($0)] })
  }

  /// Log a kernel-image message with its reader-wake fact.
  @inlinable @inline(__always)
  public borrowing func logDetailed(
    _ category: KernelCategory, _ level: KernelLogLevel, cpu: UInt64, at: () -> UInt64,
    _ message: StaticString
  ) -> KernelLogWrite {
    if !records(category, level) { return KernelLogWrite(.filtered) }
    let text = message.utf8Start
    return writeDetailed(
      category, level, cpu: cpu, at: at, length: UInt64(message.utf8CodeUnitCount),
      byte: { text[Int($0)] })
  }

  /// Log a §35 diagnostic report under its own category and level.
  @inlinable @inline(__always)
  public borrowing func report(
    _ report: TarwinDiagnosticReport, cpu: UInt64, at: () -> UInt64
  ) -> KernelLogWriteResult {
    guard let level = report.diagnostic.logLevel else { return .filtered }
    return log(
      report.diagnostic.logCategory, level, cpu: cpu, at: at,
      length: TarwinDiagnosticReport.byteCount, byte: { report.byte($0) })
  }

  @usableFromInline
  borrowing func write(
    _ category: KernelCategory, _ level: KernelLogLevel, cpu: UInt64, at: () -> UInt64,
    length: UInt64, byte: (UInt64) -> UInt8
  ) -> KernelLogWriteResult {
    writeDetailed(category, level, cpu: cpu, at: at, length: length, byte: byte).result
  }

  @usableFromInline
  borrowing func writeDetailed(
    _ category: KernelCategory, _ level: KernelLogLevel, cpu: UInt64, at: () -> UInt64,
    length: UInt64, byte: (UInt64) -> UInt8
  ) -> KernelLogWrite {
    guard cpu < 4096, acquire(cpu: cpu) else {
      countLost()
      return KernelLogWrite(.busy)
    }
    let ring = ring
    let capacity = capacity
    let unattended = state.pointee.unattended
    let produced = state.pointee.producer.produced
    var wakeReader = false
    let stored = state.pointee.producer.recordBytes(
      category, level, filter: state.pointee.filter, monotonic: at, length: length,
      readByte: { byte(UInt64($0)) },
      tail: {
        let word = ringWord(ring, KernelLogRingLayout.tailOffset)
        let consumed = word.pointee.load(ordering: .acquiring)
        guard unattended, consumed > produced || produced - consumed >= capacity else {
          return consumed
        }
        // Nobody else reads the ring: the kernel takes the oldest record
        // itself, so the ring keeps its newest. A tail beyond the head is
        // what a service that died left behind, and is replaced too.
        let oldest = produced >= capacity ? produced - capacity + 1 : 0
        word.pointee.store(oldest, ordering: .releasing)
        return oldest
      },
      writeByte: { slot, index, value in
        guard slot < capacity, index < KernelLogWireLayout.recordBytes else { return }
        ring.storeBytes(
          of: value,
          toByteOffset: Int(
            KernelLogRingLayout.recordsOffset + slot * KernelLogWireLayout.recordBytes + index),
          as: UInt8.self)
      },
      publish: {
        ringWord(ring, KernelLogRingLayout.headOffset).pointee.store($0, ordering: .releasing)
        let waiting = ringWord(ring, KernelLogRingLayout.waitingOffset)
        wakeReader = waiting.pointee.load(ordering: .sequentiallyConsistent) != 0
          && waiting.pointee.exchange(0, ordering: .sequentiallyConsistent) != 0
      })
    release()
    switch stored {
    case .stored: return KernelLogWrite(.stored, wakeReader: wakeReader)
    case .filtered: return KernelLogWrite(.filtered)
    case .full:
      countLost()
      return KernelLogWrite(.full)
    }
  }

  /// Install a log list from `cpu`. Entries being written finish under the
  /// list they were admitted by; every later entry is judged by the new one.
  /// False when the log could not be taken; the previous list stays.
  public borrowing func install(_ filter: KernelLogFilter, cpu: UInt64) -> Bool {
    guard cpu < 4096, acquire(cpu: cpu) else { return false }
    state.pointee.filter = filter
    publishRecorded(filter)
    release()
    return true
  }

  /// Install exactly one canonical `TKLL` wire list received by the kernel.
  ///
  /// `byte` must read fixed immutable input already copied out of the sender's
  /// writable memory. The whole input is validated and compiled before the log
  /// is taken, so a malformed list installs nothing and a busy log can be
  /// retried with the same bytes. Installation and log writes serialize on the
  /// log's bounded writer admission: an entry already being written finishes
  /// under the list that admitted it, while the atomic category/level bits make
  /// the new list visible to later fast-path checks only after the matrix has
  /// been replaced. No allocation, unbounded wait or partial installation
  /// exists on this path.
  public borrowing func installListWire(
    length: UInt64, byte: (UInt64) -> UInt8, cpu: UInt64
  ) -> KernelLogListInstallResult {
    guard let filter = parseKernelLogListWire(length: length, byte: byte) else {
      return .malformed
    }
    guard cpu < 4096, acquire(cpu: cpu) else { return .busy }
    state.pointee.filter = filter
    publishRecorded(filter)
    release()
    return .installed
  }

  /// Say whether a service reads the ring, from `cpu`. A log starts attended:
  /// a full ring loses the new entry, so nothing the logger service has yet
  /// to take is overwritten. While the log is unattended (no logger service
  /// runs, or it died and has not been restarted) the kernel consumes the
  /// oldest record itself, so the ring always holds the newest entries: what
  /// a panic record's log tail needs. False when the log could not be taken.
  public borrowing func setUnattended(_ unattended: Bool, cpu: UInt64) -> Bool {
    guard cpu < 4096, acquire(cpu: cpu) else { return false }
    state.pointee.unattended = unattended
    release()
    return true
  }

  /// Bytes of the newest records still in the ring, whole records only,
  /// oldest first: the log tail of a panic record (§28.4). Read on a stopped
  /// machine, where no CPU is writing.
  public var tailBytes: UInt64 {
    min(state.pointee.producer.produced, capacity) * KernelLogWireLayout.recordBytes
  }

  /// Byte `offset` of `tailBytes`; zero outside it.
  public func tailByte(_ offset: UInt64) -> UInt8 {
    let produced = state.pointee.producer.produced
    let records = min(produced, capacity)
    let record = offset / KernelLogWireLayout.recordBytes
    guard record < records else { return 0 }
    let slot = (produced - records + record) & (capacity - 1)
    return ring.load(
      fromByteOffset: Int(
        KernelLogRingLayout.recordsOffset + slot * KernelLogWireLayout.recordBytes
          + offset % KernelLogWireLayout.recordBytes),
      as: UInt8.self)
  }
}
