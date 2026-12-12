import Testing

@testable import TarwinHV

private struct CommandMemory: VGicv3ITSCommandMemory, VGicv3LpiTableMemory {
  var commands: [UInt64: ItsCommand] = [:]
  var bytes: [UInt64: UInt8] = [:]
  var failingAddresses: Set<UInt64> = []
  var failingBytes: Set<UInt64> = []
  var reads: [UInt64] = []

  mutating func readCommand(physical: UInt64) -> ItsCommand? {
    reads.append(physical)
    guard !failingAddresses.contains(physical) else { return nil }
    if let command = commands[physical] { return command }
    return [0x05, 0, 0, 0]  // SYNC targeting processor zero
  }

  mutating func readByte(physical: UInt64) -> UInt8? {
    guard !failingBytes.contains(physical) else { return nil }
    return bytes[physical] ?? 0
  }
}

private typealias LpiEnvironment = VGicv3LpiConfigurationTables<CommandMemory>

private func queueFixture()
  -> (VGicv3ITS, VGicv3ITSCommandQueue, CommandMemory, LpiEnvironment)
{
  let memory = CommandMemory()
  return (
    VGicv3ITS(cpuCount: 2, lpiLimit: 65536)!,
    VGicv3ITSCommandQueue(),
    memory,
    LpiEnvironment(cpuCount: 2, memory: memory)!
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

private func inv(_ device: UInt32, event: UInt32) -> ItsCommand {
  [0x0c | UInt64(device) << 32, UInt64(event), 0, 0]
}

private func invall(_ collection: UInt32) -> ItsCommand {
  [0x0d, 0, UInt64(collection), 0]
}

private func enable(
  _ queue: inout VGicv3ITSCommandQueue, its: inout VGicv3ITS, memory: inout CommandMemory,
  lpiConfiguration: inout LpiEnvironment, base: UInt64 = 0x4_0000
) {
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 8,
      value: UInt64(1) << 63 | base, its: &its, memory: &memory,
      lpiConfiguration: &lpiConfiguration))
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.controlOffset, width: 4, value: 1,
      its: &its, memory: &memory, lpiConfiguration: &lpiConfiguration))
}

@Test func itsCommandQueueConsumesAPublishedBatchSynchronously() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(3)
  memory.commands[base + 32] = mapc(4, cpu: 1)
  memory.commands[base + 64] = mapti(3, event: 1, intid: 8200, collection: 4)
  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 96,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 96 && !queue.stalled)
  #expect(table.deviceIsMapped(3) && table.collectionTarget(4) == 1)
  #expect(table.translation(device: 3, event: 1)?.intid == 8200)
  #expect(memory.reads == [base, base + 32, base + 64])
}

@Test func itsCommandQueueWaitsForEnableAndThenDrainsExistingCommands() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(5)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 8,
      value: UInt64(1) << 63 | base, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 0 && !table.deviceIsMapped(5))

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.controlOffset, width: 4, value: 1,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 32 && table.deviceIsMapped(5))
  #expect(queue.controlValue & (UInt64(1) << 31) != 0)
}

@Test func itsCommandQueueStallsAndRequiresRetryEvidence() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = [0xff, 0, 0, 0]
  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.stalled && queue.commandReaderValue == 1)

  memory.commands[base] = mapd(6)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.stalled && !table.deviceIsMapped(6))

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32 | 1,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(!queue.stalled && queue.commandReaderValue == 32 && table.deviceIsMapped(6))
}

@Test func itsCommandQueueStallsOnUnprovenPacketMemory() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(7)
  memory.failingAddresses.insert(base)
  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.stalled && !table.deviceIsMapped(7))

  memory.failingAddresses.remove(base)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32 | 1,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(!queue.stalled && queue.commandReaderValue == 32 && table.deviceIsMapped(7))
}

@Test func itsCommandQueueWrapsAtTheConfiguredPageBoundary() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)

  // Missing entries are benign SYNCs in the fixture. Publishing entry 127
  // first leaves the consumer at the final slot without depending on any
  // hidden internal cursor.
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 127 * 32,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 127 * 32)

  memory.commands[base + 127 * 32] = mapd(8)
  memory.commands[base] = mapc(2, cpu: 1)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 32 && !queue.stalled)
  #expect(table.deviceIsMapped(8) && table.collectionTarget(2) == 1)
}

