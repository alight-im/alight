import Testing

@testable import TarwinHV

private struct RedistributorTestMemory: VGicv3LpiTableMemory {
  var bytes: [UInt64: UInt8] = [:]
  var failingAddresses: Set<UInt64> = []
  var reads: [UInt64] = []

  mutating func readByte(physical: UInt64) -> UInt8? {
    reads.append(physical)
    if failingAddresses.contains(physical) { return nil }
    return bytes[physical] ?? 0
  }
}

private struct VpeConfigurationTestMemory: GICv4VpeConfigurationMemory {
  var writes: [(physical: UInt64, value: UInt8)] = []
  var failingAddresses: Set<UInt64> = []

  mutating func publishConfigurationByte(physical: UInt64, value: UInt8) -> Bool {
    guard !failingAddresses.contains(physical) else { return false }
    writes.append((physical, value))
    return true
  }
}

private final class DirectInvalidationRecording {
  var writes: [UInt64] = []
  var synchronizationSamples = 0
}

private struct DirectInvalidationTestPort: GICv4RedistributorInvalidationPort {
  let recording: DirectInvalidationRecording
  var completeAfterSamples = 1
  var acceptWrites = true

  init(recording: DirectInvalidationRecording = DirectInvalidationRecording()) {
    self.recording = recording
  }

  var writes: [UInt64] { recording.writes }
  var synchronizationSamples: Int { recording.synchronizationSamples }

  mutating func writeInvalidateRegister(_ value: UInt64) -> Bool {
    guard acceptWrites else { return false }
    recording.writes.append(value)
    return true
  }

  mutating func invalidationSynchronized() -> Bool {
    recording.synchronizationSamples += 1
    return recording.synchronizationSamples >= completeAfterSamples
  }
}

private func redistributorFixture()
  -> (VGicv3ITS, VGicv3LpiRedistributor<RedistributorTestMemory>)
{
  var its = VGicv3ITS(cpuCount: 2, lpiLimit: 65536)!
  _ = its.mapDevice(0, eventBits: 2)
  _ = its.mapCollection(0, cpu: 0)
  _ = its.mapCollection(1, cpu: 1)
  _ = its.mapInterrupt(device: 0, event: 0, collection: 0, intid: 8300)
  _ = its.mapInterrupt(device: 0, event: 1, collection: 1, intid: 8400)
  let redistributor = VGicv3LpiRedistributor(cpuCount: 2, memory: RedistributorTestMemory())!
  return (its, redistributor)
}

private func propertiesWire(base: UInt64, identifierBits: UInt8 = 16, attributes: UInt64 = 0)
  -> UInt64
{
  base | UInt64(identifierBits - 1) | attributes
}

@Test func redistributorPropertiesBaseUsesExactWireEvidenceAndResetReadback() throws {
  var redistributor = try #require(
    VGicv3LpiRedistributor(cpuCount: 2, memory: RedistributorTestMemory()))
  #expect(redistributor.propertiesBase(cpu: 0) == 0)
  #expect(redistributor.propertiesBase(cpu: 1) == 0)
  #expect(redistributor.propertiesBase(cpu: -1) == nil)
  #expect(redistributor.propertiesBase(cpu: 2) == nil)

  let attributes = UInt64(0x2) << 7 | UInt64(0x3) << 10 | UInt64(0x5) << 56
  let wire = propertiesWire(base: 0x0000_0001_0000_0000, attributes: attributes)
  #expect(redistributor.writePropertiesBase(cpu: 0, value: wire))
  #expect(redistributor.propertiesBase(cpu: 0) == wire)
  #expect(redistributor.propertiesBase(cpu: 1) == 0)

  // Malformed reserved evidence and arithmetic outside the architectural
  // table shape are rejected before replacement; neither drops the proven
  // binding already in use.
  #expect(!redistributor.writePropertiesBase(cpu: 0, value: wire | UInt64(1) << 5))
  #expect(!redistributor.writePropertiesBase(cpu: 0, value: wire | UInt64(1) << 63))
  #expect(!redistributor.writePropertiesBase(cpu: 0, value: 0x1800 | 15))
  #expect(!redistributor.writePropertiesBase(cpu: 2, value: wire))
  #expect(redistributor.propertiesBase(cpu: 0) == wire)
}

