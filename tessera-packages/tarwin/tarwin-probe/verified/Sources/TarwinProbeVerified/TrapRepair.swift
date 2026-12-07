import TarwinProbeEntries

/// The architecture frame operation required for native-probe trap recovery.
/// A trap frame conforming to this protocol applies exactly the recovery the
/// probe dispatcher proved: replace the interrupted program counter with the
/// trampoline landing pad, replace the architecture's first argument register
/// with the saved entry-state pointer, preserve the interrupted stack pointer
/// and interrupt state, and clear any forward-edge landing-pad expectation
/// belonging to the trapping instruction stream. The frame returns false
/// rather than partially applying recovery when its privilege or canonical
/// address validation refuses the repair.
///
/// This protocol is intentionally small. The probe package owns the security
/// invariant; `tarwin-arch-*` owns the register layout, canonical-address
/// rules and FRED/BTYPE/ELP state. Kernel composition joins them with a short
/// conformance extension instead of duplicating probe policy in three
/// architecture ports.
public protocol ProbeTrapFrameRepair: ~Copyable {
  /// Apply `recovery` to this kernel-origin frame. False means no repair is
  /// guaranteed and exception dispatch must continue down the fatal path.
  mutating func applyProbeTrapRecovery(_ recovery: ProbeTrapResume) -> Bool
}

/// The result of asking the probe architecture port to repair one trap frame.
public enum ProbeTrapRepairOutcome: Equatable, Sendable {
  /// The program counter is outside the image running on this CPU. The trap
  /// is not probe evidence and remains subject to copy fixup or panic policy.
  case notProbe
  /// The trap belonged to the current probe hit and the frame accepted the
  /// complete recovery mutation. That hit alone will return the failed word.
  case recovered
  /// The dispatcher proved the trap was a probe hit, but the architecture
  /// frame refused the repair. This is not a foreign trap: composition must
  /// treat it as fatal rather than skipping it as ordinary kernel text.
  case repairRefused
}

/// Apply an optional dispatcher recovery answer to an architecture frame.
/// This function is the complete ordering rule shared by every architecture:
/// dispatcher ownership is established first, architecture frame mutation is
/// attempted second, and a refused mutation remains distinguishable from a
/// foreign trap. It performs no scanning and its cost is independent of CPU,
/// hook, probe or attachment population.
public func applyProbeTrapRecovery<Frame: ProbeTrapFrameRepair & ~Copyable>(
  _ recovery: ProbeTrapResume?, to frame: inout Frame
) -> ProbeTrapRepairOutcome {
  guard let recovery else { return .notProbe }
  return frame.applyProbeTrapRecovery(recovery) ? .recovered : .repairRefused
}
