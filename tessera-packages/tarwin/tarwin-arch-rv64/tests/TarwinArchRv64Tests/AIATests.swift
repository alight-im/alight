import TarwinArchRv64
import Testing

@Test func imsicIndirectRegisterAndMessageEncodings() {
  #expect(RvIMSIC.maximumIdentity == 2047)
  #expect(RvIMSIC.identityValid(1))
  #expect(!RvIMSIC.identityValid(0))
  #expect(!RvIMSIC.identityValid(2048))
  #expect(RvIMSIC.message(identity: 511) == 511)
  #expect(RvIMSIC.message(identity: 0) == nil)
  #expect(RvIMSIC.topeiIdentity((UInt64(65) << 16) | 65) == 65)
  #expect(RvIMSIC.topeiIdentity(0) == nil)
  #expect(RvIMSIC.deliveryEnable == 1 && RvIMSIC.thresholdEnable == 0)
  #expect(RvIMSIC.indirectSelectValid(0x70))
  #expect(RvIMSIC.indirectSelectValid(0x72))
  #expect(RvIMSIC.indirectSelectValid(0xc0))
  #expect(!RvIMSIC.indirectSelectValid(0x71))
  #expect(!RvIMSIC.indirectSelectValid(0x100))
}

@Test func topeiClaimRefusesMalformedDuplicateOrReservedEvidence() {
  // The architectural nonzero claim carries the same identity in bits
  // 26:16 and 10:0. Reserved-high-bit noise, a missing priority copy and a
  // priority/identity disagreement are controller malfunction evidence, not
  // dispatchable interrupts.
  #expect(RvIMSIC.topeiIdentity(UInt64(65) << 16) == nil)
  #expect(RvIMSIC.topeiIdentity((UInt64(65) << 16) | 64) == nil)
  #expect(RvIMSIC.topeiIdentity((UInt64(65) << 16) | 65 | (UInt64(1) << 15)) == nil)
  #expect(RvIMSIC.topeiIdentity((UInt64(65) << 16) | 65 | (UInt64(1) << 27)) == nil)
  #expect(RvIMSIC.topeiIdentity((UInt64(65) << 16) | 65 | (UInt64(1) << 63)) == nil)
  #expect(RvIMSIC.topeiIdentity(65) == nil)
  #expect(RvIMSIC.topeiIdentity((UInt64(2047) << 16) | 2047) == 2047)
}

@Test func topeiEncodeDecodeRoundTripsAcrossEveryImplementedIdentity() {
  // This is an encoder/decoder parity proof over the complete architectural
  // identity population, not a sample of constants. It also proves the
  // decoder never accepts identity zero as a fabricated claim.
  #expect(RvIMSIC.topeiValue(identity: 0) == nil)
  #expect(RvIMSIC.topeiValue(identity: 2048) == nil)
  var identity: UInt32 = 1
  while identity <= 2047 {
    let encoded = RvIMSIC.topeiValue(identity: identity)
    #expect(encoded != nil)
    if let encoded {
      #expect(RvIMSIC.topeiIdentity(encoded) == identity)
      #expect(RvIMSIC.topeiIdentity(encoded | 1 << 63) == nil)
    }
    identity += 1
  }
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

@Test func imsicInterruptFileAddressValidationNeverOverflowsOnFirmwareFacts() {
  let base: UInt64 = 0x0000_0040_0000_0000
  // A shift at the top of UInt8 used to overflow the validator's own narrow
  // addition before the architectural 56-bit rejection. Firmware facts are
  // untrusted input: every malformed width/shift pair is simply nil.
  #expect(RvIMSIC.interruptFileAddress(
    base: base, guestIndexBits: 0, hartIndexBits: 0, groupIndexBits: 16,
    groupIndexShift: 255, hartIndex: 0) == nil)
  #expect(RvIMSIC.interruptFileAddress(
    base: base, guestIndexBits: 12, hartIndexBits: 16, groupIndexBits: 16,
    groupIndexShift: 255, hartIndex: 0) == nil)
  #expect(RvIMSIC.interruptFileAddress(
    base: base, guestIndexBits: 0, hartIndexBits: 0, groupIndexBits: 1,
    groupIndexShift: 56, hartIndex: 0) == nil)
  // The widest legal one-bit group field ends at architectural bit 55.
  #expect(RvIMSIC.interruptFileAddress(
    base: base, guestIndexBits: 0, hartIndexBits: 0, groupIndexBits: 1,
    groupIndexShift: 55, hartIndex: 0, groupIndex: 1) == base | (UInt64(1) << 55))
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
  #expect(rvAPLICDelegatedSourceConfig(childIndex: 4)! == (1 << 10) | 4)
  #expect(rvAPLICDelegatedSourceConfig(childIndex: 1023)! == (1 << 10) | 1023)
  #expect(rvAPLICDelegatedSourceConfig(childIndex: 1024) == nil)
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

@Test func wiredMSIEnableBitsFollowTheInterruptFileLayout() {
  for identity in [UInt32(1), 32, 63, 64, 65, 255] {
    guard let route = RvWiredMSI(
      source: 1, sources: 96, hartIndex: 0, identity: identity, identities: 255)
    else {
      Issue.record("route")
      continue
    }
    #expect(route.enableSelect == UInt64(RvIMSIC.enableSelect(for: identity)!))
    #expect(route.enableBit == RvIMSIC.bit(for: identity)!)
    #expect(RvIMSIC.indirectSelectValid(UInt32(route.enableSelect)))
  }
}

@Test func aplicGenerateMSIEncodesDestinationAndBusyExactly() {
  let value = RvAPLICGenerateMSI.value(hartIndex: 7, identity: 68)
  #expect(value! == (7 << 18) | 68)
  #expect(value.map { RvAPLICGenerateMSI.hartIndex(of: $0) } == 7)
  #expect(value.flatMap { RvAPLICGenerateMSI.identity(of: $0) } == 68)
  #expect(value.map { !RvAPLICGenerateMSI.isBusy($0) } == true)
  #expect(value.map { RvAPLICGenerateMSI.isBusy($0 | RvAPLICGenerateMSI.busy) } == true)
  #expect(RvAPLICGenerateMSI.value(hartIndex: 1 << 14, identity: 68) == nil)
  #expect(RvAPLICGenerateMSI.value(hartIndex: 7, identity: 0) == nil)
  #expect(RvAPLICGenerateMSI.identity(of: 0) == nil)
}
