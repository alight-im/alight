// Section 23.7 guest-side paravirtual waiting policy. TS-197 supplies exact
// hint operands and invocation; this file is the small policy primitive lock
// and scheduler code composes when deciding whether another architectural
// spin is still useful. The policy never owns the lock, never halts the CPU
// itself and never retries a hypercall: it turns machine-shape, lane-owned
// holder preemption evidence and detected hypervisor evidence into one
// explicit next action.
//
// The ordering is deliberate:
//   1. machine-shape corruption is explicit before any feature is consulted;
//   2. a preempted holder yields immediately because spinning cannot make it
//      run;
//   3. an exhausted spin budget halts only when the host proved the matching
//      kick wake facility;
//   4. every other case is the caller's ordinary architectural fallback.
//
// The policy is allocation-free and constant-time in machine size, spin count
// and wait history.

/// The next waiting action selected for a contended lock or scheduler wait.
/// `.spin` means continue the ordinary architectural fallback, not that the
/// caller may spin forever; the caller's own bounded blocking policy remains
/// authoritative. `.halt` means enter the paravirtual halt path whose wake is
/// the already-proven kick facility.
public enum ParavirtualSpinStep: Equatable, Sendable {
  case spin
  case yield(cpu: UInt64)
  case halt
  /// Scheduler or lock ownership evidence named a CPU outside the admitted
  /// machine shape. This is corruption evidence and never becomes a hint.
  case invalidCPU
}

/// Lane-validated ownership evidence for one contended wait. `cpu` is the
/// owner named by the lock or scheduler. `stealEvidence` is that same CPU's
/// latest consistent host sample, or nil when the sample was unavailable at
/// this decision boundary. Construction refuses cross-CPU evidence, so the
/// policy never has to guess whether a preemption bit belongs to the owner.
public struct ParavirtualSpinOwner: Equatable, Sendable {
  public let cpu: UInt64
  public let stealEvidence: ParavirtualStealEvidence?

  /// Bind owner identity to optional steal evidence. A torn or missing sample
  /// is represented by nil evidence, not by reusing an older sample; evidence
  /// for another CPU is ownership corruption and produces no value.
  @_semantics("tarwin.context.any")
  public init?(cpu: UInt64, stealEvidence: ParavirtualStealEvidence?) {
    if let stealEvidence, stealEvidence.cpu != cpu { return nil }
    self.cpu = cpu
    self.stealEvidence = stealEvidence
  }
}

public enum ParavirtualSpinPolicy {
  /// Choose one waiting action. `spins` is the number of architectural spins
  /// already spent and `budget` the caller's ordinary spin budget. `holder`
  /// is the lane-validated ownership record of the virtual CPU currently
  /// owning the contended word when ownership evidence knows it. Because the
  /// evidence carries the lane CPU and tri-state preemption meaning, only
  /// positive `.preempted` evidence can yield: Arm's `.unknown` is never
  /// flattened into either running or preempted, and a cross-CPU sample
  /// cannot be represented as evidence for the owner.
  ///
  /// A nil hypervisor means bare metal or no detection evidence, so the
  /// result is always the ordinary fallback. Positive evidence is consulted
  /// only after the target has been proven inside `cpuCount`; therefore an
  /// invalid owner cannot accidentally invoke even a correctly detected
  /// hypervisor facility.
  @_semantics("tarwin.context.any")
  public static func step(
    spins: UInt32, budget: UInt32, holder: ParavirtualSpinOwner?,
    cpuCount: UInt64, hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualSpinStep {
    guard cpuCount != 0 else { return .invalidCPU }
    if let holder {
      guard holder.cpu < cpuCount else { return .invalidCPU }
      if holder.stealEvidence?.preemption == .preempted, hypervisor?.yield == true {
        return .yield(cpu: holder.cpu)
      }
    }
    if spins >= budget, hypervisor?.kick == true {
      return .halt
    }
    return .spin
  }

  /// Encode the yield half of a selected step through the architecture's
  /// directed-hint contract. This convenience keeps the target validation in
  /// one place for callers that do not otherwise hold hint machinery; `.spin`,
  /// `.halt` and `.invalidCPU` produce no hypercall because none is part of
  /// their action.
  @_semantics("tarwin.context.any")
  public static func yieldEncoding(
    _ step: ParavirtualSpinStep, architecture: ParavirtualHintArchitecture,
    cpuCount: UInt64, hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualHintAvailability {
    guard case .yield(let cpu) = step else { return .unavailable }
    return ParavirtualHints.encoding(
      .yield, architecture: architecture, cpu: cpu, cpuCount: cpuCount,
      hypervisor: hypervisor)
  }
}
