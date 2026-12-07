import Synchronization

// §§11.4/28.4 crash-report transport. One machine-wide kernel-backed byte
// ring carries complete commit-last crash reports from the exception path to
// the crash handler service. Reports are tightly packed variable-length
// evidence: fixed maximum-size slots would either publish large amounts of
// padding or make the common small report pay the worst-case memory cost.
// All fields are little-endian:
//
//   0     u32 magic 54 43 52 52 ("TCRR"), u16 version 1, u16 zero
//   8     u32 ring byte capacity (a power of two), u32 maximum report bytes
//   64    u64 producer head: report bytes published since creation
//   128   u64 consumer tail: report bytes the service has taken
//   192   u64 reports lost (ring full, or the ring was being written)
//   256   u64 waiting: the service stores 1 before it sleeps; the kernel
//         clears it when a report is published so the composition can wake
//         the crash handler
//   4096  capacity bytes of tightly packed crash reports, wrapping circularly
//
// Head and tail count bytes without wrapping. The kernel publishes head with
// release ordering only after every byte of one committed report is present
// and the exact shared bytes validate. The service treats head and tail as
// transport state, never as proof of report shape; every report is copied
// into service-owned scratch, validated whole and delivered before tail moves.
public enum CrashReportRingLayout {
  public static let magic: UInt32 = 0x5252_4354
  public static let version: UInt16 = 1
  public static let pageBytes: UInt64 = 4096
  public static let headOffset: UInt64 = 64
  public static let tailOffset: UInt64 = 128
  public static let lostOffset: UInt64 = 192
  public static let waitingOffset: UInt64 = 256
  public static let reportsOffset: UInt64 = 4096

  /// Byte geometry of the crash-report ring. The lower bound admits one
  /// longest report; the upper bound keeps the ring inside a fixed boot-time
  /// memory composition. Capacity is a power of two so the interrupt-capable
  /// write path is one mask, never division.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    capacity >= CrashReportLayout.maxBytes && capacity <= 16_777_216
      && capacity & (capacity - 1) == 0
  }

  /// Whole pages a ring of `capacity` circular bytes occupies.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = reportsOffset + capacity
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }
}

func crashSnapshotFacts(
  _ snapshot: some CrashSnapshot
) -> (application: UInt64, team: UInt64, registers: UInt64, frames: UInt64)? {
  let application = UInt64(snapshot.applicationIdentifierBytes)
  let team = UInt64(snapshot.developerTeamBytes)
  let registers = UInt64(snapshot.registerBytes)
  let frames = UInt64(snapshot.frameCount)
  let memoryErrorShape = snapshot.crashCause == .memoryError && snapshot.retiredMemoryPage != 0
  let exceptionShape = snapshot.crashCause == .exception && snapshot.retiredMemoryPage == 0
  guard snapshot.process != 0, snapshot.thread != 0, snapshot.developerMode <= 1,
    application >= 1, application <= 128, team <= 128,
    registers >= 1, registers <= 4096, frames <= 256,
    memoryErrorShape || exceptionShape
  else { return nil }
  return (application, team, registers, frames)
}

/// Bytes needed for the complete untruncated canonical report of `snapshot`.
/// Nil means the snapshot cannot be a report under the container's rules.
/// Ring transport uses this exact size: transient free space never changes a
/// report into a truncated one; insufficient ring space is counted loss.
public func untruncatedCrashReportBytes(_ snapshot: some CrashSnapshot) -> UInt64? {
  guard let facts = crashSnapshotFacts(snapshot) else { return nil }
  let memoryErrorBytes: UInt64 = snapshot.crashCause == .memoryError ? 5 + 8 : 0
  let fixed = CrashReportLayout.header + 5 + 40 + 5 + facts.application + 5 + facts.team
    + 5 + facts.registers + 5 + 4 + memoryErrorBytes
  guard fixed <= CrashReportLayout.maxBytes,
    facts.frames <= (CrashReportLayout.maxBytes - fixed) / 8
  else { return nil }
  return fixed + facts.frames * 8
}

