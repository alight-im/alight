import TarwinArchRv64
import Testing

@Test func imsicIndirectRegisterAndMessageEncodings() {
  #expect(RvIMSIC.maximumIdentity == 2047)
  #expect(RvIMSIC.identityValid(1))
  #expect(!RvIMSIC.identityValid(0))
  #expect(!RvIMSIC.identityValid(2048))
  #expect(RvIMSIC.enableSelect(for: 1) == 0xc0)
  #expect(RvIMSIC.bit(for: 1) == 2)
  #expect(RvIMSIC.enableSelect(for: 32) == 0xc1)
  #expect(RvIMSIC.bit(for: 32) == 1)
  #expect(RvIMSIC.enableSelect(for: 65) == 0xc2)
  #expect(RvIMSIC.bit(for: 65) == 2)
  #expect(RvIMSIC.pendingSelect(for: 32) == 0x81)
  #expect(RvIMSIC.message(identity: 511) == 511)
  #expect(RvIMSIC.message(identity: 0) == nil)
  #expect(RvIMSIC.topeiIdentity(UInt64(65) << 16) == 65)
  #expect(RvIMSIC.topeiIdentity(0) == nil)
  #expect(RvIMSIC.deliveryEnable == 1 && RvIMSIC.thresholdEnable == 0)
  #expect(RvIMSIC.indirectSelectValid(0x70))
  #expect(RvIMSIC.indirectSelectValid(0x72))
  #expect(RvIMSIC.indirectSelectValid(0xbf))
  #expect(RvIMSIC.indirectSelectValid(0xc0))
  #expect(RvIMSIC.indirectSelectValid(0xff))
  #expect(!RvIMSIC.indirectSelectValid(0x71))
  #expect(!RvIMSIC.indirectSelectValid(0x100))
}

@Test func imsicInterruptFileAddressesUseTheExactIndexLayout() {
  let base: UInt64 = 0x0000_0040_0000_0000
  let address = RvIMSIC.interruptFileAddress(
    base: base, guestIndexBits: 2, hartIndexBits: 5, groupIndexBits: 3,
    groupIndexShift: 24, hartIndex: 7, guestIndex: 1, groupIndex: 2)
  #expect(address == base | (1 << 12) | (7 << 14) | (2 << 24))
  #expect(RvIMSIC.interruptFileAddress(
    base: base | (1 << 14), guestIndexBits: 2, hartIndexBits: 5,
    groupIndexBits: 0, groupIndexShift: 24, hartIndex: 0) == nil)
  #expect(RvIMSIC.interruptFileAddress(
    base: base, guestIndexBits: 2, hartIndexBits: 5, groupIndexBits: 0,
    groupIndexShift: 18, hartIndex: 0) == nil)
  #expect(RvIMSIC.interruptFileAddress(
    base: base, guestIndexBits: 0, hartIndexBits: 0, groupIndexBits: 0,
    groupIndexShift: 24, hartIndex: 1) == nil)
}

@Test func aplicRegisterAndControlEncodings() {
  #expect(RvAPLICRegister.sourceConfigOffset(source: 1, sources: 1023) == 4)
  #expect(RvAPLICRegister.sourceConfigOffset(source: 11, sources: 96) == 0x2c)
  #expect(RvAPLICRegister.targetOffset(source: 11, sources: 96) == 0x302c)
  #expect(RvAPLICRegister.sourceConfigOffset(source: 0, sources: 96) == nil)
  let ie = RvAPLICRegister.indexedOffset(base: RvAPLICRegister.setIEBase, source: 32, sources: 96)
  #expect(ie?.offset == RvAPLICRegister.setIEBase + 4)
  #expect(ie?.mask == 1)
  #expect(rvAPLICSourceConfig(mode: .levelHigh) == 6)
  #expect(rvAPLICSourceConfig(mode: .edgeFalling) == 5)
  #expect(rvAPLICSourceConfig(mode: .detached, delegatedChildIndex: 4)! == (1 << 10) | 4 | 1)
  #expect(RvAPLICDomainConfig.value(enable: true, msiDelivery: true) == 0x104)
  #expect(rvAPLICMSITarget(hartIndex: 3, identity: 65)! == (3 << 18) | 65)
  #expect(rvAPLICMSITarget(hartIndex: 3, guestIndex: 2, identity: 65)! == (3 << 18) | (2 << 12) | 65)
  #expect(rvAPLICMSITarget(hartIndex: 1 << 14, identity: 65) == nil)
  #expect(rvAPLICMSITarget(hartIndex: 3, identity: 0) == nil)
  #expect(rvAPLICDirectTarget(hartIndex: 2, priority: 7)! == (2 << 18) | 7)
  #expect(rvAPLICDirectTarget(hartIndex: 2, priority: 0) == nil)
}

@Test func aplicMSIAddressConfigurationPacksWidthsAndBasePPN() {
  guard let config = RvAPLICMSIAddressConfiguration(
    basePPN: 0xabc_1234_5678, lowHartIndexWidth: 4, lowHartIndexShift: 2,
    highHartIndexWidth: 3, highHartIndexShift: 24)
  else {
    Issue.record("msi config")
    return
  }
  #expect(config.low == 0x1234_5678)
  #expect(config.high & 0xfff == 0xabc)
  #expect((config.high >> 24) & 0x1f == 24)
  #expect((config.high >> 20) & 7 == 2)
  #expect((config.high >> 16) & 7 == 3)
  #expect((config.high >> 12) & 0xf == 4)
  #expect(config.high & 0x8000_0000 == 0)
  #expect(RvAPLICMSIAddressConfiguration(
    basePPN: 1 << 44, lowHartIndexWidth: 0, lowHartIndexShift: 0,
    highHartIndexWidth: 0, highHartIndexShift: 0) == nil)
}

@Test func wiredMSIUsesThirtyTwoBitEnableWords() {
  guard let low = RvWiredMSI(source: 1, sources: 96, hartIndex: 0, identity: 32, identities: 255),
    let high = RvWiredMSI(source: 1, sources: 96, hartIndex: 0, identity: 65, identities: 255)
  else {
    Issue.record("routes")
    return
  }
  #expect(low.enableSelect == 0xc1)
  #expect(low.enableBit == 1)
  #expect(high.enableSelect == 0xc2)
  #expect(high.enableBit == 2)
}