@Test func invalidateLpiWireDecodeAcceptsOnlyThePhysicalLpiForm() {
  #expect(VGicv3LpiRedistributorWire.invalidateLpiInterrupt(8192) == 8192)
  #expect(VGicv3LpiRedistributorWire.invalidateLpiInterrupt(0x00ff_ffff) == 0x00ff_ffff)
  // Interrupts below the LPI base, encodings beyond the architectural
  // twenty-four-bit LPI space, and the host virtual form's V/vPEID bits are
  // all malformed on this outer-guest redistributor lane.
  #expect(VGicv3LpiRedistributorWire.invalidateLpiInterrupt(8191) == nil)
  #expect(VGicv3LpiRedistributorWire.invalidateLpiInterrupt(0x0100_0000) == nil)
  #expect(VGicv3LpiRedistributorWire.invalidateLpiInterrupt(UInt64(1) << 63 | 8300) == nil)
  #expect(VGicv3LpiRedistributorWire.invalidateLpiInterrupt(UInt64(7) << 32 | 8300) == nil)
  #expect(VGicv3LpiRedistributorWire.invalidateAllValueIsExact(0))
  #expect(!VGicv3LpiRedistributorWire.invalidateAllValueIsExact(1))
  #expect(!VGicv3LpiRedistributorWire.invalidateAllValueIsExact(UInt64(1) << 63))
}

@Test func invalidateLpiSynchronizesOnlyTheNamedInterruptOnThatRedistributor() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  #expect(redistributor.writePropertiesBase(cpu: 1, value: propertiesWire(base: 0x9000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x41  // 8300 enabled, priority 0x40
  redistributor.configurationTables.memory.bytes[0x9000 + 208] = 0x21  // 8400 enabled, priority 0x20

  #expect(redistributor.invalidateLpi(cpu: 0, value: 8300, its: &its))
  #expect(its.translation(device: 0, event: 0)?.priority == 0x40)
  // The same register operation does not touch an interrupt of another
  // redistributor, even though both translations share the one virtual ITS.
  #expect(its.translation(device: 0, event: 1)?.priority == 0x80)
  #expect(redistributor.configurationTables.memory.reads == [0x8000 + 108])

  _ = its.postInterrupt(device: 0, event: 0)
  #expect(its.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8300)

  #expect(redistributor.invalidateLpi(cpu: 1, value: 8400, its: &its))
  #expect(its.translation(device: 0, event: 1)?.priority == 0x20)
  _ = its.postInterrupt(device: 0, event: 1)
  #expect(its.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8400)
}

@Test func invalidateLpiWithoutACachedTranslationCompletesWithoutMemoryEvidence() throws {
  var (its, redistributor) = redistributorFixture()
  // INTID 8500 has no translation at all, so there is no cached copy whose
  // configuration could need reloading. No table binding or memory read is
  // architectural evidence needed for that completed invalidation.
  #expect(redistributor.invalidateLpi(cpu: 0, value: 8500, its: &its))
  #expect(redistributor.configurationTables.memory.reads.isEmpty)

  // Architectural LPI identifiers beyond this machine's implemented limit
  // cannot name a translation either; invalidating one is the same no-op
  // completion rather than malformed input.
  #expect(redistributor.invalidateLpi(cpu: 0, value: 66000, its: &its))
  #expect(redistributor.configurationTables.memory.reads.isEmpty)

  // A matching INTID cached on another redistributor is likewise not this
  // redistributor's copy: cpu 0 has only 8300, so invalidating 8400 there is
  // a no-op success rather than cross-cache synchronization.
  #expect(redistributor.invalidateLpi(cpu: 0, value: 8400, its: &its))
  #expect(its.translation(device: 0, event: 1)?.priority == 0x80)
  #expect(redistributor.configurationTables.memory.reads.isEmpty)
}

