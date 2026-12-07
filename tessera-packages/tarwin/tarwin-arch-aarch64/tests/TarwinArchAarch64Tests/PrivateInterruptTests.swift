import Testing

@testable import TarwinArchAarch64

/// A behavioral model of one redistributor's private-interrupt register file.
/// Set/clear registers have their architectural side effects rather than
/// behaving as ordinary memory, so tests observe the ownership state produced
/// by the implementation instead of restating register constants.
struct PrivateMachine: ArmGICPrivateInterruptMachine {
  var typer: UInt64
  var control: UInt32 = 0
  var group = [UInt32](repeating: 0, count: 3)
  var modifier = [UInt32](repeating: 0, count: 3)
  var enabled = [UInt32](repeating: 0, count: 3)
  var pending = [UInt32](repeating: 0, count: 3)
  var active = [UInt32](repeating: 0, count: 3)
  var priority = [UInt8](repeating: 0, count: 80)
  var configuration = [UInt32](repeating: 0, count: 5)
  var neverSettles = false
  var dropsWrites = false
  var dropWritesAfterCount: Int? = nil
  var writeCount = 0
  var synchronizations = 0

  init(ppiEncoding: UInt64 = 2) {
    typer = ppiEncoding << 27
  }

  mutating func readRedistributorTyper() -> UInt64 { typer }

  mutating func readRedistributorControl() -> UInt32 {
    neverSettles ? ArmGICRedistributorControl.registerWritePending : 0
  }

  private static func wordIndex(_ offset: UInt64, base: UInt64) -> Int? {
    guard offset >= base, (offset - base) & 3 == 0 else { return nil }
    return Int((offset - base) / 4)
  }

  private static func byteIndex(_ offset: UInt64, base: UInt64) -> Int? {
    offset >= base ? Int(offset - base) : nil
  }

  mutating func readPrivateWord(at offset: UInt64) -> UInt32 {
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.group.baseOffset),
      index < group.count
    { return group[index] }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.groupModifier.baseOffset),
      index < modifier.count
    { return modifier[index] }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.enableSet.baseOffset),
      index < enabled.count
    { return enabled[index] }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.enableClear.baseOffset),
      index < enabled.count
    { return enabled[index] }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.pendingSet.baseOffset),
      index < pending.count
    { return pending[index] }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.pendingClear.baseOffset),
      index < pending.count
    { return pending[index] }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.activeSet.baseOffset),
      index < active.count
    { return active[index] }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.activeClear.baseOffset),
      index < active.count
    { return active[index] }
    if offset >= 0x0c00, (offset - 0x0c00) & 3 == 0 {
      let index = Int((offset - 0x0c00) / 4)
      if index < configuration.count { return configuration[index] }
    }
    return 0
  }

  mutating func writePrivateWord(at offset: UInt64, _ value: UInt32) {
    writeCount += 1
    guard !dropsWrites else { return }
    if let limit = dropWritesAfterCount, writeCount > limit { return }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.group.baseOffset),
      index < group.count
    {
      group[index] = value
      return
    }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.groupModifier.baseOffset),
      index < modifier.count
    {
      modifier[index] = value
      return
    }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.enableSet.baseOffset),
      index < enabled.count
    {
      enabled[index] |= value
      return
    }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.enableClear.baseOffset),
      index < enabled.count
    {
      enabled[index] &= ~value
      return
    }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.pendingSet.baseOffset),
      index < pending.count
    {
      pending[index] |= value
      return
    }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.pendingClear.baseOffset),
      index < pending.count
    {
      pending[index] &= ~value
      return
    }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.activeSet.baseOffset),
      index < active.count
    {
      active[index] |= value
      return
    }
    if let index = Self.wordIndex(offset, base: ArmGICPrivateRegisterKind.activeClear.baseOffset),
      index < active.count
    {
      active[index] &= ~value
      return
    }
    if offset >= 0x0c00, (offset - 0x0c00) & 3 == 0 {
      let index = Int((offset - 0x0c00) / 4)
      if index < configuration.count { configuration[index] = value }
    }
  }

  mutating func readPrivateByte(at offset: UInt64) -> UInt8 {
    guard let index = Self.byteIndex(offset, base: 0x0400), index < priority.count else { return 0 }
    return priority[index]
  }

  mutating func writePrivateByte(at offset: UInt64, _ value: UInt8) {
    writeCount += 1
    if let limit = dropWritesAfterCount, writeCount > limit { return }
    guard !dropsWrites,
      let index = Self.byteIndex(offset, base: 0x0400), index < priority.count
    else { return }
    priority[index] = value
  }

  mutating func synchronizePrivateInterruptWrites() { synchronizations += 1 }

  mutating func forceBit(_ id: UInt32, kind: ArmGICPrivateRegisterKind, set: Bool = true) {
    guard let bit = armGICPrivateRegisterBit(id) else { return }
    let index = Int(bit.word)
    switch kind {
    case .group:
      if set { group[index] |= bit.mask } else { group[index] &= ~bit.mask }
    case .groupModifier:
      if set { modifier[index] |= bit.mask } else { modifier[index] &= ~bit.mask }
    case .enableSet, .enableClear:
      if set { enabled[index] |= bit.mask } else { enabled[index] &= ~bit.mask }
    case .pendingSet, .pendingClear:
      if set { pending[index] |= bit.mask } else { pending[index] &= ~bit.mask }
    case .activeSet, .activeClear:
      if set { active[index] |= bit.mask } else { active[index] &= ~bit.mask }
    }
  }

  mutating func forcePriority(_ id: UInt32, _ value: UInt8) {
    guard let offset = armGICPrivatePriorityOffset(for: id),
      let index = Self.byteIndex(offset, base: 0x0400), index < priority.count
    else { return }
    priority[index] = value
  }

  mutating func forceConfigurationBits(_ id: UInt32, _ bits: UInt8) {
    guard let field = armGICPrivateConfigurationOffset(for: id) else { return }
    let shift = UInt32(field.indexInWord) * 2
    let index = Int((field.offset - 0x0c00) / 4)
    configuration[index] = (configuration[index] & ~(UInt32(3) << shift))
      | (UInt32(bits & 3) << shift)
  }
}

