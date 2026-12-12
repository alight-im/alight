import Testing
@testable import TarwinArchAarch64

private func snapshotCapabilities(
  listRegisters: UInt8 = 8,
  priorities: UInt8 = 7,
  preemptions: UInt8 = 6,
  identifiers: UInt8 = 16,
  tds: Bool = true
) -> ArmVirtualGICCapabilities? {
  let idEncoding: UInt64 = identifiers == 16 ? 0 : identifiers == 24 ? 1 : 2
  var raw = UInt64(priorities - 1) << 29
  raw |= UInt64(preemptions - 1) << 26
  raw |= idEncoding << 23
  raw |= 1 << 22 | 1 << 21
  if tds { raw |= 1 << 19 }
  raw |= UInt64(listRegisters - 1)
  return ArmVirtualGICCapabilities(rawValue: raw)
}

private func snapshotVMControl(
  binaryPoint0: UInt8 = 1, binaryPoint1: UInt8 = 2
) -> ArmVirtualGICVMControl {
  ArmVirtualGICVMControl(
    priorityMask: 0xf0,
    binaryPoint0: binaryPoint0,
    binaryPoint1: binaryPoint1,
    endOfInterruptMode: true,
    commonBinaryPoint: false,
    virtualFIQEnable: false,
    virtualAcknowledgeControl: false,
    group1Enabled: true,
    group0Enabled: true)
}

private func snapshotHCR() -> ArmVirtualGICHypervisorControl {
  ArmVirtualGICHypervisorControl(
    controlWriteValue: ArmVirtualGICHypervisorControl.enabled
      | ArmVirtualGICHypervisorControl.underflowInterruptEnable
      | ArmVirtualGICHypervisorControl.group1EnableInterruptEnable,
    eoiCount: 3)
}

private func snapshotListBank(
  capabilities: ArmVirtualGICCapabilities
) -> ArmVirtualGICListRegisterBank? {
  var bank = ArmVirtualGICListRegisterBank(capabilities: capabilities)
  guard let pending = ArmVirtualGICListRegister(
    virtualInterruptID: 42,
    priority: 0x40,
    group1: false,
    state: .pending,
    hardwareBackedPhysicalID: 42),
    let active = ArmVirtualGICListRegister(
      virtualInterruptID: 87,
      priority: 0x80,
      group1: true,
      state: .active,
      endOfInterruptMaintenance: true),
    let maintenance = ArmVirtualGICListRegister(
      rawValue: ArmVirtualGICListRegister.eoiBit | (UInt64(0x20) << 48) | 99),
    bank.write(0, pending), bank.write(3, active), bank.write(7, maintenance)
  else { return nil }
  return bank
}

private func snapshotActivePriorities(
  capabilities: ArmVirtualGICCapabilities
) -> ArmVirtualGICActivePriorities {
  var priorities = ArmVirtualGICActivePriorities(capabilities: capabilities)
  _ = priorities.activate(priority: 0x40, group1: false, vmcr: snapshotVMControl())
  _ = priorities.activate(priority: 0x80, group1: true, vmcr: snapshotVMControl())
  return priorities
}

private func snapshotState() -> ArmVirtualGICCpuInterfaceState? {
  guard let capabilities = snapshotCapabilities(),
    let listRegisters = snapshotListBank(capabilities: capabilities)
  else { return nil }
  return ArmVirtualGICCpuInterfaceState(
    capabilities: capabilities,
    vmControl: snapshotVMControl(),
    hypervisorControl: snapshotHCR(),
    listRegisters: listRegisters,
    activePriorities: snapshotActivePriorities(capabilities: capabilities))
}

private func corruptedVGICSnapshot(
  _ state: ArmVirtualGICCpuInterfaceState, word: Int, value: UInt64
) -> InlineArray<32, UInt64> {
  var words = state.snapshot.words
  words[word] = value
  return words
}

