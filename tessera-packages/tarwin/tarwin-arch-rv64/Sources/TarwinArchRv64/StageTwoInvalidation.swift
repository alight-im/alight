/// HFENCE.GVMA operands: rs1 is the page-aligned guest-physical address or
/// zero for every address, rs2 the VMID or zero for every VM. Fence ordering
/// and cross-hart shootdown coordination are composition work, never implied
/// by constructing operands.
@_semantics("tarwin.context.any")
public func rvHfenceGvmaOperands(gpa: UInt64, vmid: UInt16) -> (rs1: UInt64, rs2: UInt64)? {
  if gpa == 0 { return (0, UInt64(vmid)) }
  guard gpa & 4095 == 0, gpa < (UInt64(1) << 50) else { return nil }
  return (gpa, UInt64(vmid))
}
