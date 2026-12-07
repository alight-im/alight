import TarwinTime

/// The result of bringing one CPU's timer lane back into agreement with the
/// already published clock snapshot. `publicationsCurrent` is false when the
/// kernel clock itself could not be sampled; in that case the lane has marked
/// its queue evidence unavailable rather than retaining stale concrete
/// deadlines. `comparator` is the exact one-shot hardware state after the
/// refresh.
public struct DeepLaneClockRefresh: Equatable, Sendable {
  public let publicationsCurrent: Bool
  public let comparator: DeepTicklessUpdate

  @_semantics("tarwin.context.any")
  public init(publicationsCurrent: Bool, comparator: DeepTicklessUpdate) {
    self.publicationsCurrent = publicationsCurrent
    self.comparator = comparator
  }
}

/// Evidence that one epoch-proven CPU was readmitted to future machine clock
/// refreshes only after its lane and comparator were repaired against the
/// current clock. `previouslyParticipating` distinguishes the ordinary
/// return-from-withholding transition from a repeated catch-up refresh; both
/// are valid, but they are not the same machine event.
public struct DeepClockCPURefreshAdmission: Equatable, Sendable {
  public let refresh: DeepLaneClockRefresh
  public let previouslyParticipating: Bool

  @_semantics("tarwin.context.any")
  public init(refresh: DeepLaneClockRefresh, previouslyParticipating: Bool) {
    self.refresh = refresh
    self.previouslyParticipating = previouslyParticipating
  }
}

/// Outcome of returning one epoch-proven CPU to machine clock-refresh
/// participation. Refusals happen before the participation bit changes; the
/// lane refresh may still have run when admission evidence itself is later
/// found inconsistent only under broken serialization, so the exact precheck
/// outcomes are kept separate from snapshot failure.
public enum DeepClockCPURefreshAdmissionOutcome: Equatable, Sendable {
  /// The lane refresh ran first and the CPU is now a participant in future
  /// machine clock-refresh captures.
  case admitted(DeepClockCPURefreshAdmission)
  /// The CPU identity lies outside the machine admission table.
  case cpuOutOfRange
  /// The CPU has no proof of membership in this counter epoch.
  case unproven
  /// The time-page owner could not supply the kernel clock snapshot needed
  /// to repair the lane. Participation remains unchanged.
  case snapshotUnavailable
}

/// An awake-clock transition (UTC step, slew or leap smear) applied to the
/// time page and then propagated into one CPU lane.
public enum DeepClockLaneTransition: Equatable, Sendable {
  /// Authorization failed or the clock rejected the transition.
  case rejected
  /// The page accepted the transition but its writer snapshot could not be
  /// supplied to timer planning. This is explicit evidence loss, not a
  /// dropped reprogramming obligation.
  case snapshotUnavailable
  /// The page was published first and the lane was then refreshed from the
  /// kernel's matching clock snapshot.
  case applied(DeepLaneClockRefresh)
}

/// An awake-clock transition propagated as one machine-wide clock-refresh
/// rendezvous. `complete` and `pending` carry the local lane's exact refresh
/// evidence; remote lane evidence is represented by the rendezvous ticket.
public enum DeepMachineClockTransition: Equatable, Sendable {
  /// Authorization failed or the clock rejected the transition before any
  /// CPU was asked to refresh.
  case rejected
  /// The initiating CPU, target list or rendezvous CPU table was malformed.
  /// The initiating CPU must be a target for this composition because its
  /// lane evidence is part of the result.
  case invalid
  /// The epoch-admission table and rendezvous mailbox table describe
  /// different dense CPU-index spaces. Nothing was published or requested.
  case admissionMailboxMismatch
  /// The initiating CPU has no proof of membership in the clock epoch it is
  /// trying to republish. Nothing was published or requested.
  case initiatingCPUUnproven
  /// The initiating CPU is epoch-proven but currently withheld from clock
  /// refresh participation, so it cannot supply the local lane repair this
  /// composition returns as evidence. Nothing was published or requested.
  case initiatingCPUUnavailable
  /// Another clock refresh has not completed or been abandoned.
  case busy
  /// The page accepted the transition but its writer snapshot could not be
  /// supplied to the local lane. No remote delivery is attempted in this
  /// case; the machine owner may repair the evidence path and retry.
  case snapshotUnavailable
  /// The page was published but the rendezvous did not reach a well-defined
  /// start, normally because a remote delivery was refused. `local` is the
  /// local refresh evidence when that CPU had already completed its half.
  case failed(local: DeepLaneClockRefresh?)
  /// Every captured target refreshed through `ticket`.
  case complete(ticket: UInt64, local: DeepLaneClockRefresh)
  /// The publication and local refresh are visible; one or more captured
  /// remote targets still owe `ticket`.
  case pending(ticket: UInt64, local: DeepLaneClockRefresh)
}

