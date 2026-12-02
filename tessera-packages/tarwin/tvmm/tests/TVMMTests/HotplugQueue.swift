import Testing

@testable import TVMM

@Test func hotplugQueueNeverOverwritesAndSealsCorruption() {
  #expect(MachineHotplugQueue(capacity: 63) == nil)
  #expect(MachineHotplugQueue(capacity: 2048) == nil)
  var queue = MachineHotplugQueue(capacity: 64)!
  var allPublished = true
  for index in 0..<64 {
    allPublished = queue.publish(.pciPresent, index: UInt16(index)) && allPublished
  }
  let overflow = queue.publish(.pciPresent, index: 64)
  #expect(allPublished)
  #expect(!overflow)
  #expect(queue.used == 64)

  var emitted = 0
  var firstSequence: UInt64 = 0
  let failedDrain = queue.drain(limit: 1) { event in
    emitted += 1
    firstSequence = event.sequence
    return false
  }
  #expect(!failedDrain)
  #expect(emitted == 1 && firstSequence == 1 && queue.used == 64)
  var sawFirst = false
  let drained = queue.drain(limit: 64) { event in
    if event.sequence == 1 {
      sawFirst = event.kind == .pciPresent && event.index == 0
    }
    return event.index + 1 == UInt16(event.sequence)
  }
  #expect(drained)
  #expect(sawFirst && queue.empty)

  let publishedAgain = queue.publish(.cpuPresent, index: 2)
  #expect(publishedAgain)
  let backward = queue.acknowledge(copiedFrontier: 0)
  #expect(!backward)
  let acknowledged = queue.acknowledge(copiedFrontier: queue.head)
  #expect(acknowledged)
  #expect(queue.empty)
}

@Test func cpuHotplugFirmwarePublicationUsesQueueBackpressureWithoutDuplication() {
  var queue = MachineHotplugQueue(capacity: 64)!
  for index in 0..<64 {
    let published = queue.publish(.pciPresent, index: UInt16(index))
    #expect(published)
  }
  var machine = CpuHotplugController(limit: 4, hostCount: 4, bootCpus: 1, epoch: 11)!
  var created = 0
  var destroyed = 0
  let fullPublication = machine.add(
    2, generation: 11,
    create: {
      created += 1
      return true
    },
    publish: { queue.publish(.cpuPresent, index: 2) },
    destroy: {
      destroyed += 1
      return true
    })
  #expect(!fullPublication)
  #expect(created == 1 && destroyed == 1 && machine.phase(2) == .absent)
  #expect(queue.used == 64)

  var drained = 0
  let drainedAll = queue.drain(limit: 64) { _ in
    drained += 1
    return true
  }
  #expect(drainedAll && drained == 64 && queue.empty)
  let added = machine.add(
    2, generation: 11,
    create: { true },
    publish: { queue.publish(.cpuPresent, index: 2) },
    destroy: { false })
  let started = machine.online(2, generation: 11, start: { true })
  let removalBegan = machine.beginRemoval(2, generation: 11, quiesce: { true })
  #expect(added && started && removalBegan)
  let withdrawn = machine.completeRemoval(
    2, generation: 11,
    withdraw: { queue.publish(.cpuWithdrawn, index: 2) },
    destroy: { true })
  #expect(withdrawn)
  #expect(machine.phase(2) == .absent && queue.used == 2)

  var events: [(MachineHotplugEventKind, UInt16, UInt64)] = []
  let delivered = queue.drain(limit: 2) { event in
    events.append((event.kind, event.index, event.sequence))
    return true
  }
  #expect(delivered)
  #expect(events.count == 2)
  #expect(events[0].0 == .cpuPresent && events[0].1 == 2 && events[0].2 == 65)
  #expect(events[1].0 == .cpuWithdrawn && events[1].1 == 2 && events[1].2 == 66)
}


private final class HotplugBackend: VirtioPCIBackend {
  let ram = GuestAperture(base: 0, length: 4096)
  var resetCount = 0
  var failReset = false
  var master = false
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool {
    resetCount += 1
    return !failReset
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    master = enabled
    return true
  }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) {}
  func readConfig(offset: Int, width: Int) -> UInt64? { nil }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }
}

@Test func pciHotplugPublicationIsAtomicWithVisibilityAndNotDuplicatedOnRetry() throws {
  var queue = MachineHotplugQueue(capacity: 64)!
  var filled = true
  for index in 0..<64 {
    filled = queue.publish(.pciPresent, index: UInt16(index)) && filled
  }
  #expect(filled)
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: 0xc000_0000, length: 1 << 20)))
  let backend = HotplugBackend()
  let function = try #require(
    VirtioPCIFunction(
      device: 4, classCode: 0xff0000, features: 1 << 32, queues: [1], vectors: 1,
      configLength: 0, backend: backend))
  let ecam = UInt64(3 << 15)

  let fullInstall = bridge.install(function, slot: 3) { index in
    queue.publish(.pciPresent, index: UInt16(index))
  }
  #expect(!fullInstall)
  #expect(bridge.configRead(offset: ecam, width: 4) == 0xffff_ffff)
  #expect(queue.used == 64)

  let drainedOneForInstall = queue.drain(limit: 1) { _ in true }
  #expect(drainedOneForInstall)
  let installed = bridge.install(function, slot: 3) { index in
    queue.publish(.pciPresent, index: UInt16(index))
  }
  #expect(installed)
  #expect(bridge.configRead(offset: ecam, width: 4) == 0x1044_1af4)
  #expect(queue.used == 64)

  backend.failReset = true
  let fullRemoval = bridge.remove(slot: 3) { index in
    queue.publish(.pciWithdrawn, index: UInt16(index))
  }
  #expect(!fullRemoval)
  #expect(!bridge.isQuarantined(slot: 3) && backend.resetCount == 0)
  #expect(bridge.configRead(offset: ecam, width: 4) == 0x1044_1af4)

  let drainedOneForRemoval = queue.drain(limit: 1) { _ in true }
  #expect(drainedOneForRemoval)
  var withdrawalPublications = 0
  let cleanupFailed = bridge.remove(slot: 3) { index in
    withdrawalPublications += 1
    return queue.publish(.pciWithdrawn, index: UInt16(index))
  }
  #expect(!cleanupFailed)
  #expect(withdrawalPublications == 1 && bridge.isQuarantined(slot: 3))
  #expect(bridge.configRead(offset: ecam, width: 4) == 0xffff_ffff)
  #expect(backend.resetCount == 1 && queue.used == 64)

  var withdrawals = 0
  let drainedWithdrawal = queue.drain(limit: 64) { event in
    if event.kind == .pciWithdrawn { withdrawals += 1 }
    return true
  }
  #expect(drainedWithdrawal)
  #expect(withdrawals == 1 && queue.empty)
  backend.failReset = false
  let retried = bridge.remove(slot: 3) { index in
    withdrawalPublications += 1
    return queue.publish(.pciWithdrawn, index: UInt16(index))
  }
  #expect(retried)
  #expect(withdrawalPublications == 1 && queue.empty && !bridge.isQuarantined(slot: 3))
  #expect(backend.resetCount == 2)
}
