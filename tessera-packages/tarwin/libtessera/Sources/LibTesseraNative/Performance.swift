import LibTesseraTarwin
import Synchronization
import TarwinABI

// Tarwin.md section 28.3: `PerformanceSession` objects give access to CPU
// performance counters, per thread or process for its owner and system-wide
// with the `Debug` resource. The four calls are train-private (EX-003);
// their words and the sample record are the kernel's (OB-050, OB-053,
// OB-059; LT-034).

/// Whose counters a session reads.
public enum CounterScope: UInt64, Sendable {
  case thread = 1
  case process = 2
  case system = 3
}

/// Creation flags carried above the scope in a `PerformanceSession.create`
/// scope word (OB-140). The low byte remains the scope, so callers that do
/// not sample keep the original one-word shape.
public enum PerformanceSessionCreateFlags {
  /// Create the session together with its canonical kernel-backed TPSR
  /// sample-ring Memory object.
  public static let sampleRing: UInt64 = 1 << 8
  /// Every scope-word bit the version-1 call defines.
  public static let validMask: UInt64 = 0x3 | sampleRing
}

/// The two caller-owned handles a sampling creation returns. `session` is
/// the PerformanceSession object; `sampleRing` is the separate Memory object
/// backing its canonical TPSR byte ring. The ring handle is not the session:
/// closing it does not stop counting, and closing the session does not
/// destroy samples the ring handle keeps alive.
public struct PerformanceSamplingSession: Equatable, Sendable {
  public let session: Handle
  public let sampleRing: Handle
  public init(session: Handle, sampleRing: Handle) {
    self.session = session
    self.sampleRing = sampleRing
  }
}

/// The events every instruction set's unit can count, and `raw`: the
/// unit's own event number.
public enum CounterEvent: UInt8, Sendable {
  case cycles = 1
  case instructions = 2
  case branches = 3
  case branchMisses = 4
  case cacheReferences = 5
  case cacheMisses = 6
  case raw = 255
}

/// What a started session counts.
public struct CounterSelection: Sendable, Equatable {
  public var event: CounterEvent
  /// The unit's event number when `event` is `raw`, zero otherwise.
  public var raw: UInt64
  /// Count while the CPU runs user code.
  public var user: Bool
  /// Count while the CPU runs kernel code. Only a system session may.
  public var kernel: Bool
  /// Zero counts only; otherwise one sample every `period` events.
  public var period: UInt64

  public init(
    event: CounterEvent, raw: UInt64 = 0, user: Bool = true, kernel: Bool = false,
    period: UInt64 = 0
  ) {
    self.event = event
    self.raw = raw
    self.user = user
    self.kernel = kernel
    self.period = period
  }

  /// A selection no session can be started with, whatever the kernel's
  /// limits: one that counts in no mode, or names a raw number for a named
  /// event.
  var isMeaningful: Bool { (user || kernel) && (event == .raw || raw == 0) }

  /// The selection as the call carries it: the event in bits 0 to 7, user
  /// in bit 8, kernel in bit 9.
  var word: UInt64 { UInt64(event.rawValue) | (user ? 1 << 8 : 0) | (kernel ? 1 << 9 : 0) }
}

extension LibTessera {
  /// A session on one thread of the caller, or on one process the caller
  /// owns. The handle is useful to its creator only: a session sent to
  /// another process is refused there with `AccessDenied`, though that
  /// handle too keeps the session alive. A correct kernel's second result is
  /// zero because no sample ring was requested; a nonzero second word is
  /// impossible producer state, not an extra handle the caller may keep.
  public mutating func performanceSessionCreate(
    scope: CounterScope, target: Handle
  ) throws(TesseraError) -> Handle {
    guard scope != .system else { throw TesseraError(.invalidArgument) }
    let result = try call(TarwinCall.performanceSessionCreate, scope.rawValue, target.raw)
    let session = Handle(raw: result.first)
    // A non-sampling creation has no second result (OB-140). Do not let a
    // malformed kernel smuggle an unaccounted handle past this one-handle
    // entry point.
    guard result.second == 0 else {
      if session.isValid { try? handleClose(session) }
      let extra = Handle(raw: result.second)
      if extra.isValid { try? handleClose(extra) }
      throw TesseraError(.badState, subsystem: .kernel)
    }
    guard session.isValid else { throw TesseraError(.badState, subsystem: .kernel) }
    return session
  }