/// A machine-wide suspend publication and comparator-disarm rendezvous.
/// `localDisarmed` records whether the initiating lane had a comparator
/// program to cancel; it is evidence about the prior program, never a success
/// or failure bit. Completion means every captured target acknowledged that
/// exact ticket after disarming its own architectural comparator.
public enum DeepMachineClockSuspend: Equatable, Sendable {
  /// Authorization failed or the clock rejected the suspend sample before any
  /// CPU was asked to disarm.
  case rejected
  /// The initiating CPU, target list or rendezvous CPU table was malformed.
  /// The initiating CPU must be a target because its comparator state is part
  /// of the machine evidence.
  case invalid
  /// The epoch-admission table and rendezvous mailbox table describe
  /// different dense CPU-index spaces. Nothing was published or requested.
  case admissionMailboxMismatch
  /// The initiating CPU has no proof of membership in the clock epoch whose
  /// suspend is being published. Nothing was published or requested.
  case initiatingCPUUnproven
  /// The initiating CPU is epoch-proven but currently withheld from clock
  /// refresh participation, so it cannot perform the local comparator disarm
  /// whose evidence is part of machine suspend. Nothing was published or
  /// requested.
  case initiatingCPUUnavailable
  /// Another clock refresh has not completed or been abandoned.
  case busy
  /// The rendezvous ticket space is exhausted before a generation exists.
  case exhausted
  /// Every captured target disarmed and acknowledged `ticket`.
  case complete(ticket: UInt64, localDisarmed: Bool)
  /// The suspend publication and local disarm are visible; one or more remote
  /// targets still owe the exact ticket.
  case pending(ticket: UInt64, localDisarmed: Bool)
  /// The publication and mailbox requests are visible, but delivery to `cpu`
  /// could not be arranged. Because suspend publication cannot be republished
  /// as the same transition, the generation remains active and
  /// `DeepClockRefreshRendezvous.retryDelivery` is the repair path.
  case deliveryRefused(ticket: UInt64, cpu: Int, localDisarmed: Bool)
}

/// The target-CPU half of one machine suspend generation. Disarming is done
/// even when the ticket is superseded before acknowledgment: once a suspend
/// generation has reached a CPU, rearming its comparator from the suspended
/// clock would be wrong, and abandonment is uncertainty rather than permission
/// to restore architectural timer state.
public enum DeepClockSuspendOutcome: Equatable, Sendable {
  /// The CPU has no outstanding unacknowledged suspend request.
  case none
  /// The comparator was disarmed and the exact ticket was accepted as complete
  /// by the rendezvous.
  case acknowledged(ticket: UInt64, comparatorDisarmed: Bool)
  /// The comparator was disarmed, but abandonment or a newer generation
  /// superseded the sampled ticket before acknowledgment. The disarm remains
  /// correct machine state; it is not completion evidence for either ticket.
  case superseded(ticket: UInt64, comparatorDisarmed: Bool)
}

/// The target-CPU half of one machine clock-refresh generation. The lane is
/// always refreshed before acknowledgment is attempted; a generation that is
/// superseded while the target runs is explicit uncertainty and is never
/// counted as completion evidence for either generation.
public enum DeepClockRefreshOutcome: Equatable, Sendable {
  /// The CPU has no outstanding unacknowledged refresh request.
  case none
  /// The lane and comparator were refreshed from the published clock and the
  /// exact ticket was accepted as complete by the rendezvous.
  case acknowledged(ticket: UInt64, refresh: DeepLaneClockRefresh)
  /// A refresh is owed, but the time-page owner could not supply its kernel
  /// clock snapshot. The ticket remains unacknowledged so the machine owner
  /// can repair the evidence path rather than dropping the deadline repair.
  case snapshotUnavailable(ticket: UInt64)
  /// The lane and comparator were refreshed, but the ticket sampled at entry
  /// was superseded before acknowledgment. The refresh may correspond to a
  /// newer publication and is not completion evidence; the newest request
  /// must be served again on this CPU.
  case superseded(ticket: UInt64, refresh: DeepLaneClockRefresh)
}

/// Publication of system sleep and disarm of this CPU's architectural
/// comparator. Suspend intentionally does not refresh timer publications:
/// Monotonic is stopped by definition while the system is asleep. Resume is
/// the transition that republishes and reprograms them.
public enum DeepSleepClockTransition: Equatable, Sendable {
  /// Authorization failed or the clock rejected the suspend/resume samples.
  case rejected
  /// The resumed page was published but no kernel snapshot was available
  /// for lane planning.
  case snapshotUnavailable
  /// Sleep was published and the comparator program, if one existed, was
  /// cancelled before the counter epoch could be lost.
  case suspended(comparatorDisarmed: Bool)
  /// Resume was published first; the old comparator epoch was then discarded
  /// and the lane was republished/reprogrammed in the new epoch.
  case resumed(DeepLaneClockRefresh)
}

/// Republication of the external deadline projections one lane carries,
/// performed inside a clock-refresh operation after the lane-owned queue
/// publications and before the comparator replan. The closure receives the
/// lane under refresh, the exact kernel clock snapshot and its counter
/// sample, publishes every external source it owns (a UTC queue's projected
/// Boot window is the normative case) and returns whether every projection
/// is current. It runs inside the same clock snapshot as the lane's own
/// republication, so no projection can be computed against a different
/// clock state than the comparator program that depends on it.
///
/// This hook is not optional decoration: a UTC step, slew, leap smear or
/// sleep resume changes the Boot projection of every wall-clock deadline
/// without touching the lane's own Monotonic/Boot queues, and the lane
/// cannot republish sources it does not own. A refresh that acknowledges
/// completion while an external projection still carries its pre-transition
/// window is completion evidence for timer state the machine does not have.
@available(macOS 15, *)
public typealias DeepClockRefreshRepublish = (inout DeepTimerLane, SystemClocks, UInt64) -> Bool