@Test func virtualGICSnapshotRoundTripPreservesCompleteCPUInterfaceState() throws {
  let state = try #require(snapshotState())
  let snapshot = state.snapshot
  typealias Layout = ArmVirtualGICCpuInterfaceSnapshotLayout
  #expect(snapshot.words[Layout.version] == Layout.formatVersion)
  #expect(snapshot.words[Layout.capabilities] == state.capabilities.rawValue)
  #expect(snapshot.words[Layout.vmControl] == state.vmControl.rawValue)
  #expect(snapshot.words[Layout.hypervisorControl] == state.hypervisorControl.rawValue)
  #expect(snapshot.words[Layout.listRegisterBase] != 0)
  #expect(snapshot.words[Layout.listRegisterBase + 1] == 0)
  #expect(snapshot.words[Layout.listRegisterBase + 3] != 0)
  #expect(snapshot.words[Layout.listRegisterBase + 7] != 0)
  // With six implemented preemption bits, group-zero priority 0x40 maps
  // to bit sixteen of APR0 word zero, while group-one priority 0x80 maps
  // to bit zero of APR1 word one.
  #expect(snapshot.words[Layout.activeGroup0Base] == UInt64(1) << 16)
  #expect(snapshot.words[Layout.activeGroup1Base] == 0)
  #expect(snapshot.words[Layout.activeGroup1Base + 1] == 1)
  #expect(snapshot.words[Layout.activeGroup0Base + 2] == 0)
  #expect(snapshot.words[Layout.reservedBase] == 0)

  let validated = try #require(ArmVirtualGICCpuInterfaceSnapshot(words: snapshot.words))
  #expect(validated == snapshot)
  let restored = validated.restore()
  #expect(restored == state)
  #expect(restored.listRegisters.rawRegister(7) == state.listRegisters.rawRegister(7))
  #expect(restored.activePriorities == state.activePriorities)
}

@Test func virtualGICSnapshotRejectsMalformedShapeControlAndListState() throws {
  let state = try #require(snapshotState())
  typealias Layout = ArmVirtualGICCpuInterfaceSnapshotLayout
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(state, word: Layout.version, value: 2)) == nil)
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(state, word: Layout.capabilities, value: 1 << 5)) == nil)
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(state, word: Layout.vmControl, value: 1 << 5)) == nil)
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(state, word: Layout.hypervisorControl, value: 1 << 8)) == nil)
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(state, word: Layout.reservedBase, value: 1)) == nil)

  // The machine in these tests implements eight list registers. Slot eight
  // is outside its architectural shape even though it is a valid slot on a
  // wider implementation.
  let pending = try #require(ArmVirtualGICListRegister(
    virtualInterruptID: 42, priority: 0x40, group1: false, state: .pending,
    hardwareBackedPhysicalID: 42))
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(
      state, word: Layout.listRegisterBase + 8, value: pending.rawValue)) == nil)

  // A malformed reserved LR payload, a priority with an unimplemented low
  // bit and a virtual identifier outside the sixteen-bit machine width are
  // all rejected rather than narrowed.
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(
      state, word: Layout.listRegisterBase, value: pending.rawValue | (UInt64(1) << 56))) == nil)
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(
      state, word: Layout.listRegisterBase,
      value: (pending.rawValue & ~ArmVirtualGICListRegister.priorityMask)
        | (UInt64(0x41) << 48))) == nil)
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(
      state, word: Layout.listRegisterBase,
      value: (pending.rawValue & ~ArmVirtualGICListRegister.virtualIDMask) | 0x1_0000)) == nil)
}

@Test func virtualGICSnapshotRejectsNoncanonicalVMCRAndUnsupportedHCRControls() throws {
  let state = try #require(snapshotState())
  typealias Layout = ArmVirtualGICCpuInterfaceSnapshotLayout

  // The implementation has seven priority bits: bit zero of VPMR is not
  // implemented and cannot be canonical machine state.
  let oddPriorityMask = (state.vmControl.rawValue & ~ArmVirtualGICVMControl.vpmrMask)
    | UInt64(0xf1) << 24
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(state, word: Layout.vmControl, value: oddPriorityMask)) == nil)

  let capabilitiesWithoutTDS = try #require(snapshotCapabilities(tds: false))
  let emptyBank = ArmVirtualGICListRegisterBank(capabilities: capabilitiesWithoutTDS)
  let emptyPriorities = ArmVirtualGICActivePriorities(capabilities: capabilitiesWithoutTDS)
  let groupTransitionHCR = ArmVirtualGICHypervisorControl(
    controlWriteValue: ArmVirtualGICHypervisorControl.enabled
      | ArmVirtualGICHypervisorControl.group1EnableInterruptEnable)
  #expect(ArmVirtualGICCpuInterfaceState(
    capabilities: capabilitiesWithoutTDS,
    vmControl: snapshotVMControl(),
    hypervisorControl: groupTransitionHCR,
    listRegisters: emptyBank,
    activePriorities: emptyPriorities) == nil)
}