private func prioritySpace(bits: UInt8 = 5) -> ArmGICPrioritySpace {
  ArmGICPrioritySpace(implementedBits: bits)!
}

private func pseudoPolicy(space: ArmGICPrioritySpace? = nil) -> ArmGICPseudoNMIPolicy {
  armGICTarwinPseudoNMIPolicy(space: space ?? prioritySpace())!
}

private func makeLine(
  _ id: UInt32 = 23, trigger: ArmGICTrigger = .level, priority: UInt8? = nil,
  machineTyper: UInt64 = 2 << 27
) -> ArmGICPrivateLine? {
  ArmGICPrivateLine(
    interruptID: id, trigger: trigger,
    priority: priority ?? pseudoPolicy().watchdogPriority,
    redistributorTyper: ArmGICRedistributorTyper(rawValue: machineTyper),
    prioritySpace: prioritySpace())
}

@Test func maskedInstallProgramsThePrivateLineAndKeepsItQuiescent() throws {
  var machine = PrivateMachine()
  let policy = pseudoPolicy()
  let line = try #require(makeLine(23, trigger: .level, priority: policy.watchdogPriority))

  #expect(line.installMasked(machine: &machine, registerWritePolls: 4))
  let state = try #require(ArmGICPrivateLineState.observe(23, machine: &machine))
  #expect(line.matchesMaskedInstall(state))
  #expect(!state.enabled)
  #expect(!state.active)
  #expect(state.group1)
  #expect(!state.groupModifier)
  #expect(state.priority == policy.watchdogPriority)
  #expect(state.trigger == .level)
  #expect(machine.writeCount != 0)
  #expect(machine.synchronizations != 0)
}

@Test func ordinaryAndExtendedPrivateLinesUseDistinctContiguousState() throws {
  var machine = PrivateMachine()
  let ordinary = try #require(makeLine(31, trigger: .edge, priority: 0x20))
  let extended = try #require(makeLine(1056, trigger: .level, priority: 0x40))

  #expect(ordinary.installMasked(machine: &machine, registerWritePolls: 4))
  #expect(extended.installMasked(machine: &machine, registerWritePolls: 4))

  let ordinaryState = try #require(ArmGICPrivateLineState.observe(31, machine: &machine))
  let extendedState = try #require(ArmGICPrivateLineState.observe(1056, machine: &machine))
  #expect(ordinaryState.trigger == .edge)
  #expect(extendedState.trigger == .level)
  #expect(ordinaryState.priority == 0x20)
  #expect(extendedState.priority == 0x40)
  #expect(ordinary.matchesMaskedInstall(ordinaryState))
  #expect(extended.matchesMaskedInstall(extendedState))
}