/// The kernel's side of the machine-wide crash-report ring. The composition
/// owns the Memory object, its mapping rights and the crash handler's wake;
/// this value owns canonical initialization and byte publication only.
public struct CrashReportRingMemory: @unchecked Sendable {
  @usableFromInline let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  /// Take `region` as the crash-report ring. The region is zeroed before its
  /// header is written so previous kernel bytes cannot become uncommitted
  /// report evidence. Nil when the region is not page-aligned or cannot hold
  /// the self-describing ring of `capacity` bytes.
  public init?(region: UnsafeMutableRawBufferPointer, capacity: UInt64) {
    guard let bytes = CrashReportRingLayout.regionBytes(capacity: capacity),
      let base = region.baseAddress, UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & UInt(CrashReportRingLayout.pageBytes - 1) == 0
    else { return nil }
    var index = 0
    while index < Int(bytes) {
      base.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      index += 1
    }
    let header: (UInt64, UInt64) = (
      UInt64(CrashReportRingLayout.magic) | UInt64(CrashReportRingLayout.version) << 32,
      capacity | CrashReportLayout.maxBytes << 32
    )
    index = 0
    while index < 8 {
      base.storeBytes(
        of: UInt8(truncatingIfNeeded: header.0 >> UInt64(index * 8)), toByteOffset: index,
        as: UInt8.self)
      base.storeBytes(
        of: UInt8(truncatingIfNeeded: header.1 >> UInt64(index * 8)), toByteOffset: 8 + index,
        as: UInt8.self)
      index += 1
    }
    ringWord(base, CrashReportRingLayout.headOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, CrashReportRingLayout.tailOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, CrashReportRingLayout.lostOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, CrashReportRingLayout.waitingOffset).initialize(to: Atomic<UInt64>(0))
    self.base = base
    self.capacity = capacity
  }

