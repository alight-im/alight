import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private let registryV41ITS: UInt64 = 1 << 1 | 1 << 19 | 1 << 40
private let registryV41RD: UInt64 = 1 << 1 | 1 << 7

private func registryCapabilities(vpeBits: UInt8 = 16) -> GICv4Capabilities {
  guard let capabilities = GICv4Capabilities(
    itsTyper: registryV41ITS, redistributorTyper: registryV41RD, vpeBits: vpeBits)
  else {
    Issue.record("test capability shape rejected")
    return GICv4Capabilities(
      itsTyper: registryV41ITS, redistributorTyper: registryV41RD, vpeBits: 1)!
  }
  return capabilities
}

private final class RegistryTestStorage {
  let buffer: UnsafeMutableRawBufferPointer
  init?(byteCount: Int) {
    guard byteCount > 0 else { return nil }
    buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: max(16, GICv4VpeRegistry.storageAlignment))
  }
  deinit { buffer.deallocate() }
}

private struct RegistryFixture {
  var registry: GICv4VpeRegistry
  let storage: RegistryTestStorage
}

private func registryFixture(
  slotCount: Int, doorbellBase: UInt32 = 9000, doorbellCount: Int, vpeBits: UInt8 = 16
) -> RegistryFixture? {
  guard let bytes = GICv4VpeRegistry.storageBytes(
    slotCount: slotCount, doorbellCount: doorbellCount),
    let storage = RegistryTestStorage(byteCount: bytes),
    let registry = GICv4VpeRegistry(
      storage: storage.buffer, capabilities: registryCapabilities(vpeBits: vpeBits),
      slotCount: slotCount, doorbellBase: doorbellBase, doorbellCount: doorbellCount)
  else { return nil }
  return RegistryFixture(registry: registry, storage: storage)
}

private final class RegistryQueueRecording {
  var batches: [GICv4CommandBatch] = []
  var publishResult = true
  var completionResult = true
}

private struct RegistryQueue: GICv4PhysicalCommandQueue {
  let recording: RegistryQueueRecording
  mutating func publish(_ batch: GICv4CommandBatch) -> Bool {
    guard recording.publishResult else { return false }
    recording.batches.append(batch)
    return true
  }
  mutating func waitForCompletion() -> Bool { recording.completionResult }
}

@Test func vpeRegistryAdmitsOnlyCoherentStorageAndDenseDoorbellWindows() throws {
  #expect(GICv4VpeRegistry.storageBytes(slotCount: 1, doorbellCount: 1) != nil)
  #expect(GICv4VpeRegistry.storageBytes(slotCount: 0, doorbellCount: 1) == nil)
  #expect(GICv4VpeRegistry.storageBytes(slotCount: 65_537, doorbellCount: 1) == nil)
  #expect(GICv4VpeRegistry.storageBytes(slotCount: 1, doorbellCount: 0) == nil)
  #expect(GICv4VpeRegistry.storageBytes(slotCount: 1, doorbellCount: 16_769_025) == nil)

  let bytes = try #require(GICv4VpeRegistry.storageBytes(slotCount: 4, doorbellCount: 4))
  let storage = try #require(RegistryTestStorage(byteCount: bytes))
  let capabilities = registryCapabilities()
  #expect(
    GICv4VpeRegistry(
      storage: storage.buffer, capabilities: capabilities, slotCount: 4,
      doorbellBase: 8192, doorbellCount: 4) != nil)
  #expect(
    GICv4VpeRegistry(
      storage: storage.buffer, capabilities: capabilities, slotCount: 4,
      doorbellBase: 8191, doorbellCount: 4) == nil)
  #expect(
    GICv4VpeRegistry(
      storage: storage.buffer, capabilities: capabilities, slotCount: 4,
      doorbellBase: 0x00ff_ffff, doorbellCount: 2) == nil)
  // A one-bit vPE machine cannot size the registry beyond the identifiers
  // hardware can name, even when caller-pinned memory is available.
  #expect(
    GICv4VpeRegistry(
      storage: storage.buffer, capabilities: registryCapabilities(vpeBits: 1), slotCount: 4,
      doorbellBase: 8192, doorbellCount: 4) == nil)

  let shortStorage = try #require(RegistryTestStorage(byteCount: bytes - 1))
  #expect(
    GICv4VpeRegistry(
      storage: shortStorage.buffer, capabilities: capabilities, slotCount: 4,
      doorbellBase: 8192, doorbellCount: 4) == nil)

  let misalignedAllocation = UnsafeMutableRawBufferPointer.allocate(
    byteCount: bytes + 1, alignment: 16)
  defer { misalignedAllocation.deallocate() }
  let misaligned = UnsafeMutableRawBufferPointer(
    start: misalignedAllocation.baseAddress?.advanced(by: 1), count: bytes)
  #expect(
    GICv4VpeRegistry(
      storage: misaligned, capabilities: capabilities, slotCount: 4,
      doorbellBase: 8192, doorbellCount: 4) == nil)
}

