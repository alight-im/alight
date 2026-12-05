import TarwinArchRv64
import Testing

private func deviceMSITestLayout(
  base: UInt64 = 0x2400_0000,
  guestIndexBits: UInt8 = 0,
  hartIndexBits: UInt8 = 2,
  groupIndexBits: UInt8 = 0,
  groupIndexShift: UInt8 = 14
) throws -> RvIMSICInterruptFileLayout {
  try #require(RvIMSICInterruptFileLayout(
    base: base,
    guestIndexBits: guestIndexBits,
    hartIndexBits: hartIndexBits,
    groupIndexBits: groupIndexBits,
    groupIndexShift: groupIndexShift))
}

@Test func interruptFileLayoutUsesTheExactIndexPositions() throws {
  let layout = try deviceMSITestLayout(
    guestIndexBits: 2, hartIndexBits: 4, groupIndexBits: 2, groupIndexShift: 18)
  let address = try #require(layout.address(hartIndex: 3, guestIndex: 2, groupIndex: 1))
  #expect(address == 0x2400_0000 | (UInt64(2) << 12) | (UInt64(3) << 14) | (UInt64(1) << 18))
}

@Test func interruptFileLayoutRejectsIndicesEncodedOverBaseBits() {
  #expect(RvIMSICInterruptFileLayout(
    base: 0x2400_1000, guestIndexBits: 1, hartIndexBits: 2,
    groupIndexBits: 0, groupIndexShift: 15) == nil)
}

@Test func deviceMSIRunSerializesEveryVectorToItsContiguousIdentity() throws {
  let layout = try deviceMSITestLayout()
  let run = try #require(RvIMSICDeviceMSI(
    firstIdentity: 32, vectorCount: 4, implementedIdentities: 127,
    layout: layout, hartIndex: 1))
  #expect(run.message(vector: 3) == RvIMSICMessage(
    address: 0x2400_0000 + 4096, data: 35))
}

@Test func deviceMSIRunRefusesTheReservedKernelIPIIdentities() throws {
  let layout = try deviceMSITestLayout()
  #expect(RvIMSICDeviceMSI(
    firstIdentity: 3, vectorCount: 1, implementedIdentities: 127,
    layout: layout, hartIndex: 0) == nil)
}

@Test func deviceMSIRunRefusesANonPowerOfTwoMSICount() throws {
  let layout = try deviceMSITestLayout()
  #expect(RvIMSICDeviceMSI(
    firstIdentity: 32, vectorCount: 3, implementedIdentities: 127,
    layout: layout, hartIndex: 0) == nil)
}

@Test func deviceMSIRunRefusesMoreThanTheMSIArchitecturalCount() throws {
  let layout = try deviceMSITestLayout()
  #expect(RvIMSICDeviceMSI(
    firstIdentity: 32, vectorCount: 64, implementedIdentities: 127,
    layout: layout, hartIndex: 0) == nil)
}

@Test func multiMessageMSIRejectsAMisalignedFirstIdentity() throws {
  let layout = try deviceMSITestLayout()
  #expect(RvIMSICDeviceMSI(
    firstIdentity: 34, vectorCount: 4, implementedIdentities: 127,
    layout: layout, hartIndex: 0) == nil)
}

@Test func oneVectorMSIXAcceptsAnUnalignedImplementedIdentity() throws {
  let layout = try deviceMSITestLayout()
  let run = RvIMSICDeviceMSI(
    firstIdentity: 5, vectorCount: 1, implementedIdentities: 127,
    layout: layout, hartIndex: 0)
  #expect(run != nil)
}

@Test func deviceMSIMessageRefusesAVectorOutsideItsRun() throws {
  let layout = try deviceMSITestLayout()
  let run = try #require(RvIMSICDeviceMSI(
    firstIdentity: 32, vectorCount: 4, implementedIdentities: 127,
    layout: layout, hartIndex: 0))
  #expect(run.message(vector: 4) == nil)
}

@Test func retargetingMovesTheFileAddressAndPreservesTheIdentityRun() throws {
  let layout = try deviceMSITestLayout()
  let run = try #require(RvIMSICDeviceMSI(
    firstIdentity: 32, vectorCount: 4, implementedIdentities: 127,
    layout: layout, hartIndex: 0))
  let moved = try #require(run.retargeted(hartIndex: 2))
  #expect(moved.message(vector: 2) == RvIMSICMessage(
    address: 0x2400_0000 + 2 * 4096, data: 34))
}

@Test func retargetingRefusesAHartOutsideTheLayoutWidth() throws {
  let layout = try deviceMSITestLayout()
  let run = try #require(RvIMSICDeviceMSI(
    firstIdentity: 32, vectorCount: 4, implementedIdentities: 127,
    layout: layout, hartIndex: 0))
  #expect(run.retargeted(hartIndex: 4) == nil)
}

@Test func deviceMSIIdentityRunStaysExactAcrossEveryVector() throws {
  let layout = try deviceMSITestLayout()
  let run = try #require(RvIMSICDeviceMSI(
    firstIdentity: 64, vectorCount: 32, implementedIdentities: 127,
    layout: layout, hartIndex: 0))
  var exact = true
  for vector in UInt32(0)..<UInt32(32) {
    exact = exact && run.identity(vector: vector) == 64 + vector
  }
  #expect(exact)
}
