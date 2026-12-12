import TarwinArchRv64
import Testing

private func corruptedAPLICSnapshot(
  _ state: RvAPLICMSIDomainState, word: Int, value: UInt64
) -> InlineArray<1161, UInt64> {
  var words = state.snapshot.words
  words[word] = value
  return words
}

private func domain(_ sources: UInt16 = 96, children: UInt16 = 0) -> RvAPLICMSIDomainState {
  guard let domain = RvAPLICMSIDomainState(
    sourceCount: sources, childCount: children, implementedIdentities: 255)
  else { fatalError("test domain shape must be implementable") }
  return domain
}

@Test func aplicMSIDomainAdmissionAndResetStateAreExact() throws {
  #expect(RvAPLICMSIDomainState(sourceCount: 0, implementedIdentities: 255) == nil)
  #expect(RvAPLICMSIDomainState(sourceCount: 1024, implementedIdentities: 255) == nil)
  #expect(RvAPLICMSIDomainState(sourceCount: 96, implementedIdentities: 62) == nil)
  #expect(RvAPLICMSIDomainState(sourceCount: 96, implementedIdentities: 64) == nil)
  #expect(RvAPLICMSIDomainState(sourceCount: 96, implementedIdentities: 2048) == nil)
  #expect(RvAPLICMSIDomainState(sourceCount: 1, implementedIdentities: 63) != nil)
  #expect(RvAPLICMSIDomainState(sourceCount: 1023, implementedIdentities: 2047) != nil)

  let state = domain()
  #expect(state.domainConfigValue == RvAPLICDomainConfig.readOnly | RvAPLICDomainConfig.msiDelivery)
  for source: UInt16 in [1, 32, 96] {
    #expect(state.configuration(source: source) == .inactive)
    #expect(state.target(source: source) == nil)
    #expect(!state.isPending(source: source))
    #expect(!state.isEnabled(source: source))
    #expect(!state.rectifiedInput(source: source))
    #expect(!state.wireInput(source: source))
  }
  #expect(state.configuration(source: 0) == nil)
  #expect(state.configuration(source: 97) == nil)
}

@Test func aplicInactiveRowsAreReadOnlyZeroAndActivationUsesLiveWire() throws {
  var state = domain()
  #expect({ !state.writeTarget(source: 1, value: (3 << 18) | 65) }())
  #expect({ !state.setEnabled(source: 1, value: true) }())
  #expect({ !state.setPending(source: 1) }())

  #expect({ state.writeWire(source: 1, value: true) }())
  #expect({ state.writeSourceConfig(source: 1, value: RvAPLICSourceMode.levelHigh.rawValue) }())
  #expect(state.configuration(source: 1) == .levelHigh)
  #expect(state.rectifiedInput(source: 1))
  #expect(state.isPending(source: 1))
  #expect(!state.isEnabled(source: 1))
  #expect(state.target(source: 1)?.encoded == 0)

  #expect({ state.writeTarget(source: 1, value: (3 << 18) | (2 << 12) | 65) }())
  #expect(state.target(source: 1) == RvAPLICMSITarget(hartIndex: 3, guestIndex: 2, identity: 65))
  #expect({ state.writeSourceConfig(source: 1, value: 0) }())
  #expect(state.configuration(source: 1) == .inactive)
  #expect(state.target(source: 1) == nil)
  #expect(!state.isPending(source: 1))
  #expect(!state.isEnabled(source: 1))
  #expect(!state.rectifiedInput(source: 1))
  #expect(state.wireInput(source: 1))
}

@Test func aplicEdgePendingTransitionsAndManualControlsAreExact() throws {
  var state = domain()
  #expect({ state.writeSourceConfig(source: 2, value: RvAPLICSourceMode.edgeRising.rawValue) }())
  #expect({ state.writeTarget(source: 2, value: (1 << 18) | 66) }())
  #expect({ state.writeWire(source: 2, value: true) }())
  #expect(state.isPending(source: 2))
  #expect({ state.writeWire(source: 2, value: true) }())
  #expect({ state.writeWire(source: 2, value: false) }())
  #expect(state.isPending(source: 2))

  #expect({ state.clearPending(source: 2) }())
  #expect(!state.isPending(source: 2))
  #expect({ state.setPending(source: 2) }())
  #expect(state.isPending(source: 2))
  #expect({ state.clearPending(source: 2) }())
  #expect({ state.writeWire(source: 2, value: true) }())
  #expect(state.isPending(source: 2))
}