@Test func coldInstallDrainsAPreOwnershipEdgeLatchBeforePublication() throws {
  var machine = PrivateMachine()
  machine.forceBit(22, kind: .pendingSet)
  let line = try #require(makeLine(22, trigger: .edge, priority: 0x20))

  #expect(line.installMasked(machine: &machine, registerWritePolls: 4))
  let state = try #require(ArmGICPrivateLineState.observe(22, machine: &machine))
  #expect(!state.pending)
  #expect(line.matchesMaskedInstall(state))
}

@Test func foreignMutableStateRefusesInstallationWithoutAWrite() {
  let mutations: [(inout PrivateMachine) -> Void] = [
    { $0.forceBit(23, kind: .enableSet) },
    { $0.forceBit(23, kind: .activeSet) },
    { $0.forceBit(23, kind: .group) },
    { $0.forceBit(23, kind: .groupModifier) },
    { $0.forcePriority(23, 0x20) },
    { $0.forceConfigurationBits(23, 1) },
    { $0.forceConfigurationBits(23, 2) },
  ]
  for mutate in mutations {
    var machine = PrivateMachine()
    mutate(&machine)
    let line = makeLine(23)
    #expect(line != nil)
    if let line {
      #expect(!line.installMasked(machine: &machine, registerWritePolls: 4))
      #expect(machine.writeCount == 0)
    }
  }
}

@Test func maskAndCompleteMoveOnlyTheEnableState() throws {
  var machine = PrivateMachine()
  let line = try #require(makeLine(23, trigger: .level, priority: 0x20))
  #expect(line.installMasked(machine: &machine, registerWritePolls: 4))

  #expect(line.complete(machine: &machine, registerWritePolls: 4))
  var state = try #require(ArmGICPrivateLineState.observe(23, machine: &machine))
  #expect(state.enabled)

  #expect(line.mask(machine: &machine, registerWritePolls: 4))
  state = try #require(ArmGICPrivateLineState.observe(23, machine: &machine))
  #expect(!state.enabled)
  #expect(state.priority == 0x20)
  #expect(state.trigger == .level)
  #expect(state.group1)

  machine.forceBit(23, kind: .pendingSet)
  #expect(line.complete(machine: &machine, registerWritePolls: 4))
  state = try #require(ArmGICPrivateLineState.observe(23, machine: &machine))
  #expect(state.enabled)
  #expect(state.pending)
}

@Test func droppedOrUnsettledInterruptWritesAreNotEvidence() throws {
  var dropped = PrivateMachine()
  let line = try #require(makeLine(23, trigger: .level, priority: 0x20))
  #expect(line.installMasked(machine: &dropped, registerWritePolls: 4))
  #expect(line.complete(machine: &dropped, registerWritePolls: 4))
  dropped.dropsWrites = true
  #expect(!line.mask(machine: &dropped, registerWritePolls: 4))
  let droppedState = try #require(ArmGICPrivateLineState.observe(23, machine: &dropped))
  #expect(droppedState.enabled)

  var unsettled = PrivateMachine()
  unsettled.neverSettles = true
  #expect(!line.installMasked(machine: &unsettled, registerWritePolls: 2))
}

@Test func privateLineAdmissionRejectsWrongNamespaceOrGeometry() {
  #expect(makeLine(15) == nil)
  #expect(makeLine(32) == nil)
  #expect(makeLine(8192) == nil)
  // Encoding zero implements only the sixteen architectural PPIs.
  #expect(makeLine(1056, machineTyper: 0) == nil)
  // A reserved PPInum encoding makes even ordinary private-register geometry unusable.
  #expect(makeLine(23, machineTyper: 7 << 27) == nil)
  // Five priority bits cannot carry a byte with bit two set.
  #expect(makeLine(23, priority: 0x22) == nil)
}

