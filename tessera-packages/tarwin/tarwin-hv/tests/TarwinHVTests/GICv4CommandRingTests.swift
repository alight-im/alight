import Testing

@testable import TarwinHV

private final class CommandRingRecording {
  var registers: [UInt64: UInt64] = [0x88: 0, 0x90: 0]
  var writtenCommands: [(offset: UInt32, command: ItsCommand)] = []
  var writerWrites: [UInt64] = []
  var events: [String] = []
  var synchronizations = 0
  var failCommandWriteAt: Int?
  var failSynchronize = false
  var failWriterWrite = false
  var completeOnWriterWrite = true
}

private struct CommandRingInterface: GICv4ITSCommandRingInterface {
  let recording: CommandRingRecording

  mutating func readRegister(offset: UInt64) -> UInt64? {
    recording.events.append("read\(offset)")
    return recording.registers[offset]
  }

  mutating func writeRegister(offset: UInt64, value: UInt64) -> Bool {
    recording.events.append("write\(offset)")
    if offset == GICv4ITSCommandRing<CommandRingInterface>.controlWriterOffset {
      recording.writerWrites.append(value)
      guard !recording.failWriterWrite else { return false }
      recording.registers[offset] = value
      if recording.completeOnWriterWrite {
        recording.registers[GICv4ITSCommandRing<CommandRingInterface>.controlReaderOffset] = value
      }
      return true
    }
    recording.registers[offset] = value
    return true
  }

  mutating func writeCommand(byteOffset: UInt32, command: ItsCommand) -> Bool {
    recording.events.append("command\(byteOffset)")
    if recording.failCommandWriteAt == recording.writtenCommands.count { return false }
    recording.writtenCommands.append((byteOffset, command))
    return true
  }

  mutating func synchronizeCommandMemory() -> Bool {
    recording.events.append("sync")
    recording.synchronizations += 1
    return !recording.failSynchronize
  }
}

private func ringBatch(_ first: UInt64, count: UInt8 = 2) -> GICv4CommandBatch {
  var batch = GICv4CommandBatch()
  for index in 0..<UInt64(count) {
    #expect(batch.append([first + index, index << 32, index << 8, 0]))
  }
  return batch
}

private func ring(
  _ recording: CommandRingRecording, queueBytes: UInt32 = 4096, polls: UInt32 = 4
) -> GICv4ITSCommandRing<CommandRingInterface>? {
  GICv4ITSCommandRing(
    interface: CommandRingInterface(recording: recording), queueBytes: queueBytes,
    completionPolls: polls)
}

@Test func physicalItsCommandRingPublishesOnlyAfterMemoryOrdering() throws {
  let recording = CommandRingRecording()
  var ring = try #require(ring(recording))
  let batch = ringBatch(0x25)
  #expect(ring.publish(batch))
  #expect(ring.writerOffset == 64)
  #expect(recording.writerWrites == [64])
  #expect(recording.synchronizations == 1)
  #expect(recording.writtenCommands.count == 2)
  #expect(recording.writtenCommands[0].offset == 0)
  #expect(recording.writtenCommands[0].command[0] == 0x25)
  #expect(recording.writtenCommands[1].offset == 32)
  #expect(recording.writtenCommands[1].command[0] == 0x26)
  // The commit is strictly after every packet write and the visibility
  // barrier. Without that order the ITS could consume a half-written batch.
  let commit = try #require(recording.events.firstIndex(of: "write136"))
  let sync = try #require(recording.events.firstIndex(of: "sync"))
  #expect(recording.events.firstIndex(of: "command0")! < sync)
  #expect(recording.events.firstIndex(of: "command32")! < sync)
  #expect(sync < commit)
  #expect(ring.waitForCompletion())
}

@Test func physicalItsCommandRingPreflightsCircularBackpressureAndWraps() throws {
  let recording = CommandRingRecording()
  recording.registers[0x88] = 4064
  recording.registers[0x90] = 4064
  var ring = try #require(ring(recording))
  #expect(ring.writerOffset == 4064)

  // The final slot of a 4 KiB ring is at byte 4064. A two-entry batch uses
  // that slot and slot zero, wrapping the committed producer to byte 32.
  #expect(ring.publish(ringBatch(0x29)))
  #expect(recording.writtenCommands.map { $0.offset } == [4064, 0])
  #expect(recording.writerWrites == [32])
  #expect(ring.writerOffset == 32)

  // Put the consumer at byte 96: exactly one circular entry is free, so
  // another two-command transaction is refused before touching queue memory
  // or the producer register.
  recording.registers[0x90] = 96
  let writes = recording.writtenCommands.count
  let commits = recording.writerWrites.count
  #expect(!ring.publish(ringBatch(0x25)))
  #expect(recording.writtenCommands.count == writes)
  #expect(recording.writerWrites.count == commits)
}

@Test func physicalItsCommandRingFailuresStayBeforeTheProducerCommit() throws {
  let recording = CommandRingRecording()
  recording.failSynchronize = true
  var ring = try #require(ring(recording))
  #expect(!ring.publish(ringBatch(0x25)))
  #expect(recording.writtenCommands.count == 2)
  #expect(recording.writerWrites.isEmpty)

  recording.failSynchronize = false
  recording.failWriterWrite = true
  recording.registers[0x90] = 0
  #expect(!ring.publish(ringBatch(0x25)))
  #expect(recording.writerWrites.count == 1)
  #expect(ring.writerOffset == 0)

  recording.failWriterWrite = false
  recording.failCommandWriteAt = 0
  recording.registers[0x88] = 0
  recording.registers[0x90] = 0
  #expect(!ring.publish(ringBatch(0x25)))
  #expect(ring.writerOffset == 0)
}

@Test func physicalItsCommandRingCompletionIsBoundedAndFailClosed() throws {
  let recording = CommandRingRecording()
  recording.completeOnWriterWrite = false
  var ring = try #require(ring(recording, polls: 2))
  #expect(ring.publish(ringBatch(0x25, count: 1)))
  let readsBeforeWait = recording.events.filter { $0 == "read144" }.count
  #expect(!ring.waitForCompletion())
  // The first sample plus two polling retries is the bounded policy.
  #expect(recording.events.filter { $0 == "read144" }.count == readsBeforeWait + 3)

  recording.registers[0x90] = 1
  #expect(!ring.waitForCompletion())

  recording.registers[0x90] = 0x20
  #expect(ring.waitForCompletion())

  recording.registers[0x90] = UInt64(1) << 40
  #expect(!ring.waitForCompletion())
}

@Test func physicalItsCommandRingAdoptsOnlyAnEmptyQuiescentRing() {
  let malformed = CommandRingRecording()
  malformed.registers[0x88] = 1
  malformed.registers[0x90] = 1
  #expect(ring(malformed) == nil)

  let nonempty = CommandRingRecording()
  nonempty.registers[0x88] = 32
  nonempty.registers[0x90] = 0
  #expect(ring(nonempty) == nil)

  let retry = CommandRingRecording()
  retry.registers[0x88] = 1
  retry.registers[0x90] = 0
  #expect(ring(retry) == nil)

  let stalled = CommandRingRecording()
  stalled.registers[0x88] = 0
  stalled.registers[0x90] = 1
  #expect(ring(stalled) == nil)
}
