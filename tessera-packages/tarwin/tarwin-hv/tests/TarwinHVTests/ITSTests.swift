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
  // Re-MAPD is not duplicate rejection: architecturally it invalidates the
  // old ITT state and installs the replacement mapping.
  #expect(!badDevice && !badSize && goodDevice && duplicateDevice)
  #expect(!badCollection && !badCpu && goodCollection)

  let missingDevice = table.mapInterrupt(device: 1, event: 0, collection: 2, intid: 8192)
  let missingEvent = table.mapInterrupt(device: 0, event: 2, collection: 2, intid: 8192)
  let unmappedCollection = table.mapInterrupt(device: 0, event: 0, collection: 3, intid: 8193)
  let physicalId = table.mapInterrupt(device: 0, event: 1, collection: 2, intid: 1019)
  // MAPTI may name a collection before MAPC gives it a target. The ITTE
  // exists, but it has no routable translation and a device edge is blocked.
  #expect(!missingDevice && !missingEvent && unmappedCollection && !physicalId)
  #expect(table.translation(device: 0, event: 0) == nil)
  #expect(!table.postInterrupt(device: 0, event: 0))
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

  let badMoveCollection = table.moveInterrupt(device: 0, event: 0, collection: 9)
  #expect(!badMoveCollection)
  #expect(table.translation(device: 0, event: 0)?.collection == 0)
  #expect(table.translation(device: 0, event: 0)?.intid == 9000)
  let movedOk = table.moveInterrupt(device: 0, event: 0, collection: 1)
  #expect(movedOk)
  let moved = try #require(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff))
  // MOVI carries no replacement interrupt number: the existing virtual
  // INTID moves with the pending edge.
  #expect(moved.intid == 9000 && moved.collection == 1)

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

@Test func itsMapdReplacementAndUnmapInvalidateExistingTranslations() throws {
  var table = its()
  _ = table.mapDevice(4, eventBits: 2)
  _ = table.mapCollection(0, cpu: 0)
  _ = table.mapInterrupt(device: 4, event: 1, collection: 0, intid: 9000)
  _ = table.setInterruptEnabled(device: 4, event: 1, true)
  _ = table.postInterrupt(device: 4, event: 1)

  // MAPD on a mapped device first invalidates the old ITT state. The
  // pending edge cannot survive under the replacement event namespace.
  #expect(table.mapDevice(4, eventBits: 1))
  #expect(table.deviceIsMapped(4))
  #expect(table.translation(device: 4, event: 1) == nil)
  #expect(!table.postInterrupt(device: 4, event: 1))
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff) == nil)

  // Unmap is the same invalidation endpoint and is complete even when the
  // device was already absent.
  _ = table.mapInterrupt(device: 4, event: 0, collection: 0, intid: 9001)
  #expect(table.unmapDevice(4))
  #expect(!table.deviceIsMapped(4))
  #expect(table.translation(device: 4, event: 0) == nil)
  #expect(table.unmapDevice(4))
}

@Test func itsArchitecturalCommandPacketsDriveTranslationAndDelivery() throws {
  var table = its()
  func deviceEvent(_ opcode: UInt64, device: UInt32, event: UInt32) -> ItsCommand {
    [opcode | UInt64(device) << 32, UInt64(event), 0, 0]
  }

  // MAPD device 3 with 2^2 events, then MAPTI event 1 to collection 4 as
  // vLPI 8200. The collection is not mapped yet: the ITTE exists but has no
  // routable target.
  #expect(table.execute(command: [0x08 | UInt64(3) << 32, 1, UInt64(1) << 63, 0]))
  #expect(
    table.execute(command: [0x0a | UInt64(3) << 32, 1 | UInt64(8200) << 32, 4, 0]))
  #expect(table.translation(device: 3, event: 1) == nil)
  #expect(!table.execute(command: deviceEvent(0x03, device: 3, event: 1)))

  // MAPC gives collection 4 processor target 1. INT is the architectural
  // injection command, not a bypass around translation state.
  #expect(table.execute(command: [0x09, 0, 4 | UInt64(1) << 16 | UInt64(1) << 63, 0]))
  #expect(table.translation(device: 3, event: 1)?.cpu == 1)
  _ = table.setInterruptEnabled(device: 3, event: 1, true)
  #expect(table.execute(command: deviceEvent(0x03, device: 3, event: 1)))
  let pending = try #require(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff))
  #expect(pending.intid == 8200 && pending.collection == 4)

  // MOVI carries only a new collection. The virtual INTID is unchanged.
  #expect(table.execute(command: [0x09, 0, 5 | UInt64(0) << 16 | UInt64(1) << 63, 0]))
  #expect(table.execute(command: [0x01 | UInt64(3) << 32, 1, 5, 0]))
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8200)
  #expect(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff) == nil)

  // MOVALL moves effective interrupt state from processor 0 to processor 1
  // without rewriting collection 5's target. A later explicit MAPC is newer
  // routing evidence and retargets translations naming that collection.
  #expect(table.execute(command: deviceEvent(0x03, device: 3, event: 1)))
  #expect(table.execute(command: [0x0e, 0, 0, UInt64(1) << 16]))
  #expect(table.collectionTarget(5) == 0)
  #expect(table.translation(device: 3, event: 1)?.cpu == 1)
  #expect(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8200)
  #expect(table.execute(command: [0x09, 0, 5 | UInt64(1) << 63, 0]))
  #expect(table.translation(device: 3, event: 1)?.cpu == 0)

  #expect(table.execute(command: deviceEvent(0x04, device: 3, event: 1)))
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff) == nil)
  // Without redistributor configuration memory, invalidation commands fail
  // closed rather than claiming cache synchronization they cannot prove.
  #expect(!table.execute(command: deviceEvent(0x0c, device: 3, event: 1)))
  #expect(!table.execute(command: [0x0d, 0, 5, 0]))
  #expect(table.execute(command: [0x05, 0, UInt64(1) << 16, 0]))
  #expect(table.execute(command: deviceEvent(0x0f, device: 3, event: 1)))
  #expect(!table.execute(command: deviceEvent(0x03, device: 3, event: 1)))
  #expect(table.execute(command: [0x08 | UInt64(3) << 32, 0, 0, 0]))

  // Reserved/virtual opcodes are never aliased onto another command, and a
  // MOVALL target outside the machine is a command error before mutation.
  #expect(!table.execute(command: deviceEvent(0x2a, device: 0, event: 0)))
  #expect(!table.execute(command: deviceEvent(0xff, device: 0, event: 0)))
  #expect(!table.execute(command: [0x0e, 0, 0, UInt64(2) << 16]))
}

