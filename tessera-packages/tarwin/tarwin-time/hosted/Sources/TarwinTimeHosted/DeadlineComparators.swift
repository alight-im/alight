import TarwinArchHostedMachine
import TarwinTime
import TarwinTimeDeep

/// The calling CPU's deadline comparator of a hosted machine as the deep
/// timer lane's architectural hardware (Tarwin.md section 17.2 rule 3).
/// Arming replaces the previous program exactly as the one-shot
/// architectural comparators do; disarming withdraws a pending timer
/// interrupt, which is the idempotent cancellation the lane's interrupt
/// entry and idle entry rely on.
///
/// The counter read is the calling CPU's own read of the counter. On a
/// machine whose CPUs share one epoch — the only machine a kernel may
/// publish clocks over, which `HostedTimekeeper.checkPeerCounter` proves —
/// that read is the counter of the lane's comparator hardware itself.
public struct HostedDeadlineTimerHardware: DeepDeadlineTimerHardware {
  public let machine: HostedMachine

  public init(machine: HostedMachine) {
    self.machine = machine
  }

  /// The counter as this CPU reads it; the machine-wide counter when the
  /// caller executes for no CPU, which the lane's serialization excludes.
  public mutating func readCounter() -> UInt64 {
    machine.readCounter() ?? machine.counter()
  }

  /// Program the absolute counter value of the next deadline interrupt on
  /// this CPU. False when the caller executes for no CPU: the comparator is
  /// per-CPU hardware, so there is nothing to arm.
  public mutating func programDeadline(_ counter: UInt64) -> Bool {
    machine.armDeadline(counter)
  }

  /// Disarm this CPU's comparator, withdrawing a timer interrupt that
  /// already became pending. On no CPU there is nothing to disarm.
  public mutating func cancelDeadline() {
    _ = machine.disarmDeadline()
  }
}