@Test func itsCommandQueueRejectsOutOfRangeProducerEvidenceWithoutConsuming() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(9)
  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)

  // One page is 128 entries. Byte offset 4096 is entry 128, outside the ring.
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 4096,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 0 && !table.deviceIsMapped(9) && !queue.stalled)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 32,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 32 && table.deviceIsMapped(9))
}

@Test func itsCommandQueueExposesExactRegisterHalvesAndReadOnlyRules() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let typer = VGicv3ITS.implementedTyper
  #expect(queue.readRegister(offset: VGicv3ITSCommandQueue.typerOffset, width: 8) == typer)
  #expect(queue.readRegister(offset: VGicv3ITSCommandQueue.typerOffset, width: 4) == typer & 0xffff_ffff)
  #expect(queue.readRegister(offset: VGicv3ITSCommandQueue.typerOffset + 4, width: 4) == typer >> 32)
  #expect(queue.controlValue == UInt64(1) << 31)

  let base = UInt64(0x4_0000)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 4, value: UInt64(base & 0xffff_ffff),
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset + 4, width: 4,
      value: UInt64(1) << 31, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandBaseValue == UInt64(1) << 63 | base)

  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)
  // The base is read-only once enabled. The write completes as a write-ignore
  // register access but cannot move live queue memory.
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 8,
      value: UInt64(1) << 63 | 0x8_0000, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandBaseValue == UInt64(1) << 63 | base)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandReaderOffset, width: 8, value: 4096,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 0)
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset + 4, width: 4, value: 1,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandWriterValue == 0)
  #expect(
    !queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset + 4, width: 8, value: 32,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(
    !queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandReaderOffset + 4, width: 8, value: 0,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
}

@Test func itsCommandQueueInvSynchronizesThroughTheTargetRedistributorsTable() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(3)
  memory.commands[base + 32] = mapc(4, cpu: 0)
  memory.commands[base + 64] = mapti(3, event: 1, intid: 8300, collection: 4)
  memory.commands[base + 96] = inv(3, event: 1)

  #expect(lpiConfiguration.bind(cpu: 0, base: 0x8000, identifierBits: 16))
  // INTID 8300's byte is base + (8300 - 8192): enabled at priority 0x40.
  lpiConfiguration.memory.bytes[0x8000 + 108] = 0x41
  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)

  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 128,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.commandReaderValue == 128 && !queue.stalled)
  let translation = try #require(table.translation(device: 3, event: 1))
  #expect(translation.priority == 0x40)
  #expect(table.postInterrupt(device: 3, event: 1))
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8300)
}

@Test func itsCommandQueueInvFailureStallsAndRetryProvesTheSameByte() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(3)
  memory.commands[base + 32] = mapc(4, cpu: 0)
  memory.commands[base + 64] = mapti(3, event: 1, intid: 8300, collection: 4)
  memory.commands[base + 96] = inv(3, event: 1)
  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)

  // No redistributor table is bound, so the architectural byte cannot be
  // proven. Prior kernel-owned commands remain executed; the failing INV
  // itself neither enables nor reprices the interrupt.
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 128,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(queue.stalled && queue.commandReaderValue == (96 | 1))
  let before = try #require(table.translation(device: 3, event: 1))
  #expect(before.priority == 0x80)
  #expect(table.postInterrupt(device: 3, event: 1))
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff) == nil)

  // Retry re-examines the same packet after the guest-visible binding and
  // byte become provable; only then does the consumer pass it.
  #expect(lpiConfiguration.bind(cpu: 0, base: 0x8000, identifierBits: 16))
  lpiConfiguration.memory.bytes[0x8000 + 108] = 0x21
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 128 | 1,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration))
  #expect(!queue.stalled && queue.commandReaderValue == 128)
  let after = try #require(table.translation(device: 3, event: 1))
  #expect(after.priority == 0x20)
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8300)
}

