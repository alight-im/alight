import TarwinTime
import TarwinTimeDeep

// Power service and thermal-poll deadlines as sources of the kernel's deep
// per-CPU timer lanes (Tarwin §17.2, §26.2 and §26.4). Both power-machine
// hooks already carry one coalesced Boot instant: `UInt64.max` means no
// deadline, and every other value is the end of the earliest window the
// owner must service. Publishing that value here is what lets one
// architectural comparator serve power work beside scheduler, timer-object
// and accounting deadlines instead of giving every subsystem its own timer.

/// The already-coalesced power deadline as a deep deadline-center
/// publication. The deadline is a Boot instant by the power machine's
/// contract, so it is never converted or reinterpreted here.
@_semantics("tarwin.context.any")
public func kernelPowerDeepDeadlinePublication(_ deadline: UInt64) -> DeepDeadlinePublication {
  deadline == .max ? .none : .windowEnd(deadline)
}

/// Register one power-owned deadline source of a deep per-CPU lane. Power
/// deadlines are Boot instants by construction; registering them anywhere
/// else would reinterpret the same value on another clock. The token is the
/// composition's stable diagnostic identity of this source. Use separate
/// registrations and tokens for the power-service deadline and the thermal
/// poll deadline: their owners drain independently when the comparator root
/// routes work to them.
@_semantics("tarwin.context.any")
public func registerKernelPowerDeadlineSource(
  lane: inout DeepTimerLane, token: UInt64
) -> DeepDeadlineKey? {
  lane.registerDeadlineSource(token: token, domain: .boot)
}

/// Publish the power owner's already coalesced Boot deadline without
/// touching the architectural comparator. Normal mutations use
/// `programKernelPowerDeadline`, whose publication and comparator replanning
/// are one serialized operation. This publication-only form is for the
/// middle of a split comparator interrupt: the power owner drains and
/// republishes there, and the lane's finish pass makes the single comparator
/// program from the final center state. False means the key is not a live
/// Boot source, so a misrouted registration fails closed rather than
/// reinterpreting the instant.
@_semantics("tarwin.context.any")
@discardableResult
public func publishKernelPowerDeadline(
  lane: inout DeepTimerLane, source: DeepDeadlineKey, deadline: UInt64
) -> Bool {
  guard lane.deadlineSourceDomain(source) == .boot else { return false }
  return lane.publishDeadlineSource(
    source, publication: kernelPowerDeepDeadlinePublication(deadline))
}

/// Publish the power owner's already coalesced Boot deadline into one deep
/// per-CPU lane and replan that lane's architectural comparator in the same
/// serialized operation. This is the composition helper behind
/// `PowerCallMachine.powerDeadlineChanged` and
/// `PowerCallMachine.powerThermalPollDeadlineChanged`: each hook supplies
/// its owner's registration, the exact deadline it announced, the
/// composition's clock and the lane's comparator hardware. The center root
/// decides the program, so an earlier scheduler, timer-object, lane or other
/// power deadline remains the interrupt instant rather than being replaced
/// by this owner's later one.
///
/// The result is the exact post-publication comparator state. Nil means the
/// supplied registration is not a live Boot source, a composition error;
/// a hardware refusal or unreadable clock is instead reported in the
/// non-nil `DeepTicklessUpdate`, never hidden as a dropped deadline.
@_semantics("tarwin.context.any")
@discardableResult
public func programKernelPowerDeadline<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey, deadline: UInt64,
  clock: SystemClocks, hardware: inout Hardware
) -> DeepTicklessUpdate? {
  guard lane.deadlineSourceDomain(source) == .boot else { return nil }
  let result = lane.publishDeadlineSourceAndReplan(
    source,
    publication: kernelPowerDeepDeadlinePublication(deadline),
    clock: clock, hardware: &hardware)
  guard result.mutation else { return nil }
  return result.comparator
}
