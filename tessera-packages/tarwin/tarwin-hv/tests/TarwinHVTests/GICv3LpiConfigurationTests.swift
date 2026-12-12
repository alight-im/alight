import Testing

@testable import TarwinHV

private struct TestTableMemory: VGicv3LpiTableMemory {
  var bytes: [UInt64: UInt8] = [:]
  var failingAddresses: Set<UInt64> = []

  mutating func readByte(physical: UInt64) -> UInt8? {
    if failingAddresses.contains(physical) { return nil }
    return bytes[physical] ?? 0
  }
}

private func configuredITS() -> VGicv3ITS {
  var table = VGicv3ITS(cpuCount: 2, lpiLimit: 65536)!
  _ = table.mapDevice(0, eventBits: 2)
  _ = table.mapCollection(0, cpu: 0)
  _ = table.mapCollection(1, cpu: 1)
  _ = table.mapInterrupt(device: 0, event: 0, collection: 0, intid: 8300)
  _ = table.mapInterrupt(device: 0, event: 1, collection: 1, intid: 8400)
  return table
}

@Test func lpiTableBindingValidatesShapeBeforeReplacingState() throws {
  var table = VGicv3LpiConfigurationTable()
  #expect(!table.bound)
  #expect(table.byteAddress(intid: 8300) == nil)

  // Widths that cannot count to the first LPI, widths beyond the interrupt
  // identifier type, and misaligned bases never bind.
  #expect(!table.bind(base: 0x1000, identifierBits: 13))
  #expect(!table.bind(base: 0x1000, identifierBits: 33))
  #expect(!table.bind(base: 0x1800, identifierBits: 14))
  #expect(!table.bound)

  // A base so high that the table's last byte wraps the physical address
  // space is arithmetic evidence of no representable table.
  #expect(!table.bind(base: UInt64.max & ~UInt64(4095), identifierBits: 32))
  #expect(!table.bound)

  #expect(table.bind(base: 0x0000_0001_0000_0000, identifierBits: 16))
  #expect(table.bound && table.base == 0x0000_0001_0000_0000 && table.identifierBits == 16)

  // A failed rebind keeps the previous exact binding rather than dropping
  // or halving it.
  #expect(!table.bind(base: 0x2000 + 1, identifierBits: 16))
  #expect(table.bound && table.base == 0x0000_0001_0000_0000)

  table.unbind()
  #expect(!table.bound && table.byteAddress(intid: 8300) == nil)
}

@Test func lpiTableByteAddressesFollowArchitecturalIndexing() throws {
  var table = VGicv3LpiConfigurationTable()
  #expect(table.bind(base: 0x4000, identifierBits: 16))
  // The byte of INTID 8192 is at the base; every further LPI is one byte on,
  // indexed by identifier minus the architectural base.
  #expect(table.byteAddress(intid: 8192) == 0x4000)
  #expect(table.byteAddress(intid: 8300) == 0x4000 + 108)
  // Non-LPI identifiers have no configuration in this table at all.
  #expect(table.byteAddress(intid: 8191) == nil)
  #expect(table.byteAddress(intid: 0) == nil)
  // An identifier outside the bound width is not in this table; 2^16 - 1 is
  // the last representable identifier of a sixteen-bit table.
  #expect(table.byteAddress(intid: 65535) == 0x4000 + 65535 - 8192)
  #expect(table.byteAddress(intid: 65536) == nil)
}

@Test func configurationByteDecodingIsExactAndTotal() {
  let disabled = VGicv3LpiConfigurationByte(0x00)
  #expect(!disabled.enabled && disabled.priority == 0)
  let enabledLow = VGicv3LpiConfigurationByte(0x01)
  #expect(enabledLow.enabled && enabledLow.priority == 0)
  // Bits [7:2] are the priority in place; bit one is not part of either
  // field and never changes the decoded meaning.
  let prioritized = VGicv3LpiConfigurationByte(0xa1)
  #expect(prioritized.enabled && prioritized.priority == 0xa0)
  let withReservedBit = VGicv3LpiConfigurationByte(0xa3)
  #expect(withReservedBit.enabled && withReservedBit.priority == 0xa0)
  let full = VGicv3LpiConfigurationByte(0xff)
  #expect(full.enabled && full.priority == 0xfc)
}

@Test func invSynchronizationAppliesExactGuestByteAtomically() throws {
  var its = configuredITS()
  var table = VGicv3LpiConfigurationTable()
  #expect(table.bind(base: 0x8000, identifierBits: 16))
  var memory = TestTableMemory()
  // INTID 8300's byte lives at base + 108: enabled at priority 0x40.
  memory.bytes[0x8000 + 108] = 0x41

  #expect(its.synchronizeConfiguration(device: 0, event: 0, table: table, memory: &memory))
  let translation = try #require(its.translation(device: 0, event: 0))
  #expect(translation.priority == 0x40)
  // The applied enable now gates delivery exactly like a hypervisor-set one.
  _ = its.postInterrupt(device: 0, event: 0)
  #expect(its.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8300)
}