@Test func virtualGICSnapshotPreservesHypervisorBinaryPointImageExactly() throws {
  // Guest-interface BPR writes have clamping behavior, but ICH_VMCR_EL2 is
  // the hypervisor's exact control image. Snapshot restore is not the place
  // to impose that write path's minimum on otherwise representable fields.
  let capabilities = try #require(snapshotCapabilities())
  let control = snapshotVMControl(binaryPoint0: 0, binaryPoint1: 0)
  let state = try #require(ArmVirtualGICCpuInterfaceState(
    capabilities: capabilities,
    vmControl: control,
    hypervisorControl: snapshotHCR(),
    listRegisters: ArmVirtualGICListRegisterBank(capabilities: capabilities),
    activePriorities: ArmVirtualGICActivePriorities(capabilities: capabilities)))
  let snapshot = try #require(ArmVirtualGICCpuInterfaceSnapshot(words: state.snapshot.words))
  #expect(snapshot.restore().vmControl.binaryPoint0 == 0)
  #expect(snapshot.restore().vmControl.binaryPoint1 == 0)
}

@Test func virtualGICSnapshotValidatesActivePriorityWidthAndBufferShape() throws {
  let capabilities = try #require(snapshotCapabilities(preemptions: 5))
  var priorities = ArmVirtualGICActivePriorities(capabilities: capabilities)
  let wideControl = snapshotVMControl(binaryPoint0: 2, binaryPoint1: 3)
  _ = priorities.activate(priority: 0x40, group1: false, vmcr: wideControl)
  let state = try #require(ArmVirtualGICCpuInterfaceState(
    capabilities: capabilities,
    vmControl: wideControl,
    hypervisorControl: snapshotHCR(),
    listRegisters: ArmVirtualGICListRegisterBank(capabilities: capabilities),
    activePriorities: priorities))
  typealias Layout = ArmVirtualGICCpuInterfaceSnapshotLayout

  // Five preemption bits implement exactly one active-priority word per
  // group. A bit in word one belongs to a wider implementation.
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(state, word: Layout.activeGroup0Base + 1, value: 1)) == nil)
  #expect(ArmVirtualGICCpuInterfaceSnapshot(
    words: corruptedVGICSnapshot(state, word: Layout.activeGroup1Base + 1, value: 1)) == nil)

  var transfer = [UInt64](repeating: 0, count: Layout.wordCount)
  let fixed = state.snapshot.words
  for index in 0..<Layout.wordCount { transfer[index] = fixed[index] }
  transfer.withUnsafeBufferPointer { buffer in
    #expect(ArmVirtualGICCpuInterfaceSnapshot.valid(buffer))
    #expect(!ArmVirtualGICCpuInterfaceSnapshot.valid(
      UnsafeBufferPointer(rebasing: buffer.dropLast())))
    let decoded = ArmVirtualGICCpuInterfaceSnapshot(words: buffer)
    #expect(decoded?.restore() == state)
  }

  var outgoing = [UInt64](repeating: 0, count: Layout.wordCount)
  let copied = outgoing.withUnsafeMutableBufferPointer { state.snapshot.copyWords(into: $0) }
  #expect(copied)
  #expect(outgoing == transfer)
  var shortOutput = [UInt64](repeating: 7, count: Layout.wordCount - 1)
  let shortCopy = shortOutput.withUnsafeMutableBufferPointer {
    state.snapshot.copyWords(into: $0)
  }
  #expect(!shortCopy)
  #expect(shortOutput == [UInt64](repeating: 7, count: Layout.wordCount - 1))
}