/// Re-establish one lane after any awake clock publication has become
/// visible to processes. The function deliberately reads the kernel snapshot
/// through the time page owner rather than a separately cached clock copy:
/// timer conversion and user-visible time are then the same clock state.
/// `republishExternal` runs after the lane-owned queue publications and
/// before the one comparator replan, inside the same snapshot; its result
/// is part of `publicationsCurrent` exactly as the lane-owned half is.
///
/// This helper is also the per-CPU half used for remote CPUs after a UTC
/// step, slew or leap smear. Invoke it under the lane serialization on the
/// CPU that owns `lane` and `hardware`; only that CPU may program its
/// architectural comparator.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepRefreshLaneAfterClockPublication<Hardware: DeepDeadlineTimerHardware>(
  clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane, hardware: inout Hardware,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepLaneClockRefresh? {
  let counter = hardware.readCounter()
  return clock.withKernelClocks(counter: counter) { clocks, counter in
    let publications = lane.refreshPublications(clock: clocks, counter: counter)
    let external = republishExternal(&lane, clocks, counter)
    let update = lane.replanComparator(clock: clocks, hardware: &hardware)
    return DeepLaneClockRefresh(publicationsCurrent: publications && external, comparator: update)
  }
}

/// Return one epoch-proven CPU to future machine clock-refresh participation
/// after withholding. The ordering is the architectural rule and is therefore
/// owned here rather than written as a CPU-online comment: first repair this
/// CPU's lane publications and architectural comparator from the current
/// clock, and only then allow later machine transitions to capture the CPU.
/// A transition already captured while the CPU was participating is unaffected
/// by withholding and is not part of this catch-up evidence.
///
/// Execute on the CPU that owns `lane` and `hardware`, under the CPU-online
/// serialization that also excludes machine clock-transition coordination.
/// The `cpu` argument is admission-table identity; execution placement remains
/// the caller's evidence exactly as in initial clock admission. A false
/// `publicationsCurrent` inside `.admitted` is explicit lane evidence, not a
/// failure of participation: the lane is fail-closed and future transitions
/// can still repair it. Nil kernel-clock evidence instead leaves the
/// participation bit unchanged.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepAdmitRefreshedClockCPU<Hardware: DeepDeadlineTimerHardware>(
  cpu: Int, into table: borrowing DeepMachineClockAdmission,
  clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane, hardware: inout Hardware,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepClockCPURefreshAdmissionOutcome {
  switch table.refreshParticipation(forCPU: cpu) {
  case .outOfRange: return .cpuOutOfRange
  case .unproven: return .unproven
  case .withheld, .participating: break
  }
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
  else { return .snapshotUnavailable }
  guard let mutation = table.admitRefreshParticipant(cpu: cpu) else { return .unproven }
  return .admitted(DeepClockCPURefreshAdmission(
    refresh: refresh, previouslyParticipating: mutation.previouslyParticipating))
}

/// Interrupt-safe form of `deepAdmitRefreshedClockCPU`. The caller's exact
/// mask token is restored only after the lane refresh, external republication,
/// comparator program and participation mutation have completed, including on
/// every refusal path. This is the same-CPU exclusion half; CPU-online
/// serialization remains the cross-CPU half.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepAdmitRefreshedClockCPUInterrupts<Hardware: DeepDeadlineTimerHardware>(
  cpu: Int, into table: borrowing DeepMachineClockAdmission,
  clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane, hardware: inout Hardware,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockCPURefreshAdmissionOutcome {
  let ticket = mask()
  defer { restore(ticket) }
  return deepAdmitRefreshedClockCPU(
    cpu: cpu, into: table, clock: clock, lane: &lane, hardware: &hardware,
    republishExternal: republishExternal)
}

@available(macOS 15, *)
@_semantics("tarwin.context.any")
private func deepApplyAwakeClockTransition<Hardware: DeepDeadlineTimerHardware>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy resource: UInt64,
  republishExternal: DeepClockRefreshRepublish
) -> DeepClockLaneTransition {
  let counter = hardware.readCounter()
  guard clock.update(change, counter: counter, authorizedBy: resource) else { return .rejected }
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
  else { return .snapshotUnavailable }
  return .applied(refresh)
}

/// Step UTC through the Clock resource, publish the step to every process,
/// then refresh this CPU lane from exactly the published kernel snapshot.
/// UTC timers are represented through their Boot projection, so recomputing
/// every lane publication after a step is mandatory even though Monotonic
/// and Boot themselves did not jump.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepStepUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, republishExternal: republishExternal)
}

/// Apply a UTC slew and refresh the lane. The parent clock enforces the
/// section 17.1 rate budget; deep composition owns the required timer
/// republication because the Boot projection of every UTC deadline changes
/// continuously while the correction is outstanding.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSlewUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, republishExternal: republishExternal)
}

/// Schedule one leap-second smear and refresh the lane. Leap smears are a
/// UTC correction window, not a new timer clock: owners keep UTC deadlines
/// in UTC while this lane carries their currently projected Boot windows.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepLeapUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, republishExternal: republishExternal)
}

// Invariant: `targets` addresses initialized Int elements for its count; the
// rendezvous validates every element again before using it as a CPU index.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe private func deepMachineTargetsIncludeInitiator(
  _ targets: UnsafeBufferPointer<Int>, initiatingCpu: Int
) -> Bool {
  guard let base = targets.baseAddress else { return false }
  for position in 0..<targets.count where unsafe base[position] == initiatingCpu { return true }
  return false
}