@Test func aplicLevelMSIPendingDropsOnlyAfterDeassertion() throws {
  var state = domain()
  #expect({ state.writeWire(source: 11, value: true) }())
  #expect({ state.writeSourceConfig(source: 11, value: RvAPLICSourceMode.levelHigh.rawValue) }())
  #expect(state.isPending(source: 11))

  #expect({ state.clearPending(source: 11) }())
  #expect(!state.isPending(source: 11))
  #expect({ state.setPending(source: 11) }())
  #expect(state.isPending(source: 11))
  #expect({ state.writeWire(source: 11, value: false) }())
  #expect(!state.rectifiedInput(source: 11))
  #expect(!state.isPending(source: 11))
  #expect({ state.setPending(source: 11) }())
  #expect(!state.isPending(source: 11))
  #expect({ state.writeWire(source: 11, value: true) }())
  #expect(state.isPending(source: 11))
}

@Test func aplicInvertedLevelInputIsRectifiedExactly() throws {
  var state = domain()
  #expect({ state.writeWire(source: 12, value: true) }())
  #expect({ state.writeSourceConfig(source: 12, value: RvAPLICSourceMode.levelLow.rawValue) }())
  #expect(!state.rectifiedInput(source: 12))
  #expect(!state.isPending(source: 12))

  #expect({ state.writeWire(source: 12, value: false) }())
  #expect(state.rectifiedInput(source: 12))
  #expect(state.isPending(source: 12))
  #expect({ state.writeWire(source: 12, value: true) }())
  #expect(!state.rectifiedInput(source: 12))
  #expect(!state.isPending(source: 12))
}

@Test func aplicDeliveryRequiresPendingEnableAndIEAndClearsOnIssue() throws {
  var state = domain()
  for source: UInt16 in [1, 2] {
    #expect({ state.writeSourceConfig(source: source, value: RvAPLICSourceMode.detached.rawValue) }())
    #expect({ state.setPending(source: source) }())
    #expect({ state.setEnabled(source: source, value: true) }())
  }
  #expect({ state.writeTarget(source: 1, value: (5 << 18) | (1 << 12) | 66) }())
  #expect({ state.writeTarget(source: 2, value: (7 << 18) | 65) }())
  #expect({ state.nextDelivery() == nil }())

  state.writeDomainConfig(RvAPLICDomainConfig.interruptEnable)
  #expect(state.domainConfigValue == RvAPLICDomainConfig.readOnly
    | RvAPLICDomainConfig.msiDelivery | RvAPLICDomainConfig.interruptEnable)
  #expect({ state.nextDelivery() == RvAPLICMSIDelivery(
    source: 1, hartIndex: 5, guestIndex: 1, identity: 66) }())
  #expect(!state.isPending(source: 1))
  #expect({ state.nextDelivery() == RvAPLICMSIDelivery(
    source: 2, hartIndex: 7, guestIndex: 0, identity: 65) }())
  #expect({ state.nextDelivery() == nil }())

  state.writeDomainConfig(RvAPLICDomainConfig.interruptEnable | RvAPLICDomainConfig.bigEndian)
  #expect(state.domainConfigValue & RvAPLICDomainConfig.bigEndian == 0)
  #expect(state.domainConfigValue & RvAPLICDomainConfig.msiDelivery != 0)
}

@Test func aplicMemoryMappedRegisterImageUsesExactArraysAndNumberedPorts() throws {
  var state = domain()
  #expect(state.read32(offset: RvAPLICRegister.domainConfig) ==
    RvAPLICDomainConfig.readOnly | RvAPLICDomainConfig.msiDelivery)
  #expect({ state.write32(offset: RvAPLICRegister.domainConfig,
    value: RvAPLICDomainConfig.interruptEnable) }())

  let configOffset = try #require(RvAPLICRegister.sourceConfigOffset(source: 33, sources: 96))
  let targetOffset = try #require(RvAPLICRegister.targetOffset(source: 33, sources: 96))
  #expect({ state.write32(offset: configOffset, value: RvAPLICSourceMode.detached.rawValue) }())
  #expect(state.read32(offset: configOffset) == RvAPLICSourceMode.detached.rawValue)
  #expect({ state.write32(offset: targetOffset, value: (9 << 18) | 65 | (1 << 11)) }())
  #expect(state.read32(offset: targetOffset)! == (9 << 18) | 65)

  #expect({ state.write32(offset: RvAPLICRegister.setIPNumber, value: 33) }())
  let pendingOffset = try #require(RvAPLICRegister.indexedOffset(
    base: RvAPLICRegister.setIPBase, source: 33, sources: 96))
  #expect(state.read32(offset: pendingOffset.offset)! == pendingOffset.mask)
  #expect({ state.write32(offset: RvAPLICRegister.setIENumber, value: 33) }())
  let enableOffset = try #require(RvAPLICRegister.indexedOffset(
    base: RvAPLICRegister.setIEBase, source: 33, sources: 96))
  #expect(state.read32(offset: enableOffset.offset)! == enableOffset.mask)
  #expect({ state.nextDelivery() == RvAPLICMSIDelivery(
    source: 33, hartIndex: 9, guestIndex: 0, identity: 65) }())
  #expect(state.read32(offset: pendingOffset.offset) == 0)

  #expect({ state.write32(offset: RvAPLICRegister.setIPNumberLE, value: 33) }())
  #expect(state.isPending(source: 33))
  #expect({ state.write32(offset: RvAPLICRegister.clearIPNumber, value: 33) }())
  #expect(!state.isPending(source: 33))
  #expect(state.read32(offset: RvAPLICRegister.clearIPNumber) == 0)
  #expect(state.read32(offset: RvAPLICRegister.setIPNumberBE) == 0)
}