  /// A session on the whole machine. `debug` is the `Debug` resource. As
  /// with owned creation, an unexpected second result is impossible producer
  /// state and both returned handles are closed before `BadState` escapes.
  public mutating func performanceSessionCreateSystem(
    debug: Handle
  ) throws(TesseraError) -> Handle {
    let result = try call(
      TarwinCall.performanceSessionCreate, CounterScope.system.rawValue, debug.raw)
    let session = Handle(raw: result.first)
    guard result.second == 0 else {
      if session.isValid { try? handleClose(session) }
      let extra = Handle(raw: result.second)
      if extra.isValid { try? handleClose(extra) }
      throw TesseraError(.badState, subsystem: .kernel)
    }
    guard session.isValid else { throw TesseraError(.badState, subsystem: .kernel) }
    return session
  }

  /// A session and its kernel-backed sample ring on one thread of the
  /// caller, or on one process the caller owns. The call's first result is
  /// the session and its second the ring Memory handle (OB-140). Both
  /// handles are caller-owned. A correct kernel never answers one without
  /// the other; if a malformed composition does, the usable half is closed
  /// before `BadState` is thrown so partial evidence cannot escape.
  public mutating func performanceSessionCreateWithSampleRing(
    scope: CounterScope, target: Handle
  ) throws(TesseraError) -> PerformanceSamplingSession {
    guard scope != .system else { throw TesseraError(.invalidArgument) }
    let result = try call(
      TarwinCall.performanceSessionCreate,
      scope.rawValue | PerformanceSessionCreateFlags.sampleRing, target.raw)
    let session = Handle(raw: result.first), ring = Handle(raw: result.second)
    guard session.isValid, ring.isValid else {
      if session.isValid { try? handleClose(session) }
      if ring.isValid { try? handleClose(ring) }
      throw TesseraError(.badState, subsystem: .kernel)
    }
    return PerformanceSamplingSession(session: session, sampleRing: ring)
  }

  /// A system-wide session and its kernel-backed sample ring. `debug` is
  /// the `Debug` resource. Counting kernel-mode time still requires the
  /// system scope's existing authority rule; the sampling flag changes only
  /// transport creation, not counter authority.
  public mutating func performanceSessionCreateSystemWithSampleRing(
    debug: Handle
  ) throws(TesseraError) -> PerformanceSamplingSession {
    let result = try call(
      TarwinCall.performanceSessionCreate,
      CounterScope.system.rawValue | PerformanceSessionCreateFlags.sampleRing, debug.raw)
    let session = Handle(raw: result.first), ring = Handle(raw: result.second)
    guard session.isValid, ring.isValid else {
      if session.isValid { try? handleClose(session) }
      if ring.isValid { try? handleClose(ring) }
      throw TesseraError(.badState, subsystem: .kernel)
    }
    return PerformanceSamplingSession(session: session, sampleRing: ring)
  }

  /// Starts counting `selection`. A session that was stopped may be started
  /// again, under another selection too; it keeps adding to one total.
  public mutating func performanceSessionStart(
    _ session: Handle, _ selection: CounterSelection
  ) throws(TesseraError) {
    guard selection.isMeaningful else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.performanceSessionStart, session.raw, selection.word, selection.raw,
      selection.period)
  }

  /// The events counted since the session was first started.
  public mutating func performanceSessionRead(_ session: Handle) throws(TesseraError) -> UInt64 {
    try call(TarwinCall.performanceSessionRead, session.raw).first
  }

  /// Stops counting. The total stays readable.
  public mutating func performanceSessionStop(_ session: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.performanceSessionStop, session.raw)
  }
}

/// How one sample was taken.
public enum PerformanceSampleSource: UInt8, Sendable {
  case framePointer = 1
  case shadowStack = 2
  case armSPE = 3
  case intelPEBS = 4
  case amdIBS = 5
}