/// Apply an awake clock transition once, then rendezvous every captured CPU
/// lane behind that publication. The initiating CPU's lane and hardware are
/// supplied directly because only the current CPU may program its comparator;
/// each remote CPU's execution context serves the request through
/// `deepServeClockRefresh` (or its interrupt-safe form) under its own lane
/// serialization. `kick` is the platform operation that arranges that
/// execution and returns only delivery acceptance.
///
/// This composition deliberately requires the initiating CPU to appear in
/// the target list. Otherwise the function could return local evidence for a
/// lane it had never refreshed, which would be worse than refusing the
/// malformed machine operation before publication.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepApplyAwakeClockTransitionMachine<Hardware: DeepDeadlineTimerHardware>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  guard unsafe deepMachineTargetsIncludeInitiator(targets, initiatingCpu: initiatingCpu)
  else { return .invalid }
  let counter = hardware.readCounter()
  var local: DeepLaneClockRefresh?
  var localSnapshotUnavailable = false
  let start = unsafe rendezvous.beginAfterPublication(
    initiatingCpu: initiatingCpu, targets: targets,
    publish: {
      clock.update(change, counter: counter, authorizedBy: clockResource)
    },
    refreshLocal: { _ in
      guard let refresh = deepRefreshLaneAfterClockPublication(
        clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
      else {
        localSnapshotUnavailable = true
        return false
      }
      local = refresh
      return true
    },
    kick: kick)
  switch start {
  case .rejected: return .rejected
  case .invalid: return .invalid
  case .busy: return .busy
  case .failed:
    if localSnapshotUnavailable { return .snapshotUnavailable }
    return .failed(local: local)
  case .complete(let ticket):
    guard let local else { return .failed(local: nil) }
    return .complete(ticket: ticket, local: local)
  case .pending(let ticket):
    guard let local else { return .failed(local: nil) }
    return .pending(ticket: ticket, local: local)
  }
}

/// Step UTC once, publish it to every process and rendezvous every captured
/// CPU lane behind that same publication. UTC timers retain their UTC
/// deadlines; every lane recomputes their Boot projection before its
/// acknowledgment can count toward machine completion.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepStepUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachine(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    republishExternal: republishExternal)
}

/// Machine-wide UTC slew form of `deepStepUTCAndRefreshMachine`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSlewUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachine(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    republishExternal: republishExternal)
}

/// Machine-wide leap-smear form of `deepStepUTCAndRefreshMachine`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepLeapUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachine(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    republishExternal: republishExternal)
}

/// Publish one sleep resume and rendezvous every captured CPU lane behind the
/// new counter epoch. The initiating CPU's resume is exact only when it is a
/// target, exactly as for an awake clock transition. After the resumed clock
/// is visible, each target discards its belief about the comparator program
/// left over from before the sleep, republishes lane-owned and external
/// deadlines in the new epoch, programs its own architectural comparator and
/// only then acknowledges the generation. `kick` arranges that target-CPU
/// execution; true means delivery acceptance, never completed repair.
///
/// The hardware-loss discard is part of the package boundary rather than a
/// caller-side convention: a power-down or counter reset can leave the lane's
/// bookkeeping naming the same compare value the new epoch needs, and merely
/// reusing the awake-refresh service would then skip the architectural
/// program the hardware no longer holds.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepResumeClockAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  guard unsafe deepMachineTargetsIncludeInitiator(targets, initiatingCpu: initiatingCpu)
  else { return .invalid }
  let counter = hardware.readCounter()
  var local: DeepLaneClockRefresh?
  var localSnapshotUnavailable = false
  let start = unsafe rendezvous.beginAfterPublication(
    initiatingCpu: initiatingCpu, targets: targets,
    publish: {
      clock.resume(counter: counter, sleptNS: sleptNS, authorizedBy: powerResource)
    },
    refreshLocal: { _ in
      lane.noteComparatorHardwareLost()
      guard let refresh = deepRefreshLaneAfterClockPublication(
        clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
      else {
        localSnapshotUnavailable = true
        return false
      }
      local = refresh
      return true
    },
    kick: kick)
  switch start {
  case .rejected: return .rejected
  case .invalid: return .invalid
  case .busy: return .busy
  case .failed:
    if localSnapshotUnavailable { return .snapshotUnavailable }
    return .failed(local: local)
  case .complete(let ticket):
    guard let local else { return .failed(local: nil) }
    return .complete(ticket: ticket, local: local)
  case .pending(let ticket):
    guard let local else { return .failed(local: nil) }
    return .pending(ticket: ticket, local: local)
  }
}

/// Publish system sleep and rendezvous every captured CPU behind exact
/// comparator-disarm evidence. The machine owner invokes this only after due
/// timers have been drained, `deepSleepClockPlan` has admitted the sleep and
/// the power transition has reached the point where suspending the published
/// clocks is committed. Publication comes first, then the initiating lane's
/// comparator is disarmed, then remote delivery is accepted; a target service
/// acknowledges only after its own architectural comparator is disarmed.
///
/// Suspend is irreversible as a single clock transition: once published it
/// cannot be republished as the same transition merely to repair delivery.
/// This function therefore uses the rendezvous's irreversible form. A refused
/// kick leaves the exact generation active and retriable rather than skipping
/// the only ticket that can ever prove the machine's comparators are off.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSuspendClockAndDisarmMachine<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool
) -> DeepMachineClockSuspend {
  guard unsafe deepMachineTargetsIncludeInitiator(targets, initiatingCpu: initiatingCpu)
  else { return .invalid }
  let counter = hardware.readCounter()
  var localDisarmed = false
  let start = unsafe rendezvous.beginIrreversibleAfterPublication(
    initiatingCpu: initiatingCpu, targets: targets,
    publish: {
      clock.suspend(counter: counter, authorizedBy: powerResource)
    },
    refreshLocal: { _ in
      localDisarmed = lane.disarmComparator(hardware: &hardware)
    },
    kick: kick)
  switch start {
  case .rejected: return .rejected
  case .invalid: return .invalid
  case .busy: return .busy
  case .exhausted: return .exhausted
  case .deliveryRefused(ticket: let ticket, cpu: let cpu):
    return .deliveryRefused(ticket: ticket, cpu: cpu, localDisarmed: localDisarmed)
  case .complete(let ticket):
    return .complete(ticket: ticket, localDisarmed: localDisarmed)
  case .pending(let ticket):
    return .pending(ticket: ticket, localDisarmed: localDisarmed)
  }
}

