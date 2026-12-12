import Testing

@testable import TarwinHV

private struct CommandMemory: VGicv3ITSCommandMemory {
  var commands: [UInt64: ItsCommand] = [:]
  var failingAddresses: Set<UInt64> = []
  var reads: [UInt64] = []

  mutating func readCommand(physical: UInt64) -> ItsCommand? {
    reads.append(physical)
    guard !failingAddresses.contains(physical) else { return nil }
    if let command = commands[physical] { return command }
    return [0x05, 0, 0, 0]  // SYNC targeting processor zero
  }
}

private func queueFixture() -> (VGicv3ITS, VGicv3ITSCommandQueue, CommandMemory) {
  (
    VGicv3ITS(cpuCount: 2, lpiLimit: 65536)!,
    VGicv3ITSCommandQueue(),
    CommandMemory()
  )
}

private func mapd(_ device: UInt32, eventBitsMinusOne: UInt64 = 1) -> ItsCommand {
  [0x08 | UInt64(device) << 32, eventBitsMinusOne, UInt64(1) << 63, 0]
}

private func mapc(_ collection: UInt32, cpu: UInt64) -> ItsCommand {
  [0x09, 0, UInt64(collection) | cpu << 16 | UInt64(1) << 63, 0]
}

private func mapti(_ device: UInt32, event: UInt32, intid: UInt32, collection: UInt32)
  -> ItsCommand
{
  [0x0a | UInt64(device) << 32, UInt64(event) | UInt64(intid) << 32, UInt64(collection), 0]
}

private func enable(
  _ queue: inout VGicv3ITSCommandQueue, its: inout VGicv3ITS, memory: inout CommandMemory,
  base: UInt64 = 0x4_0000
) {
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 8,
      value: UInt64(1) << 63 | base, its: &its, memory: &memory))
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.controlOffset, width: 4, value: 1,
      its: &its, memory: &memory))
}

@Test func itsCommandQueueConsumesAPublishedBatchSynchronously() throws {
  var (table, queue, memory) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(3)
  memory.commands[base + 32] = mapc(4, cpu: 1)
  memory.commands[base + 64] = mapti(3, event: 1, intid: 8200, collection: 4)
  enable(&queue, its: &table, memory: &memory, base: base)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 96,
      its: &table, memory: &memory))
  #expect(queue.commandReaderValue == 96 && !queue.stalled)
  #expect(table.deviceIsMapped(3) && table.collectionTarget(4) == 1)
  #expect(table.translation(device: 3, event: 1)?.intid == 8200)
  #expect(memory.reads == [base, base + 32, base + 64])
}

@Test func itsCommandQueueWaitsForEnableAndThenDrainsExistingCommands() throws {
  var (table, queue, memory) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(5)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 8,
      value: UInt64(1) << 63 | base, its: &table, memory: &memory))
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory))
  #expect(queue.commandReaderValue == 0 && !table.deviceIsMapped(5))

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.controlOffset, width: 4, value: 1,
      its: &table, memory: &memory))
  #expect(queue.commandReaderValue == 32 && table.deviceIsMapped(5))
  #expect(queue.controlValue & (UInt64(1) << 31) != 0)
}

@Test func itsCommandQueueStallsAndRequiresRetryEvidence() throws {
  var (table, queue, memory) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = [0xff, 0, 0, 0]
  enable(&queue, its: &table, memory: &memory, base: base)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory))
  #expect(queue.stalled && queue.commandReaderValue == 1)

  memory.commands[base] = mapd(6)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory))
  #expect(queue.stalled && !table.deviceIsMapped(6))

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32 | 1,
      its: &table, memory: &memory))
  #expect(!queue.stalled && queue.commandReaderValue == 32 && table.deviceIsMapped(6))
}

@Test func itsCommandQueueStallsOnUnprovenPacketMemory() throws {
  var (table, queue, memory) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(7)
  memory.failingAddresses.insert(base)
  enable(&queue, its: &table, memory: &memory, base: base)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory))
  #expect(queue.stalled && !table.deviceIsMapped(7))

  memory.failingAddresses.remove(base)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32 | 1,
      its: &table, memory: &memory))
  #expect(!queue.stalled && queue.commandReaderValue == 32 && table.deviceIsMapped(7))
}

@Test func itsCommandQueueWrapsAtTheConfiguredPageBoundary() throws {
  var (table, queue, memory) = queueFixture()
  let base = UInt64(0x4_0000)
  enable(&queue, its: &table, memory: &memory, base: base)

  // Missing entries are benign SYNCs in the fixture. Publishing entry 127
  // first leaves the consumer at the final slot without depending on any
  // hidden internal cursor.
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 127 * 32,
      its: &table, memory: &memory))
  #expect(queue.commandReaderValue == 127 * 32)

  memory.commands[base + 127 * 32] = mapd(8)
  memory.commands[base] = mapc(2, cpu: 1)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory))
  #expect(queue.commandReaderValue == 32 && !queue.stalled)
  #expect(table.deviceIsMapped(8) && table.collectionTarget(2) == 1)
}

@Test func itsCommandQueueRejectsOutOfRangeProducerEvidenceWithoutConsuming() throws {
  var (table, queue, memory) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(9)
  enable(&queue, its: &table, memory: &memory, base: base)

  // One page is 128 entries. Byte offset 4096 is entry 128, outside the ring.
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 4096,
      its: &table, memory: &memory))
  #expect(queue.commandReaderValue == 0 && !table.deviceIsMapped(9) && !queue.stalled)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory))
  #expect(queue.commandReaderValue == 32 && table.deviceIsMapped(9))
}

@Test func itsCommandQueueExposesExactRegisterHalvesAndReadOnlyRules() throws {
  var (table, queue, memory) = queueFixture()
  let typer = VGicv3ITS.implementedTyper
  #expect(queue.readRegister(offset: VGicv3ITSCommandQueue.typerOffset, width: 8) == typer)
  #expect(queue.readRegister(offset: VGicv3ITSCommandQueue.typerOffset, width: 4) == typer & 0xffff_ffff)
  #expect(queue.readRegister(offset: VGicv3ITSCommandQueue.typerOffset + 4, width: 4) == typer >> 32)
  #expect(queue.controlValue == UInt64(1) << 31)

  let base = UInt64(0x4_0000)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 4, value: UInt64(base & 0xffff_ffff),
      its: &table, memory: &memory))
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset + 4, width: 4,
      value: UInt64(1) << 31, its: &table, memory: &memory))
  #expect(queue.commandBaseValue == UInt64(1) << 63 | base)

  enable(&queue, its: &table, memory: &memory, base: base)
  // The base is read-only once enabled. The write completes as a write-ignore
  // register access but cannot move live queue memory.
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 8,
      value: UInt64(1) << 63 | 0x8_0000, its: &table, memory: &memory))
  #expect(queue.commandBaseValue == UInt64(1) << 63 | base)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandReaderOffset, width: 8, value: 4096,
      its: &table, memory: &memory))
  #expect(queue.commandReaderValue == 0)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset + 4, width: 4, value: 1,
      its: &table, memory: &memory))
  #expect(queue.commandWriterValue == 0)
  #expect(
    !queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset + 4, width: 8, value: 32,
      its: &table, memory: &memory))
  #expect(
    !queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandReaderOffset + 4, width: 8, value: 0,
      its: &table, memory: &memory))
}