/// One sample record of a session with a period, read in place. The record
/// is refused whole unless it is exactly one the kernel writes: version,
/// source, reserved bytes, counts, a length that is the header and the
/// addresses and nothing more, a target, and no zero address.
public struct PerformanceSample {
  /// The most addresses in each of the two chains.
  public static let chainLimit = 128
  static let headerBytes = 24
  /// The most bytes one canonical sample record occupies: its fixed header
  /// and both complete address chains at their limits.
  public static let recordBytes = headerBytes + chainLimit * 2 * 8

  private let record: UnsafeRawBufferPointer
  /// `Monotonic` nanoseconds at the sample.
  public let time: UInt64
  /// The thread sampled: its kernel object identifier.
  public let target: UInt64
  public let source: PerformanceSampleSource
  /// Addresses from the frame chain, the sampled instruction first.
  public let frameCount: Int
  /// Return addresses from the shadow stack.
  public let shadowCount: Int

  public init?(_ record: UnsafeRawBufferPointer) {
    guard record.count >= PerformanceSample.headerBytes,
      Wire.u8(record, 0) == 1, Wire.u8(record, 2) == 0, Wire.u8(record, 3) == 0,
      let source = PerformanceSampleSource(rawValue: Wire.u8(record, 1))
    else { return nil }
    let frames = Int(Wire.u16(record, 4))
    let shadows = Int(Wire.u16(record, 6))
    guard frames <= PerformanceSample.chainLimit, shadows <= PerformanceSample.chainLimit,
      frames + shadows != 0,
      record.count == PerformanceSample.headerBytes + (frames + shadows) * 8,
      Wire.u64(record, 16) != 0
    else { return nil }
    for index in 0..<(frames + shadows)
    where Wire.u64(record, PerformanceSample.headerBytes + index * 8) == 0 {
      return nil
    }
    self.record = record
    self.source = source
    time = Wire.u64(record, 8)
    target = Wire.u64(record, 16)
    frameCount = frames
    shadowCount = shadows
  }

  /// The `index`th address of the frame chain, nil beyond it.
  public func frame(_ index: Int) -> UInt64? {
    guard index >= 0, index < frameCount else { return nil }
    return Wire.u64(record, PerformanceSample.headerBytes + index * 8)
  }

  /// The `index`th return address of the shadow stack, nil beyond it.
  public func shadow(_ index: Int) -> UInt64? {
    guard index >= 0, index < shadowCount else { return nil }
    return Wire.u64(record, PerformanceSample.headerBytes + (frameCount + index) * 8)
  }
}

/// The canonical shared-memory form of one performance session's sample ring
/// (Tarwin.md section 28.3, OB-136). The kernel owns the producing end and
/// the Memory object; the session's owner or the trace service owns one
/// consuming end. Records are tightly packed variable-length OB-021 sample
/// records in a circular byte ring. All fields are little-endian:
///
///   0     u32 magic 54 50 53 52 ("TPSR"), u16 version 1,
///         u16 maximum record bytes (2,072)
///   8     u32 ring byte capacity (a power of two, 4,096 to 65,536), u32 zero
///   64    u64 producer head: sample bytes published since creation
///   128   u64 consumer tail: sample bytes the owner has taken
///   192   u64 samples lost (ring full, or the ring was being written)
///   4096  capacity bytes of tightly packed records, wrapping circularly
///
/// Head and tail count bytes without wrapping. The kernel publishes head
/// with release ordering only after a whole validated record is present; the
/// reader copies and validates the same bytes after acquiring head, and
/// releases tail only after delivery. A record may straddle the end of the
/// circular storage without ever being two records to a consumer.
public enum PerformanceSampleRingLayout {
  public static let magic: UInt32 = 0x5253_5054
  public static let version: UInt16 = 1
  public static let pageBytes: UInt64 = 4096
  public static let headOffset: UInt64 = 64
  public static let tailOffset: UInt64 = 128
  public static let lostOffset: UInt64 = 192
  public static let recordsOffset: UInt64 = 4096