/// Serve one target CPU's outstanding machine suspend request. The exact owed
/// ticket is sampled first, the owning lane's comparator is disarmed second,
/// and acknowledgment is attempted only after that hardware state exists. No
/// clock snapshot is needed: suspend publication deliberately does not republish
/// lane deadlines, whose source-clock instants do not move while the machine is
/// asleep. Invoke only on the CPU that owns `lane` and `hardware`, under that
/// lane's serialization.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepServeClockSuspend<Hardware: DeepDeadlineTimerHardware>(
  on cpu: Int, lane: inout DeepTimerLane, hardware: inout Hardware,
  rendezvous: borrowing DeepClockRefreshRendezvous
) -> DeepClockSuspendOutcome {
  guard let ticket = rendezvous.requestedRefresh(on: cpu) else { return .none }
  let disarmed = lane.disarmComparator(hardware: &hardware)
  guard rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
  else { return .superseded(ticket: ticket, comparatorDisarmed: disarmed) }
  return .acknowledged(ticket: ticket, comparatorDisarmed: disarmed)
}

/// Serve one target CPU's outstanding sleep-resume refresh request. This is
/// the remote half that matches `deepResumeClockAndRefreshMachine`: sample
/// the exact owed ticket, discard the pre-sleep comparator-program belief,
/// refresh this CPU's lane/external projections and architectural comparator
/// from the published resumed clock, and only then acknowledge. The discard
/// happens even when the snapshot is unavailable or the ticket is superseded,
/// because the machine's counter epoch really was replaced by the sleep; those
/// outcomes remain explicit uncertainty rather than completion evidence.
///
/// Invoke only on the CPU that owns `lane` and `hardware`, under that lane's
/// serialization and the machine clock serialization `withKernelClocks`
/// requires.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepServeClockResumeRefresh<Hardware: DeepDeadlineTimerHardware>(
  on cpu: Int, clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, rendezvous: borrowing DeepClockRefreshRendezvous,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepClockRefreshOutcome {
  guard let ticket = rendezvous.requestedRefresh(on: cpu) else { return .none }
  lane.noteComparatorHardwareLost()
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
  else { return .snapshotUnavailable(ticket: ticket) }
  guard rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
  else { return .superseded(ticket: ticket, refresh: refresh) }
  return .acknowledged(ticket: ticket, refresh: refresh)
}

/// Serve one target CPU's outstanding machine clock-refresh request. This is
/// the complete remote half of the rendezvous contract: sample the exact owed
/// ticket, refresh this CPU's lane and architectural comparator from the
/// published kernel clock, and only then acknowledge that ticket. A missing
/// clock snapshot is not acknowledged. If abandonment and retry supersede the
/// ticket while this CPU is refreshing, the refresh is returned as explicit
/// uncertainty and the newest ticket remains to be served; neither generation
/// may count uncertain evidence. The rendezvous half is constant-cost — one
/// mailbox read and at most one acknowledgment — so service cost remains the
/// owning lane's existing republication and comparator programming cost,
/// never a scan of unrelated CPUs.
///
/// Invoke only on the CPU that owns `lane` and `hardware`, under that lane's
/// serialization and the machine clock serialization `withKernelClocks`
/// requires. `clock` is borrowed because the machine clock owner retains
/// publication ownership while target CPUs consume the already-published
/// snapshot. `republishExternal` carries this CPU's external projection
/// owners (normatively its UTC queue) into the refresh, so the acknowledged
/// ticket never represents completion with a pre-transition wall-clock
/// window still standing in the lane's center.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepServeClockRefresh<Hardware: DeepDeadlineTimerHardware>(
  on cpu: Int, clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, rendezvous: borrowing DeepClockRefreshRendezvous,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepClockRefreshOutcome {
  guard let ticket = rendezvous.requestedRefresh(on: cpu) else { return .none }
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
  else { return .snapshotUnavailable(ticket: ticket) }
  guard rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
  else { return .superseded(ticket: ticket, refresh: refresh) }
  return .acknowledged(ticket: ticket, refresh: refresh)
}

/// Publish system sleep and cancel this CPU lane's architectural compare.
/// The caller performs this only after due timers have been drained and
/// `deepSleepClockPlan` has admitted the sleep/programmed any independent
/// wake alarm. No lane publication is recomputed here: a suspended clock
/// cannot be sampled, and retaining the queue publications is correct
/// because their source-clock deadlines do not move while asleep.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSuspendClockAndLane<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64
) -> DeepSleepClockTransition {
  let counter = hardware.readCounter()
  guard clock.suspend(counter: counter, authorizedBy: powerResource) else { return .rejected }
  let disarmed = lane.disarmComparator(hardware: &hardware)
  return .suspended(comparatorDisarmed: disarmed)
}

