import Testing

@testable import TarwinHV

private func its() -> VGicv3ITS {
  VGicv3ITS(cpuCount: 2, lpiLimit: 65536)!
}

@Test func itsDeviceCollectionAndTranslationValidationPrecedesPublication() throws {
  var table = its()
  let badDevice = table.mapDevice(256, eventBits: 1)
  let badSize = table.mapDevice(0, eventBits: 13)
  let goodDevice = table.mapDevice(0, eventBits: 1)
  let duplicateDevice = table.mapDevice(0, eventBits: 1)
  let badCollection = table.mapCollection(256, cpu: 0)
  let badCpu = table.mapCollection(2, cpu: 2)
  let goodCollection = table.mapCollection(2, cpu: 1)
  #expect(!badDevice && !badSize && goodDevice && !duplicateDevice)
  #expect(!badCollection && !badCpu && goodCollection)

  let missingDevice = table.mapInterrupt(device: 1, event: 0, collection: 2, intid: 8192)
  let missingEvent = table.mapInterrupt(device: 0, event: 2, collection: 2, intid: 8192)
  let missingCollection = table.mapInterrupt(device: 0, event: 1, collection: 3, intid: 8192)
  let physicalId = table.mapInterrupt(device: 0, event: 1, collection: 2, intid: 1019)
  #expect(!missingDevice && !missingEvent && !missingCollection && !physicalId)
  #expect(table.translation(device: 0, event: 1) == nil)
  let mapped = table.mapInterrupt(device: 0, event: 1, collection: 2, intid: 8192)
  let duplicateMapping = table.mapInterrupt(device: 0, event: 1, collection: 2, intid: 8193)
  #expect(mapped && !duplicateMapping)
  let translated = try #require(table.translation(device: 0, event: 1))
  #expect(translated.cpu == 1 && translated.intid == 8192 && translated.priority == 0x80)
}

@Test func itsPendingLpiDeliveryRespectsTargetEnableAndPriority() throws {
  var table = its()
  _ = table.mapDevice(0, eventBits: 2)
  _ = table.mapCollection(0, cpu: 0)
  _ = table.mapCollection(1, cpu: 1)
  _ = table.mapInterrupt(device: 0, event: 0, collection: 0, intid: 8300)
  _ = table.mapInterrupt(device: 0, event: 1, collection: 1, intid: 8200)
  _ = table.mapInterrupt(device: 0, event: 2, collection: 0, intid: 8250)
  _ = table.setInterruptPriority(device: 0, event: 2, priority: 0x20)

  let post0 = table.postInterrupt(device: 0, event: 0)
  let post1 = table.postInterrupt(device: 0, event: 1)
  let post2 = table.postInterrupt(device: 0, event: 2)
  #expect(post0 && post1 && post2)
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff) == nil)

  _ = table.setInterruptEnabled(device: 0, event: 0, true)
  _ = table.setInterruptEnabled(device: 0, event: 2, true)
  let first = try #require(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff))
  #expect(first.intid == 8250 && first.cpu == 0)
  #expect(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff) == nil)
  _ = table.setInterruptEnabled(device: 0, event: 1, true)
  #expect(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8200)

  #expect(table.highestPending(cpu: 0, priorityMask: 0x20, runningPriority: 0xff) == nil)
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0x20) == nil)
  let acknowledged = table.acknowledge(first)
  let duplicateAcknowledgement = table.acknowledge(first)
  #expect(acknowledged && !duplicateAcknowledgement)
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8300)
}

@Test func itsDiscardMoveAndUnmapDoNotPartiallyCommitOrRetainUnknownEdges() throws {
  var table = its()
  _ = table.mapDevice(0, eventBits: 1)
  _ = table.mapCollection(0, cpu: 0)
  _ = table.mapCollection(1, cpu: 1)
  _ = table.mapInterrupt(device: 0, event: 0, collection: 0, intid: 9000)
  _ = table.setInterruptEnabled(device: 0, event: 0, true)
  _ = table.postInterrupt(device: 0, event: 0)

  let earlyUnmap = table.unmapDevice(0)
  let badMoveCollection = table.moveInterrupt(device: 0, event: 0, collection: 9, intid: 9001)
  #expect(!earlyUnmap && !badMoveCollection)
  #expect(table.translation(device: 0, event: 0)?.collection == 0)
  #expect(table.translation(device: 0, event: 0)?.intid == 9000)
  let badMoveId = table.moveInterrupt(device: 0, event: 0, collection: 1, intid: 1000)
  #expect(!badMoveId)
  #expect(table.translation(device: 0, event: 0)?.intid == 9000)
  let movedOk = table.moveInterrupt(device: 0, event: 0, collection: 1, intid: 9001)
  #expect(movedOk)
  let moved = try #require(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff))
  #expect(moved.intid == 9001 && moved.collection == 1)

  let cleared = table.clearInterrupt(device: 0, event: 0)
  #expect(cleared)
  #expect(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff) == nil)
  let unknownPost = table.postInterrupt(device: 0, event: 1)
  #expect(!unknownPost)
  let discarded = table.discardInterrupt(device: 0, event: 0)
  let discardedPost = table.postInterrupt(device: 0, event: 0)
  #expect(discarded && !discardedPost)
  let unmapped = table.unmapDevice(0)
  #expect(unmapped)
  #expect(!table.deviceIsMapped(0))
}

@Test func itsTranslationPoolIsBoundedAndNaturallyAllocated() throws {
  var table = its()
  let wholePool = table.mapDevice(0, eventBits: 12)
  let noSpace = table.mapDevice(1, eventBits: 0)
  #expect(wholePool && !noSpace)
  _ = table.mapCollection(0, cpu: 0)
  _ = table.mapInterrupt(device: 0, event: 4095, collection: 0, intid: 8192)
  #expect(table.invalidateInterrupt(device: 0, event: 4095))
  #expect(!table.invalidateInterrupt(device: 0, event: 4096))
  #expect(table.invalidateDevice(0))
  #expect(table.invalidateAll())
  let discarded = table.discardInterrupt(device: 0, event: 4095)
  let unmapped = table.unmapDevice(0)
  let remap = table.mapDevice(1, eventBits: 12)
  #expect(discarded && unmapped && remap)
}