@Test func invalidateLpiRejectsMalformedValuesAndUnprovenBytesWithoutMutation() throws {
  var (its, redistributor) = redistributorFixture()
  _ = its.setInterruptEnabled(device: 0, event: 0, true)
  _ = its.setInterruptPriority(device: 0, event: 0, priority: 0x20)
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))

  #expect(!redistributor.invalidateLpi(cpu: 0, value: 8191, its: &its))
  #expect(!redistributor.invalidateLpi(cpu: 0, value: UInt64(1) << 63 | 8300, its: &its))
  #expect(!redistributor.invalidateLpi(cpu: 2, value: 8300, its: &its))
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)
  #expect(redistributor.configurationTables.memory.reads.isEmpty)

  redistributor.configurationTables.memory.failingAddresses.insert(0x8000 + 108)
  #expect(!redistributor.invalidateLpi(cpu: 0, value: 8300, its: &its))
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)
  #expect(redistributor.configurationTables.memory.reads == [0x8000 + 108])
}

@Test func invalidateAllUsesTheRedistributorsOwnTableForEveryCurrentTarget() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  #expect(redistributor.writePropertiesBase(cpu: 1, value: propertiesWire(base: 0x9000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x41
  redistributor.configurationTables.memory.bytes[0x9000 + 108] = 0x21
  redistributor.configurationTables.memory.bytes[0x9000 + 208] = 0xe1

  // MOVALL changes effective redistributor targets without changing the
  // architectural collection ownership used by an ITS INVALL command. The
  // redistributor INVALLR operation is deliberately target-scoped instead:
  // both translations now target cpu 1, so both synchronize through cpu 1's
  // own property table.
  #expect(its.moveAllInterrupts(from: 0, to: 1))
  #expect(redistributor.invalidateAllLpis(cpu: 1, value: 0, its: &its))
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)
  #expect(its.translation(device: 0, event: 1)?.priority == 0xe0)
  #expect(redistributor.configurationTables.memory.reads == [0x9000 + 108, 0x9000 + 208])

  // cpu 0 now has no cached target, so INVALLR completes without reading
  // even though its table is bound.
  let readsBefore = redistributor.configurationTables.memory.reads.count
  #expect(redistributor.invalidateAllLpis(cpu: 0, value: 0, its: &its))
  #expect(redistributor.configurationTables.memory.reads.count == readsBefore)
}

@Test func invalidateAllRejectsMalformedInputAndStopsAtUnprovenEvidence() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 1, value: propertiesWire(base: 0x9000)))
  redistributor.configurationTables.memory.bytes[0x9000 + 208] = 0xe1
  #expect(!redistributor.invalidateAllLpis(cpu: 1, value: 1, its: &its))
  #expect(!redistributor.invalidateAllLpis(cpu: 2, value: 0, its: &its))
  #expect(redistributor.configurationTables.memory.reads.isEmpty)

  redistributor.configurationTables.memory.failingAddresses.insert(0x9000 + 208)
  #expect(!redistributor.invalidateAllLpis(cpu: 1, value: 0, its: &its))
  #expect(its.translation(device: 0, event: 1)?.priority == 0x80)
  #expect(redistributor.configurationTables.memory.reads == [0x9000 + 208])
}

@Test func invalidationDoesNotRetroactivelyChangeAcknowledgedRunningPriority() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(its.setInterruptEnabled(device: 0, event: 0, true))
  #expect(its.setInterruptPriority(device: 0, event: 0, priority: 0x40))
  #expect(its.postInterrupt(device: 0, event: 0))
  let pending = try #require(
    its.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff))
  #expect(its.acknowledge(pending))
  #expect(its.activePriority(cpu: 0) == 0x40)

  // INV reloads the cached configuration used for later delivery decisions.
  // The already acknowledged interrupt's running priority is CPU-interface
  // state and remains the priority latched at acknowledgement until EOI.
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0xe1
  #expect(redistributor.invalidateLpi(cpu: 0, value: 8300, its: &its))
  #expect(its.translation(device: 0, event: 0)?.priority == 0xe0)
  #expect(its.activePriority(cpu: 0) == 0x40)

  #expect(its.endOfInterrupt(cpu: 0, intid: 8300))
  #expect(its.activePriority(cpu: 0) == 0xff)
  #expect(its.postInterrupt(device: 0, event: 0))
  #expect(
    its.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.priority == 0xe0)
}