@Test func vpeRegistryAllocatesUniqueIdentitiesAndReusesThemOnlyAfterRelease() throws {
  let fixture = try #require(registryFixture(slotCount: 3, doorbellCount: 2, vpeBits: 7))
  var registry = fixture.registry
  let firstValue = registry.createVpe(slot: 0)
  let secondValue = registry.createVpe(slot: 1)
  let first = try #require(firstValue)
  let second = try #require(secondValue)
  #expect(first.id != second.id)
  #expect(first.doorbell != second.doorbell)
  #expect(Set([first.doorbell, second.doorbell]) == Set([9000, 9001]))
  let duplicate = registry.createVpe(slot: 0)
  let outOfRange = registry.createVpe(slot: 3)
  #expect(duplicate == nil)
  #expect(outOfRange == nil)
  // Only two dense doorbells exist, so a third slot fails before consuming a
  // vPE identifier even though the seven-bit identifier space is not full.
  let doorbellExhausted = registry.createVpe(slot: 2)
  #expect(doorbellExhausted == nil)
  #expect(registry.identifiers.inUse == 2)

  let releasedFirst = registry.releaseVpe(slot: 0)
  #expect(releasedFirst)
  let replacementValue = registry.createVpe(slot: 2)
  let replacement = try #require(replacementValue)
  #expect(replacement.id != second.id)
  #expect(replacement.doorbell != second.doorbell)
  #expect(replacement.doorbell == first.doorbell)
  #expect(registry.identifiers.inUse == 2 && registry.doorbellsInUse == 2)
}

@Test func vpeRegistryDoorbellsReverseToMachineSlotsNotExecutionCpus() throws {
  let fixture = try #require(registryFixture(slotCount: 2, doorbellCount: 2))
  var registry = fixture.registry
  let createdValue = registry.createVpe(slot: 1)
  let created = try #require(createdValue)
  let belowWindow = registry.fireDoorbell(8999)
  let aboveWindow = registry.fireDoorbell(9002)
  #expect(belowWindow == nil)
  #expect(aboveWindow == nil)
  let unallocated = 9000 == created.doorbell ? 9001 : 9000
  let unallocatedFire = registry.fireDoorbell(UInt32(unallocated))
  #expect(unallocatedFire == nil)

  // A created but not yet VMAPPed vPE has no architectural pending state, so
  // its doorbell can reverse to the owner but cannot wake it.
  let dormantFire = registry.fireDoorbell(created.doorbell)
  let dormant = try #require(dormantFire)
  #expect(dormant.slot == 1 && !dormant.wake)

  // The machine slot is only a direct-injection identity. The vPE's first
  // execution CPU is supplied separately when VMAPP is issued.
  let recording = RegistryQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: RegistryQueue(recording: recording))
  let mapped = registry.mapVpe(
    slot: 1, physicalCpu: 7, coordinator: &coordinator, redistributor: 0x20_0000,
    pendingTable: 0x40_0000, configurationTable: 0x60_0000, tableBits: 16,
    pendingTableZeroed: true)
  #expect(mapped)
  #expect(registry.vpe(slot: 1)?.residency == .parked)
  #expect(registry.vpe(slot: 1)?.cpu == 7)

  let wakeFire = registry.fireDoorbell(created.doorbell)
  let wake = try #require(wakeFire)
  #expect(wake.slot == 1 && wake.wake)
  #expect(registry.vpe(slot: 1)?.pendingWhileParked == true)

  // Once the same object is resident the physical interrupt is redundant,
  // never evidence for another scheduler wake.
  let becameResident = registry.withVpe(slot: 1) { vpe in
    vpe.load(cpu: 7, redistributor: 0x20_0000, itsList: 0, group0: false, group1: true) { _ in
      true
    } != nil
  }
  #expect(becameResident == true)
  let residentFire = registry.fireDoorbell(created.doorbell)
  let resident = try #require(residentFire)
  #expect(resident.slot == 1 && !resident.wake)
}