  /// The byte capacities a ring may have. The lower bound admits one longest
  /// record with useful slack; the upper bound keeps one session inside the
  /// train's fixed-memory ring regime. The power-of-two rule makes circular
  /// reduction one mask rather than a division.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    capacity >= 4096 && capacity <= 65_536 && capacity & (capacity - 1) == 0
  }

  /// Whole pages one ring of `capacity` bytes occupies; nil for a capacity
  /// no ring may have.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = recordsOffset + capacity
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }

  /// Read the capacity of an initialized ring header, or nil when it is not
  /// the canonical version-1 sample-ring header. `region` need cover only
  /// the first page.
  public static func capacity(of region: UnsafeRawBufferPointer) -> UInt64? {
    guard region.count >= Int(pageBytes), Wire.u32(region, 0) == magic,
      Wire.u16(region, 4) == version,
      Wire.u16(region, 6) == UInt16(PerformanceSample.recordBytes),
      Wire.u32(region, 12) == 0
    else { return nil }
    let capacity = UInt64(Wire.u32(region, 8))
    return validCapacity(capacity) ? capacity : nil
  }
}

/// What one attempt to take a sample ring record did.
public enum PerformanceSampleRingStep: Equatable, Sendable {
  /// No published byte is waiting.
  case empty
  /// One complete canonical record was delivered and its bytes released.
  case record
  /// The sink did not accept the stable record. The shared tail did not
  /// move, so the same evidence is retried by the next step.
  case backpressure
  /// The shared ring is not canonical transport evidence. The reader is
  /// abandoned rather than skipping bytes whose meaning cannot be proved.
  case invalid
}

/// The no-kernel-entry consuming end of one performance session's canonical
/// sample ring. One instance is the ring's only consuming cursor; when the
/// owner is replaced, a new instance begins at the tail its predecessor
/// released rather than replaying consumed evidence. The session-to-Memory
/// association and mapping lifetime remain the kernel composition's
/// responsibilities: this value validates and drains bytes, never authenticates
/// which session they belong to.
public struct PerformanceSampleRingReader: ~Copyable {
  public let capacity: UInt64
  private let base: UnsafeMutableRawPointer
  private let headWord: UnsafePointer<Atomic<UInt64>>
  private let tailWord: UnsafeMutablePointer<Atomic<UInt64>>
  private let lostWord: UnsafePointer<Atomic<UInt64>>
  /// Bytes this cursor has delivered and released.
  public private(set) var consumed: UInt64
  /// False once shared counts or record bytes stopped making sense. Nothing
  /// is read from such a ring again.
  public private(set) var isValid = true

