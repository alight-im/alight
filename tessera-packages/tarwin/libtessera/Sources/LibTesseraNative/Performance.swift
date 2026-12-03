import LibTesseraTarwin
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
  /// handle too keeps the session alive.
  public mutating func performanceSessionCreate(
    scope: CounterScope, target: Handle
  ) throws(TesseraError) -> Handle {
    guard scope != .system else { throw TesseraError(.invalidArgument) }
    return Handle(
      raw: try call(TarwinCall.performanceSessionCreate, scope.rawValue, target.raw).first)
  }

  /// A session on the whole machine. `debug` is the `Debug` resource.
  public mutating func performanceSessionCreateSystem(
    debug: Handle
  ) throws(TesseraError) -> Handle {
    Handle(
      raw: try call(
        TarwinCall.performanceSessionCreate, CounterScope.system.rawValue, debug.raw
      ).first)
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