/// Publish resume with the independent sleep clock's elapsed nanoseconds,
/// discard any belief about the old counter epoch, then republish and
/// reprogram this lane from the new snapshot. The ordering matters: process
/// readers observe the resumed clocks before any CPU programs a compare
/// derived from them, while timer deadlines themselves survive the sleep in
/// their source clocks.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepResumeClockAndLane<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepSleepClockTransition {
  let counter = hardware.readCounter()
  guard clock.resume(counter: counter, sleptNS: sleptNS, authorizedBy: powerResource)
  else { return .rejected }
  lane.noteComparatorHardwareLost()
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
  else { return .snapshotUnavailable }
  return .resumed(refresh)
}

// MARK: Interrupt-safe forms
//
// Clock publication, lane publication refresh and comparator programming are
// one same-CPU critical section. Masking must begin before the first counter
// or hardware access: a comparator interrupt inside the transition could
// otherwise drain, republish and reprogram the lane underneath it, after
// which the transition would resume with stale lane and comparator state.
// Each form restores the exact caller token once, including when resource
// authorization or the clock transition itself is rejected.

/// Interrupt-safe form of `deepRefreshLaneAfterClockPublication`. The center
/// sample, fire-now decision and architectural program are inside the masked
/// section, and the exact ticket is restored after all hardware access ends.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepRefreshLaneAfterClockPublicationInterrupts<Hardware: DeepDeadlineTimerHardware>(
  clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane, hardware: inout Hardware,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepLaneClockRefresh? {
  let ticket = mask()
  defer { restore(ticket) }
  return deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
}

/// Interrupt-safe target-CPU clock-refresh service. Masking begins before
/// the owed ticket is sampled and covers counter sampling, lane publication
/// repair, architectural programming and acknowledgment, so a comparator
/// interrupt on the target CPU cannot split service of one generation. The
/// exact token is restored once even when there is no request or the ticket
/// was superseded.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepServeClockRefreshInterrupts<Hardware: DeepDeadlineTimerHardware>(
  on cpu: Int, clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, rendezvous: borrowing DeepClockRefreshRendezvous,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockRefreshOutcome {
  let interruptTicket = mask()
  defer { restore(interruptTicket) }
  return deepServeClockRefresh(
    on: cpu, clock: clock, lane: &lane, hardware: &hardware, rendezvous: rendezvous,
    republishExternal: republishExternal)
}

/// Interrupt-safe target-CPU sleep-resume service. Masking begins before the
/// owed ticket is sampled and covers the comparator-epoch discard, lane and
/// external republication, architectural programming and acknowledgment, so a
/// comparator interrupt on the target CPU cannot split repair of the resumed
/// epoch. The exact token is restored once even when no request exists or the
/// ticket was superseded.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepServeClockResumeRefreshInterrupts<Hardware: DeepDeadlineTimerHardware>(
  on cpu: Int, clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, rendezvous: borrowing DeepClockRefreshRendezvous,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockRefreshOutcome {
  let interruptTicket = mask()
  defer { restore(interruptTicket) }
  return deepServeClockResumeRefresh(
    on: cpu, clock: clock, lane: &lane, hardware: &hardware, rendezvous: rendezvous,
    republishExternal: republishExternal)
}

/// Interrupt-safe UTC step composition. Publication of the step, every lane
/// publication repair and the comparator program are one masked operation;
/// rejection still restores the exact token exactly once.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepStepUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepStepUTCAndRefreshLane(
    to: utc, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: clockResource,
    republishExternal: republishExternal)
}

/// Interrupt-safe UTC slew composition with the same masking contract as
/// `deepStepUTCAndRefreshLaneInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSlewUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepSlewUTCAndRefreshLane(
    by: ns, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: clockResource,
    republishExternal: republishExternal)
}

/// Interrupt-safe leap-smear composition with the same masking contract as
/// `deepStepUTCAndRefreshLaneInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepLeapUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepLeapUTCAndRefreshLane(
    leap, startingAtBoot: start, clock: &clock, lane: &lane,
    hardware: &hardware, authorizedBy: clockResource, republishExternal: republishExternal)
}

/// Interrupt-safe machine transition composition. Masking covers the counter
/// sample, clock publication, local lane refresh and delivery-acceptance
/// loop so a local comparator interrupt cannot split the transition and
/// reprogram from a partially observed lane state. Remote CPUs still perform
/// their own lane masking inside the refresh they acknowledge; their work is
/// asynchronous completion evidence, not part of this same-CPU critical
/// section. The exact token is restored once on every outcome.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepApplyAwakeClockTransitionMachineInterrupts<
  Hardware: DeepDeadlineTimerHardware
>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return unsafe deepApplyAwakeClockTransitionMachine(
    change, clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    republishExternal: republishExternal)
}

/// Interrupt-safe machine UTC step with the same masking contract as
/// `deepApplyAwakeClockTransitionMachineInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepStepUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineInterrupts(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    republishExternal: republishExternal, mask: mask, restore: restore)
}

/// Interrupt-safe machine UTC slew with the same masking contract as
/// `deepApplyAwakeClockTransitionMachineInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSlewUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineInterrupts(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    republishExternal: republishExternal, mask: mask, restore: restore)
}

/// Interrupt-safe machine leap-smear transition with the same masking
/// contract as `deepApplyAwakeClockTransitionMachineInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepLeapUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineInterrupts(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    republishExternal: republishExternal, mask: mask, restore: restore)
}

