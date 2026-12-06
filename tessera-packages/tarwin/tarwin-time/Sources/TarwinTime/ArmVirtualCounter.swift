/// Proof that one aarch64 CPU's virtual counter is the machine counter for
/// the kernel clock epoch. The architecture defines the virtual count as the
/// physical count minus that CPU's virtual-offset register. The two counters
/// are therefore the same clock exactly when the offset is zero; measuring a
/// pair of counter samples can never prove exact equality because the reads
/// are sequential. The register state is the proof.
///
/// The privileged read and write operations remain architecture-port work and
/// are supplied as closures. This composition owns the ordering and evidence:
/// prove execution on the named CPU, read the offset before any mutation,
/// zero it only while booting that CPU's clock epoch, and require an exact
/// zero readback before the proof token can exist. The caller performs the
/// whole proof with migration and independent offset-register mutation
/// excluded, normally during serialized CPU boot. The token is meaningful
/// only while the kernel keeps exclusive control of the offset register and
/// the virtual-timer lane remains on the same CPU.
public struct ArmVirtualCounterProof: Equatable, Sendable {
  /// Scheduler/architecture CPU identity whose offset was proven zero.
  public let cpu: UInt64

  fileprivate init(cpu: UInt64) { self.cpu = cpu }
}

/// Why zero virtual-counter offset could not be proven.
public enum ArmVirtualCounterProofFailure: Error, Equatable, Sendable {
  /// The port could not establish which CPU executed the proof.
  case cpuUnavailable
  /// The proof ran on a CPU other than the one the token would name.
  case wrongCPU(expected: UInt64, actual: UInt64)
  /// The privileged offset read did not produce a value.
  case offsetUnavailable
  /// The offset was already nonzero and the proof-only form was used.
  case nonzeroOffset(UInt64)
  /// The privileged zero write was refused or trapped.
  case zeroingRefused
  /// The write returned success but exact zero readback did not prove it.
  /// Nil means the readback itself was unavailable.
  case zeroingUnproven(UInt64?)
}

@_semantics("tarwin.context.any")
private func armVirtualProofPreflight(
  cpu: UInt64, currentCPU: () -> UInt64?
) -> ArmVirtualCounterProofFailure? {
  guard let actual = currentCPU() else { return .cpuUnavailable }
  return actual == cpu ? nil : .wrongCPU(expected: cpu, actual: actual)
}

/// Prove without mutation that `cpu`'s virtual-offset register is zero.
/// Use this only for a CPU whose boot or firmware contract already
/// establishes the zero state. `readOffset` must read that CPU's privileged
/// virtual-offset register, never infer the offset from counter samples.
@_semantics("tarwin.context.any")
public func proveArmVirtualCounterZeroOffset(
  cpu: UInt64, currentCPU: () -> UInt64?, readOffset: () -> UInt64?
) -> Result<ArmVirtualCounterProof, ArmVirtualCounterProofFailure> {
  if let failure = armVirtualProofPreflight(cpu: cpu, currentCPU: currentCPU) {
    return .failure(failure)
  }
  guard let offset = readOffset() else { return .failure(.offsetUnavailable) }
  guard offset == 0 else { return .failure(.nonzeroOffset(offset)) }
  return .success(ArmVirtualCounterProof(cpu: cpu))
}

/// Establish the zero-offset clock epoch on `cpu`, writing zero when boot
/// state has not already done so. This operation is for CPU clock
/// initialization before the counter is published or virtual deadlines are
/// armed. Zeroing a nonzero offset can move the virtual counter, so it is
/// not a repair to perform after timers or readers already use that counter.
///
/// A successful write is not evidence by itself: the exact privileged
/// readback must also be zero. The port's write closure includes every
/// architectural synchronization barrier needed before that readback or the
/// first counter use. Any refusal leaves no token, and the caller must select
/// the physical-counter clocksource or refuse CPU admission.
@_semantics("tarwin.context.any")
public func establishArmVirtualCounterZeroOffset(
  cpu: UInt64, currentCPU: () -> UInt64?, readOffset: () -> UInt64?,
  writeZeroOffset: () -> Bool
) -> Result<ArmVirtualCounterProof, ArmVirtualCounterProofFailure> {
  if let failure = armVirtualProofPreflight(cpu: cpu, currentCPU: currentCPU) {
    return .failure(failure)
  }
  guard let initial = readOffset() else { return .failure(.offsetUnavailable) }
  if initial != 0 {
    guard writeZeroOffset() else { return .failure(.zeroingRefused) }
    guard let readback = readOffset() else { return .failure(.zeroingUnproven(nil)) }
    guard readback == 0 else { return .failure(.zeroingUnproven(readback)) }
  }
  return .success(ArmVirtualCounterProof(cpu: cpu))
}