@Test func itsCommandPacketsRejectReservedOperandBitsBeforeMutation() throws {
  var table = its()
  #expect(table.execute(command: [0x08 | UInt64(3) << 32, 1, UInt64(1) << 63, 0]))
  let translations = table.deviceIsMapped(3)

  // The architectural packet has no spare operand bytes for the virtual
  // implementation to reinterpret. Nonzero RES0 bits in every command class
  // fail before any mutation rather than being masked down to a smaller or
  // different command.
  #expect(!table.execute(command: [0x08 | UInt64(3) << 32, 1 | 1 << 5, UInt64(1) << 63, 0]))
  #expect(!table.execute(command: [0x08 | UInt64(3) << 32, 1, UInt64(1) << 63 | 1 << 7, 0]))
  #expect(!table.execute(command: [0x08 | UInt64(3) << 32 | 1 << 8, 1, UInt64(1) << 63, 0]))
  #expect(!table.execute(command: [0x09, 1, UInt64(1) << 63, 0]))
  #expect(!table.execute(command: [0x09, 0, UInt64(1) << 32 | UInt64(1) << 63, 0]))
  #expect(!table.execute(command: [0x0a | UInt64(3) << 32, UInt64(8200) << 32, 1 << 16, 0]))
  #expect(!table.execute(command: [0x0b | UInt64(3) << 32, UInt64(1) << 32, 0, 0]))
  #expect(!table.execute(command: [0x01 | UInt64(3) << 32, 0, 0, 1]))
  #expect(!table.execute(command: [0x03 | UInt64(3) << 32, UInt64(1) << 32, 0, 0]))
  #expect(!table.execute(command: [0x03 | UInt64(3) << 32, 0, 1, 0]))
  #expect(!table.execute(command: [0x0e, 0, 1, 0]))
  #expect(!table.execute(command: [0x05, 0, UInt64(1) << 63, 0]))
  #expect(!table.execute(command: [0x05, 0, UInt64(2) << 16, 0]))
  #expect(!table.execute(command: [0x0d, 0, 1 << 16, 0]))
  #expect(table.deviceIsMapped(3) == translations)
}

@Test func itsCollectionUnmapIsNotATranslationDiscard() throws {
  var table = its()
  _ = table.mapDevice(0, eventBits: 1)
  _ = table.mapCollection(0, cpu: 0)
  _ = table.mapInterrupt(device: 0, event: 0, collection: 0, intid: 8192)
  _ = table.setInterruptEnabled(device: 0, event: 0, true)
  #expect(table.unmapCollection(0))
  #expect(table.translation(device: 0, event: 0) == nil)
  #expect(!table.postInterrupt(device: 0, event: 0))
  // Unmapping the target does not discard the ITTE. Remapping the same
  // collection to another redistributor makes the same translation routable.
  #expect(table.mapCollection(0, cpu: 1))
  #expect(table.translation(device: 0, event: 0)?.cpu == 1)
  #expect(table.postInterrupt(device: 0, event: 0))
  #expect(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8192)
}

@Test func itsTranslationPoolIsBoundedAndNaturallyAllocated() throws {
  var table = its()
  let zeroBits = table.mapDevice(1, eventBits: 0)
  let wholePool = table.mapDevice(0, eventBits: 12)
  let noSpace = table.mapDevice(1, eventBits: 1)
  // MAPD's wire size field stores eventID-bits - 1, so a zero-bit namespace
  // is not representable architecturally.
  #expect(!zeroBits && wholePool && !noSpace)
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