@Test func vpeConfigurationTableUsesTheArchitecturalByteIndexAndWidth() throws {
  let table = try #require(GICv4VpeConfigurationTable(base: 0x0004_0000, identifierBits: 14))
  #expect(table.byteAddress(intid: 8192) == 0x0004_0000)
  #expect(table.byteAddress(intid: 16383) == 0x0004_0000 + 8191)
  #expect(table.byteAddress(intid: 8191) == nil)
  #expect(table.byteAddress(intid: 16384) == nil)
  #expect(GICv4VpeConfigurationTable(base: 0x0004_8000, identifierBits: 14) == nil)
  #expect(GICv4VpeConfigurationTable(base: UInt64(1) << 52, identifierBits: 14) == nil)
  #expect(GICv4VpeConfigurationTable(base: 0x0004_0000, identifierBits: 13) == nil)
  #expect(GICv4VpeConfigurationTable(base: 0x0004_0000, identifierBits: 33) == nil)
  let wide = try #require(GICv4VpeConfigurationTable(base: 0x0004_0000, identifierBits: 32))
  #expect(wide.byteAddress(intid: 0x00ff_ffff) != nil)
  #expect(wide.byteAddress(intid: 0x0100_0000) == nil)

  var memory = VpeConfigurationTestMemory()
  #expect(table.publish(intid: 8192, configuration: VGicv3LpiConfigurationByte(0x21), memory: &memory))
  #expect(!table.publish(intid: 16384, configuration: VGicv3LpiConfigurationByte(0x21), memory: &memory))
  #expect(memory.writes.count == 1)
  #expect(memory.writes[0].physical == 0x0004_0000 && memory.writes[0].value == 0x23)
}

@Test func directInjectionMirrorCompletesSingleInvalidationBeforeSuccess() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x21
  let vpe = GICv4Vpe(id: 5, doorbell: 9000)
  let recording = DirectInvalidationRecording()
  var physical = GICv4RedistributorInvalidator(
    port: DirectInvalidationTestPort(recording: recording), completionPolls: 2)
  let vpeTable = try #require(GICv4VpeConfigurationTable(base: 0x0002_0000, identifierBits: 16))
  var vpeMemory = VpeConfigurationTestMemory()
  var publications: [(intid: UInt32, enabled: Bool, priority: UInt8)] = []
  var publicationSawHardwareWrite = false

  #expect(
    redistributor.invalidateLpiWithDirectInjection(
      cpu: 0, value: 8300, its: &its, vpe: vpe, physical: &physical
    ) { intid, configuration in
      publicationSawHardwareWrite = publicationSawHardwareWrite || !recording.writes.isEmpty
      publications.append((intid, configuration.enabled, configuration.priority))
      return vpeTable.publish(intid: intid, configuration: configuration, memory: &vpeMemory)
    })
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)
  #expect(publications.count == 1)
  #expect(publications[0].intid == 8300 && publications[0].enabled)
  #expect(publications[0].priority == 0x20)
  #expect(vpeMemory.writes.count == 1)
  #expect(vpeMemory.writes[0].physical == 0x0002_0000 + 108)
  // The guest byte's ignored bit one was zero. Physical republication still
  // encodes non-secure Group 1 because that is the group virtual LPI delivery
  // uses; copying the zero would make hardware behavior diverge.
  #expect(vpeMemory.writes[0].value == 0x23)
  // The physical table publication is strictly before the invalidation
  // register write; hardware must not reload the stale byte it replaces.
  #expect(!publicationSawHardwareWrite)
  let expected = UInt64(1) << 63 | UInt64(5) << 32 | 8300
  #expect(physical.port.writes == [expected])
  #expect(physical.port.synchronizationSamples == 1)
}

@Test func directInjectionMirrorDoesNotWriteHardwareWhenPublicationFails() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x21
  let vpe = GICv4Vpe(id: 5, doorbell: 9000)
  var physical = GICv4RedistributorInvalidator(
    port: DirectInvalidationTestPort(), completionPolls: 2)

  #expect(
    !redistributor.invalidateLpiWithDirectInjection(
      cpu: 0, value: 8300, its: &its, vpe: vpe, physical: &physical
    ) { _, _ in false })
  #expect(physical.port.writes.isEmpty)
  #expect(physical.port.synchronizationSamples == 0)
  #expect(its.translation(device: 0, event: 0)?.priority == 0x80)
}

