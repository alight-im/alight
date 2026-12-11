/// A distribution of durations in nanoseconds, kept in a fixed number of
/// buckets so recording costs the same whatever was recorded before. A
/// bucket is at most one sixteenth as wide as the values it holds, and a
/// percentile is answered with the upper edge of its bucket, so an answer
/// is never below the true value and at most 6.25% above it. Durations of
/// 2^32 ns and more are counted as beyond the range and answered with the
/// longest duration recorded.
///
/// A handle on words of its meter's storage: copies name the same words,
/// and nothing the size of the distribution is ever a value on a stack.
@safe
public struct SchedulerLatencyDistribution {
  // Sixteen exact buckets for 0 to 15, then sixteen for each power of two
  // from 2^4 to 2^31.
  @_semantics("tarwin.context.any")
  static var bucketCount: Int { 464 }
  // After the buckets: the durations beyond the range, the number recorded,
  // their sum and the longest.
  @_semantics("tarwin.context.any")
  static var wordCount: Int { bucketCount + 4 }

  private let words: UnsafeMutablePointer<UInt64>

  // Invariant: `words` addresses `wordCount` initialized words that stay
  // valid for as long as the handle or a copy of it is used.
  @_semantics("tarwin.context.any")
  init(words: UnsafeMutablePointer<UInt64>) {
    unsafe self.words = words
  }

  // Invariant: Every caller passes a bucket number below `bucketCount`, or
  // `bucketCount` plus 0 to 3, so the index is below `wordCount`, the
  // extent the initializer was given.
  @_semantics("tarwin.context.any")
  private func word(_ index: Int) -> UInt64 { unsafe words[index] }

  // Invariant: As for `word`.
  @_semantics("tarwin.context.any")
  private func set(_ index: Int, _ value: UInt64) { unsafe words[index] = value }

  /// Number of durations recorded.
  public var count: UInt64 {
    @_semantics("tarwin.context.any")
    get { word(Self.bucketCount + 1) }
  }
  /// Their sum, saturating.
  public var sum: UInt64 {
    @_semantics("tarwin.context.any")
    get { word(Self.bucketCount + 2) }
  }
  /// The longest of them; zero when none was recorded.
  public var longest: UInt64 {
    @_semantics("tarwin.context.any")
    get { word(Self.bucketCount + 3) }
  }

  @_semantics("tarwin.context.any")
  private static func bucket(of value: UInt64) -> Int? {
    if value < 16 { return Int(value) }
    let exponent = 63 - value.leadingZeroBitCount
    guard exponent < 32 else { return nil }
    return 16 + (exponent - 4) * 16 + Int((value >> UInt64(exponent - 4)) & 15)
  }

  @_semantics("tarwin.context.any")
  private static func upperEdge(of bucket: Int) -> UInt64 {
    if bucket < 16 { return UInt64(bucket) }
    let shift = UInt64((bucket - 16) / 16)
    let lower = UInt64(16 + (bucket - 16) % 16) << shift
    return lower + ((1 as UInt64) << shift) - 1
  }

  @_semantics("tarwin.context.any")
  func record(_ nanoseconds: UInt64) {
    // Beyond the range is the word after the buckets.
    let bucket = Self.bucket(of: nanoseconds) ?? Self.bucketCount
    set(bucket, word(bucket) &+ 1)
    set(Self.bucketCount + 1, count &+ 1)
    let (total, overflow) = sum.addingReportingOverflow(nanoseconds)
    set(Self.bucketCount + 2, overflow ? .max : total)
    if nanoseconds > longest { set(Self.bucketCount + 3, nanoseconds) }
  }

  /// The duration that `numerator` in `denominator` of the recorded ones do
  /// not exceed (99 in 100 is the 99th percentile), rounded up to its
  /// bucket's edge. Nil when nothing was recorded or the fraction is not in
  /// (0, 1].
  @_semantics("tarwin.context.any")
  public func percentile(_ numerator: UInt32, in denominator: UInt32) -> UInt64? {
    guard count != 0, numerator != 0, numerator <= denominator else { return nil }
    let n = UInt64(numerator)
    let d = UInt64(denominator)
    // ceil(count * n / d) without the product leaving 64 bits.
    let rank = count / d * n + ((count % d) * n + d - 1) / d
    var seen: UInt64 = 0
    for bucket in 0..<Self.bucketCount {
      seen &+= word(bucket)
      if seen >= rank { return min(Self.upperEdge(of: bucket), longest) }
    }
    return longest
  }

