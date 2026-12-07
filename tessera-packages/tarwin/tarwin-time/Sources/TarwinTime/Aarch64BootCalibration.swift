// aarch64 counter-frequency evidence of section 17.1. CNTFRQ_EL0 is the
// architectural exact frequency report, while CNTVOFF_EL2 decides whether
// the virtual counter a process reads is the same clock as the physical
// counter the host kernel calibrates and programs. The two pieces of
// evidence are therefore one boot composition rather than independent caller
// chores.

/// A calibrated aarch64 counter together with the per-CPU proof that its
/// virtual-counter view is the same clock. The proof is carried beside the
/// frequency evidence because it is not optional composition metadata: a
/// kernel that publishes counter-based time to processes through CNTVCT_EL0
/// has no evidence that kernel and user views agree without it.
public struct Aarch64CounterCalibration: Equatable, Sendable {
  public let counter: CalibratedCounter
  public let virtualCounter: ArmVirtualCounterProof

  @_semantics("tarwin.context.any")
  public init(counter: CalibratedCounter, virtualCounter: ArmVirtualCounterProof) {
    self.counter = counter
    self.virtualCounter = virtualCounter
  }
}

/// Why aarch64 frequency evidence, virtual-counter equality and calibration
/// did not produce a calibrated counter.
public enum Aarch64CounterCalibrationFailure: Error, Equatable, Sendable {
  /// CNTFRQ_EL0 could not be read or read as zero. Zero is not a frequency
  /// a clock can use and is architectural absence of usable evidence here.
  case frequencyUnavailable
  /// The zero virtual-offset proof for the named CPU could not be established.
  case virtualCounter(ArmVirtualCounterProofFailure)
  /// The exact frequency report and optional second reference did not calibrate.
  case calibration(CalibrationFailure)
}

/// The complete aarch64 boot frequency composition of section 17.1: read
/// the architectural frequency register, establish exact zero-offset
/// evidence on the CPU whose clock is being initialized, then corroborate
/// the exact report against `reference` where the platform has a second
/// reference.
///
/// The ordering is part of the evidence. `hardware` is never asked for a
/// counter sample before the virtual-offset proof exists, so an implementation
/// may safely read CNTVCT_EL0 as its calibration counter. The frequency read
/// itself is performed before the proof mutation because it is read-only
/// architectural input; a missing or zero frequency therefore cannot trigger
/// a needless offset write. After the proof, calibration and any later epoch
/// sample are serialized on the same CPU by the caller exactly as every other
/// boot clock operation is.
///
/// `readFrequency`, `readOffset` and `writeZeroOffset` are privileged
/// architecture-port operations executed on the current CPU. They include
/// every barrier the architecture requires. `currentCPU` is placement
/// evidence, not a convenience label: a proof made on the wrong CPU is
/// refused before the token can exist. This composition does not select the
/// physical or virtual deadline timer; it proves the counter views are one
/// clock so that either admitted timer ownership remains meaningful.
@_semantics("tarwin.context.any")
public func calibrateAarch64Counter<Hardware: CalibrationHardware & ~Copyable>(
  cpu: UInt64,
  currentCPU: () -> UInt64?,
  readFrequency: () -> UInt64?,
  readOffset: () -> UInt64?,
  writeZeroOffset: () -> Bool,
  reference: ReferenceTimerDescription?,
  policy: CalibrationPolicy = CalibrationPolicy(),
  hardware: inout Hardware
) -> Result<Aarch64CounterCalibration, Aarch64CounterCalibrationFailure> {
  guard let frequency = readFrequency(), frequency != 0
  else { return .failure(.frequencyUnavailable) }

  let proof: ArmVirtualCounterProof
  switch establishArmVirtualCounterZeroOffset(
    cpu: cpu, currentCPU: currentCPU, readOffset: readOffset,
    writeZeroOffset: writeZeroOffset)
  {
  case .failure(let failure): return .failure(.virtualCounter(failure))
  case .success(let established): proof = established
  }

  switch calibrateCounter(
    report: .exact(frequency), reference: reference, policy: policy, hardware: &hardware)
  {
  case .failure(let failure): return .failure(.calibration(failure))
  case .success(let counter):
    return .success(Aarch64CounterCalibration(counter: counter, virtualCounter: proof))
  }
}