@Test func directInjectionMirrorDoesNotWriteHardwareForVirtualFailure() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.failingAddresses.insert(0x8000 + 108)
  let vpe = GICv4Vpe(id: 5, doorbell: 9000)
  var physical = GICv4RedistributorInvalidator(
    port: DirectInvalidationTestPort(), completionPolls: 2)

  #expect(
    !redistributor.invalidateLpiWithDirectInjection(
      cpu: 0, value: 8191, its: &its, vpe: vpe, physical: &physical) { _, _ in true })
  #expect(
    !redistributor.invalidateLpiWithDirectInjection(
      cpu: 0, value: 8300, its: &its, vpe: vpe, physical: &physical) { _, _ in true })
  #expect(physical.port.writes.isEmpty)
  #expect(physical.port.synchronizationSamples == 0)
}

@Test func directInjectionMirrorReportsWriteAndCompletionFailureExactly() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x21
  let vpe = GICv4Vpe(id: 5, doorbell: 9000)
  var rejectedPort = DirectInvalidationTestPort()
  rejectedPort.acceptWrites = false
  var rejected = GICv4RedistributorInvalidator(port: rejectedPort, completionPolls: 2)
  #expect(
    !redistributor.invalidateLpiWithDirectInjection(
      cpu: 0, value: 8300, its: &its, vpe: vpe, physical: &rejected) { _, _ in true })
  #expect(rejected.port.writes.isEmpty)
  #expect(rejected.port.synchronizationSamples == 0)

  var timeoutPort = DirectInvalidationTestPort()
  timeoutPort.completeAfterSamples = Int.max
  var timeout = GICv4RedistributorInvalidator(port: timeoutPort, completionPolls: 2)
  #expect(
    !redistributor.invalidateLpiWithDirectInjection(
      cpu: 0, value: 8300, its: &its, vpe: vpe, physical: &timeout) { _, _ in true })
  let expected = UInt64(1) << 63 | UInt64(5) << 32 | 8300
  #expect(timeout.port.writes == [expected])
  // Two additional samples after the first means exactly three reads of
  // GICR_SYNCR before completion evidence is exhausted.
  #expect(timeout.port.synchronizationSamples == 3)
  // Completion evidence was lost before the virtual cache slot could be
  // committed. False is therefore the consistency-failure boundary documented
  // by the composition, not a hidden software-injection fallback.
  #expect(its.translation(device: 0, event: 0)?.priority == 0x80)
}

@Test func directInjectionMirrorWithoutACachedCopyCompletesWithoutHardwareEvidence() throws {
  var (its, redistributor) = redistributorFixture()
  let vpe = GICv4Vpe(id: 5, doorbell: 9000)
  var physical = GICv4RedistributorInvalidator(
    port: DirectInvalidationTestPort(), completionPolls: 2)

  // Neither an unimplemented architectural INTID nor an INTID implemented
  // only on another redistributor is a cache entry of this redistributor.
  // Direct injection therefore needs no physical invalidate operation either.
  #expect(
    redistributor.invalidateLpiWithDirectInjection(
      cpu: 0, value: 66000, its: &its, vpe: vpe, physical: &physical) { _, _ in true })
  #expect(
    redistributor.invalidateLpiWithDirectInjection(
      cpu: 0, value: 8400, its: &its, vpe: vpe, physical: &physical) { _, _ in true })
  #expect(physical.port.writes.isEmpty)
  #expect(physical.port.synchronizationSamples == 0)
  #expect(redistributor.configurationTables.memory.reads.isEmpty)

  #expect(its.moveAllInterrupts(from: 0, to: 1))
  #expect(
    redistributor.invalidateAllLpisWithDirectInjection(
      cpu: 0, value: 0, its: &its, vpe: vpe, physical: &physical) { _, _ in true })
  #expect(physical.port.writes.isEmpty)
  #expect(physical.port.synchronizationSamples == 0)
  #expect(redistributor.configurationTables.memory.reads.isEmpty)
}