  /// Add another distribution's durations to this one.
  @_semantics("tarwin.context.any")
  func add(_ other: SchedulerLatencyDistribution) {
    // The buckets, the count beyond the range and the number recorded.
    for index in 0...Self.bucketCount + 1 { set(index, word(index) &+ other.word(index)) }
    let (total, overflow) = sum.addingReportingOverflow(other.sum)
    set(Self.bucketCount + 2, overflow ? .max : total)
    if other.longest > longest { set(Self.bucketCount + 3, other.longest) }
  }
}

/// The four limits of section 12.11, in nanoseconds.
public struct SchedulerTargets: Equatable, Sendable {
  /// Wake-up to running, `UserInteractive`, 99th percentile.
  public var interactiveWake: UInt64
  /// Release jitter, `Deadline`, 99.9th percentile.
  public var deadlineRelease: UInt64
  /// Thread switch within a process.
  public var switchWithinProcess: UInt64
  /// Thread switch between processes.
  public var switchBetweenProcesses: UInt64

  @_semantics("tarwin.context.any")
  public init(
    interactiveWake: UInt64, deadlineRelease: UInt64, switchWithinProcess: UInt64,
    switchBetweenProcesses: UInt64
  ) {
    self.interactiveWake = interactiveWake
    self.deadlineRelease = deadlineRelease
    self.switchWithinProcess = switchWithinProcess
    self.switchBetweenProcesses = switchBetweenProcesses
  }

  /// The table of section 12.11.
  @_semantics("tarwin.context.any")
  public static var specified: SchedulerTargets {
    SchedulerTargets(
      interactiveWake: 50_000, deadlineRelease: 20_000, switchWithinProcess: 800,
      switchBetweenProcesses: 1_200)
  }
}

/// What a meter measured against the targets. A measure with no sample is
/// nil and counts as not met: a target is met only by a measurement.
public struct SchedulerTargetReport: Equatable, Sendable {
  public var interactiveWakeSamples: UInt64
  public var interactiveWake99: UInt64?
  public var deadlineReleaseSamples: UInt64
  public var deadlineRelease999: UInt64?
  public var switchesWithinProcess: UInt64
  public var switchWithinProcessMean: UInt64?
  public var switchesBetweenProcesses: UInt64
  public var switchBetweenProcessesMean: UInt64?

  /// The measures that miss `targets`, as a set of `Miss` bits; zero when
  /// every target is measured and met.
  @_semantics("tarwin.context.any")
  public func misses(of targets: SchedulerTargets) -> Miss {
    var missed = Miss()
    if interactiveWake99.map({ $0 > targets.interactiveWake }) ?? true {
      missed.insert(.interactiveWake)
    }
    if deadlineRelease999.map({ $0 > targets.deadlineRelease }) ?? true {
      missed.insert(.deadlineRelease)
    }
    if switchWithinProcessMean.map({ $0 > targets.switchWithinProcess }) ?? true {
      missed.insert(.switchWithinProcess)
    }
    if switchBetweenProcessesMean.map({ $0 > targets.switchBetweenProcesses }) ?? true {
      missed.insert(.switchBetweenProcesses)
    }
    return missed
  }

  public struct Miss: OptionSet, Sendable {
    public let rawValue: UInt8
    @_semantics("tarwin.context.any")
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    @_semantics("tarwin.context.any")
    public static var interactiveWake: Miss { Miss(rawValue: 1) }
    @_semantics("tarwin.context.any")
    public static var deadlineRelease: Miss { Miss(rawValue: 2) }
    @_semantics("tarwin.context.any")
    public static var switchWithinProcess: Miss { Miss(rawValue: 4) }
    @_semantics("tarwin.context.any")
    public static var switchBetweenProcesses: Miss { Miss(rawValue: 8) }
  }
}

/// One CPU's measures of the section 12.11 targets: the distribution of
/// wake-up to running for `UserInteractive` threads and of release to
/// running for `Deadline` threads, and the cost of thread switches within
/// and between processes.
///
/// The meter is a handle on `storageWords` words (some 15 KiB) its composer
/// pins for the CPU: copies name the same words. They are written only by
/// that CPU under its run-queue serialization; a reader on another CPU
/// holds the same serialization, or reads after the CPU stopped measuring.
@safe
public struct SchedulerTargetMeter {
  /// Words of storage one meter occupies.
  @_semantics("tarwin.context.any")
  public static var storageWords: Int { 4 * SchedulerLatencyDistribution.wordCount }

  private let words: UnsafeMutablePointer<UInt64>