/// Interrupt-safe machine sleep-resume composition. Masking covers the
/// counter sample, resumed-clock publication, local comparator-epoch discard,
/// lane/external republication, architectural programming and the delivery-
/// acceptance loop. Remote CPUs perform their own masked service; their
/// completion is asynchronous evidence outside this same-CPU critical section.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepResumeClockAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return unsafe deepResumeClockAndRefreshMachine(
    sleptNS: sleptNS, clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: powerResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    republishExternal: republishExternal)
}

/// Interrupt-safe machine suspend composition. Masking covers the counter
/// sample, suspend publication, local comparator disarm and delivery acceptance
/// loop so a comparator interrupt on the initiating CPU cannot split the point
/// of no return. Remote CPUs mask their own ticket/disarm/acknowledgment
/// critical sections; their completion is asynchronous evidence outside this
/// same-CPU section. The exact token is restored once on every outcome.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSuspendClockAndDisarmMachineInterrupts<
  Hardware: DeepDeadlineTimerHardware
>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockSuspend {
  let ticket = mask()
  defer { restore(ticket) }
  return unsafe deepSuspendClockAndDisarmMachine(
    clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: powerResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick)
}

/// Interrupt-safe target-CPU suspend service. Masking begins before the owed
/// ticket is sampled and covers the comparator disarm and acknowledgment, so a
/// comparator interrupt on the target cannot consume or reinterpret the
/// one-shot state in the middle of the service. The exact token is restored
/// once even when no request exists or the ticket was superseded.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepServeClockSuspendInterrupts<Hardware: DeepDeadlineTimerHardware>(
  on cpu: Int, lane: inout DeepTimerLane, hardware: inout Hardware,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockSuspendOutcome {
  let interruptTicket = mask()
  defer { restore(interruptTicket) }
  return deepServeClockSuspend(
    on: cpu, lane: &lane, hardware: &hardware, rendezvous: rendezvous)
}

/// Interrupt-safe suspend composition. The clock publication and comparator
/// disarm cannot be split by a comparator interrupt on the CPU going to
/// sleep; the exact token is restored even when power authorization fails.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSuspendClockAndLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepSleepClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepSuspendClockAndLane(
    clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: powerResource)
}

/// Interrupt-safe resume composition. The resumed clock publication, old
/// comparator-epoch discard, lane republication and new architectural program
/// are one masked critical section whose exact token is always restored.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepResumeClockAndLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepSleepClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepResumeClockAndLane(
    sleptNS: sleptNS, clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: powerResource, republishExternal: republishExternal)
}


@available(macOS 15, *)
private func deepMachineClockTransitionFromEpochStart(
  _ result: DeepClockEpochRefreshStart, local: DeepLaneClockRefresh?,
  localSnapshotUnavailable: Bool
) -> DeepMachineClockTransition {
  switch result {
  case .admissionMailboxMismatch: return .admissionMailboxMismatch
  case .initiatingCPUUnproven: return .initiatingCPUUnproven
  case .initiatingCPUUnavailable: return .initiatingCPUUnavailable
  case .started(let start):
    switch start {
    case .rejected: return .rejected
    case .invalid: return .invalid
    case .busy: return .busy
    case .failed:
      if localSnapshotUnavailable { return .snapshotUnavailable }
      return .failed(local: local)
    case .complete(let ticket):
      guard let local else { return .failed(local: nil) }
      return .complete(ticket: ticket, local: local)
    case .pending(let ticket):
      guard let local else { return .failed(local: nil) }
      return .pending(ticket: ticket, local: local)
    }
  }
}

/// Apply an awake clock transition to exactly the admitted CPUs currently
/// participating in the current machine clock epoch. The admission table, not
/// a parallel caller list, is the target evidence: unmeasured, refused and
/// foreign-epoch CPUs cannot be asked to repair a lane against a clock they do
/// not share, while withheld CPUs cannot execute that repair until their
/// catch-up readmission. The initiating CPU must itself be a participating
/// admitted CPU because its lane evidence is part of the result.
/// Admission/mailbox mismatch, an unproven initiator and a withheld initiator
/// are pre-publication outcomes and mutate neither the clock nor a mailbox.
///
/// The local refresh and remote delivery ordering are the ordinary
/// publication-first rendezvous contract; this composition adds only the
/// ownership of target capture. `kick` remains delivery acceptance evidence,
/// never remote completion evidence.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepApplyAwakeClockTransitionMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  let counter = hardware.readCounter()
  var local: DeepLaneClockRefresh?
  var localSnapshotUnavailable = false
  let start = unsafe rendezvous.beginClockEpochRefreshAfterPublication(
    admission: admission, initiatingCpu: initiatingCpu,
    publish: {
      clock.update(change, counter: counter, authorizedBy: clockResource)
    },
    refreshLocal: { _ in
      guard let refresh = deepRefreshLaneAfterClockPublication(
        clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
      else {
        localSnapshotUnavailable = true
        return false
      }
      local = refresh
      return true
    },
    kick: kick)
  return deepMachineClockTransitionFromEpochStart(
    start, local: local, localSnapshotUnavailable: localSnapshotUnavailable)
}

/// Machine epoch-owned UTC step form of
/// `deepApplyAwakeClockTransitionMachineEpoch`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepStepUTCAndRefreshMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineEpoch(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, kick: kick, republishExternal: republishExternal)
}