@Test func directInjectionMirrorPublishesEveryByteBeforeVirtualInvalidateAll() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x21
  redistributor.configurationTables.memory.bytes[0x8000 + 208] = 0xe1
  #expect(its.moveAllInterrupts(from: 1, to: 0))
  let vpe = GICv4Vpe(id: 5, doorbell: 9000)
  let recording = DirectInvalidationRecording()
  var physical = GICv4RedistributorInvalidator(
    port: DirectInvalidationTestPort(recording: recording), completionPolls: 0)
  var publications: [(intid: UInt32, priority: UInt8)] = []
  var publicationSawHardwareWrite = false

  #expect(
    redistributor.invalidateAllLpisWithDirectInjection(
      cpu: 0, value: 0, its: &its, vpe: vpe, physical: &physical
    ) { intid, configuration in
      publicationSawHardwareWrite = publicationSawHardwareWrite || !recording.writes.isEmpty
      publications.append((intid, configuration.priority))
      return true
    })
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)
  #expect(its.translation(device: 0, event: 1)?.priority == 0xe0)
  #expect(publications.count == 2)
  #expect(publications[0].intid == 8300 && publications[0].priority == 0x20)
  #expect(publications[1].intid == 8400 && publications[1].priority == 0xe0)
  // One invalidate-all is legal only because both configuration bytes were
  // already visible in the physical table. Interleaving publication after
  // that write would leave silicon with the stale bytes it was meant to drop.
  #expect(!publicationSawHardwareWrite)
  #expect(physical.port.writes == [UInt64(1) << 63 | UInt64(5) << 32])
  #expect(physical.port.synchronizationSamples == 1)
  #expect(GICv4Command.invalidateAllRegister(vpe: 5) == UInt64(1) << 63 | UInt64(5) << 32)
}

@Test func directInjectionInvalidateAllPublicationFailurePrecedesHardwareAndCommit() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x21
  redistributor.configurationTables.memory.bytes[0x8000 + 208] = 0xe1
  #expect(its.moveAllInterrupts(from: 1, to: 0))
  let vpe = GICv4Vpe(id: 5, doorbell: 9000)
  var physical = GICv4RedistributorInvalidator(
    port: DirectInvalidationTestPort(), completionPolls: 0)
  var publications = 0

  #expect(
    !redistributor.invalidateAllLpisWithDirectInjection(
      cpu: 0, value: 0, its: &its, vpe: vpe, physical: &physical
    ) { _, _ in
      publications += 1
      return publications == 1
    })
  #expect(publications == 2)
  #expect(physical.port.writes.isEmpty)
  #expect(physical.port.synchronizationSamples == 0)
  #expect(its.translation(device: 0, event: 0)?.priority == 0x80)
  #expect(its.translation(device: 0, event: 1)?.priority == 0x80)
}

@Test func itsInvCommandCompletesDirectInjectionInvalidationBeforeCacheCommit() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x21
  let command: ItsCommand = [0x0c, 0, 0, 0]  // device zero, event zero
  let vpe = GICv4Vpe(id: 5, doorbell: 9000)
  var physical = GICv4RedistributorInvalidator(
    port: DirectInvalidationTestPort(), completionPolls: 0)

  var directBytes: [(enabled: Bool, priority: UInt8)] = []
  #expect(
    its.execute(command: command, lpiConfiguration: &redistributor.configurationTables) {
      cpu, intid, configuration in
      directBytes.append((configuration.enabled, configuration.priority))
      return cpu == 0 && intid == 8300 && physical.invalidateLpi(vpe: vpe, intid: intid)
    })
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)
  #expect(directBytes.count == 1)
  #expect(directBytes[0].enabled && directBytes[0].priority == 0x20)
  #expect(physical.port.writes == [UInt64(1) << 63 | UInt64(5) << 32 | 8300])

  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0xe1
  var rejectedPort = DirectInvalidationTestPort()
  rejectedPort.acceptWrites = false
  var rejected = GICv4RedistributorInvalidator(port: rejectedPort, completionPolls: 0)
  #expect(
    !its.execute(command: command, lpiConfiguration: &redistributor.configurationTables) {
      cpu, intid, _ in
      cpu == 0 && intid == 8300 && rejected.invalidateLpi(vpe: vpe, intid: intid)
    })
  // The byte was proven but the direct-injection cache could not be
  // invalidated, so the slot still carries the result of the first completed
  // command rather than the uncommitted newer byte.
  #expect(its.translation(device: 0, event: 0)?.priority == 0x20)

  var consulted = false
  #expect(
    its.execute(
      command: [0x05, 0, 0, 0], lpiConfiguration: &redistributor.configurationTables
    ) { _, _, _ in
      consulted = true
      return false
    })
  #expect(!consulted)
}