  /// Lay an empty meter over `storage`, whatever it held. Nil when the
  /// storage is smaller than `storageWords`.
  // Invariant: The caller passes storage it pins, and lets no one else
  // write, for as long as the meter or a copy of it is used. Exactly
  // `storageWords` words are written, which the guard holds within it.
  @_semantics("tarwin.context.any")
  public init?(storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let base = storage.baseAddress, storage.count >= Self.storageWords else {
      return nil
    }
    unsafe base.initialize(repeating: 0, count: Self.storageWords)
    unsafe words = base
  }

  /// Borrow storage already initialized as a meter. This is the composition
  /// access path: constructing a handle must not zero the measurements a CPU
  /// has already written, unlike the public storage initializer.
  // Invariant: the caller of this `@unsafe` initializer passes meter storage
  // initialized once by the public initializer or by
  // `SchedulerTargetMeterComposition`, and keeps it pinned for as long as the
  // handle or a copy of it is used.
  @_semantics("tarwin.context.any")
  @unsafe init(borrowing storage: UnsafeMutableBufferPointer<UInt64>) {
    unsafe words = storage.baseAddress!
  }

  // Invariant: `index` is 0 to 3, so the distribution's `wordCount` words
  // lie within the `storageWords` the initializer checked.
  @_semantics("tarwin.context.any")
  private func distribution(_ index: Int) -> SchedulerLatencyDistribution {
    unsafe SchedulerLatencyDistribution(
      words: words + index * SchedulerLatencyDistribution.wordCount)
  }

  /// Wake-up to running of `UserInteractive` threads.
  public var interactiveWake: SchedulerLatencyDistribution {
    @_semantics("tarwin.context.any")
    get { distribution(0) }
  }
  /// Release to running of `Deadline` threads.
  public var deadlineRelease: SchedulerLatencyDistribution {
    @_semantics("tarwin.context.any")
    get { distribution(1) }
  }
  /// Thread switches that keep the address space.
  public var switchWithinProcess: SchedulerLatencyDistribution {
    @_semantics("tarwin.context.any")
    get { distribution(2) }
  }
  /// Thread switches that change it.
  public var switchBetweenProcesses: SchedulerLatencyDistribution {
    @_semantics("tarwin.context.any")
    get { distribution(3) }
  }

  /// Record a thread of class `qos` running `nanoseconds` after its wake-up
  /// was owed. Classes other than `UserInteractive` and `Deadline` have no
  /// target and are not recorded.
  @_semantics("tarwin.context.any")
  public func recordWake(qos: UInt8, nanoseconds: UInt64) {
    if qos == SchedClass.interactive {
      interactiveWake.record(nanoseconds)
    } else if qos == SchedClass.deadline {
      deadlineRelease.record(nanoseconds)
    }
  }

  /// Record one thread switch that took `nanoseconds`.
  @_semantics("tarwin.context.any")
  public func recordSwitch(withinProcess: Bool, nanoseconds: UInt64) {
    if withinProcess {
      switchWithinProcess.record(nanoseconds)
    } else {
      switchBetweenProcesses.record(nanoseconds)
    }
  }

  /// Add another CPU's measures to this meter, for the system's figures.
  @_semantics("tarwin.context.any")
  public func add(_ other: SchedulerTargetMeter) {
    for index in 0..<4 { distribution(index).add(other.distribution(index)) }
  }

  @_semantics("tarwin.context.any")
  private static func mean(_ distribution: SchedulerLatencyDistribution) -> UInt64? {
    // A saturated sum would give a mean below the true one.
    guard distribution.count != 0, distribution.sum != .max else { return nil }
    // Rounded up, so a mean is never reported below the true one.
    let (mean, rest) = distribution.sum.quotientAndRemainder(dividingBy: distribution.count)
    return rest == 0 ? mean : mean + 1
  }

  @_semantics("tarwin.context.any")
  public func report() -> SchedulerTargetReport {
    SchedulerTargetReport(
      interactiveWakeSamples: interactiveWake.count,
      interactiveWake99: interactiveWake.percentile(99, in: 100),
      deadlineReleaseSamples: deadlineRelease.count,
      deadlineRelease999: deadlineRelease.percentile(999, in: 1000),
      switchesWithinProcess: switchWithinProcess.count,
      switchWithinProcessMean: Self.mean(switchWithinProcess),
      switchesBetweenProcesses: switchBetweenProcesses.count,
      switchBetweenProcessesMean: Self.mean(switchBetweenProcesses))
  }
}

/// What a metering machine asks of its composition: the CPU's Monotonic
/// clock, and whether two threads belong to one process.
public protocol SchedulerTargetClock {
  /// Monotonic nanoseconds now, on the clock the scheduler is driven with.
  @_semantics("tarwin.context.any")
  mutating func monotonicNow() -> UInt64
  /// Whether a switch from `from` to `to` keeps the address space.
  @_semantics("tarwin.context.any")
  mutating func sharesProcess(_ from: UInt64, _ to: UInt64) -> Bool
}

