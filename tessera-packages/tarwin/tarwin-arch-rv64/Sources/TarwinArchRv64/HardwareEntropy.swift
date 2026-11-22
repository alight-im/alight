/// Zkr hardware-entropy CSR decoding. The `seed` CSR is a 32-bit architectural
/// value zero-extended into XLEN: OPST in bits 31...30, reserved/custom bits
/// 29...16, and sixteen entropy bits when OPST is ES16. The architecture port
/// preserves BIST/WAIT/DEAD as distinct machine evidence; none of them may be
/// collapsed into a random word or a generic failure.
public enum RvHardwareEntropyRead: Equatable, Sendable {
  case builtInSelfTest
  case waiting
  case entropy(UInt16)
  case dead
  case malformed(UInt64)
}

@_semantics("tarwin.context.any")
public func rvHardwareEntropyRead(_ raw: UInt64) -> RvHardwareEntropyRead {
  guard raw & 0xffff_ffff_0000_0000 == 0 else { return .malformed(raw) }
  let opst = (raw >> 30) & 3
  let entropy = raw & 0xffff
  guard opst == 2 || entropy == 0 else { return .malformed(raw) }
  switch opst {
  case 0: return .builtInSelfTest
  case 1: return .waiting
  case 2: return .entropy(UInt16(entropy))
  default: return .dead
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_seed_csr") private func readSeedCSR() -> UInt64

  /// Perform exactly one Zkr seed-CSR poll and decode its architectural
  /// status. Retrying WAIT, deciding whether BIST may complete, or treating
  /// DEAD as terminal platform evidence are caller policy; hiding a loop here
  /// could make entropy collection an unbounded interrupt-disabled section.
  /// Use requires machine-wide Zkr evidence plus the platform's supervisor
  /// access delegation.
  @_semantics("tarwin.context.any")
  public func rv64HardwareEntropySample() -> RvHardwareEntropyRead {
    rvHardwareEntropyRead(readSeedCSR())
  }
#endif
