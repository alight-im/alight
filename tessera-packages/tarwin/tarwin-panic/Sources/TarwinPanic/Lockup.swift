import KCore

// Tarwin §30.2.2: the soft-lockup detector flags a CPU that has not
// scheduled for 10 s; the hard-lockup detector, run from NMI or pseudo-NMI
// context, flags one that has not taken interrupts for 20 s. Both panic in
// release images.
//
// Each CPU owns two heartbeats: the scheduler stamps one after every
// scheduling decision, the timer interrupt stamps the other. Stamping is one
// relaxed store to the CPU's own cache line. A CPU's own timer interrupt
// checks its scheduling heartbeat (interrupts still arrive in a soft
// lockup); its interrupt heartbeat is checked from NMI context on the CPU
// itself, and by the nearest monitored CPU before it, whose timer still
// runs when this one's does not.

public enum LockupKind: UInt8, Sendable, Equatable {
  case soft = 1
  case hard = 2
}

/// The detector's intervals, in nanoseconds of `Monotonic`.
public struct LockupThresholds: Sendable, Equatable {
  public let softNanoseconds: UInt64
  public let hardNanoseconds: UInt64

  /// The intervals of section 30.2: 10 s and 20 s.
  @_semantics("tarwin.context.any")
  public static var specified: LockupThresholds {
    LockupThresholds(unchecked: 10_000_000_000, hard: 20_000_000_000)
  }

  @_semantics("tarwin.context.any")
  public init?(softNanoseconds: UInt64, hardNanoseconds: UInt64) {
    guard softNanoseconds > 0, hardNanoseconds > 0 else { return nil }
    self.softNanoseconds = softNanoseconds
    self.hardNanoseconds = hardNanoseconds
  }
  @_semantics("tarwin.context.any")
  private init(unchecked soft: UInt64, hard: UInt64) {
    softNanoseconds = soft
    hardNanoseconds = hard
  }
}

/// One CPU's heartbeats, padded to a cache line so that stamping never
/// shares a line with another CPU.
public struct LockupSlot: ~Copyable, Sendable {
  fileprivate let scheduled = KernelAtomicUInt64(0)
  fileprivate let interrupt = KernelAtomicUInt64(0)
  /// The stalled stamp already reported, so a debug image reports each
  /// episode once.
  fileprivate let softReported = KernelAtomicUInt64(UInt64.max)
  fileprivate let hardReported = KernelAtomicUInt64(UInt64.max)
  fileprivate let mode = KernelAtomicUInt32(0)
  private let pad0 = KernelAtomicUInt32(0)
  private let pad1 = KernelAtomicUInt64(0)
  private let pad2 = KernelAtomicUInt64(0)
  private let pad3 = KernelAtomicUInt64(0)
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct LockupReport: Sendable, Equatable {
  public let kind: LockupKind
  /// The stalled CPU.
  public let cpu: UInt32
  /// The CPU whose check found it.
  public let observer: UInt32
  public let stalledNanoseconds: UInt64

  /// The panic this lockup raises.
  @_semantics("tarwin.context.any")
  public var cause: PanicCause {
    .lockup(kind, cpu: cpu, detectedBy: observer, stalledNanoseconds: stalledNanoseconds)
  }
}

public enum LockupVerdict: Sendable, Equatable {
  /// The CPU is making progress, or is not being monitored (offline, idle
  /// without a tick, suspended, stopped for the debugger).
  case healthy
  /// Release images: the kernel must panic with `report.cause`.
  case panic(LockupReport)
  /// Debug images: log the report and the CPU's backtrace and keep running,
  /// so a kernel stopped under a debugger or a slow instrumented build is
  /// not reset. Raised once per stall.
  case report(LockupReport)
}

@safe public struct LockupDetector: ~Copyable, @unchecked Sendable {
  private let slots: UnsafeMutablePointer<LockupSlot>
  private let monitored: UnsafeMutablePointer<KernelAtomicUInt64>
  public let cpuCount: UInt32
  public let thresholds: LockupThresholds
  public let image: KernelImageKind
  /// No stall is measured from before this instant. Raised on resume from
  /// suspend and when the debugger lets the machine go.
  private let floor = KernelAtomicUInt64(0)
  private let paused = KernelAtomicUInt32(0)

  @_semantics("tarwin.context.any")
  private static var offline: UInt32 { 0 }
  @_semantics("tarwin.context.any")
  private static var running: UInt32 { 1 }
  @_semantics("tarwin.context.any")
  private static var idle: UInt32 { 2 }

  /// 64-bit words of monitored-CPU bitmap an instance for `cpuCount` needs.
  @_semantics("tarwin.context.any")
  public static func bitmapWords(cpuCount: UInt32) -> Int { Int((cpuCount + 63) / 64) }

