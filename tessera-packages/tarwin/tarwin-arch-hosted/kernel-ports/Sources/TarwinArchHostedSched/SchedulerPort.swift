import TarwinArchHostedMachine
import TarwinSched

// Tarwin.md sections 11.3, 12.10 and 18 on the hosted machine: the hosted
// machine boundary is tarwin-sched's `SchedulerMachine`, so the scheduler's
// own run queue, kernel floating-point bracket and lazy extended-unit
// policy run in hosted tests against machine behavior rather than a
// scripted frame recorder.
//
// A thread switch moves a lazy unit's state inside the machine's
// `save(thread:)` and `restore(thread:)`, so the split-out operations have
// work to do only at the kernel floating-point bracket they are also called
// for: there they save the user's units beside the frame and clear the live
// registers, and make them exact again on the way out, which is what the
// machine's `saveExtendedUnits` and `restoreExtendedUnits` are. `enableExtendedVector`
// is not a default: the machine has lazy units, and the scheduler's mask
// may only gain one the machine admits.
extension HostedSchedulerMachine: @retroactive SchedulerMachine {
  public mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.saveExtendedUnits(forThread: thread, mask: mask)
  }

  public mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.restoreExtendedUnits(forThread: thread, mask: mask)
  }

  public mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    guard let hosted = HostedExtendedUnit(rawValue: unit.rawValue) else { return false }
    return machine.enableExtendedUnit(hosted, forThread: thread)
  }
}

// The machine counter in the scheduler's counter-source shape: the hosted
// counter is invariant and never goes backwards, exactly what the
// execution-boundary samples of section 17.1 require of it.
extension HostedCounterSource: @retroactive SchedulerCounterSource {}

/// A hosted machine's clusters in the shape the scheduler's frequency
/// control drives (`SchedulerFrequencyHardware`, Tarwin.md section 12.7
/// rule 1). Every ask reaches the machine: the point is exactly one of the
/// cluster's operating points or the machine refuses it, the transition
/// takes the cluster's latency on the machine counter, and the hardware
/// limit holds under whatever was asked. The answer is the counter instant
/// the cluster runs at the point, which is the scheduler's Monotonic time
/// because the hosted counter counts nanoseconds.
public struct HostedSchedulerFrequencyHardware: Sendable {
  public let machine: HostedMachine
  public init(machine: HostedMachine) { self.machine = machine }

  public mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    // Hosted machines are 64-bit, so every UInt32 cluster number is an Int;
    // the machine itself refuses one it does not have.
    if case .accepted(let effectiveAt) = machine.requestFrequency(cluster: Int(cluster), hz: hz) {
      return effectiveAt
    }
    return nil
  }
}

extension HostedSchedulerFrequencyHardware: SchedulerFrequencyHardware {}

// The machine's interrupt mask as the preemption measurement's mask source
// (Tarwin.md section 12.9): its token is the CPU's complete prior mask
// state, exactly the nesting contract `PreemptionMaskSource` asks of an
// architecture, so the accounted mask measures real preemption-off windows
// on a hosted CPU rather than a depth counter.
extension HostedInterruptMask: @retroactive PreemptionMaskSource {}
