import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinTime

// LibTessera.md section 8.

public enum Clock: UInt32, Sendable {
  case monotonic = 0
  case boottime = 1
  case realtime = 2
  case processCpu = 3
  case threadCpu = 4
}

public struct RealtimeDetails: Equatable, Sendable {
  public var monotonicOffset: Int64
  public var synchronised: Bool
  public var lastSet, errorBound: UInt64
  public static let byteCount = 32
  public init(wire b: UnsafeRawBufferPointer) {
    monotonicOffset = Wire.i64(b, 0)
    synchronised = Wire.u8(b, 8) != 0
    lastSet = Wire.u64(b, 16)
    errorBound = Wire.u64(b, 24)
  }
}

public struct TimerOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// The timer wakes the system from sleep.
  public static let wake = TimerOptions(rawValue: 1 << 0)
}

/// The architectural counter the time page is calibrated against:
/// `CNTVCT_EL0`, the invariant TSC, or `time` (Tarwin.md section 17.1). The
/// image supplies the one instruction; it must be ordered against memory
/// loads, as the page's sequence check requires.
public protocol CounterSource {
  func ticks() -> UInt64
}

/// The kernel time page mapped into every process (Tarwin.md section 10.4).
/// `Monotonic`, `Boottime` and `Realtime` come from it with no system call.
public struct TimePage<C: CounterSource> {
  public let counter: C
  private let reader: TimePageReader
  private let page: UnsafeRawBufferPointer

  /// `page` is the whole mapped time page, at its page-aligned address.
  public init?(page: UnsafeRawBufferPointer, counter: C) {
    guard let reader = TimePageReader(page: page) else { return nil }
    self.reader = reader
    self.page = page
    self.counter = counter
  }

  /// Where the kernel maps the page: the first page of the shared region at
  /// the top of the user range (Appendix A.2).
  public static func address(userRangeBits: UInt64) -> UInt64? {
    TimePageReader.address(userRangeBits: userRangeBits)
  }

  /// The publication sequence is the first atomic word of the train-shared
  /// time-page format. Reading it here does not replace the reader's whole
  /// snapshot check; it only tells a writer in progress from a clock that is
  /// unavailable, so the former can wait without entering the kernel while
  /// the latter is answered immediately.
  @inline(__always)
  private func publicationSequence() -> UInt64 {
    // Invariant: the initializer accepted exactly the page `TimePageReader`
    // validated, whose writer bound its first word as an atomic publication
    // sequence before the page was mapped.
    unsafe page.baseAddress.unsafelyUnwrapped.assumingMemoryBound(to: Atomic<UInt64>.self)
      .pointee.load(ordering: .sequentiallyConsistent)
  }

  /// Give a publisher time to finish one ordered-field update. Retrying in a
  /// tight loop is not a fair test of a seqlock: the reader can exhaust every
  /// attempt inside one store of the writer. The counter read is the pause:
  /// on hardware it is an ordered architectural instruction, and on every
  /// counter source the bounded number of calls gives the publisher CPU time
  /// without entering the kernel. The counter is not asked to advance here;
  /// a simulation's counter may move only when the test says so.
  @inline(__always)
  private func waitForPublisher(attempt: Int) {
    let reads = 16 << min(attempt, 7)
    for _ in 0..<reads { _ = counter.ticks() }
  }

  /// Nil when the page cannot answer: a CPU clock, a suspended page, or
  /// `Realtime` before the time service has set it. A snapshot torn by one
  /// publication is retried with a bounded backoff; persistent interference
  /// still answers nil rather than spinning indefinitely.
  @inline(__always)
  public func read(_ clock: Clock) -> UInt64? {
    guard clock.rawValue <= Clock.realtime.rawValue else { return nil }
    let counter = self.counter
    var unavailable = 0
    for attempt in 0..<128 {
      if let time = reader.read(counter: { counter.ticks() }) {
        switch clock {
        case .monotonic: return time.monotonic
        case .boottime: return time.boot
        default: return time.utc
        }
      }
      if publicationSequence() & 1 != 0 {
        waitForPublisher(attempt: attempt)
        unavailable = 0
      } else {
        // An even sequence after a failed snapshot means either that the
        // writer completed after the snapshot began (one immediate retry
        // answers) or that the page is genuinely unavailable. Do not turn
        // suspend or an unset clock into a stall.
        unavailable += 1
        if unavailable == 4 { return nil }
      }
    }
    return nil
  }
}

extension LibTessera {
  /// `Time.read` through the kernel. Use the `page:` form on the hot path.
  public mutating func timeRead(_ clock: Clock) throws(TesseraError) -> UInt64 {
    try call(TarwinCall.timeRead, UInt64(clock.rawValue)).first
  }

  /// `Time.read` of a page clock with no system call. The page's three
  /// clocks never fall back into the kernel: when the page cannot answer,
  /// the call has no time to return and `BadState` is the clock's
  /// unavailable-state error. CPU clocks are not on the page and still use
  /// the kernel.
  @inline(__always)
  public mutating func timeRead<C: CounterSource>(_ clock: Clock, page: TimePage<C>)
    throws(TesseraError) -> UInt64
  {
    guard clock.rawValue > Clock.realtime.rawValue else {
      guard let now = page.read(clock) else { throw TesseraError(.badState) }
      return now
    }
    return try timeRead(clock)
  }

  public mutating func timeResolution(_ clock: Clock) throws(TesseraError) -> UInt64 {
    try call(TarwinCall.timeResolution, UInt64(clock.rawValue)).first
  }

  public mutating func timeRealtimeDetails() throws(TesseraError) -> RealtimeDetails {
    try withRecord(RealtimeDetails.byteCount) { (bytes) throws(TesseraError) in
      _ = try call(TarwinCall.timeRealtimeDetails, address(bytes.baseAddress))
      return RealtimeDetails(wire: UnsafeRawBufferPointer(bytes))
    }
  }

  // MARK: Timer

  /// Timers run on `Monotonic` or `Boottime` only.
  public mutating func timerCreate(clock: Clock) throws(TesseraError) -> Handle {
    guard clock == .monotonic || clock == .boottime else { throw TesseraError(.invalidArgument) }
    return Handle(raw: try call(TarwinCall.timerCreate, UInt64(clock.rawValue)).first)
  }

  /// Arms a one-shot timer, replacing any earlier arming. The completion
  /// has kind `Timer`, result0 = 1 and result1 = the instant it fired.
  public mutating func timerSet(
    _ timer: Handle, deadline: UInt64, slack: UInt64 = 0, options: TimerOptions = TimerOptions(rawValue: 0),
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.timerSet, timer.raw, deadline, slack, UInt64(options.rawValue), port.raw, key)
  }

  /// Arms a periodic timer; each completion carries the expirations since
  /// the last one in result0 and has `MORE` set.
  public mutating func timerSetPeriodic(
    _ timer: Handle, first: UInt64, period: UInt64, slack: UInt64 = 0,
    options: TimerOptions = TimerOptions(rawValue: 0), port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard period != 0 else { throw TesseraError(.invalidArgument) }
    _ = try callWide(
      TarwinCall.timerSetPeriodic, count: 7,
      (timer.raw, first, period, slack, UInt64(options.rawValue), port.raw, key, 0, 0, 0, 0, 0))
  }

  /// True when a pending arming was cancelled before it fired.
  public mutating func timerCancel(_ timer: Handle) throws(TesseraError) -> Bool {
    try call(TarwinCall.timerCancel, timer.raw).first != 0
  }
}
