import Synchronization
import TarwinArchHostedMachine
import TarwinTime
import TarwinTimeDeep

/// The hosted kernel's clocks (Tarwin.md section 17.1): one calibrated
/// counter domain, published on a time page the kernel and every process
/// read without a lock, changed only through the `Clock` and `Power`
/// resources, and told of every system sleep so `Monotonic` stops and
/// `Boot` does not.
///
/// UTC is absent until the time service steps it: the kernel reads no
/// real-time clock of its own.
public final class HostedTimekeeper: @unchecked Sendable {
  public let machine: HostedMachine
  /// The counter's corroborated frequency.
  public let frequency: UInt64
  private let page: UnsafeMutableRawBufferPointer
  private let deepClock: UnsafeMutablePointer<DeepTimePageClock>
  private let clockLock: Mutex<()>
  private let powerResource: UInt64
  private let exchange = CounterExchange()
  private let rounds: Mutex<UInt64>

  /// The bytes of a time page; a host page of any size holds one.
  public static let pageBytes = 16_384

  /// Boots the clocks on the calling CPU, the machine's boot CPU, before
  /// any other CPU reads them: calibrates the counter (see
  /// `bootCounterFrequency`), starts `Monotonic` and `Boot` at the counter
  /// read here and publishes the time page through the deep composition,
  /// whose verification counter sample is taken only after the first page
  /// publication. `clockResource` and `powerResource` are the words the
  /// callers of `update` and `sleep`
  /// prove their resource with; they differ and neither is zero.
  public init(
    boot machine: HostedMachine, policy: HostedCalibrationPolicy = HostedCalibrationPolicy(),
    clockResource: UInt64, powerResource: UInt64, wait: ((UInt64) -> Void)? = nil
  ) throws(HostedTimeFailure) {
    let calibrated = try machine.bootCounter(
      policy: policy, wait: wait ?? { machine.spinCounter(for: $0) }
    ).get()
    guard let counter = machine.readCounter() else { throw .notOnCPU }
    let page = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Self.pageBytes, alignment: Self.pageBytes)
    guard let start = DeepPlatformClockStart(
      calibration: calibrated, reference: machine.referenceTimerDescription,
      originCounter: counter),
      let published = unsafe DeepTimePageClock(
        freshPage: page, platformStart: start,
        clockResource: clockResource, powerResource: powerResource,
        verificationCounter: { machine.readCounter() })
    else {
      page.deallocate()
      throw .timePage
    }
    let clockPointer = UnsafeMutablePointer<DeepTimePageClock>.allocate(capacity: 1)
    clockPointer.initialize(to: consume published)
    self.machine = machine
    frequency = calibrated.frequency
    self.page = page
    deepClock = clockPointer
    clockLock = Mutex(())
    self.powerResource = powerResource
    rounds = Mutex(1)
  }

  deinit {
    deepClock.deinitialize(count: 1)
    deepClock.deallocate()
    page.deallocate()
  }

  /// The published page, for mapping read-only into a process and for a
  /// reader on the host.
  public var timePage: UnsafeRawBufferPointer { UnsafeRawBufferPointer(page) }

  /// The counter as the calling CPU reads it.
  public func counter() -> UInt64 { machine.readCounter() ?? machine.counter() }

  /// The clocks now, read from the time page as a process reads them: no
  /// lock is taken. Nil while the system sleeps.
  public func now() -> SystemTime? { deepClock.pointee.read(counter: { self.counter() }) }

  /// A change to UTC by the time service (`stepUTC`, `slewUTC`, `leap`)
  /// under the `Clock` resource. `afterPublish` runs with the new clocks
  /// once the page shows them, under the clock lock, for replanning timers.
  @discardableResult
  public func update(
    _ change: ClockUpdate, authorizedBy resource: UInt64,
    afterPublish: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> Bool {
    switch change {
    case .suspend, .resume: return false
    case .stepUTC, .slewUTC, .leap: break
    }
    // `afterPublish` runs synchronously inside the lock and never escapes.
    nonisolated(unsafe) let publish = afterPublish
    return clockLock.withLock { _ in
      deepClock.pointee.update(
        change, counter: counter(), authorizedBy: resource, afterPublish: publish)
    }
  }

  /// The clocks as the kernel holds them, with the counter read under the
  /// clock lock, for planning against them (`OneShotTimers.nextWake`,
  /// `compareValue`). Nil once the page's sequence is exhausted.
  public func withClocks<Result>(_ body: (SystemClocks, UInt64) -> Result) -> Result? {
    // The body runs synchronously inside the lock and never escapes it;
    // the transfer is sound because the lock holder finishes before
    // `withLock` returns.
    nonisolated(unsafe) let transferred = body
    return clockLock.withLock { _ in
      deepClock.pointee.withKernelClocks(counter: counter(), transferred)
    }
  }

  /// One system sleep, on the suspending CPU with the other CPUs parked:
  /// publishes that the clocks stopped, runs `park` (the CPU's suspended
  /// idle), and on its return resumes the clocks with the time the counter
  /// counted meanwhile added to `Boot` alone. The hosted counter counts
  /// through a suspend, so it is the independent measure of the sleep.
  /// `afterWake` runs with the new clocks and the nanoseconds slept, for
  /// the timer tables that keep their own count of it.
  ///
  /// Nil, with `park` not run, when the resource is not the `Power`
  /// resource or the clocks are already stopped.
  public func sleep(
    authorizedBy resource: UInt64, park: () -> Void,
    afterWake: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> UInt64? {
    let stoppedAt = counter()
    let stopped = clockLock.withLock { _ in
      deepClock.pointee.suspend(counter: stoppedAt, authorizedBy: resource)
    }
    guard stopped else { return nil }
    park()
    let resumedAt = counter()
    let slept = counterDuration(resumedAt &- stoppedAt, frequency: frequency)
    // The resource was checked when the clocks stopped; starting them again
    // is not a second decision.
    let sleptNS = slept.valid && resumedAt >= stoppedAt ? slept.ns : 0
    // `afterWake` runs synchronously inside the lock and never escapes.
    nonisolated(unsafe) let wake = afterWake
    let resumed = clockLock.withLock { _ in
      deepClock.pointee.resume(counter: resumedAt, sleptNS: sleptNS, authorizedBy: powerResource) {
        clock, _ in wake(clock, sleptNS)
      }
    }
    return resumed ? sleptNS : nil
  }

  /// One system sleep that the kernel's timers decide the end of (Tarwin.md
  /// section 17.2 rule 2). `timers` folds every timer queue and every table
  /// of timer objects into what they owe the sleep, with the clocks held so
  /// no UTC step falls between the fold and the alarm. The sleep is entered
  /// only when no table refuses it and no wake is already owed; `park`
  /// receives the counter value the machine's wake alarm is to be armed
  /// with, nil when no timer needs the system woken. `afterWake` is where
  /// the tables of timer objects are told the nanoseconds slept.
  ///
  /// The caller serializes this with arming, as sleep admission does: the
  /// other CPUs are parked.
  public func sleep(
    authorizedBy resource: UInt64,
    timers: (inout SystemSleepTimers, SystemClocks, UInt64, SystemTime) -> Void,
    park: (_ wakeAlarm: UInt64?) -> Void,
    afterWake: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> HostedTimedSleep {
    let planned = withClocks { clocks, counter -> Result<UInt64?, HostedTimedSleep> in
      guard let now = clocks.read(counter: counter) else { return .failure(.wakeUnavailable) }
      var owed = SystemSleepTimers()
      timers(&owed, clocks, counter, now)
      guard owed.admission == .admissible else { return .failure(.monotonicWakeSource) }
      switch owed.wake {
      case .none: return .success(nil)
      case .unavailable: return .failure(.wakeUnavailable)
      case .atBoot(let instant):
        guard instant > now.boot else { return .failure(.wakeOwed) }
        guard let alarm = clocks.compareValue(forBoot: instant, counter: counter) else {
          return .failure(.wakeUnavailable)
        }
        return .success(alarm)
      }
    }
    switch planned {
    case nil: return .wakeUnavailable
    case .failure(let refusal): return refusal
    case .success(let alarm):
      guard let slept = sleep(authorizedBy: resource, park: { park(alarm) }, afterWake: afterWake)
      else { return .refused }
      return .slept(slept)
    }
  }

  // MARK: The counter's epoch on every CPU

  /// The ticks a peer's answer may take and still be evidence.
  public var maximumExchangeSpan: UInt64 { max(frequency / 100, 1) }

  /// Checks, from the calling CPU, that the CPU answering with
  /// `answerCounterCheck` reads the same counter: a CPU whose counter is
  /// ahead or behind is not brought into the clocks. One pair at a time.
  /// `waiting` is called between looks and returns false to give up; nil
  /// spins for at most a second of the counter.
  public func checkPeerCounter(waiting: (() -> Bool)? = nil) -> CounterEpochVerdict {
    let first = rounds.withLock { next -> UInt64 in
      defer { next += 2 }
      return next
    }
    let deadline = counter().addingReportingOverflow(frequency)
    let bounded = {
      hostedSpinPause()
      return !deadline.overflow && self.counter() < deadline.partialValue
    }
    return exchange.check(
      firstRound: first, minimumTicks: max(frequency / 1_000, 1), maximumSpan: maximumExchangeSpan,
      counter: { self.counter() }, waiting: waiting ?? bounded)
  }

  /// The other side of `checkPeerCounter`, on the CPU being checked: gives
  /// its two reads of the counter. `waiting` is called between looks and
  /// returns false to give up.
  @discardableResult
  public func answerCounterCheck(waiting: () -> Bool) -> Bool {
    exchange.answerCheck(counter: { self.counter() }, waiting: waiting)
  }
}

/// How a sleep the timers were asked about ended, or why it was not entered.
public enum HostedTimedSleep: Equatable, Sendable, Error {
  /// Slept this many nanoseconds.
  case slept(UInt64)
  /// A wake source on the Monotonic clock is armed: its clock would stop
  /// for the sleep, so no alarm can carry it.
  case monotonicWakeSource
  /// A wake source's window has already ended: it fires first.
  case wakeOwed
  /// A wake source's instant cannot be put on the wake alarm.
  case wakeUnavailable
  /// Not the `Power` resource, or the clocks are already stopped.
  case refused
}