  /// Take `mapping` as one canonical sample ring. Nil when its header or
  /// geometry is not version-1 sample-ring evidence or the mapping does not
  /// cover the whole region. The mapping must be writable because consuming
  /// releases the shared tail; a Memory mapping's natural page alignment is
  /// stronger than the word alignment this transport requires.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress,
      UInt(bitPattern: base) % UInt(MemoryLayout<Atomic<UInt64>>.alignment) == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8,
      let capacity = PerformanceSampleRingLayout.capacity(
        of: UnsafeRawBufferPointer(mapping)),
      let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity),
      UInt64(mapping.count) >= bytes
    else { return nil }
    self.base = base
    self.capacity = capacity
    headWord = UnsafePointer(
      (base + Int(PerformanceSampleRingLayout.headOffset)).assumingMemoryBound(
        to: Atomic<UInt64>.self))
    tailWord = (base + Int(PerformanceSampleRingLayout.tailOffset)).assumingMemoryBound(
      to: Atomic<UInt64>.self)
    lostWord = UnsafePointer(
      (base + Int(PerformanceSampleRingLayout.lostOffset)).assumingMemoryBound(
        to: Atomic<UInt64>.self))
    consumed = tailWord.pointee.load(ordering: .acquiring)
  }

  /// Bytes the kernel-side producer has published. Meaningful only while
  /// `isValid`; the value is shared transport state, not authentication.
  public func head() -> UInt64 {
    headWord.pointee.load(ordering: .acquiring)
  }

  /// Samples the producer could not record because the ring was full or
  /// another CPU was writing it.
  public var lost: UInt64 {
    lostWord.pointee.load(ordering: .relaxed)
  }

  /// Published bytes not yet delivered by this cursor, or zero once the
  /// counts no longer describe a possible ring.
  public var unreadBytes: UInt64 {
    let published = head()
    return isValid && published >= consumed && published - consumed <= capacity
      ? published - consumed : 0
  }

  @inline(__always)
  private func byte(position: UInt64) -> UInt8 {
    let at = position & (capacity - 1)
    return base.load(
      fromByteOffset: Int(PerformanceSampleRingLayout.recordsOffset + at), as: UInt8.self)
  }

  /// Take at most one complete sample. The next record is copied into fixed
  /// private scratch after head is acquired, validated exactly as a canonical
  /// `PerformanceSample`, and passed to `sink` as a stable byte snapshot.
  /// Only an accepting sink moves the shared tail, so output backpressure
  /// retries identical evidence. Returning `.invalid` abandons this reader;
  /// malformed shared evidence is never skipped silently.
  public mutating func step(
    sink: (UInt64, (UInt64) -> UInt8) -> Bool
  ) -> PerformanceSampleRingStep {
    guard isValid else { return .invalid }
    let published = head()
    guard published >= consumed, published - consumed <= capacity else {
      isValid = false
      return .invalid
    }
    guard published != consumed else { return .empty }
    let available = published - consumed
    guard available >= UInt64(PerformanceSample.headerBytes) else {
      isValid = false
      return .invalid
    }

    // 2,072 bytes, the longest canonical sample record, as aligned words on
    // this frame. No record copy allocates or escapes the step.
    var scratch = InlineArray<259, UInt64>(repeating: 0)
    var outcome = PerformanceSampleRingStep.invalid
    var release: UInt64? = nil
    withUnsafeMutableBytes(of: &scratch) { bytes in
      var index = 0
      while index < PerformanceSample.headerBytes {
        bytes[index] = byte(position: consumed + UInt64(index))
        index += 1
      }
      let header = UnsafeRawBufferPointer(
        rebasing: bytes[0..<PerformanceSample.headerBytes])
      let frames = Int(Wire.u16(header, 4))
      let shadows = Int(Wire.u16(header, 6))
      guard frames <= PerformanceSample.chainLimit, shadows <= PerformanceSample.chainLimit,
        frames + shadows != 0
      else { return }
      let length = PerformanceSample.headerBytes + (frames + shadows) * 8
      guard length <= PerformanceSample.recordBytes, UInt64(length) <= available,
        consumed <= UInt64.max - UInt64(length)
      else { return }
      while index < length {
        bytes[index] = byte(position: consumed + UInt64(index))
        index += 1
      }
      let record = UnsafeRawBufferPointer(rebasing: bytes[0..<length])
      guard PerformanceSample(record) != nil else { return }
      guard sink(UInt64(length), { bytes[Int($0)] }) else {
        outcome = .backpressure
        return
      }
      release = consumed + UInt64(length)
      outcome = .record
    }
    guard outcome != .backpressure else { return .backpressure }
    guard let released = release else {
      isValid = false
      return .invalid
    }
    consumed = released
    tailWord.pointee.store(released, ordering: .releasing)
    return .record
  }

  /// Copy the oldest unread sample into caller-owned storage and release its
  /// ring bytes. `out` may be any size: when it is smaller than the record
  /// the answer is `.backpressure`, the tail does not move and a later call
  /// with enough storage receives the same record. The largest buffer a
  /// caller ever needs is `PerformanceSample.recordBytes`.
  public mutating func next(
    into out: UnsafeMutableRawBufferPointer
  ) -> PerformanceSampleRingStep {
    step { length, byte in
      guard length <= UInt64(out.count), let destination = out.baseAddress else { return false }
      var index: UInt64 = 0
      while index < length {
        destination.storeBytes(of: byte(index), toByteOffset: Int(index), as: UInt8.self)
        index += 1
      }
      return true
    }
  }
}
