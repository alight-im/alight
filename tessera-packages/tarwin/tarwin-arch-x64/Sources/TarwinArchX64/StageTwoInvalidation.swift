/// INVEPT invalidation type. The EP4TA qualification of the single-context
/// form means exactly the EPTP of one guest root; the all-contexts form is
/// never justified for a one-VM extent retirement. INVVPID belongs to
/// stage-1-in-guest state, not guest-physical translation, and is outside
/// this surface. Instruction encoding, serialization and cross-core
/// shootdown coordination are composition work.
public enum X64InveptType: UInt64, Equatable, Sendable {
  case singleContext = 1
  case allContexts = 2
}

/// INVEPT 128-bit descriptor: EPTP in the low qword, high qword zero. The
/// EPTP low bits carry memory type 6 (WB) in [2:0] and walk-length-minus-one
/// 3 in [5:3] for the four-level guest radix walk; the root must be
/// 4096-aligned in bits [51:12].
@_semantics("tarwin.context.any")
public func x64InveptDescriptor(
  _ type: X64InveptType, eptp: UInt64
) -> (low: UInt64, high: UInt64)? {
  switch type {
  case .singleContext:
    guard eptp & 7 == 6, (eptp >> 3) & 7 == 3, eptp & 0xfff == 6 | (3 << 3),
      eptp < (UInt64(1) << 52), eptp != 0x1e
    else { return nil }
    return (eptp, 0)
  case .allContexts:
    return eptp == 0 ? (0, 0) : nil
  }
}