@Test func invSynchronizationFailureInventsNeitherEnableNorPriority() throws {
  var its = configuredITS()
  _ = its.setInterruptEnabled(device: 0, event: 0, true)
  _ = its.setInterruptPriority(device: 0, event: 0, priority: 0x20)
  var table = VGicv3LpiConfigurationTable()
  var memory = TestTableMemory()

  // An unbound table proves no byte; the cached values keep their previous
  // exact state rather than regressing toward either default.
  #expect(!its.synchronizeConfiguration(device: 0, event: 0, table: table, memory: &memory))
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)
  _ = its.postInterrupt(device: 0, event: 0)
  #expect(its.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8300)

  // A machine-memory failure is the same fail-closed outcome.
  #expect(table.bind(base: 0x8000, identifierBits: 16))
  memory.failingAddresses.insert(0x8000 + 108)
  #expect(!its.synchronizeConfiguration(device: 0, event: 0, table: table, memory: &memory))
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)

  // A missing translation fails before any memory access at all.
  #expect(!its.synchronizeConfiguration(device: 0, event: 3, table: table, memory: &memory))
}

@Test func invallSynchronizesEveryTranslationTargetingTheCpu() throws {
  var its = configuredITS()
  var table = VGicv3LpiConfigurationTable()
  #expect(table.bind(base: 0x8000, identifierBits: 16))
  var memory = TestTableMemory()
  memory.bytes[0x8000 + 108] = 0x41  // 8300: enabled, priority 0x40
  memory.bytes[0x8000 + 208] = 0x80  // 8400: disabled, priority 0x80

  // Make cpu 1's interrupt deliverable first, so the synchronization below
  // is provably what disables it and re-prices it.
  _ = its.setInterruptEnabled(device: 0, event: 1, true)
  _ = its.setInterruptPriority(device: 0, event: 1, priority: 0x10)
  _ = its.postInterrupt(device: 0, event: 1)
  #expect(its.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8400)

  #expect(its.synchronizeAllConfigurations(cpu: 0, table: table, memory: &memory))
  #expect(its.translation(device: 0, event: 0)?.priority == 0x40)
  // Only cpu 0's translations were in the pass; cpu 1's are untouched.
  #expect(its.translation(device: 0, event: 1)?.priority == 0x10)
  #expect(its.synchronizeAllConfigurations(cpu: 1, table: table, memory: &memory))
  #expect(its.translation(device: 0, event: 1)?.priority == 0x80)

  // The cpu-0 interrupt now delivers; the cpu-1 byte decoded disabled, so
  // its posted edge is latched but never deliverable.
  _ = its.postInterrupt(device: 0, event: 0)
  _ = its.postInterrupt(device: 0, event: 1)
  #expect(its.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8300)
  #expect(its.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff) == nil)

  // A cpu outside the machine fails before any enumeration.
  #expect(!its.synchronizeAllConfigurations(cpu: 2, table: table, memory: &memory))
  #expect(!its.synchronizeAllConfigurations(cpu: -1, table: table, memory: &memory))
}

@Test func invallStopsAtTheFirstUnprovenByte() throws {
  var its = configuredITS()
  var table = VGicv3LpiConfigurationTable()
  #expect(table.bind(base: 0x8000, identifierBits: 16))
  var memory = TestTableMemory()
  memory.bytes[0x8000 + 108] = 0x41
  memory.failingAddresses.insert(0x8000 + 208)

  // cpu 1's only byte cannot be proven: the pass reports failure and never
  // claims a completed invalidation.
  #expect(!its.synchronizeAllConfigurations(cpu: 1, table: table, memory: &memory))
  // cpu 0's byte is independent of that failure and synchronizes exactly.
  #expect(its.synchronizeAllConfigurations(cpu: 0, table: table, memory: &memory))
  #expect(its.translation(device: 0, event: 0)?.priority == 0x40)
}

@Test func translationEnumerationIsBoundedCopiesInPoolOrder() throws {
  var its = configuredITS()
  var visited: [UInt32] = []
  its.forEachTranslation(cpu: 0) { visited.append($0.intid) }
  #expect(visited == [8300])
  visited = []
  its.forEachTranslation(cpu: 1) { visited.append($0.intid) }
  #expect(visited == [8400])
  // An out-of-range cpu enumerates nothing rather than scanning garbage.
  visited = []
  its.forEachTranslation(cpu: 7) { visited.append($0.intid) }
  #expect(visited.isEmpty)
  // Mutating the visited copy cannot reach the slot behind the boundary.
  var copy = try #require(its.translation(device: 0, event: 0))
  copy = VGicItsTranslation(
    device: copy.device, event: copy.event, collection: copy.collection,
    intid: copy.intid, cpu: copy.cpu, priority: 0x01)
  #expect(its.translation(device: 0, event: 0)?.priority == 0x80)
}
