// Tarwin §30.2.1: "The kernel services the platform's hardware watchdog (Arm
// generic watchdog, the chipset watchdog, or the SoC's), so a kernel that
// stops scheduling is reset."
//
// The watchdog is serviced only on evidence that the scheduler is making
// decisions, never merely because time passed: a timer interrupt keeps
// firing in a kernel that no longer schedules, and servicing from it would
// defeat the watchdog. Once the kernel panics the watchdog is left to run,
// so a panic path that hangs is reset too.

/// The platform's hardware watchdog driver (a boot-critical driver, §4.2).
public protocol PlatformWatchdog: ~Copyable {
  /// The longest interval the hardware can count before it resets.
  @_semantics("tarwin.context.any")
  var maximumTimeoutNanoseconds: UInt64 { get }
  /// Arm the watchdog: unless serviced, the machine resets `timeout` from
  /// now. False when the hardware refused or is owned by firmware.
  @_semantics("tarwin.context.any")
  mutating func start(timeoutNanoseconds: UInt64) -> Bool
  /// Restart the countdown. False when the hardware did not accept it.
  @_semantics("tarwin.context.any")
  mutating func service() -> Bool
  /// Stop counting, for suspend. False when the hardware cannot be stopped.
  @_semantics("tarwin.context.any")
  mutating func stop() -> Bool
}

/// When the watchdog resets and how often it is serviced.
public struct WatchdogPolicy: Sendable, Equatable {
  public let timeoutNanoseconds: UInt64
  public let serviceIntervalNanoseconds: UInt64

  /// The timeout must exceed the hard-lockup interval, so that a lockup
  /// panics and leaves a panic record before the hardware resets the
  /// machine without one; and at least two service intervals must fit in
  /// it, so one late service does not reset a healthy kernel.
  @_semantics("tarwin.context.any")
  public init?(
    timeoutNanoseconds: UInt64, serviceIntervalNanoseconds: UInt64,
    lockups: LockupThresholds = .specified
  ) {
    guard serviceIntervalNanoseconds > 0,
      timeoutNanoseconds > lockups.hardNanoseconds,
      timeoutNanoseconds > lockups.softNanoseconds,
      serviceIntervalNanoseconds <= timeoutNanoseconds / 2
    else { return nil }
    self.timeoutNanoseconds = timeoutNanoseconds
    self.serviceIntervalNanoseconds = serviceIntervalNanoseconds
  }

  /// The train's policy: reset after 30 s without service, service every 5 s.
  @_semantics("tarwin.context.any")
  public static var standard: WatchdogPolicy {
    WatchdogPolicy(unchecked: 30_000_000_000, interval: 5_000_000_000)
  }
  @_semantics("tarwin.context.any")
  private init(unchecked timeout: UInt64, interval: UInt64) {
    timeoutNanoseconds = timeout
    serviceIntervalNanoseconds = interval
  }
}

public enum WatchdogServiceResult: Sendable, Equatable {
  /// The countdown was restarted.
  case serviced
  /// Serviced recently enough; the hardware was not touched.
  case notDue
  /// No scheduling decision completed since the last service. The hardware
  /// was not touched: if this persists, it resets the machine.
  case noSchedulingProgress
  /// Not armed, suspended, or the kernel has panicked.
  case inactive
  /// The hardware refused the service. The machine will be reset.
  case failed
}

/// Services one hardware watchdog. Owned by the kernel's watchdog thread,
/// which runs at the scheduler's pleasure: that is the point.
public struct WatchdogServicer<Hardware: PlatformWatchdog & ~Copyable>: ~Copyable {
  private var hardware: Hardware
  public let policy: WatchdogPolicy
  private var armed = false
  private var suspended = false
  private var lastService: UInt64 = 0
  private var lastDispatches: UInt64 = 0

  /// Nil when the hardware cannot count the policy's timeout.
  @_semantics("tarwin.context.any")
  public init?(hardware: consuming Hardware, policy: WatchdogPolicy = .standard) {
    guard hardware.maximumTimeoutNanoseconds >= policy.timeoutNanoseconds else { return nil }
    self.hardware = hardware
    self.policy = policy
  }

  @_semantics("tarwin.context.any")
  public var isArmed: Bool { armed && !suspended }

  /// Arm the watchdog. `dispatches` is the machine-wide count of completed
  /// scheduling decisions, the same counter later passed to `service`.
  @_semantics("tarwin.context.any")
  public mutating func arm(now: UInt64, dispatches: UInt64) -> Bool {
    guard !armed, hardware.start(timeoutNanoseconds: policy.timeoutNanoseconds) else {
      return false
    }
    armed = true
    lastService = now
    lastDispatches = dispatches
    return true
  }

  /// Service the watchdog if it is due and the scheduler has made progress.
  /// `panicActive` is whether the kernel has panicked; a failed kernel never
  /// has its watchdog fed again.
  @_semantics("tarwin.context.any")
  public mutating func service(
    now: UInt64, dispatches: UInt64, panicActive: Bool
  ) -> WatchdogServiceResult {
    guard armed, !suspended, !panicActive else { return .inactive }
    guard now >= lastService, now - lastService >= policy.serviceIntervalNanoseconds else {
      return .notDue
    }
    guard dispatches != lastDispatches else { return .noSchedulingProgress }
    guard hardware.service() else { return .failed }
    lastService = now
    lastDispatches = dispatches
    return .serviced
  }

  /// Service the watchdog if it is due and the scheduler has made progress.
  @_semantics("tarwin.context.any")
  public mutating func service(
    now: UInt64, dispatches: UInt64, panic: borrowing PanicState
  ) -> WatchdogServiceResult {
    service(now: now, dispatches: dispatches, panicActive: panic.isPanicking)
  }

  /// When the watchdog thread must next run, or nil when nothing is armed.
  @_semantics("tarwin.context.any")
  public var nextServiceTime: UInt64? {
    isArmed ? lastService &+ policy.serviceIntervalNanoseconds : nil
  }

  /// Entering suspend. A watchdog that cannot be stopped keeps counting, and
  /// the system must not suspend past its timeout: returns false, and the
  /// watchdog stays armed.
  @_semantics("tarwin.context.any")
  public mutating func suspend() -> Bool {
    guard armed, !suspended else { return armed }
    guard hardware.stop() else { return false }
    suspended = true
    return true
  }

  /// Leaving suspend: count again from now.
  @_semantics("tarwin.context.any")
  public mutating func resume(now: UInt64, dispatches: UInt64) -> Bool {
    guard armed, suspended else { return armed }
    guard hardware.start(timeoutNanoseconds: policy.timeoutNanoseconds) else { return false }
    suspended = false
    lastService = now
    lastDispatches = dispatches
    return true
  }
}
