/// Validate one machine-wide ASID width. aarch64 implements either eight or
/// sixteen ASID bits, reported by ID_AA64MMFR0_EL1.ASIDBits; no other width is
/// architecturally valid for Tarwin's EL2&0 stage-one translation regime.
@_semantics("tarwin.context.any")
public func armASIDWidthValid(_ bits: UInt8) -> Bool {
  bits == 8 || bits == 16
}

/// Whether `asid` is representable in the machine-wide width. ASID zero is a
/// valid allocation: in the VHE host regime the kernel upper-half root has no
/// ASID, so zero is not reserved for kernel translations.
@_semantics("tarwin.context.any")
public func armASIDValid(_ asid: UInt16, bits: UInt8) -> Bool {
  armASIDWidthValid(bits) && UInt32(asid) < (UInt32(1) << bits)
}

/// Construct the exact TTBR0_EL2 value for one finished user root and ASID.
/// Bits [63:48] carry the ASID and bits [47:14] the 16 KiB-aligned root. CnP
/// remains zero because use of common-not-private translation entries requires
/// separate machine-wide feature evidence and shootdown policy.
@_semantics("tarwin.context.any")
public func armUserRootTTBR0Value(
  physicalRoot: UInt64, asid: UInt16, asidBits: UInt8
) -> UInt64? {
  guard physicalRoot != 0, physicalRoot & 16383 == 0, physicalRoot < UInt64(1) << 48,
    armASIDValid(asid, bits: asidBits)
  else { return nil }
  return physicalRoot | UInt64(asid) << 48
}

/// Construct the TTBR0_EL2 value for a type-proven finished root.
@_semantics("tarwin.context.any")
public func armUserRootTTBR0Value(
  _ root: borrowing ArmFinishedUserRoot, asid: UInt16, asidBits: UInt8
) -> UInt64? {
  armUserRootTTBR0Value(physicalRoot: root.physical, asid: asid, asidBits: asidBits)
}
