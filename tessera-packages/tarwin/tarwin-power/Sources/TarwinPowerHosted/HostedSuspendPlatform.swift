import Synchronization
import TarwinArchHostedMachine
import TarwinPower
import TarwinTime

// The hosted machine as the suspend path's platform (Tarwin §26.1 to §26.3).
// `HostedSuspendHardware` in tarwin-arch-hosted is the half that needs only
// the machine: parking the other CPUs, memory self-refresh, the boot CPU's
// suspended idle and the wake alarm. This file adds what the kernel side
// owns: which interrupts are wake sources, the wake gate they signal, and
// the device power plane.

/// The hosted machine's wake sources: the wake alarm and the device lines
/// the board marks wake-capable. One value per suspend controller, shared
/// between the suspend path, which arms and disarms it, and the machine's
/// interrupt handler, which hands it every interrupt.
///
/// A wake line has to be routed to the CPU that suspends the machine: the
/// other CPUs are parked and take no interrupt until they are resumed.
public final class HostedWakeSources: Sendable {
  public let machine: HostedMachine
  /// Lines and message vectors that end a suspend.
  public let lines: [Int]
  private nonisolated(unsafe) let gate: UnsafePointer<WakeGate>
  /// The armed suspend's gate token, zero when nothing is armed.
  private let token = Atomic<UInt64>(0)
  /// The CPU whose suspended idle a wake ends, -1 before the first arm.
  private let sleeper = Atomic<Int>(-1)

  /// `gate` is the controller's pinned gate, the one its `SystemSleep` was
  /// made with; it outlives this value. Nil when a line is not one of the
  /// machine's or is named twice.
  public init?(machine: HostedMachine, gate: UnsafePointer<WakeGate>, lines: [Int] = []) {
    let total = machine.lineCount + machine.messageVectorCount
    var seen = Set<Int>()
    for line in lines {
      guard line >= 0, line < total, seen.insert(line).inserted else { return nil }
    }
    self.machine = machine
    self.gate = gate
    self.lines = lines
  }

  /// The machine's interrupt handler calls this for every interrupt it is
  /// given. True when the interrupt was a wake source of the armed suspend
  /// and is the one that ended it; the handler still completes a line as it
  /// always does. An interrupt that is no wake source, arrives when nothing
  /// is armed, or comes after another wake already ended the suspend,
  /// changes nothing.
  ///
  /// The machine is running for all but a sliver of its life, so the one
  /// load of the armed token comes first: an interrupt of a running machine
  /// is never scanned against the wake lines. Line matching happens only
  /// while a suspend is armed, when an interrupt is the rare event the
  /// machine is waiting for.
  @discardableResult
  public func interrupt(_ interrupt: HostedInterrupt) -> Bool {
    let armed = token.load(ordering: .acquiring)
    guard armed != 0 else { return false }
    let cause: WakeCause
    switch interrupt.source {
    case .wakeAlarm: cause = .timer
    case .line(let line):
      guard lines.contains(line) else { return false }
      cause = .interrupt
    default: return false
    }
    return signal(cause, armed: armed)
  }

  /// A wake that is not an interrupt of this machine (a policy change, a
  /// wake lock taken by a producer on a host thread). The kick stays pending
  /// on the suspending CPU, so the wake cannot fall between that CPU's last
  /// look at the gate and its idle.
  @discardableResult
  public func signal(_ cause: WakeCause) -> Bool {
    let armed = token.load(ordering: .acquiring)
    guard armed != 0 else { return false }
    return signal(cause, armed: armed)
  }

  /// Signal the gate with a token already read. A disarm that lands between
  /// the load and here is safe: the gate itself validates the token against
  /// the cycle it holds, so a stale one signals nothing.
  private func signal(_ cause: WakeCause, armed: UInt64) -> Bool {
    gate.pointee.signal(armed, cause: cause) {
      let cpu = sleeper.load(ordering: .acquiring)
      if cpu >= 0 { machine.kickWake(cpu) }
    }
  }

  func arm(_ armed: UInt64) -> Bool {
    guard let cpu = machine.currentCPU else { return false }
    sleeper.store(cpu, ordering: .releasing)
    var marked = 0
    while marked < lines.count, machine.setWakeCapable(lines[marked], true) { marked += 1 }
    guard marked == lines.count else {
      // A message vector released since the board named it: no wake source
      // may be half armed.
      for line in lines[..<marked] { machine.setWakeCapable(line, false) }
      return false
    }
    token.store(armed, ordering: .releasing)
    return true
  }

  func disarm() {
    token.store(0, ordering: .releasing)
    machine.cancelWakeAlarm()
    for line in lines { machine.setWakeCapable(line, false) }
  }
}

/// The device half of the platform: the power plane's nodes, suspended and
/// resumed one at a time in the order `SystemSleep` computed.
public protocol HostedDevicePower: ~Copyable {
  /// Suspend one device of the power plane; false leaves it running.
  mutating func suspendDevice(_ node: Int) -> Bool
  /// Resume one device; false means it is not available yet and is retried.
  mutating func resumeDevice(_ node: Int) -> Bool
}

/// The hosted machine as a `SuspendPlatform`. The caller executes for the
/// suspending CPU with interrupts unmasked, and the machine's interrupt
/// handler passes every interrupt to `wake`.
public struct HostedSuspendPlatform<Devices: HostedDevicePower & ~Copyable>: SuspendPlatform,
  ~Copyable
{
  public var hardware: HostedSuspendHardware
  public let wake: HostedWakeSources
  public let gate: UnsafePointer<WakeGate>
  public var devices: Devices

  /// `gate` is the gate `wake` was made with. `parkBound` is the host time
  /// the other CPUs are given to park.
  public init(
    wake: HostedWakeSources, gate: UnsafePointer<WakeGate>, devices: consuming Devices,
    parkBound: UInt64 = 1_000_000_000
  ) {
    self.hardware = HostedSuspendHardware(machine: wake.machine, parkBound: parkBound)
    self.wake = wake
    self.gate = gate
    self.devices = devices
  }

  public mutating func bootNow() -> UInt64 { hardware.bootNow() }

  public mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool {
    wake.arm(token)
  }

  public mutating func suspendDevice(_ node: Int) -> Bool { devices.suspendDevice(node) }
  public mutating func resumeDevice(_ node: Int) -> Bool { devices.resumeDevice(node) }

  public mutating func disarmAndDrain(token: UInt64) -> Bool {
    // The alarm's pending interrupt is withdrawn with it; a wake line that
    // is still pending is an ordinary device interrupt again and is
    // delivered to its driver.
    wake.disarm()
    return true
  }

  public mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool {
    hardware.parkSecondaryCPUs()
  }

  public mutating func prepareMemorySelfRefresh() -> Bool { hardware.prepareMemorySelfRefresh() }

  public mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake plan: TimerWakePlan) {
    let wakeAt: UInt64?
    switch plan {
    case .atBoot(let instant): wakeAt = instant
    case .none: wakeAt = nil
    // No alarm can be programmed for a wake that is owed: not idling is the
    // one answer that cannot sleep through it. Admission refuses this plan.
    case .unavailable: return
    }
    let gate = self.gate
    hardware.parkBootCPU(wakeAt: wakeAt) { gate.pointee.armed(token) }
  }

  public mutating func finishMemorySelfRefresh() { hardware.finishMemorySelfRefresh() }
  public mutating func resumeSecondaryCPUs() { hardware.resumeSecondaryCPUs() }
}
