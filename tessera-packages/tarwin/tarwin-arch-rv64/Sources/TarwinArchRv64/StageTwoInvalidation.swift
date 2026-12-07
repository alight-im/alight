/// The widest VMID field of the rv64 G-stage translation modes Tarwin
/// composes. Sv39x4, Sv48x4 and Sv57x4 have VMIDMAX = 14. A nonzero value
/// outside that field is reserved input, not a VM alias admission may ignore.
@_semantics("tarwin.context.any")
public func rvGuestVMIDValid(_ vmid: UInt16) -> Bool {
  vmid < 16_384
}

/// HFENCE.GVMA operands for one translated x4 guest-physical stage. A nonzero
/// architectural rs1 value is the guest-physical address shifted right by
/// two bits, the encoding that carries the x4 modes' wider addresses in one
/// register. `gpa` zero is the all-guest-address form rather than page zero:
/// the architecture selects that form by register number x0, so page zero
/// has no single-page HFENCE.GVMA representation. `vmid` zero is likewise
/// every VMID. The assembly primitive chooses the x0 forms from these zero
/// values; a general register that merely contains zero would instead name
/// page zero or VMID zero. `mode` is architectural evidence, not formatting:
/// Sv39x4, Sv48x4 and Sv57x4 admit different nonzero address widths, while
/// Bare has no G-stage walker to invalidate. Fence ordering and cross-hart
/// shootdown coordination are composition work, never implied by constructing operands.
@_semantics("tarwin.context.any")
public func rvHfenceGvmaOperands(
  gpa: UInt64,
  vmid: UInt16,
  mode: Rv64GuestTranslationMode = .sv48x4
) -> (rs1: UInt64, rs2: UInt64)? {
  guard rvGuestVMIDValid(vmid) else { return nil }
  if gpa == 0 { return (0, UInt64(vmid)) }
  guard let limit = Rv64GuestTranslationGeometry.guestPhysicalLimit(mode),
    gpa & 4095 == 0,
    rv64GuestPhysicalRangeValid(gpa, bytes: 1, mode: mode),
    gpa < limit
  else { return nil }
  return (gpa >> 2, UInt64(vmid))
}

/// HFENCE.VVMA operands for one guest virtual address and ASID of the VMID
/// installed in hgatp when the fence runs. Unlike HFENCE.GVMA the address is
/// not shifted. `va` zero is every guest virtual address and `asid` zero is
/// every guest ASID, again because the assembly primitive selects the
/// architectural x0 register forms for them. `sv57` must describe the guest
/// stage-one mode; a non-canonical address cannot be one the guest published.
@_semantics("tarwin.context.any")
public func rvHfenceVvmaOperands(
  va: UInt64, asid: UInt16, sv57: Bool = false
) -> (rs1: UInt64, rs2: UInt64)? {
  if va == 0 { return (0, UInt64(asid)) }
  guard va & 4095 == 0, rvCanonicalAddress(va, sv57: sv57) else { return nil }
  return (va, UInt64(asid))
}