@Test func vpeRegistryCommitsPhysicalMappingAndReleaseInStateOrder() throws {
  let fixture = try #require(registryFixture(slotCount: 1, doorbellCount: 1))
  var registry = fixture.registry
  let createdValue = registry.createVpe(slot: 0)
  let created = try #require(createdValue)
  let recording = RegistryQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: RegistryQueue(recording: recording))

  let mapped = registry.mapVpe(
    slot: 0, physicalCpu: 2, coordinator: &coordinator, redistributor: 0x20_0000,
    pendingTable: 0x40_0000, configurationTable: 0x60_0000, tableBits: 16,
    pendingTableZeroed: true)
  #expect(mapped)
  #expect(registry.vpe(slot: 0)?.residency == .parked)
  #expect(recording.batches.count == 1)
  #expect((recording.batches[0].commands[0][0] & 0xff) == 0x29)
  #expect((recording.batches[0].commands[1][0] & 0xff) == 0x25)

  // Mapping is hardware ownership. The identifier and doorbell cannot be
  // reused until the invalidating VMAPP has completed in the physical queue.
  let earlyRelease = registry.releaseVpe(slot: 0)
  #expect(!earlyRelease)
  let unmapped = registry.unmapVpe(slot: 0, coordinator: &coordinator)
  #expect(unmapped)
  #expect(registry.vpe(slot: 0)?.residency == .unmapped)
  #expect(recording.batches.count == 2)
  let released = registry.releaseVpe(slot: 0)
  #expect(released)
  let recreated = registry.createVpe(slot: 0)
  #expect(recreated?.doorbell == created.doorbell)
}

@Test func vpeRegistryPhysicalPublicationFailureLeavesIdentitiesReusable() throws {
  let fixture = try #require(registryFixture(slotCount: 1, doorbellCount: 1))
  var registry = fixture.registry
  let createdValue = registry.createVpe(slot: 0)
  let created = try #require(createdValue)
  let recording = RegistryQueueRecording()
  recording.publishResult = false
  var coordinator = GICv4DirectInjectionCoordinator(queue: RegistryQueue(recording: recording))

  let unpublished = registry.mapVpe(
    slot: 0, physicalCpu: 0, coordinator: &coordinator, redistributor: 0x20_0000,
    pendingTable: 0x40_0000, configurationTable: 0x60_0000, tableBits: 16,
    pendingTableZeroed: true)
  #expect(!unpublished)
  #expect(registry.vpe(slot: 0)?.residency == .unmapped)
  #expect(!coordinator.completionEvidenceLost)

  // The failed publication did not consume lifecycle state: teardown can
  // release the exact identity without first emitting an unmap hardware would
  // never have accepted.
  let released = registry.releaseVpe(slot: 0)
  #expect(released)
  let recreated = registry.createVpe(slot: 0)
  #expect(recreated?.id == created.id)
}

private func registryClockNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// §1.3 scale evidence for machine-wide vPE ownership: doorbell reverse
/// lookup is a dense-index operation and create/release touch bitmap slices
/// proportional only to the fixed machine resource size. Cost does not grow
/// with the number of lifecycle generations the machine has already processed,
/// so a long-running host does not make every newer vCPU creation or wake
/// slower.
@Test func vpeRegistryLifecycleAndDoorbellCostDoesNotGrowWithHistory() throws {
  let slots = 4096
  let fixture = try #require(registryFixture(slotCount: slots, doorbellCount: slots))
  var registry = fixture.registry
  for slot in 0..<slots {
    let created = registry.createVpe(slot: slot)
    #expect(created != nil)
  }

  let iterations = 6_000
  let batch = 600
  var batchTimes: [UInt64] = []
  var checksum: UInt64 = 0
  var failures = 0
  var start = registryClockNanoseconds()

  for iteration in 0..<iterations {
    let slot = (iteration * 37 + 11) % slots
    guard let before = registry.vpe(slot: slot) else {
      failures += 1
      continue
    }
    guard registry.releaseVpe(slot: slot), let created = registry.createVpe(slot: slot) else {
      failures += 1
      continue
    }
    guard let fired = registry.fireDoorbell(created.doorbell) else {
      failures += 1
      continue
    }
    checksum = checksum &+ UInt64(fired.slot) &+ UInt64(created.id) &+ UInt64(before.id)
    if (iteration + 1) % batch == 0 {
      let end = registryClockNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(failures == 0 && checksum != 0)
  print("gicv4-vpe-registry lifecycle+doorbell batch times (ns per \(batch)): \(batchTimes)")
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  #expect(late <= max(early * 3, 200_000))
}
