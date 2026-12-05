import Testing
import TarwinArchRv64

@Test func hfenceGvmaEncodesTheArchitecturalShiftedAddress() {
  let gpa: UInt64 = 1 << 20
  let operands = rvHfenceGvmaOperands(gpa: gpa, vmid: 3)
  #expect(operands?.rs1 == gpa >> 2)
  #expect(operands?.rs2 == 3)
}

@Test func hfenceGvmaKeepsWildcardOperandsAndRefusesMalformedOnes() {
  let all = rvHfenceGvmaOperands(gpa: 0, vmid: 0)
  let allForVM = rvHfenceGvmaOperands(gpa: 0, vmid: 3)
  #expect(all?.rs1 == 0 && all?.rs2 == 0)
  #expect(allForVM?.rs1 == 0 && allForVM?.rs2 == 3)
  #expect(rvHfenceGvmaOperands(gpa: 0x1001, vmid: 0) == nil)
  #expect(rvHfenceGvmaOperands(gpa: UInt64(1) << 50, vmid: 0) == nil)
  #expect(rvHfenceGvmaOperands(gpa: 0x1000, vmid: 16_384) == nil)
}

@Test func hfenceVvmaKeepsTheGuestVirtualAddressUnshifted() {
  let va: UInt64 = 0x4000
  let operands = rvHfenceVvmaOperands(va: va, asid: 9)
  #expect(operands?.rs1 == va)
  #expect(operands?.rs2 == 9)
}

@Test func hfenceVvmaAdmitsWildcardsAndTheActiveCanonicalForm() {
  let all = rvHfenceVvmaOperands(va: 0, asid: 0)
  let allForASID = rvHfenceVvmaOperands(va: 0, asid: 9)
  #expect(all?.rs1 == 0 && all?.rs2 == 0)
  #expect(allForASID?.rs1 == 0 && allForASID?.rs2 == 9)
  #expect(rvHfenceVvmaOperands(va: 0x1001, asid: 0) == nil)
  #expect(rvHfenceVvmaOperands(va: UInt64(1) << 47, asid: 0) == nil)
  #expect(rvHfenceVvmaOperands(va: UInt64(1) << 47, asid: 0, sv57: true) != nil)
}