/// Machine epoch-owned UTC slew form of
/// `deepApplyAwakeClockTransitionMachineEpoch`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSlewUTCAndRefreshMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineEpoch(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, kick: kick, republishExternal: republishExternal)
}

/// Machine epoch-owned leap-smear form of
/// `deepApplyAwakeClockTransitionMachineEpoch`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepLeapUTCAndRefreshMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineEpoch(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, kick: kick, republishExternal: republishExternal)
}

/// Publish one sleep resume to exactly the admitted CPUs currently
/// participating in machine clock refresh. Resuming is the end of that
/// counter epoch as hardware evidence, but membership in the pre-sleep
/// machine is still the exact membership evidence from which participation
/// is selected; withheld offline CPUs have no comparator program to discard
/// and rejoin only through catch-up refresh. Admission/mailbox mismatch, an
/// unproven initiator and a withheld initiator are pre-publication outcomes.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepResumeClockAndRefreshMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true }
) -> DeepMachineClockTransition {
  let counter = hardware.readCounter()
  var local: DeepLaneClockRefresh?
  var localSnapshotUnavailable = false
  let start = unsafe rendezvous.beginClockEpochRefreshAfterPublication(
    admission: admission, initiatingCpu: initiatingCpu,
    publish: {
      clock.resume(counter: counter, sleptNS: sleptNS, authorizedBy: powerResource)
    },
    refreshLocal: { _ in
      lane.noteComparatorHardwareLost()
      guard let refresh = deepRefreshLaneAfterClockPublication(
        clock: clock, lane: &lane, hardware: &hardware, republishExternal: republishExternal)
      else {
        localSnapshotUnavailable = true
        return false
      }
      local = refresh
      return true
    },
    kick: kick)
  return deepMachineClockTransitionFromEpochStart(
    start, local: local, localSnapshotUnavailable: localSnapshotUnavailable)
}

/// Publish committed system sleep and disarm exactly the comparators of the
/// admitted CPUs currently participating in machine clock refresh. Withheld
/// offline CPUs are already outside timer-comparator execution and rejoin
/// after resume only through the catch-up lane repair. This is the
/// irreversible rendezvous form: a refused delivery leaves the one exact
/// generation active and retriable rather than inventing a second suspend
/// publication.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSuspendClockAndDisarmMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool
) -> DeepMachineClockSuspend {
  let counter = hardware.readCounter()
  var localDisarmed = false
  let start = unsafe rendezvous.beginIrreversibleClockEpochRefreshAfterPublication(
    admission: admission, initiatingCpu: initiatingCpu,
    publish: {
      clock.suspend(counter: counter, authorizedBy: powerResource)
    },
    refreshLocal: { _ in
      localDisarmed = lane.disarmComparator(hardware: &hardware)
    },
    kick: kick)
  switch start {
  case .admissionMailboxMismatch: return .admissionMailboxMismatch
  case .initiatingCPUUnproven: return .initiatingCPUUnproven
  case .initiatingCPUUnavailable: return .initiatingCPUUnavailable
  case .started(let inner):
    switch inner {
    case .rejected: return .rejected
    case .invalid: return .invalid
    case .busy: return .busy
    case .exhausted: return .exhausted
    case .deliveryRefused(ticket: let ticket, cpu: let cpu):
      return .deliveryRefused(ticket: ticket, cpu: cpu, localDisarmed: localDisarmed)
    case .complete(let ticket):
      return .complete(ticket: ticket, localDisarmed: localDisarmed)
    case .pending(let ticket):
      return .pending(ticket: ticket, localDisarmed: localDisarmed)
    }
  }
}

/// Interrupt-safe form of `deepApplyAwakeClockTransitionMachineEpoch`. The
/// exact token is restored once on every outcome; masking covers counter
/// sampling, publication, local lane repair and delivery acceptance.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepApplyAwakeClockTransitionMachineEpochInterrupts<
  Hardware: DeepDeadlineTimerHardware
>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return unsafe deepApplyAwakeClockTransitionMachineEpoch(
    change, clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, kick: kick, republishExternal: republishExternal)
}

/// Interrupt-safe machine epoch-owned UTC step.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepStepUTCAndRefreshMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineEpochInterrupts(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, kick: kick, republishExternal: republishExternal,
    mask: mask, restore: restore)
}

/// Interrupt-safe machine epoch-owned UTC slew.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSlewUTCAndRefreshMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineEpochInterrupts(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, kick: kick, republishExternal: republishExternal,
    mask: mask, restore: restore)
}

/// Interrupt-safe machine epoch-owned leap-smear transition.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepLeapUTCAndRefreshMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineEpochInterrupts(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, kick: kick, republishExternal: republishExternal,
    mask: mask, restore: restore)
}

/// Interrupt-safe machine epoch-owned sleep resume.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepResumeClockAndRefreshMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  republishExternal: DeepClockRefreshRepublish = { _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return unsafe deepResumeClockAndRefreshMachineEpoch(
    sleptNS: sleptNS, clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: powerResource, admission: admission, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, kick: kick, republishExternal: republishExternal)
}

/// Interrupt-safe machine epoch-owned suspend composition.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSuspendClockAndDisarmMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  admission: borrowing DeepMachineClockAdmission,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int,
  kick: (Int, UInt64) -> Bool,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockSuspend {
  let ticket = mask()
  defer { restore(ticket) }
  return unsafe deepSuspendClockAndDisarmMachineEpoch(
    clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: powerResource,
    admission: admission, rendezvous: rendezvous, initiatingCpu: initiatingCpu, kick: kick)
}