@Test func itsInvallCommandUsesTheDirectInjectionBoundaryForEachProvenTarget() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 1, value: propertiesWire(base: 0x9000)))
  redistributor.configurationTables.memory.bytes[0x9000 + 108] = 0x41
  redistributor.configurationTables.memory.bytes[0x9000 + 208] = 0xe1
  #expect(its.moveAllInterrupts(from: 0, to: 1))
  var invalidations: [(Int, UInt32)] = []

  // INVALL names collection zero, but MOVALL moved every effective target to
  // redistributor one. Each proven byte still reaches the hardware boundary
  // before that slot's cache commit; foreign collection one's translation is
  // not synchronized by this command.
  #expect(
    its.execute(command: [0x0d, 0, 0, 0], lpiConfiguration: &redistributor.configurationTables) {
      cpu, intid, _ in
      invalidations.append((cpu, intid))
      return true
    })
  #expect(invalidations.count == 1)
  #expect(invalidations[0].0 == 1 && invalidations[0].1 == 8300)
  #expect(its.translation(device: 0, event: 0)?.priority == 0x40)
  #expect(its.translation(device: 0, event: 1)?.priority == 0x80)
}

/// Redistributor invalidation is synchronous fixed-pool work: the ten-thousandth
/// operation must cost like the first rather than walking a growing history of
/// translations, publications or prior invalidations. The batch medians compare
/// early and late rounds so a regression that retains per-operation evidence is
/// visible even though individual timing samples on a shared machine are noisy.
@Test func invalidateAllCostDoesNotGrowWithInvalidationHistory() throws {
  var (its, redistributor) = redistributorFixture()
  #expect(redistributor.writePropertiesBase(cpu: 0, value: propertiesWire(base: 0x8000)))
  redistributor.configurationTables.memory.bytes[0x8000 + 108] = 0x21
  redistributor.configurationTables.memory.bytes[0x8000 + 208] = 0xe1
  #expect(its.moveAllInterrupts(from: 1, to: 0))
  let batch = 200
  var costs: [Duration] = []
  var completed = 0
  let clock = ContinuousClock()
  for _ in 0..<8 {
    let cost = clock.measure {
      for _ in 0..<batch {
        if redistributor.invalidateAllLpis(cpu: 0, value: 0, its: &its) { completed += 1 }
      }
    }
    costs.append(cost)
  }
  #expect(completed == 8 * batch)
  print("lpi invalidate-all batch times (per \(batch)): \(costs)")
  let early = costs[..<4].sorted()[1]
  let late = costs[4...].sorted()[1]
  #expect(late < early * 4 + .milliseconds(20))
}

@Test func redistributorSynchronizationIsCompleteOnlyForAnExistingCpu() throws {
  let redistributor = try #require(
    VGicv3LpiRedistributor(cpuCount: 2, memory: RedistributorTestMemory()))
  #expect(redistributor.synchronizationComplete(cpu: 0))
  #expect(redistributor.synchronizationComplete(cpu: 1))
  #expect(!redistributor.synchronizationComplete(cpu: -1))
  #expect(!redistributor.synchronizationComplete(cpu: 2))
  #expect(VGicv3LpiRedistributor(cpuCount: 0, memory: RedistributorTestMemory()) == nil)
  #expect(VGicv3LpiRedistributor(cpuCount: 513, memory: RedistributorTestMemory()) == nil)
}