@Test func aplicGenerateMSIBusyAndDeliveryAreIndependentOfIE() throws {
  var state = domain()
  let command = try #require(RvAPLICGenerateMSI.value(hartIndex: 7, identity: 68))
  #expect({ state.writeGenerateMSI(command) }())
  #expect(RvAPLICGenerateMSI.isBusy(state.generateMSIValue))
  #expect({ !state.writeGenerateMSI(command) }())
  #expect({ state.nextDelivery() == RvAPLICMSIDelivery(
    source: 0, hartIndex: 7, guestIndex: 0, identity: 68) }())
  #expect(state.generateMSIValue == 0)
  #expect({ state.nextDelivery() == nil }())
  #expect({ !state.writeGenerateMSI(0) }())
}

@Test func aplicDelegationUsesExactChildTableAndLeafRule() throws {
  var leaf = domain()
  #expect({ leaf.writeSourceConfig(source: 4, value: rvAPLICDelegatedSourceConfig(childIndex: 0)!) }())
  #expect(leaf.configuration(source: 4) == .inactive)

  var parent = domain(children: 3)
  #expect({ parent.writeSourceConfig(source: 4, value: rvAPLICDelegatedSourceConfig(childIndex: 2)!) }())
  #expect(parent.configuration(source: 4) == .delegated(2))
  #expect({ parent.writeTarget(source: 4, value: (1 << 18) | 65) == false }())
  #expect({ parent.setEnabled(source: 4, value: true) == false }())
  #expect({ parent.setPending(source: 4) == false }())
  #expect({ parent.writeSourceConfig(source: 4, value: rvAPLICDelegatedSourceConfig(childIndex: 3)!) }())
  #expect(parent.configuration(source: 4) == .inactive)
}

@Test func aplicTargetWidthsAndMachineLevelGuestZeroAreExact() throws {
  var narrow = try #require(RvAPLICMSIDomainState(
    sourceCount: 8, implementedIdentities: 63, guestIndexBits: 2))
  #expect({ narrow.writeSourceConfig(source: 1, value: RvAPLICSourceMode.detached.rawValue) }())
  #expect({ narrow.writeTarget(source: 1, value: (1 << 18) | (7 << 12) | 130) }())
  #expect(narrow.target(source: 1) == RvAPLICMSITarget(hartIndex: 1, guestIndex: 3, identity: 2))

  var machine = try #require(RvAPLICMSIDomainState(
    sourceCount: 8, implementedIdentities: 255, machineLevel: true, guestIndexBits: 0))
  #expect({ machine.writeSourceConfig(source: 1, value: RvAPLICSourceMode.detached.rawValue) }())
  #expect({ machine.writeTarget(source: 1, value: (1 << 18) | (7 << 12) | 65) }())
  #expect(machine.target(source: 1) == RvAPLICMSITarget(hartIndex: 1, guestIndex: 0, identity: 65))
  #expect(RvAPLICMSIDomainState(
    sourceCount: 8, implementedIdentities: 255, machineLevel: true, guestIndexBits: 1) == nil)
}

@Test func aplicDeliverySerializesTheExactInterruptFileMessage() throws {
  let layout = try #require(RvIMSICInterruptFileLayout(
    base: 0x2400_0000,
    guestIndexBits: 2,
    hartIndexBits: 4,
    groupIndexBits: 2,
    groupIndexShift: 18))
  let delivery = RvAPLICMSIDelivery(source: 9, hartIndex: 3, guestIndex: 2, identity: 65)
  #expect(delivery.imsicMessage(layout: layout, groupIndex: 1) == RvIMSICMessage(
    address: 0x2400_0000 | (UInt64(2) << 12) | (UInt64(3) << 14) | (UInt64(1) << 18),
    data: 65))
  #expect(RvAPLICMSIDelivery(source: 0, hartIndex: 3, guestIndex: 2, identity: 0)
    .imsicMessage(layout: layout, groupIndex: 1)?.data == 0)
  #expect(RvAPLICMSIDelivery(source: 1, hartIndex: 16, guestIndex: 0, identity: 65)
    .imsicMessage(layout: layout) == nil)
}