  /// The consumer's byte tail as last published. Untrusted transport state.
  @inlinable
  public func consumed() -> UInt64 {
    ringWord(base, CrashReportRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Store byte `index` of the report beginning at monotonic byte position
  /// `position`. Positions are reduced modulo the circular byte capacity.
  @inlinable
  public func write(position: UInt64, index: UInt64, byte: UInt8) {
    let at = (position + index) & (capacity - 1)
    base.storeBytes(
      of: byte, toByteOffset: Int(CrashReportRingLayout.reportsOffset + at), as: UInt8.self)
  }

  /// Read byte `index` of the report beginning at monotonic byte position
  /// `position`, using the same circular reduction as writes.
  @inlinable
  public func read(position: UInt64, index: UInt64) -> UInt8 {
    let at = (position + index) & (capacity - 1)
    return base.load(
      fromByteOffset: Int(CrashReportRingLayout.reportsOffset + at), as: UInt8.self)
  }

  /// Publish the producer head once a complete committed report is present.
  /// The result is true for the single publication that consumed the crash
  /// handler's waiting indication; the wake itself belongs to the kernel
  /// composition, never to this shared-memory writer.
  @discardableResult
  @inlinable
  public func publish(_ head: UInt64) -> Bool {
    ringWord(base, CrashReportRingLayout.headOffset).pointee.store(
      head, ordering: .releasing)
    return takeWaiting()
  }

  /// Count one report that did not reach the ring.
  @inlinable
  public func countLost() {
    ringWord(base, CrashReportRingLayout.lostOffset).pointee.wrappingAdd(
      1, ordering: .relaxed)
  }

  /// Clear the service's waiting indication after publishing. True means it
  /// was waiting and the composition must wake the crash handler. The kernel
  /// performs no scheduling or blocking operation inside this value.
  public func takeWaiting() -> Bool {
    let word = ringWord(base, CrashReportRingLayout.waitingOffset)
    guard word.pointee.load(ordering: .sequentiallyConsistent) != 0 else { return false }
    return word.pointee.exchange(0, ordering: .sequentiallyConsistent) != 0
  }
}

public enum CrashReportRingWriteResult: Equatable, Sendable {
  /// The exception snapshot cannot form a complete canonical report.
  case invalid
  /// Another CPU is writing the ring; the report is counted lost rather
  /// than making an exception path wait on the crash handler's consumption.
  case busy
  /// The service has not consumed enough bytes for the complete report;
  /// the report is counted lost rather than truncated by transient occupancy.
  case full
  case stored
}

/// The complete scheduling-relevant result of one crash-report ring write.
/// `wakeReader` is true only when a stored report consumed the crash
/// handler's waiting indication. Invalid input, writer-busy loss and
/// full-ring loss never consume that indication.
public struct CrashReportRingWrite: Equatable, Sendable {
  public let result: CrashReportRingWriteResult
  public let wakeReader: Bool

  public init(_ result: CrashReportRingWriteResult, wakeReader: Bool = false) {
    self.result = result
    self.wakeReader = wakeReader
  }
}

/// The kernel's machine-wide producing end of the crash-report ring. Reports
/// can be captured concurrently on several CPUs, so admission is one bounded
/// atomic writer word. There is no queue and no allocation: a writer that
/// cannot enter counts exactly one lost report and lets the exception path
/// continue terminating the process.
public struct CrashReportRingProducer: ~Copyable, @unchecked Sendable {
  public let memory: CrashReportRingMemory
  private var produced: UInt64 = 0
  private let writer = Atomic<UInt32>(0)

  /// Attempts one writer makes before treating the ring as busy.
  static let writerAttempts: UInt32 = 65_536

  public init(memory: CrashReportRingMemory) {
    self.memory = memory
  }

  /// Bytes published since creation.
  public var producedBytes: UInt64 { produced }

  private func acquire(cpu: UInt64) -> Bool {
    let mine = UInt32(truncatingIfNeeded: cpu) + 1
    var attempt: UInt32 = 0
    while attempt < CrashReportRingProducer.writerAttempts {
      let (exchanged, holder) = writer.compareExchange(
        expected: 0, desired: mine, ordering: .acquiringAndReleasing)
      if exchanged { return true }
      if holder == mine { return false }
      attempt += 1
    }
    return false
  }

  private func releaseWriter() {
    writer.store(0, ordering: .releasing)
  }

  /// Capture and publish one complete crash report. The report length is the
  /// length its untruncated canonical container requires, independent of how
  /// much ring space happens to be free. A tail no consumer could have
  /// reached is full-ring transport damage, never permission to overwrite
  /// evidence outside the unconsumed byte window. After the bytes are written
  /// they are read back from the ring and validated as one exact committed
  /// report before head moves, so validation cannot pass one sequence while
  /// publication exposes another.
  public mutating func publishDetailed(
    snapshot: some CrashSnapshot, cpu: UInt64
  ) -> CrashReportRingWrite {
    guard cpu < 4096, let length = untruncatedCrashReportBytes(snapshot) else {
      return .init(.invalid)
    }
    guard acquire(cpu: cpu) else {
      memory.countLost()
      return .init(.busy)
    }
    let consumed = memory.consumed()
    guard consumed <= produced, produced - consumed <= memory.capacity,
      produced <= UInt64.max - length,
      produced - consumed + length <= memory.capacity
    else {
      releaseWriter()
      memory.countLost()
      return .init(.full)
    }

    let position = produced
    var wroteOutside = false
    let written = captureCrashReport(
      snapshot, capacity: length,
      put: { index, byte in
        guard index < length else {
          wroteOutside = true
          return
        }
        memory.write(position: position, index: index, byte: byte)
      },
      persist: {})
    guard written, !wroteOutside,
      let validation = validateCrashReport(length, {
        memory.read(position: position, index: $0)
      }),
      validation.length == length, !validation.truncated
    else {
      releaseWriter()
      return .init(.invalid)
    }
    produced += length
    let wakeReader = memory.publish(produced)
    releaseWriter()
    return .init(.stored, wakeReader: wakeReader)
  }

  /// Capture and publish one report, discarding only the reader-wake
  /// scheduling bit. Exception paths whose composition routes wakes use
  /// `publishDetailed`; this compatibility form is for transports that have
  /// no sleeping reader.
  public mutating func publish(
    snapshot: some CrashSnapshot, cpu: UInt64
  ) -> CrashReportRingWriteResult {
    publishDetailed(snapshot: snapshot, cpu: cpu).result
  }
}

/// The crash handler service's view of the mapped ring. Initialization proves
/// the self-describing geometry only. Report bytes are still evidence input:
/// the drain copies and validates a complete report before any consumer use.
public struct CrashReportRingView: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  /// Nil unless `mapping` starts with a version-1 crash-report ring header
  /// whose geometry fits inside it. The region must be page-aligned because
  /// the transport is a whole-page Memory object mapping.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress,
      UInt64(mapping.count) >= CrashReportRingLayout.reportsOffset,
      UInt(bitPattern: base) & UInt(CrashReportRingLayout.pageBytes - 1) == 0
    else { return nil }
    var first: UInt64 = 0
    var second: UInt64 = 0
    var index = 0
    while index < 8 {
      first |= UInt64(base.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
      second |= UInt64(base.load(fromByteOffset: 8 + index, as: UInt8.self)) << UInt64(index * 8)
      index += 1
    }
    let capacity = second & 0xffff_ffff
    guard first & 0xffff_ffff == UInt64(CrashReportRingLayout.magic),
      (first >> 32) & 0xffff == UInt64(CrashReportRingLayout.version),
      first >> 48 == 0, capacity != 0, second >> 32 == CrashReportLayout.maxBytes,
      let bytes = CrashReportRingLayout.regionBytes(capacity: capacity),
      UInt64(mapping.count) >= bytes
    else { return nil }
    self.base = base
    self.capacity = capacity
  }

  /// Report bytes the kernel has published.
  public func head() -> UInt64 {
    ringWord(base, CrashReportRingLayout.headOffset).pointee.load(ordering: .acquiring)
  }

  /// Report bytes already taken from the ring. A replacement service begins
  /// here rather than replaying bytes its predecessor released.
  public func tail() -> UInt64 {
    ringWord(base, CrashReportRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Byte zero at monotonic ring position `position`. Positions are reduced
  /// modulo capacity; the drain's cursor proof decides whether the position
  /// is inside published unconsumed evidence.
  public func copyByte(position: UInt64) -> UInt8 {
    let at = position & (capacity - 1)
    return base.load(
      fromByteOffset: Int(CrashReportRingLayout.reportsOffset + at), as: UInt8.self)
  }

  /// Give the kernel back every byte before `consumed`.
  public func releaseTail(_ consumed: UInt64) {
    ringWord(base, CrashReportRingLayout.tailOffset).pointee.store(
      consumed, ordering: .releasing)
  }

  /// Reports the kernel could not write.
  public var lost: UInt64 {
    ringWord(base, CrashReportRingLayout.lostOffset).pointee.load(ordering: .relaxed)
  }

  /// Say that the crash handler is about to sleep. The service performs this
  /// store before one final empty scan; a later publication clears the word
  /// and wakes the reader through the kernel composition.
  public func announceWaiting() {
    ringWord(base, CrashReportRingLayout.waitingOffset).pointee.store(
      1, ordering: .sequentiallyConsistent)
  }

  /// Whether the crash handler's waiting indication is still published.
  public var waiting: Bool {
    ringWord(base, CrashReportRingLayout.waitingOffset).pointee.load(
      ordering: .sequentiallyConsistent) != 0
  }
}

public enum CrashReportRingDrainResult: Equatable {
  case empty, progress, backpressure, invalid
}

/// The consuming cursor of the crash-report ring. One step copies the whole
/// next report into fixed service-owned scratch after acquiring head,
/// validates the exact canonical container, delivers that stable byte range,
/// and only then moves the shared tail. Backpressure therefore retries
/// identical evidence and malformed bytes can never be skipped silently.
public struct CrashReportRingDrain: ~Copyable {
  public let capacity: UInt64
  public private(set) var consumed: UInt64

  public init?(capacity: UInt64, consumed: UInt64 = 0) {
    guard CrashReportRingLayout.validCapacity(capacity) else { return nil }
    self.capacity = capacity
    self.consumed = consumed
  }

  /// Take at most one report. `copyByte` names monotonic ring byte positions
  /// and implements circular reduction. `scratch` is fixed service memory of
  /// at least `CrashReportLayout.maxBytes` for a conforming service; a smaller
  /// buffer fails closed rather than exposing a truncated copy. `sink`
  /// receives the exact committed length and a byte accessor over scratch.
  public mutating func step(
    head: UInt64,
    copyByte: (UInt64) -> UInt8?,
    scratch: UnsafeMutableRawBufferPointer,
    sink: (UInt64, (UInt64) -> UInt8) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> CrashReportRingDrainResult {
    switch copyNext(head: head, copyByte: copyByte, scratch: scratch) {
    case .empty: return .empty
    case .invalid: return .invalid
    case .copied(let validation):
      guard let scratchBase = scratch.baseAddress else { return .invalid }
      guard sink(validation.length, {
        scratchBase.load(fromByteOffset: Int($0), as: UInt8.self)
      }) else { return .backpressure }
      consumed += validation.length
      releaseTail(consumed)
      return .progress
    }
  }

  /// Take at most one report and hand its structured validation proof to
  /// `sink` with the stable scratch bytes. This is the service-composition
  /// form of `step`: the drain performs transport copying and whole-container
  /// validation once, while the crash handler need not reimplement or repeat
  /// container parsing before archiving the evidence. The validation value
  /// describes exactly the byte accessor it is paired with; backpressure
  /// leaves both the shared tail and this cursor unmoved for an identical
  /// retry.
  public mutating func stepValidated(
    head: UInt64,
    copyByte: (UInt64) -> UInt8?,
    scratch: UnsafeMutableRawBufferPointer,
    sink: (borrowing CrashReportValidation, (UInt64) -> UInt8) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> CrashReportRingDrainResult {
    switch copyNext(head: head, copyByte: copyByte, scratch: scratch) {
    case .empty: return .empty
    case .invalid: return .invalid
    case .copied(let validation):
      guard let scratchBase = scratch.baseAddress else { return .invalid }
      guard sink(validation, {
        scratchBase.load(fromByteOffset: Int($0), as: UInt8.self)
      }) else { return .backpressure }
      consumed += validation.length
      releaseTail(consumed)
      return .progress
    }
  }

  private enum CopyNext {
    case empty, invalid, copied(CrashReportValidation)
  }

  /// Copy and validate the next report without consuming it. Keeping this
  /// transport phase separate is not merely deduplication: neither public
  /// sink shape may adapt one non-escaping byte accessor through another,
  /// and both must consume exactly the validation length they delivered.
  private func copyNext(
    head: UInt64,
    copyByte: (UInt64) -> UInt8?,
    scratch: UnsafeMutableRawBufferPointer
  ) -> CopyNext {
    guard head >= consumed, head - consumed <= capacity else { return .invalid }
    guard head != consumed else { return .empty }
    let available = head - consumed
    guard available >= CrashReportLayout.header,
      let scratchBase = scratch.baseAddress,
      UInt64(scratch.count) >= CrashReportLayout.maxBytes
    else { return .invalid }

    var header: InlineArray<12, UInt8> = .init(repeating: 0)
    var index: UInt64 = 0
    while index < CrashReportLayout.header {
      guard let byte = copyByte(consumed + index) else { return .invalid }
      header[Int(index)] = byte
      index += 1
    }
    let length = crashInteger({ header[Int($0)] }, 4, 4)
    guard length >= CrashReportLayout.header, length <= CrashReportLayout.maxBytes,
      length <= available
    else { return .invalid }

    index = 0
    while index < length {
      guard let byte = copyByte(consumed + index) else { return .invalid }
      scratchBase.storeBytes(of: byte, toByteOffset: Int(index), as: UInt8.self)
      index += 1
    }
    guard let validation = validateCrashReport(length, {
      scratchBase.load(fromByteOffset: Int($0), as: UInt8.self)
    }), validation.length == length
    else { return .invalid }
    return .copied(validation)
  }
}

/// The crash handler service's composed end of the canonical ring. It binds
/// the untrusted shared-memory view to a drain cursor initialized from the
/// published tail, so a replacement service does not replay reports its
/// predecessor released. Mapping lifetime, archival and crash-handler wake
/// policy remain service composition responsibilities.
public struct CrashReportServiceRing: ~Copyable {
  public let view: CrashReportRingView
  public private(set) var drain: CrashReportRingDrain

  /// Take `mapping` as the crash-report ring. Nil when its self-describing
  /// header or geometry is not version-1 crash-report transport.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let view = CrashReportRingView(mapping: mapping),
      let drain = CrashReportRingDrain(capacity: view.capacity, consumed: view.tail())
    else { return nil }
    self.view = view
    self.drain = drain
  }

  /// Take at most one complete report under validation-before-tail. The
  /// service supplies the fixed scratch the report is copied into.
  public mutating func step(
    scratch: UnsafeMutableRawBufferPointer,
    sink: (UInt64, (UInt64) -> UInt8) -> Bool
  ) -> CrashReportRingDrainResult {
    drain.step(
      head: view.head(), copyByte: { view.copyByte(position: $0) }, scratch: scratch,
      sink: sink, releaseTail: { view.releaseTail($0) })
  }

  /// Take at most one complete report and pass its already proven structured
  /// validation with the stable scratch bytes to `sink`.
  public mutating func stepValidated(
    scratch: UnsafeMutableRawBufferPointer,
    sink: (borrowing CrashReportValidation, (UInt64) -> UInt8) -> Bool
  ) -> CrashReportRingDrainResult {
    drain.stepValidated(
      head: view.head(), copyByte: { view.copyByte(position: $0) }, scratch: scratch,
      sink: sink, releaseTail: { view.releaseTail($0) })
  }
}

/// What one crash-handler pump step delivered.
public enum CrashReportHandlerStepResult: Equatable, Sendable {
  /// No unreported transport loss and no committed report are available.
  case empty
  /// The crash handler accepted one complete validated report.
  case report
  /// The crash handler accepted the ring's current cumulative loss count.
  case loss
  /// Output backpressure or input corruption left all transport state unmoved.
  case backpressure
  case invalid
}

/// The crash handler's fixed-memory pump over the machine-wide `TCRR` ring.
///
/// `CrashReportServiceRing` deliberately remains a small transport join: its
/// caller must supply scratch and parse the stable bytes again when it needs
/// structured evidence. This value is the canonical service pump above it.
/// It owns no allocation: the composition pins one maximum-report scratch
/// region for the life of the pump. Every step either emits the ring's
/// cumulative lost-report count or one complete report whose structured
/// validation was produced by the drain itself. Output backpressure moves
/// neither the loss high-water mark nor the shared tail, so a retry presents
/// identical evidence. The loss count emitted is cumulative transport truth,
/// not a delta invented by this service instance; a replacement crash handler
/// therefore reports the machine's current count once rather than treating an
/// unknown predecessor watermark as evidence.
public struct CrashReportHandlerRing: ~Copyable, @unchecked Sendable {
  private var ring: CrashReportServiceRing
  private let scratch: UnsafeMutableRawBufferPointer
  private var lossExported: UInt64 = 0

  /// Bytes of reports the ring has consumed.
  public var consumed: UInt64 { ring.drain.consumed }
  /// Reports the kernel producer counted as transport loss.
  public var lost: UInt64 { ring.view.lost }
  /// The cumulative loss count this pump has delivered successfully.
  public var exportedLoss: UInt64 { lossExported }
  /// Whether the crash handler's waiting indication is published in the ring.
  public var waiting: Bool { ring.view.waiting }

  /// Bind `mapping` and `scratch` as one crash-handler pump. Nil when the
  /// mapping is not canonical `TCRR` transport or scratch cannot hold one
  /// maximum-size report. The caller keeps both regions pinned and uses the
  /// scratch only through this value for the pump's lifetime.
  // Invariant: `mapping` and `scratch` outlive every use of this value, and
  // scratch is private to one pump even though the ring is shared evidence.
  @_semantics("tarwin.context.any")
  public init?(
    mapping: UnsafeMutableRawBufferPointer,
    scratch: UnsafeMutableRawBufferPointer
  ) {
    guard let ring = CrashReportServiceRing(mapping: mapping),
      UInt64(scratch.count) >= CrashReportLayout.maxBytes,
      scratch.baseAddress != nil
    else { return nil }
    self.ring = ring
    self.scratch = scratch
  }

  /// Publish the service sleeping indication before the caller's final empty
  /// scan. Wake ownership and the sleep itself remain in the service
  /// composition; this pump only preserves the canonical shared-word access.
  public func announceWaiting() {
    ring.view.announceWaiting()
  }

  /// Deliver at most one piece of crash-handler evidence. Ring loss is
  /// presented before report bytes, matching the other observability exports:
  /// an archive must not look cleaner than the transport that produced it.
  /// `loss` receives the current cumulative count, never a delta; it is
  /// called again after a later increase only. `report` receives the drain's
  /// structured validation and a stable byte accessor valid for that call.
  ///
  /// A false callback is backpressure. Nothing is consumed, the loss
  /// high-water mark does not move and the same evidence is offered again.
  /// A true report callback is acceptance: the callee has copied or archived
  /// every byte it needs before returning, because the accessor is valid only
  /// for that call and the shared tail is published immediately afterwards.
  /// Corrupt ring bytes or a regressing loss count are `.invalid` and are
  /// never skipped.
  public mutating func step(
    loss: (UInt64) -> Bool,
    report: (borrowing CrashReportValidation, (UInt64) -> UInt8) -> Bool
  ) -> CrashReportHandlerStepResult {
    let currentLoss = ring.view.lost
    guard currentLoss >= lossExported else { return .invalid }
    if currentLoss != lossExported {
      guard loss(currentLoss) else { return .backpressure }
      lossExported = currentLoss
      return .loss
    }
    switch ring.stepValidated(scratch: scratch, sink: report) {
    case .empty: return .empty
    case .progress: return .report
    case .backpressure: return .backpressure
    case .invalid: return .invalid
    }
  }
}