  /// `slots` must hold `cpuCount` slots and `bitmap`
  /// `bitmapWords(cpuCount:)` words; both are initialized here, must be used
  /// by nothing else, and must stay pinned for the life of the kernel.
  // Invariant: the caller hands over exclusive, sufficiently large storage,
  // checked above; no CPU can use a detector that has not been returned.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    slots: UnsafeMutableBufferPointer<LockupSlot>,
    bitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>, cpuCount: UInt32,
    thresholds: LockupThresholds = .specified, image: KernelImageKind
  ) {
    guard cpuCount > 0, cpuCount <= 4096, slots.count >= Int(cpuCount),
      bitmap.count >= LockupDetector.bitmapWords(cpuCount: cpuCount),
      let slotBase = slots.baseAddress, let bitmapBase = bitmap.baseAddress
    else { return nil }
    var index = 0
    while index < Int(cpuCount) {
      unsafe (slotBase + index).initialize(to: LockupSlot())
      index += 1
    }
    index = 0
    while index < LockupDetector.bitmapWords(cpuCount: cpuCount) {
      unsafe (bitmapBase + index).initialize(to: KernelAtomicUInt64(0))
      index += 1
    }
    unsafe self.slots = slotBase
    unsafe self.monitored = bitmapBase
    self.cpuCount = cpuCount
    self.thresholds = thresholds
    self.image = image
  }

  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private func slot(_ cpu: UInt32) -> UnsafeMutablePointer<LockupSlot> {
    unsafe slots + Int(cpu)
  }
  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private func setMonitored(_ cpu: UInt32, _ on: Bool) {
    let bit = UInt64(1) << UInt64(cpu % 64)
    if on {
      _ = unsafe (monitored + Int(cpu / 64)).pointee.bitwiseOrAcqRel(bit)
    } else {
      _ = unsafe (monitored + Int(cpu / 64)).pointee.bitwiseAndAcqRel(~bit)
    }
  }

  // MARK: Heartbeats

  /// The scheduler completed a scheduling decision on `cpu` at `now`.
  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  public borrowing func noteScheduled(cpu: UInt32, now: UInt64) {
    guard cpu < cpuCount else { return }
    unsafe slot(cpu).pointee.scheduled.storeRelaxed(now)
  }

  /// `cpu` entered its timer interrupt at `now`.
  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  public borrowing func noteInterrupt(cpu: UInt32, now: UInt64) {
    guard cpu < cpuCount else { return }
    unsafe slot(cpu).pointee.interrupt.storeRelaxed(now)
  }

  // MARK: Monitoring state

  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private borrowing func start(_ cpu: UInt32, _ now: UInt64) {
    unsafe slot(cpu).pointee.scheduled.storeRelaxed(now)
    unsafe slot(cpu).pointee.interrupt.storeRelaxed(now)
    unsafe slot(cpu).pointee.mode.storeRelease(LockupDetector.running)
    setMonitored(cpu, true)
  }

  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private borrowing func stop(_ cpu: UInt32, _ mode: UInt32) {
    setMonitored(cpu, false)
    unsafe slot(cpu).pointee.mode.storeRelease(mode)
  }

  /// `cpu` came online and starts being monitored.
  @_semantics("tarwin.context.any")
  public borrowing func cpuOnline(_ cpu: UInt32, now: UInt64) {
    guard cpu < cpuCount else { return }
    start(cpu, now)
  }

  /// `cpu` is going offline or being parked.
  @_semantics("tarwin.context.any")
  public borrowing func cpuOffline(_ cpu: UInt32) {
    guard cpu < cpuCount else { return }
    stop(cpu, LockupDetector.offline)
  }

  /// `cpu` is entering idle with its tick stopped: it neither schedules nor
  /// takes timer interrupts until work arrives, and that is not a lockup.
  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  public borrowing func enterIdle(cpu: UInt32) {
    guard cpu < cpuCount,
      unsafe slot(cpu).pointee.mode.loadAcquire() == LockupDetector.running
    else { return }
    stop(cpu, LockupDetector.idle)
  }

  /// `cpu` left idle.
  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  public borrowing func exitIdle(cpu: UInt32, now: UInt64) {
    guard cpu < cpuCount,
      unsafe slot(cpu).pointee.mode.loadAcquire() == LockupDetector.idle
    else { return }
    start(cpu, now)
  }

  /// Stop detecting: the system is suspending, or the kernel debugger has
  /// stopped every CPU.
  @_semantics("tarwin.context.any")
  public borrowing func pause() { paused.storeRelease(1) }