@Test func virtualGICControlReplacementIsAtomicAndMachineShapeChecked() throws {
  var state = try #require(snapshotState())
  let original = state

  let badVMCR = ArmVirtualGICVMControl(
    priorityMask: 0xf1,
    binaryPoint0: 1,
    binaryPoint1: 2,
    endOfInterruptMode: true,
    commonBinaryPoint: false,
    virtualFIQEnable: false,
    virtualAcknowledgeControl: false,
    group1Enabled: true,
    group0Enabled: true)
  #expect({ !state.replaceVMControl(badVMCR) }())
  #expect(state == original)

  let validVMCR = snapshotVMControl().replacingPriorityMask(0xe0)
  #expect({ state.replaceVMControl(validVMCR) }())
  #expect(state.vmControl.priorityMask == 0xe0)

  let writeable = ArmVirtualGICHypervisorControl.enabled
    | ArmVirtualGICHypervisorControl.noPendingInterruptEnable
  #expect({ state.replaceHypervisorControlBits(writeable) }())
  #expect(state.hypervisorControl.controlWriteValue == writeable)
  #expect(state.hypervisorControl.eoiCount == 3)

  #expect({ !state.replaceHypervisorControlBits(1 << 8) }())
  #expect(state.hypervisorControl.controlWriteValue == writeable)

  let folded = ArmVirtualGICHypervisorControl(controlWriteValue: writeable, eoiCount: 9)
  #expect({ state.replaceHypervisorControl(folded) }())
  #expect(state.hypervisorControl.eoiCount == 9)
}

@Test func virtualGICCPUInterfaceStateMutatesOnlyThroughArchitecturalOperations() throws {
  let capabilities = try #require(snapshotCapabilities())
  var state = try #require(ArmVirtualGICCpuInterfaceState(
    capabilities: capabilities,
    vmControl: snapshotVMControl(),
    hypervisorControl: snapshotHCR(),
    listRegisters: ArmVirtualGICListRegisterBank(capabilities: capabilities),
    activePriorities: ArmVirtualGICActivePriorities(capabilities: capabilities)))
  let pending = try #require(ArmVirtualGICListRegister(
    virtualInterruptID: 42, priority: 0x40, group1: false, state: .pending,
    hardwareBackedPhysicalID: 42))

  #expect({ state.installListRegisterFirstEmpty(pending) }() == 0)
  #expect({ state.acknowledgeVirtualInterrupt(group1: false) }()
    == .acknowledged(virtualInterruptID: 42, listRegister: 0, priority: 0x40))
  #expect(state.listRegisters.register(0)?.state == .active)
  #expect(state.activePriorities.highestActivePriority == 0x40)

  #expect({ state.endVirtualInterrupt(group1: false, virtualInterruptID: 42) }()
    == .priorityDropOnly(droppedPriority: 0x40, listRegister: 0))
  #expect(state.activePriorities.isIdle)
  #expect(state.listRegisters.register(0)?.state == .active)
  #expect({ state.deactivateVirtualInterrupt(42) }()
    == .deactivated(listRegister: 0, physicalInterruptID: 42))
  #expect(state.listRegisters.register(0)?.state == .invalid)
  #expect(state.listRegisters.register(0)?.physicalInterruptID == 42)

  #expect({ state.writeListRegister(0, nil) }())
  #expect(state.listRegisters.rawRegister(0) == 0)
  #expect({ !state.writeListRegister(8, pending) }())
  #expect({ state.installListRegisterFirstEmpty(pending) }() == 0)
  let validated = try #require(ArmVirtualGICCpuInterfaceSnapshot(words: state.snapshot.words))
  #expect(validated.restore() == state)
}

@Test func virtualGICCPUInterfaceStateMutationRefusalIsAtomic() throws {
  let capabilities = try #require(snapshotCapabilities())
  var state = try #require(ArmVirtualGICCpuInterfaceState(
    capabilities: capabilities,
    vmControl: snapshotVMControl(),
    hypervisorControl: snapshotHCR(),
    listRegisters: ArmVirtualGICListRegisterBank(capabilities: capabilities),
    activePriorities: ArmVirtualGICActivePriorities(capabilities: capabilities)))
  let original = state
  let noncanonical = try #require(ArmVirtualGICListRegister(
    virtualInterruptID: 42, priority: 0x41, group1: false, state: .pending))

  #expect({ !state.writeListRegister(0, noncanonical) }())
  #expect(state == original)
  #expect({ state.installListRegisterFirstEmpty(noncanonical) }() == nil)
  #expect(state == original)

  var raw = [UInt64](repeating: 0, count: 16)
  raw[0] = noncanonical.rawValue
  let refused = raw.withUnsafeBufferPointer { state.foldRawMachineListRegisters($0) }
  #expect(!refused)
  #expect(state == original)
}
