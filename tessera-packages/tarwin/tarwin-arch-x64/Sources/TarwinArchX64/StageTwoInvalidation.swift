/// INVEPT invalidation type. The EP4TA qualification of the single-context
/// form means exactly the EPTP of one guest root. The all-contexts form is
/// architectural broad evidence: it is required for EPTP-shape changes that
/// can alter the interpretation of cached translations and is the permitted
/// fallback when a machine implements INVEPT without the single-context
/// extent. INVVPID's separate guest-linear extent admission lives with the
/// cross-CPU guest-shootdown surface. Instruction encoding, serialization and
/// cross-core shootdown coordination are composition work.
public enum X64InveptType: UInt64, Equatable, Sendable {
  case singleContext = 1
  case allContexts = 2
}

/// A four-level EPTP in Tarwin's guest-root form. The low bits carry memory
/// type 6 (WB) in [2:0] and walk-length-minus-one 3 in [5:3]; accessed/dirty
/// tracking is not part of Tarwin's present EPTP shape. Bits at and above
/// the CPU's discovered physical width are zero and the root frame is nonzero
/// and 4096-aligned. `physicalBits` is CPUID.80000008H:EAX[7:0], never a
/// machine-type guess.
@_semantics("tarwin.context.any")
public func x64EPTPValid(_ eptp: UInt64, physicalBits: UInt8) -> Bool {
  guard physicalBits >= 32, physicalBits <= 52,
    eptp & 0xfff == 6 | (3 << 3), eptp != 0x1e,
    eptp >> UInt64(physicalBits) == 0
  else { return false }
  return true
}

/// INVEPT 128-bit descriptor: EPTP in the low qword, high qword zero. A
/// single-context descriptor names exactly the EP4TA qualification of one
/// guest root; the all-contexts descriptor is architecturally all zero.
@_semantics("tarwin.context.any")
public func x64InveptDescriptor(
  _ type: X64InveptType, eptp: UInt64, physicalBits: UInt8 = 52
) -> (low: UInt64, high: UInt64)? {
  switch type {
  case .singleContext:
    guard x64EPTPValid(eptp, physicalBits: physicalBits) else { return nil }
    return (eptp, 0)
  case .allContexts:
    return eptp == 0 ? (0, 0) : nil
  }
}