  /// Detect again. Time that passed while paused counts against no CPU.
  @_semantics("tarwin.context.any")
  public borrowing func resume(now: UInt64) {
    floor.storeRelease(now)
    paused.storeRelease(0)
  }

  // MARK: Checks

  // Invariant: the caller checked `cpu < cpuCount`, so the slot and its bitmap
  // word lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private borrowing func judge(
    _ kind: LockupKind, cpu: UInt32, observer: UInt32, now: UInt64
  ) -> LockupVerdict {
    let mode = unsafe slot(cpu).pointee.mode.loadAcquire()
    guard paused.loadAcquire() == 0, mode == LockupDetector.running else { return .healthy }
    let stamp =
      unsafe kind == .soft
      ? slot(cpu).pointee.scheduled.loadRelaxed() : slot(cpu).pointee.interrupt.loadRelaxed()
    let since = max(stamp, floor.loadAcquire())
    let limit = kind == .soft ? thresholds.softNanoseconds : thresholds.hardNanoseconds
    guard now >= since, now - since >= limit else { return .healthy }
    // A pause that began after the stamps were read ends the check.
    guard paused.loadAcquire() == 0 else { return .healthy }
    let report = LockupReport(kind: kind, cpu: cpu, observer: observer, stalledNanoseconds: now - since)
    if image == .release { return .panic(report) }
    let reported =
      unsafe kind == .soft
      ? slot(cpu).pointee.softReported.exchangeRelease(since)
      : slot(cpu).pointee.hardReported.exchangeRelease(since)
    return reported == since ? .healthy : .report(report)
  }

  /// Soft-lockup check, from `cpu`'s own timer interrupt.
  @_semantics("tarwin.context.any")
  public borrowing func checkSoft(cpu: UInt32, now: UInt64) -> LockupVerdict {
    guard cpu < cpuCount else { return .healthy }
    return judge(.soft, cpu: cpu, observer: cpu, now: now)
  }

  /// Hard-lockup check of `cpu` from NMI or pseudo-NMI context on `cpu`
  /// itself (the performance-counter or pseudo-NMI watchdog source).
  @_semantics("tarwin.context.any")
  public borrowing func checkHard(cpu: UInt32, now: UInt64) -> LockupVerdict {
    guard cpu < cpuCount else { return .healthy }
    return judge(.hard, cpu: cpu, observer: cpu, now: now)
  }

  /// The CPU whose interrupt heartbeat `observer` is responsible for: the
  /// next monitored CPU after it, wrapping, or nil when it is the only one.
  /// Every monitored CPU therefore has exactly one monitored observer.
  @_semantics("tarwin.context.any")
  public borrowing func neighbour(of observer: UInt32) -> UInt32? {
    guard observer < cpuCount else { return nil }
    let words = UInt32(LockupDetector.bitmapWords(cpuCount: cpuCount))
    let first = (observer + 1) % cpuCount
    var word = first / 64
    // Bits at and above `first` in its word, then whole words, wrapping to
    // finish with the bits below `first`.
    var mask = ~UInt64(0) << UInt64(first % 64)
    var visited: UInt32 = 0
    while visited <= words {
      // Invariant: word < words, inside the bitmap adopted by `init`.
      let bits = unsafe (monitored + Int(word)).pointee.loadAcquire() & mask
      if bits != 0 {
        let cpu = word * 64 + UInt32(bits.trailingZeroBitCount)
        return cpu == observer || cpu >= cpuCount ? nil : cpu
      }
      mask = ~0
      word = (word + 1) % words
      visited += 1
    }
    return nil
  }

  /// Hard-lockup check of `observer`'s neighbour, from `observer`'s timer
  /// interrupt. A stalled neighbour cannot run its own check; the panic's
  /// NMI stop is what captures its registers.
  @_semantics("tarwin.context.any")
  public borrowing func checkNeighbour(observer: UInt32, now: UInt64) -> LockupVerdict {
    guard let cpu = neighbour(of: observer) else { return .healthy }
    return judge(.hard, cpu: cpu, observer: observer, now: now)
  }

  /// The whole of `cpu`'s timer-interrupt duty: stamp its interrupt
  /// heartbeat, check that it has scheduled, then check its neighbour's
  /// interrupts. The first unhealthy verdict is returned.
  @_semantics("tarwin.context.any")
  public borrowing func timerInterrupt(cpu: UInt32, now: UInt64) -> LockupVerdict {
    noteInterrupt(cpu: cpu, now: now)
    let own = checkSoft(cpu: cpu, now: now)
    guard own == .healthy else { return own }
    return checkNeighbour(observer: cpu, now: now)
  }
}