@Test func itsCommandQueueInvHonorsTheDirectInjectionCompletionBoundary() throws {
  var (table, queue, memory, lpiConfiguration) = queueFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = mapd(3, eventBitsMinusOne: 2)
  memory.commands[base + 32] = mapc(4, cpu: 0)
  memory.commands[base + 64] = mapti(3, event: 1, intid: 8300, collection: 4)
  memory.commands[base + 96] = mapti(3, event: 2, intid: 8400, collection: 4)
  memory.commands[base + 128] = inv(3, event: 1)
  memory.commands[base + 160] = inv(3, event: 2)
  enable(&queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration, base: base)
  #expect(lpiConfiguration.bind(cpu: 0, base: 0x8000, identifierBits: 16))
  lpiConfiguration.memory.bytes[0x8000 + 108] = 0x41
  lpiConfiguration.memory.bytes[0x8000 + 208] = 0xe1

  // Complete the first direct-injection invalidation and fail the second
  // before its cache slot can commit. The queue must stop exactly at the
  // failed INV rather than treating hardware completion loss as a virtual
  // synchronization point.
  var invalidations: [(Int, UInt32)] = []
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 192,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration
    ) { cpu, intid, _ in
      invalidations.append((cpu, intid))
      return invalidations.count == 1
    })
  #expect(queue.stalled && queue.commandReaderValue == (160 | 1))
  #expect(invalidations.count == 2)
  #expect(invalidations[0].0 == 0 && invalidations[0].1 == 8300)
  #expect(invalidations[1].0 == 0 && invalidations[1].1 == 8400)
  #expect(table.translation(device: 3, event: 1)?.priority == 0x40)
  #expect(table.translation(device: 3, event: 2)?.priority == 0x80)

  // Retry re-proves the same byte and now completes the hardware boundary;
  // only then does the consumer pass the second INV.
  #expect(
    queue.writeRegister(
      offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 192 | 1,
      its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration
    ) { cpu, intid, _ in
      invalidations.append((cpu, intid))
      return true
    })
  #expect(!queue.stalled && queue.commandReaderValue == 192)
  #expect(invalidations.count == 3)
  #expect(table.translation(device: 3, event: 2)?.priority == 0xe0)
}

@Test func invallSynchronizesItsCollectionEvenAfterMovallChangesTarget() throws {
  var table = VGicv3ITS(cpuCount: 2, lpiLimit: 65536)!
  var lpiConfiguration = LpiEnvironment(cpuCount: 2, memory: CommandMemory())!
  #expect(table.mapDevice(3, eventBits: 2))
  #expect(table.mapCollection(4, cpu: 0))
  #expect(table.mapCollection(5, cpu: 1))
  #expect(table.mapInterrupt(device: 3, event: 0, collection: 4, intid: 8300))
  #expect(table.mapInterrupt(device: 3, event: 1, collection: 5, intid: 8400))
  #expect(table.moveAllInterrupts(from: 0, to: 1))

  // Both translations now target cpu 1, but only collection 4 is the INVALL
  // operand's architectural owner. Collection 5 merely shares the target
  // redistributor and must not be synchronized by collection 4's command.
  #expect(lpiConfiguration.bind(cpu: 1, base: 0x9000, identifierBits: 16))
  lpiConfiguration.memory.bytes[0x9000 + 108] = 0x41  // 8300 enabled, priority 0x40
  lpiConfiguration.memory.bytes[0x9000 + 208] = 0xe1  // 8400 enabled, priority 0xe0

  #expect(table.execute(command: invall(4), lpiConfiguration: &lpiConfiguration))
  #expect(table.translation(device: 3, event: 0)?.priority == 0x40)
  #expect(table.translation(device: 3, event: 1)?.priority == 0x80)

  // The matching INVALL for collection 5 proves and applies its own byte.
  #expect(table.execute(command: invall(5), lpiConfiguration: &lpiConfiguration))
  #expect(table.translation(device: 3, event: 1)?.priority == 0xe0)
}

@Test func environmentlessInvAndInvallFailClosed() throws {
  var table = VGicv3ITS(cpuCount: 2, lpiLimit: 65536)!
  #expect(table.mapDevice(3, eventBits: 1))
  #expect(table.mapCollection(4, cpu: 0))
  #expect(table.mapInterrupt(device: 3, event: 1, collection: 4, intid: 8300))
  #expect(!table.execute(command: inv(3, event: 1)))
  #expect(!table.execute(command: invall(4)))
}
