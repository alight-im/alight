import Synchronization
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

/// What one routed power-deadline publication did to the architectural
/// comparator. `.deferred` means the publication happened inside the power
/// owner's bounded split-interrupt drain, so the lane's finish pass owns the
/// one comparator write; `.refused` means the registration was wrong or dead
/// and no power state or hardware was touched.
public enum KernelPowerDeadlineProgramming: Equatable, Sendable {
  case programmed(DeepTicklessUpdate)
  case deferred
  case refused
}

/// The power work one routed comparator deadline drained. A service drain's
/// `more` is `KernelPowerSpace.service`'s bounded-batch continuation answer;
/// a thermal drain carries the complete poll outcome for the composition's
/// audit and diagnostics.
public enum KernelPowerDeadlineDrain: Equatable {
  case powerService(more: Bool)
  case thermalPoll(KernelThermalPollOutcome)
}

/// The power owner's registrations and split-interrupt routing of one deep
/// per-CPU timer lane. Boot makes one beside the lane, with distinct nonzero
/// diagnostic tokens for the power-service deadline and the thermal-poll
/// deadline. A composition's `powerDeadlineChanged` and
/// `powerThermalPollDeadlineChanged` machine hooks call the matching
/// `*DeadlineChanged` method under the same lane serialization as the lane's
/// comparator programming. When the lane's begin pass identifies one of
/// these registrations as its pre-drain root, the interrupt owner calls
/// `drainComparatorDeadline` before `finishComparatorInterrupt`.
///
/// The router adds no queue and no timer state of its own. It only keeps the
/// two registrations and the reentrancy evidence that distinguishes an
/// ordinary deadline change (publication and comparator replanning are one
/// operation) from a deadline change announced synchronously by the owner
/// drain itself (publication only, because the split interrupt's finish pass
/// must make the single post-drain comparator write). The flags are atomic
/// because the machine hook is reentered through the power or thermal space
/// while the drain is in progress; the lane serialization already excludes
/// concurrent independent use of one router.
@safe
public struct KernelPowerDeadlineRouter: ~Copyable, @unchecked Sendable {
  /// The power-service deadline source.
  public let serviceSource: DeepDeadlineKey
  /// The thermal firmware-poll deadline source.
  public let thermalPollSource: DeepDeadlineKey
  private let servicingPower = Atomic<Bool>(false)
  private let servicingThermalPoll = Atomic<Bool>(false)

  /// Register both power sources of `lane`. The tokens are stable diagnostic
  /// identities, nonzero and distinct. If the second registration cannot be
  /// made the first is withdrawn before initialization fails, so a failed
  /// boot composition leaves no half-owned power source behind.
  // Invariant: the caller uses the returned value only under the lane's
  // deadline serialization and keeps it for no longer than the registrations.
  @_semantics("tarwin.context.any")
  public init?(lane: inout DeepTimerLane, serviceToken: UInt64, thermalPollToken: UInt64) {
    guard serviceToken != 0, thermalPollToken != 0, serviceToken != thermalPollToken,
      let service = registerKernelPowerDeadlineSource(lane: &lane, token: serviceToken)
    else { return nil }
    guard let thermal = registerKernelPowerDeadlineSource(lane: &lane, token: thermalPollToken)
    else {
      _ = lane.unregisterDeadlineSource(service)
      return nil
    }
    serviceSource = service
    thermalPollSource = thermal
  }

  /// The composition's routing of `PowerCallMachine.powerDeadlineChanged`.
  /// Outside a split-interrupt service drain the exact announced Boot instant
  /// is published and the comparator replanned as one operation. Inside that
  /// drain the same announcement only republishes: reprogramming now could
  /// repeat or overtake the finish pass's one post-drain program.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func powerServiceDeadlineChanged<Hardware: DeepDeadlineTimerHardware>(
    lane: inout DeepTimerLane, deadline: UInt64,
    clock: SystemClocks, hardware: inout Hardware
  ) -> KernelPowerDeadlineProgramming {
    if servicingPower.load(ordering: .acquiring) {
      return publishKernelPowerDeadline(lane: &lane, source: serviceSource, deadline: deadline)
        ? .deferred : .refused
    }
    guard
      let update = programKernelPowerDeadline(
        lane: &lane, source: serviceSource, deadline: deadline,
        clock: clock, hardware: &hardware)
    else { return .refused }
    return .programmed(update)
  }

  /// The composition's routing of
  /// `PowerCallMachine.powerThermalPollDeadlineChanged`, with the same
  /// ordinary/split-interrupt distinction as the power-service deadline.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func thermalPollDeadlineChanged<Hardware: DeepDeadlineTimerHardware>(
    lane: inout DeepTimerLane, deadline: UInt64,
    clock: SystemClocks, hardware: inout Hardware
  ) -> KernelPowerDeadlineProgramming {
    if servicingThermalPoll.load(ordering: .acquiring) {
      return publishKernelPowerDeadline(lane: &lane, source: thermalPollSource, deadline: deadline)
        ? .deferred : .refused
    }
    guard
      let update = programKernelPowerDeadline(
        lane: &lane, source: thermalPollSource, deadline: deadline,
        clock: clock, hardware: &hardware)
    else { return .refused }
    return .programmed(update)
  }

  /// Drain the power owner implicated by a lane begin pass's pre-drain root.
  /// Nil means the root is absent, not due, or belongs to another subsystem;
  /// this router deliberately does not scan both power owners because the
  /// center root is the bounded interrupt's dispatch evidence. A due service
  /// root expires wake locks and delivers at most `serviceLimit` wakes through
  /// the real power space. A due thermal root reads at most `thermalLimit`
  /// firmware sensors, evaluates, enforces and publishes through the real
  /// thermal space.
  ///
  /// `power` and `thermalPoll` are the composition's pinned spaces. Machine
  /// deadline hooks raised synchronously by either drain must route through
  /// this same router; the atomic drain evidence then makes those hooks
  /// publication-only, and the lane finish pass programs the comparator from
  /// the final center state.
  // Invariant: the caller holds the lane serialization from the begin pass
  // until the finish pass, and the pinned spaces outlive the call. Neither
  // space is reentered by this method beyond its documented machine hooks.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func drainComparatorDeadline<M: PowerCallMachine>(
    _ deadline: DeepNextDeadline?,
    power: UnsafePointer<KernelPowerSpace>,
    thermalPoll: UnsafePointer<KernelThermalSpace>,
    machine: M,
    serviceLimit: Int = 16,
    thermalLimit: Int = 16
  ) -> KernelPowerDeadlineDrain? {
    guard let deadline, deadline.due else { return nil }
    if deadline.source == serviceSource {
      servicingPower.store(true, ordering: .releasing)
      // Invariant: `power` is the caller's pinned space.
      let more = unsafe power.pointee.service(machine: machine, limit: serviceLimit)
      servicingPower.store(false, ordering: .releasing)
      return .powerService(more: more)
    }
    guard deadline.source == thermalPollSource else { return nil }
    servicingThermalPoll.store(true, ordering: .releasing)
    // Invariant: `thermalPoll` is the caller's pinned space.
    let outcome = unsafe thermalPoll.pointee.pollFirmwareAndApply(
      now: machine.bootTime(), limit: thermalLimit, machine: machine)
    servicingThermalPoll.store(false, ordering: .releasing)
    return .thermalPoll(outcome)
  }
}
