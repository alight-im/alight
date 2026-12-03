import TarwinArchHostedMachine
import TarwinPower
import TarwinPowerHosted
import TarwinTime
import TarwinTimeHosted

// A system sleep of the hosted machine on the kernel's clocks (Tarwin
// §26.1, §17.2 rule 2). `HostedSuspendPlatform` alone takes the machine's
// counter for the Boot clock; here the clocks are the hosted timekeeper's:
// the kernel's timer tables are part of the admission, the wake alarm is
// the admitted Boot instant converted by the published clocks, the clocks
// stop for exactly the suspending CPU's idle, and on wake `Boot` gains the
// time slept, `Monotonic` does not, and the tables are told.

/// The kernel's timer tables as one system sleep sees them. The kernel
/// composition conforms the value that holds its timer queues and its
/// tables of timer objects.
public protocol HostedSleepTimerTables: ~Copyable {
  /// Folds what every table owes a sleep entered now into `owed`
  /// (`SystemSleepTimers.include` for a queue, `includeTimerObjects` for a
  /// table of timer objects). Called with the clocks held, so no UTC change
  /// falls between the tables' answers.
  mutating func include(
    in owed: inout SystemSleepTimers, clocks: SystemClocks, counter: UInt64, now: SystemTime)
  /// The system slept `nanoseconds`, the same value the clocks were resumed
  /// with; `clocks` are the resumed clocks. Called on the suspending CPU
  /// before any other CPU runs again.
  mutating func systemSlept(for nanoseconds: UInt64, clocks: SystemClocks)
}

/// A machine with no timer tables beside the power alarms.
public struct NoSleepTimerTables: HostedSleepTimerTables {
  public init() {}
  public mutating func include(
    in owed: inout SystemSleepTimers, clocks: SystemClocks, counter: UInt64, now: SystemTime
  ) {}
  public mutating func systemSlept(for nanoseconds: UInt64, clocks: SystemClocks) {}
}

/// What the clocks did in the last parking of the suspending CPU.
public enum HostedClockedPark: Equatable, Sendable {
  /// The clocks stopped, the CPU idled and they resumed with this many
  /// nanoseconds added to `Boot`.
  case slept(UInt64)
  /// The admitted wake cannot be put on the machine's wake alarm; the CPU
  /// did not idle and the clocks did not stop.
  case alarmUnavailable
  /// The timekeeper refused to stop the clocks (the resource given is not
  /// its `Power` resource, or they were stopped already); the CPU did not
  /// idle.
  case clocksRefused
  /// The CPU idled, and the timekeeper could not publish the resumed
  /// clocks (the time page's sequence is exhausted): the page still says
  /// they are stopped, and the timer tables were not told of the sleep.
  case clocksNotResumed
}

/// The hosted machine as a `SuspendPlatform` whose clocks are the kernel's.
/// The caller executes for the suspending CPU with interrupts unmasked, and
/// the machine's interrupt handler passes every interrupt to `base.wake`.
/// While the suspending CPU idles the time page says the clocks are
/// stopped: an interrupt handler that runs before the idle returns reads no
/// time.
public struct HostedClockedSuspendPlatform<
  Devices: HostedDevicePower & ~Copyable, Timers: HostedSleepTimerTables & ~Copyable
>: SuspendPlatform, ~Copyable {
  public var base: HostedSuspendPlatform<Devices>
  public let keeper: HostedTimekeeper
  public var timers: Timers
  private let powerResource: UInt64
  /// The last Boot instant given out, so the clock this platform reports
  /// never goes back when the page cannot be read.
  private var lastBoot: UInt64 = 0
  /// What the clocks did the last time the suspending CPU was parked; nil
  /// before the first.
  public private(set) var lastPark: HostedClockedPark?
  /// Nanoseconds slept over every sleep of this platform.
  public private(set) var totalSlept: UInt64 = 0

  /// `keeper` is the timekeeper of `base`'s machine and `powerResource`
  /// the word it was booted with for the `Power` resource. Nil when the
  /// timekeeper is another machine's.
  public init?(
    base: consuming HostedSuspendPlatform<Devices>, keeper: HostedTimekeeper,
    powerResource: UInt64, timers: consuming Timers
  ) {
    guard keeper.machine === base.wake.machine else { return nil }
    self.base = base
    self.keeper = keeper
    self.powerResource = powerResource
    self.timers = timers
  }

  /// The kernel's Boot clock, read from the time page.
  public mutating func bootNow() -> UInt64 {
    if let now = keeper.now(), now.boot > lastBoot { lastBoot = now.boot }
    return lastBoot
  }

  public mutating func timersOwed() -> SystemSleepTimers? {
    keeper.withClocks { clocks, counter -> SystemSleepTimers? in
      guard let now = clocks.read(counter: counter) else { return nil }
      var owed = SystemSleepTimers()
      timers.include(in: &owed, clocks: clocks, counter: counter, now: now)
      return owed
    } ?? nil
  }

  public mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool {
    base.armWakeSources(mode, token: token)
  }
  public mutating func suspendDevice(_ node: Int) -> Bool { base.suspendDevice(node) }
  public mutating func resumeDevice(_ node: Int) -> Bool { base.resumeDevice(node) }
  public mutating func disarmAndDrain(token: UInt64) -> Bool { base.disarmAndDrain(token: token) }
  public mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool {
    base.parkSecondaryCPUs(mode, token: token)
  }
  public mutating func prepareMemorySelfRefresh() -> Bool { base.prepareMemorySelfRefresh() }

  public mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake plan: TimerWakePlan) {
    // The admitted plan is a Boot instant, which no UTC change moves; the
    // counter value it stands for is taken from the clocks as they are now,
    // the last moment before they stop.
    let alarm: UInt64?
    switch plan {
    case .none: alarm = nil
    case .unavailable:
      lastPark = .alarmUnavailable
      return
    case .atBoot(let instant):
      let compare = keeper.withClocks { clocks, counter in
        clocks.compareValue(forBoot: instant, counter: counter)
      }
      guard let compare, let value = compare else {
        // Idling without the alarm could sleep through a wake that is owed.
        lastPark = .alarmUnavailable
        return
      }
      alarm = value
    }
    let gate = base.gate
    let keeper = self.keeper
    var hardware = base.hardware
    var parked = false
    var slept: UInt64?
    _ = keeper.sleep(
      authorizedBy: powerResource,
      park: {
        parked = true
        hardware.parkBootCPU(wakeAt: alarm) { gate.pointee.armed(token) }
      },
      afterWake: { clocks, nanoseconds in
        slept = nanoseconds
        timers.systemSlept(for: nanoseconds, clocks: clocks)
      })
    guard parked else {
      lastPark = .clocksRefused
      return
    }
    guard let slept else {
      lastPark = .clocksNotResumed
      return
    }
    totalSlept &+= slept
    lastPark = .slept(slept)
  }

  public mutating func finishMemorySelfRefresh() { base.finishMemorySelfRefresh() }
  public mutating func resumeSecondaryCPUs() { base.resumeSecondaryCPUs() }
}