/// Scheduler-machine adapter that measures the section 12.11 targets on one
/// CPU into its meter. The wrapped machine is called exactly as before.
///
/// Wake-up to running ends when the woken thread's frame is restored and
/// its accounting run is open, on the adapter's own clock reading. A thread
/// switch is timed from the scheduler committing it (the context-switch
/// event, after the choice is made) to the same point: closing the outgoing
/// accounting run, saving, restoring and opening the incoming run. Choosing
/// the thread is part of wake-up to running, not of the switch. Switches to
/// and from idle are not thread switches and are not timed. The clock is
/// read before the wrapped machine observes the event, so what the machine
/// spends on a trace record of the switch is in its cost.
@safe
public struct SchedulerTargetMachine<Machine: SchedulerMachine & ~Copyable, Clock: SchedulerTargetClock>:
  SchedulerMachine, ~Copyable
{
  public var machine: Machine
  public var clock: Clock
  private let meter: SchedulerTargetMeter?
  private var switchStart: UInt64 = 0
  private var switchFrom: UInt64 = 0
  private var switchTo: UInt64 = 0

  // Invariant: A composed meter stays valid, and is written by no one else,
  // for as long as this machine schedules its CPU. Nil stays nil: the wrapped
  // machine runs exactly and no measurement is written.
  @_semantics("tarwin.context.any")
  public init(machine: consuming Machine, clock: Clock, meter: SchedulerTargetMeter?) {
    self.machine = machine
    self.clock = clock
    self.meter = meter
  }

  @_semantics("tarwin.context.any")
  public mutating func save(thread: UInt64) { machine.save(thread: thread) }

  @_semantics("tarwin.context.any")
  public mutating func restore(thread: UInt64) { machine.restore(thread: thread) }

  @_semantics("tarwin.context.any")
  public mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {
    machine.saveUserFPForKernel(thread: thread, depth: depth)
  }

  @_semantics("tarwin.context.any")
  public mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    machine.restoreUserFPForKernel(thread: thread, depth: depth)
  }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle() { machine.enterIdle() }

  @_semantics("tarwin.context.any")
  public mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.saveExtendedVectors(thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.restoreExtendedVectors(thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    machine.enableExtendedVector(unit, thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func releaseExtendedVectors(thread: UInt64) {
    machine.releaseExtendedVectors(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle(state: Int?) { machine.enterIdle(state: state) }

  @_semantics("tarwin.context.any")
  public mutating func settleEnergy() { machine.settleEnergy() }

  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged() { machine.frequencyChanged() }

  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    machine.frequencyWriteAccepted(cpu: cpu, hz: hz)
  }

  @_semantics("tarwin.context.any")
  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.endCPUAccounting(executing: executing, charging: charging)
  }

  // Invariant: `meter` is the composed, pinned meter of the initializer's
  // contract, and this CPU's run-queue serialization is held.
  @_semantics("tarwin.context.any")
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.beginCPUAccounting(executing: executing, charging: charging)
    guard let meter, switchTo != 0, switchTo == executing else { return }
    let now = clock.monotonicNow()
    let within = clock.sharesProcess(switchFrom, switchTo)
    meter.recordSwitch(
      withinProcess: within, nanoseconds: now >= switchStart ? now - switchStart : 0)
    switchTo = 0
  }

  @_semantics("tarwin.context.any")
  public mutating func schedulerEvent(_ event: SchedulerEvent) {
    if meter != nil, case .contextSwitch(_, let from, _, let to, _, _) = event {
      if from != 0, to != 0 {
        switchFrom = from
        switchTo = to
        switchStart = clock.monotonicNow()
      } else {
        switchTo = 0
      }
    }
    machine.schedulerEvent(event)
  }

  // Invariant: As for `beginCPUAccounting`.
  @_semantics("tarwin.context.any")
  public mutating func schedulerMeasure(_ measure: SchedulerMeasure) {
    switch measure {
    case .wakeToRunning(_, _, let qos, let wokenAt, let selectedAt):
      // The clock is read only for a class that has a target.
      if let meter, qos == SchedClass.interactive || qos == SchedClass.deadline {
        let running = max(clock.monotonicNow(), selectedAt)
        meter.recordWake(
          qos: qos, nanoseconds: running >= wokenAt ? running - wokenAt : 0)
      }
    }
    machine.schedulerMeasure(measure)
  }
}