@Test func performanceBindingsUseTheCorrectPseudoNMIPriorityAndFirmwareShape() throws {
  let typer = ArmGICRedistributorTyper(rawValue: 2 << 27)
  let space = prioritySpace()
  let policy = pseudoPolicy(space: space)
  let pmu = ArmFirmwareInterrupt(interruptID: 23, edgeTriggered: false, activeLow: false)
  let overflow = try #require(ArmPerformanceInterruptBinding(
    kind: .pmuOverflow, firmware: pmu, redistributorTyper: typer,
    prioritySpace: space, pseudoNMIPolicy: policy))
  #expect(overflow.line.priority == policy.watchdogPriority)
  #expect(overflow.line.trigger == .level)

  let spe = ArmFirmwareInterrupt(interruptID: 21, edgeTriggered: false, activeLow: false)
  let profiling = try #require(ArmPerformanceInterruptBinding(
    kind: .statisticalProfilingBuffer, firmware: spe, redistributorTyper: typer,
    prioritySpace: space, pseudoNMIPolicy: policy))
  #expect(profiling.line.priority == policy.profilingPriority)
  #expect(profiling.line.trigger == .level)

  let edgeSPE = ArmFirmwareInterrupt(interruptID: 21, edgeTriggered: true, activeLow: false)
  #expect(ArmPerformanceInterruptBinding(
    kind: .statisticalProfilingBuffer, firmware: edgeSPE, redistributorTyper: typer,
    prioritySpace: space, pseudoNMIPolicy: policy) == nil)
  let shared = ArmFirmwareInterrupt(interruptID: 32, edgeTriggered: false, activeLow: false)
  #expect(ArmPerformanceInterruptBinding(
    kind: .pmuOverflow, firmware: shared, redistributorTyper: typer,
    prioritySpace: space, pseudoNMIPolicy: policy) == nil)
}

@Test func privateInterruptAllocationClaimsExactlyOnceAcrossBothRanges() {
  var allocation = ArmGICPrivateInterruptAllocation()
  let initiallyEmpty = allocation.isEmpty
  let claim16 = allocation.claim(16)
  let claim31 = allocation.claim(31)
  let claim1056 = allocation.claim(1056)
  let claim1119 = allocation.claim(1119)
  let duplicate16 = allocation.claim(16)
  let duplicate1119 = allocation.claim(1119)
  let sgi = allocation.claim(15)
  let spi = allocation.claim(32)
  let contains16 = allocation.contains(16)
  let contains1056 = allocation.contains(1056)
  let releaseUnclaimed = allocation.release(17)
  let release16 = allocation.release(16)
  let released16Absent = !allocation.contains(16)
  let reclaim16 = allocation.claim(16)
  let finallyEmpty = allocation.isEmpty

  #expect(initiallyEmpty)
  #expect(claim16)
  #expect(claim31)
  #expect(claim1056)
  #expect(claim1119)
  #expect(!duplicate16)
  #expect(!duplicate1119)
  #expect(!sgi)
  #expect(!spi)
  #expect(contains16)
  #expect(contains1056)
  #expect(!releaseUnclaimed)
  #expect(release16)
  #expect(released16Absent)
  #expect(reclaim16)
  #expect(!finallyEmpty)
}

@Test func everyPrivateIdentifierHasUniqueLinearRegisterState() {
  var seenPriorities = Set<UInt64>()
  var seenConfigurations = Set<UInt64>()
  for integerID in Array(16...31) + Array(1056...1119) {
    let id = UInt32(integerID)
    guard let priority = armGICPrivatePriorityOffset(for: id),
      let configuration = armGICPrivateConfigurationOffset(for: id),
      let bit = armGICPrivateRegisterBit(id)
    else {
      Issue.record("private PPI \(id) has no register state")
      continue
    }
    #expect(seenPriorities.insert(priority).inserted)
    let configurationIdentity = configuration.offset * 32 + UInt64(configuration.indexInWord)
    #expect(seenConfigurations.insert(configurationIdentity).inserted)
    #expect(bit.mask != 0)
  }
  #expect(seenPriorities.count == 80)
  #expect(seenConfigurations.count == 80)
}

@Test func privateLineInstallAndAllocationStayFlatAtScale() throws {
  let clock = ContinuousClock()
  var accepted = 0
  let elapsed = clock.measure {
    for iteration in 0..<20_000 {
      var machine = PrivateMachine()
      let id = UInt32(16 + iteration % 16)
      if let line = makeLine(id, trigger: iteration & 1 == 0 ? .level : .edge, priority: 0x20),
        line.installMasked(machine: &machine, registerWritePolls: 1)
      {
        accepted += 1
      }
      var allocation = ArmGICPrivateInterruptAllocation()
      for integerID in Array(16...31) + Array(1056...1119) where allocation.claim(UInt32(integerID)) {}
      if allocation.contains(31) && allocation.contains(1119) { accepted += 1 }
    }
  }
  #expect(accepted == 40_000)
  print("aarch64 private interrupts: 20000 installs and allocations in \(elapsed)")
}
