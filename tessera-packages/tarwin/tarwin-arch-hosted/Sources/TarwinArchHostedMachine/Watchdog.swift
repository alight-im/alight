import KCore

/// What the platform lets the kernel do with the hardware watchdog.
public struct HostedWatchdogHardware: Sendable {
  /// The longest interval the counter can hold, in nanoseconds.
  public var maximumTimeoutNanoseconds: UInt64
  /// False for hardware that cannot be stopped once armed.
  public var stoppable: Bool
  /// True when firmware keeps the watchdog and the kernel may not arm it.
  public var firmwareOwned: Bool

  public init(
    maximumTimeoutNanoseconds: UInt64 = 600_000_000_000, stoppable: Bool = true,
    firmwareOwned: Bool = false
  ) {
    self.maximumTimeoutNanoseconds = maximumTimeoutNanoseconds
    self.stoppable = stoppable
    self.firmwareOwned = firmwareOwned
  }
}

final class HostedWatchdogState: @unchecked Sendable {
  let monitor = HostMonitor()
  var hardware = HostedWatchdogHardware()
  var armed = false
  var timeout: UInt64 = 0
  var deadline = UInt64.max
  var resets: UInt64 = 0
  /// The counter at which a hypervisor paused the machine, while it is
  /// paused: the watchdog is the hypervisor's device and stands still too.
  var frozenAt: UInt64?

  /// Latches an expiry that the counter has reached and says whether there
  /// was one. The caller holds the monitor.
  func expire(at now: UInt64) -> Bool {
    guard armed, frozenAt == nil, now >= deadline else { return false }
    // The machine reset: the watchdog comes back unarmed.
    armed = false
    deadline = .max
    return true
  }
}

extension HostedMachine {
  /// Latches a watchdog expiry and resets the machine for it: a warm reset
  /// that halts every CPU, the observing one included, at its next delivery
  /// point. The caller holds the watchdog's monitor.
  func settleWatchdog(at now: UInt64) {
    guard watchdog.expire(at: now) else { return }
    // Counted only when this expiry is what reset the machine, not when a
    // software reset got there first.
    if beginReset(.warm, cause: .watchdog, at: now, excluding: nil) { watchdog.resets &+= 1 }
  }

  /// Replaces the watchdog hardware description. The watchdog is disarmed,
  /// as after a cold start.
  public func installWatchdog(_ hardware: HostedWatchdogHardware) {
    watchdog.monitor.lock()
    watchdog.hardware = hardware
    watchdog.armed = false
    watchdog.deadline = .max
    watchdog.monitor.unlock()
  }

  /// How many times the watchdog has reset the machine: once, when the
  /// counter passed an armed interval without a service.
  public var watchdogResetCount: UInt64 {
    watchdog.monitor.lock()
    defer { watchdog.monitor.unlock() }
    settleWatchdog(at: counter())
    return watchdog.resets
  }

  /// True while the watchdog counts down.
  public var watchdogArmed: Bool {
    watchdog.monitor.lock()
    defer { watchdog.monitor.unlock() }
    settleWatchdog(at: counter())
    return watchdog.armed
  }

  /// Counter ticks left before the watchdog resets the machine; nil when it
  /// is not counting.
  public var watchdogRemaining: UInt64? {
    watchdog.monitor.lock()
    defer { watchdog.monitor.unlock() }
    let now = watchdog.frozenAt ?? counter()
    settleWatchdog(at: now)
    return watchdog.armed ? (watchdog.deadline > now ? watchdog.deadline - now : 0) : nil
  }

  func startWatchdog(timeout: UInt64) -> Bool {
    watchdog.monitor.lock()
    defer { watchdog.monitor.unlock() }
    let now = watchdog.frozenAt ?? counter()
    settleWatchdog(at: now)
    // A machine that has reset arms nothing; its next boot does.
    guard resetState.loadSeqCst() == 0, !watchdog.hardware.firmwareOwned, timeout > 0,
      timeout <= watchdog.hardware.maximumTimeoutNanoseconds
    else { return false }
    watchdog.armed = true
    watchdog.timeout = timeout
    let (deadline, overflow) = now.addingReportingOverflow(timeout)
    watchdog.deadline = overflow ? .max : deadline
    return true
  }

  func serviceWatchdog() -> Bool {
    watchdog.monitor.lock()
    defer { watchdog.monitor.unlock() }
    let now = watchdog.frozenAt ?? counter()
    settleWatchdog(at: now)
    // After an expiry the machine has reset; there is nothing to service.
    guard watchdog.armed else { return false }
    let (deadline, overflow) = now.addingReportingOverflow(watchdog.timeout)
    watchdog.deadline = overflow ? .max : deadline
    return true
  }

  func stopWatchdog() -> Bool {
    watchdog.monitor.lock()
    defer { watchdog.monitor.unlock() }
    settleWatchdog(at: counter())
    guard watchdog.hardware.stoppable else { return false }
    watchdog.armed = false
    watchdog.deadline = .max
    return true
  }
}

/// The machine's hardware watchdog in the shape the kernel's watchdog
/// service drives (`PlatformWatchdog` in tarwin-panic, section 30.2). It
/// counts against the machine counter, so it expires whether or not any
/// CPU still runs; an expiry is a machine reset, counted in
/// `HostedMachine.watchdogResetCount`.
public struct HostedWatchdog: Sendable {
  public let machine: HostedMachine
  public init(machine: HostedMachine) { self.machine = machine }

  public var maximumTimeoutNanoseconds: UInt64 {
    machine.watchdog.monitor.lock()
    defer { machine.watchdog.monitor.unlock() }
    return machine.watchdog.hardware.maximumTimeoutNanoseconds
  }

  public mutating func start(timeoutNanoseconds: UInt64) -> Bool {
    machine.startWatchdog(timeout: timeoutNanoseconds)
  }

  public mutating func service() -> Bool { machine.serviceWatchdog() }

  public mutating func stop() -> Bool { machine.stopWatchdog() }
}
