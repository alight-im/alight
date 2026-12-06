/// Proof that one rv64 hart's Sstc supervisor comparator is architecturally
/// present and writable for the kernel clock epoch. Firmware extension
/// advertisements are admission input, not evidence of the live CSR: M-mode
/// can withhold S-mode time comparison, entry code can run on the wrong hart,
/// and a WARL implementation can drop bits a deadline later depends on. The
/// exact comparator register state is the evidence.
///
/// The privileged access operations remain architecture-port work and are
/// supplied as closures. This composition owns the probe ordering: prove
/// execution on the named hart, read the initial compare word, write its
/// bitwise complement, require exact readback, restore the initial word and
/// require exact readback again. The complement is always a different full
/// 64-bit word, so a successful probe exercises every bit rather than only a
/// implementation-defined subset.
///
/// The proof is a clock-epoch boot operation. The caller performs it on the
/// hart with migration excluded, the supervisor timer interrupt masked and no
/// deadline relying on the comparator; the probe transiently replaces the
/// compare word and must never run after the comparator is published. A
/// failure yields no token. Once a probe write has succeeded, a failed probe
/// readback can leave that replacement word in the CSR; the evidence is
/// already invalid, so the caller refuses and parks that hart before timer
/// interrupts can be unmasked. If restoration itself fails the hart's
/// comparator state is likewise uncertain rather than masked.
public struct RvSstcCapabilityProof: Equatable, Sendable {
  /// Hart identity whose comparator passed the exact write/readback probe.
  public let hart: UInt64

  fileprivate init(hart: UInt64) { self.hart = hart }
}

/// Why Sstc capability could not be proven.
public enum RvSstcCapabilityFailure: Error, Equatable, Sendable {
  /// The port could not establish which hart executed the proof.
  case hartUnavailable
  /// The proof ran on a hart other than the one the token would name.
  case wrongHart(expected: UInt64, actual: UInt64)
  /// The initial privileged compare read did not produce a value.
  case compareUnavailable
  /// The privileged probe write was refused or trapped.
  case probeWriteRefused
  /// The probe write did not read back as the exact word written. Nil means
  /// the readback itself was unavailable.
  case probeUnproven(expected: UInt64, actual: UInt64?)
  /// The write restoring the original compare word was refused or trapped.
  case restoreWriteRefused
  /// Restoration did not read back as the exact initial compare word. Nil
  /// means the readback itself was unavailable.
  case restoreUnproven(expected: UInt64, actual: UInt64?)
}

/// Prove the live Sstc comparator on `hart` without trusting firmware's
/// extension list. `readCompare` must read `stimecmp` on the executing hart;
/// `writeCompare` must write the complete rv64 compare word in one CSR write
/// and report whether that privileged operation completed. Both closures
/// include any architecture-required trap evidence or synchronization in the
/// port boundary.
///
/// Exactly one initial read precedes mutation. A successful probe performs
/// one complement write and readback followed by one restore write and
/// readback. No token exists unless both exact readbacks succeed.
@_semantics("tarwin.context.any")
public func proveRvSstcCapability(
  hart: UInt64, currentHart: () -> UInt64?,
  readCompare: () -> UInt64?, writeCompare: (UInt64) -> Bool
) -> Result<RvSstcCapabilityProof, RvSstcCapabilityFailure> {
  guard let actual = currentHart() else { return .failure(.hartUnavailable) }
  guard actual == hart else {
    return .failure(.wrongHart(expected: hart, actual: actual))
  }
  guard let original = readCompare() else { return .failure(.compareUnavailable) }
  let probe = ~original
  guard writeCompare(probe) else { return .failure(.probeWriteRefused) }
  guard let probeReadback = readCompare() else {
    return .failure(.probeUnproven(expected: probe, actual: nil))
  }
  guard probeReadback == probe else {
    return .failure(.probeUnproven(expected: probe, actual: probeReadback))
  }
  guard writeCompare(original) else { return .failure(.restoreWriteRefused) }
  guard let restored = readCompare() else {
    return .failure(.restoreUnproven(expected: original, actual: nil))
  }
  guard restored == original else {
    return .failure(.restoreUnproven(expected: original, actual: restored))
  }
  return .success(RvSstcCapabilityProof(hart: hart))
}