@Test func aplicSnapshotRoundTripsCompleteArchitecturalState() throws {
  var state = domain(children: 2)
  state.writeDomainConfig(RvAPLICDomainConfig.interruptEnable)
  #expect({ state.writeWire(source: 1, value: true) }())
  #expect({ state.writeSourceConfig(source: 1, value: RvAPLICSourceMode.levelHigh.rawValue) }())
  #expect({ state.writeTarget(source: 1, value: (3 << 18) | (1 << 12) | 65) }())
  #expect({ state.setEnabled(source: 1, value: true) }())
  #expect({ state.writeSourceConfig(source: 2, value: RvAPLICSourceMode.edgeFalling.rawValue) }())
  #expect({ state.writeWire(source: 2, value: true) }())
  #expect({ state.writeTarget(source: 2, value: (4 << 18) | 66) }())
  #expect({ state.writeSourceConfig(source: 3, value: rvAPLICDelegatedSourceConfig(childIndex: 1)!) }())
  #expect({ state.writeGenerateMSI(RvAPLICGenerateMSI.value(hartIndex: 2, identity: 67)!) }())

  let snapshot = try #require(RvAPLICMSIDomainSnapshot(words: state.snapshot.words))
  let restored = snapshot.restore()
  #expect(restored == state)
  #expect(restored.snapshot == snapshot)
  #expect(restored.configuration(source: 3) == .delegated(1))
  #expect(restored.isPending(source: 1))
  #expect(restored.isEnabled(source: 1))
  #expect(restored.target(source: 1)?.identity == 65)
  #expect(RvAPLICGenerateMSI.isBusy(restored.generateMSIValue))
}

@Test func aplicSnapshotValidationRejectsMalformedStateWithoutPartialRestore() throws {
  var state = domain()
  #expect({ state.writeWire(source: 1, value: true) }())
  #expect({ state.writeSourceConfig(source: 1, value: RvAPLICSourceMode.levelHigh.rawValue) }())
  #expect({ state.writeTarget(source: 1, value: 65) }())
  let valid = state.snapshot

  typealias L = RvAPLICMSIDomainSnapshotLayout
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.version, value: 0)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.sourceCount, value: 0)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.interruptEnable, value: 2)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.extemporePending, value: 1)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.extemporeValue, value: UInt64(UInt32.max) + 1)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.enabledBase, value: 2)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.rectifiedBase, value: 0)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.sourceStateBase + 1, value: UInt64(RvAPLICSourceMode.levelHigh.rawValue) << 32 | UInt64(1) << 11)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: corruptedAPLICSnapshot(state, word: L.sourceStateBase + 1, value: (UInt64(UInt32.max) + 1) << 32)) == nil)
  #expect(RvAPLICMSIDomainSnapshot(words: valid.words) != nil)
}

@Test func aplicSnapshotCanRepresentEveryArchitecturalSourceEndpoint() throws {
  var state = try #require(RvAPLICMSIDomainState(
    sourceCount: 1023, childCount: 1024, implementedIdentities: 2047))
  #expect({ state.writeWire(source: 1023, value: true) }())
  #expect({ state.writeSourceConfig(source: 1023, value: RvAPLICSourceMode.edgeRising.rawValue) }())
  #expect({ state.writeTarget(source: 1023, value: (UInt32(0x3fff) << 18) | (63 << 12) | 2047) }())
  #expect({ state.setEnabled(source: 1023, value: true) }())
  state.writeDomainConfig(RvAPLICDomainConfig.interruptEnable)

  var restored = try #require(RvAPLICMSIDomainSnapshot(words: state.snapshot.words)).restore()
  #expect(restored == state)
  #expect({ restored.nextDelivery() == RvAPLICMSIDelivery(
    source: 1023, hartIndex: 0x3fff, guestIndex: 63, identity: 2047) }())
}

@Test func aplicDeliveryAndSnapshotCostsAreFixedAtMaximumSourceCount() throws {
  var state = try #require(RvAPLICMSIDomainState(
    sourceCount: 1023, childCount: 0, implementedIdentities: 2047))
  #expect({ state.writeSourceConfig(source: 1023, value: RvAPLICSourceMode.detached.rawValue) }())
  #expect({ state.setPending(source: 1023) }())
  #expect({ state.setEnabled(source: 1023, value: true) }())
  state.writeDomainConfig(RvAPLICDomainConfig.interruptEnable)

  let clock = ContinuousClock()
  var snapshotChecksum: UInt64 = 0
  var delivered = 0
  let elapsed = clock.measure {
    for _ in 0..<32 {
      snapshotChecksum &+= state.snapshot.words[RvAPLICMSIDomainSnapshotLayout.sourceStateBase + 1023]
      if state.nextDelivery() != nil {
        delivered += 1
        #expect({ state.setPending(source: 1023) }())
      }
    }
  }
  #expect(delivered == 32)
  #expect(snapshotChecksum != 0)
  #expect(elapsed < .milliseconds(200))
}
