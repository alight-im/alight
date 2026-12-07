// Exact completion evidence for the startup self-check coverage a validated
// boot policy owes. A checklist by itself can be dropped by a composition;
// this fixed-bitset tracker makes omission, foreign evidence and duplicate
// completion observable before the kernel treats startup validation as done.

/// Why one startup self-check completion cannot be recorded.
public enum KernelStartupSelfCheckRecordingRejection: UInt8, Equatable, Sendable, Error {
  /// The completed domain/pass pair is not owed by the authenticated policy.
  /// Recording it anyway would let unrelated work masquerade as required
  /// startup evidence.
  case notOwed = 0
  /// The exact obligation was already recorded. Startup checks are terminal
  /// evidence rather than retryable jobs, so duplicate completion means the
  /// composition's checklist wiring is corrupt.
  case duplicate = 1
}

/// Mutable fixed-capacity completion evidence for one self-check plan.
///
/// The tracker uses one bit per canonical checklist entry. It allocates no
/// storage and performs only fixed-count scans, so it is suitable for early
/// boot compositions that cannot heap-allocate while proving heap, memory,
/// scheduler and object readiness.
public struct KernelStartupSelfCheckCompletion: Equatable, Sendable {
  /// The authenticated coverage being completed.
  public let plan: KernelStartupSelfCheckPlan
  private var recordedMask: UInt8

  /// Start with no obligation complete. The plan itself is immutable evidence;
  /// only completion of its exact entries mutates.
  public init(plan: KernelStartupSelfCheckPlan) {
    self.plan = plan
    self.recordedMask = 0
  }

  private var owedMask: UInt8 {
    var mask: UInt8 = 0
    for index in 0..<plan.count { mask |= UInt8(1) << index }
    return mask
  }

  /// Record completion of one already composed obligation. The whole-step
  /// form is preferred at checklist-driven call sites because it cannot
  /// transpose the domain and pass of two different entries.
  public mutating func record(
    _ step: KernelStartupSelfCheckStep
  ) -> Result<Void, KernelStartupSelfCheckRecordingRejection> {
    record(domain: step.domain, pass: step.pass)
  }

  /// Record completion of one exact obligation. Returns `.failure` without
  /// mutating the tracker when the obligation is foreign or duplicated.
  public mutating func record(
    domain: KernelStartupSelfCheckDomain, pass: KernelStartupSelfCheckPass
  ) -> Result<Void, KernelStartupSelfCheckRecordingRejection> {
    for index in 0..<plan.count {
      let step = plan.steps[index]
      guard step.domain == domain, step.pass == pass else { continue }
      let bit = UInt8(1) << index
      guard recordedMask & bit == 0 else { return .failure(.duplicate) }
      recordedMask |= bit
      return .success(())
    }
    return .failure(.notOwed)
  }

  /// Number of owed obligations already recorded. Foreign and duplicate
  /// completions cannot inflate this count because they are rejected before
  /// mutation.
  public var completedCount: Int {
    (recordedMask & owedMask).nonzeroBitCount
  }

  /// Number of owed obligations not yet recorded.
  public var missingCount: Int { plan.count - completedCount }

  /// Whether every obligation of the authenticated plan has been recorded
  /// exactly once. Recording APIs make extra evidence impossible, so equality
  /// with the owed mask is complete proof rather than a heuristic threshold.
  public var complete: Bool { (recordedMask & owedMask) == owedMask }

  /// Enumerate missing obligations in the plan's canonical evidence order.
  /// `index` is an index into the missing sequence, not the underlying plan;
  /// nil means there is no such missing obligation. This checked form lets a
  /// composition report or terminally diagnose exact omissions without
  /// exposing padding or mutable bitset internals.
  public func missing(at index: Int) -> KernelStartupSelfCheckStep? {
    guard index >= 0 else { return nil }
    var missingIndex = 0
    for stepIndex in 0..<plan.count {
      let bit = UInt8(1) << stepIndex
      guard recordedMask & bit == 0 else { continue }
      if missingIndex == index { return plan.steps[stepIndex] }
      missingIndex += 1
    }
    return nil
  }

  /// Whether one already composed obligation has been recorded.
  public func recorded(_ step: KernelStartupSelfCheckStep) -> Bool {
    recorded(domain: step.domain, pass: step.pass)
  }

  /// Whether one exact obligation has been recorded. Unowed obligations are
  /// always false even if their domain is part of the plan under another pass.
  public func recorded(
    domain: KernelStartupSelfCheckDomain, pass: KernelStartupSelfCheckPass
  ) -> Bool {
    for index in 0..<plan.count {
      let step = plan.steps[index]
      guard step.domain == domain, step.pass == pass else { continue }
      return recordedMask & (UInt8(1) << index) != 0
    }
    return false
  }
}
