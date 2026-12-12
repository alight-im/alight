import Foundation
import Testing

@testable import TarwinDebugImage

private func memoryTagPacketBytes(_ text: String) -> [UInt8] { Array(text.utf8) }

private func unpackMemoryTagReply(_ output: [UInt8]) -> String? {
  guard output.count >= 4, output[0] == 36, output[output.count - 3] == 35 else { return nil }
  let payload = Array(output[1..<(output.count - 3)])
  var sum: UInt64 = 0
  for byte in payload { sum = (sum + UInt64(byte)) & 255 }
  let high = nibble(output[output.count - 2])
  let low = nibble(output[output.count - 1])
  guard high < 16, low < 16, high * 16 + low == sum else { return nil }
  return String(decoding: payload, as: UTF8.self)
}

private final class MemoryTagMachine {
  var tags: [UInt64: UInt8]
  var untagged: Set<UInt64> = []
  var writes: [(address: UInt64, tag: UInt8)] = []
  var failReads = false
  var failWrites = false

  init(tags: [UInt64: UInt8]) {
    self.tags = tags
  }

  func tagged(_ address: UInt64) -> Bool {
    let granule = address & ~UInt64(15)
    return tags[granule] != nil && !untagged.contains(granule)
  }

  func read(_ address: UInt64) -> UInt8? {
    guard !failReads else { return nil }
    let granule = address & ~UInt64(15)
    return tagged(granule) ? tags[granule] : nil
  }

  func write(_ address: UInt64, _ tag: UInt8) -> Bool {
    writes.append((address, tag))
    guard !failWrites else { return false }
    let granule = address & ~UInt64(15)
    guard tagged(granule), tag <= 15 else { return false }
    tags[granule] = tag
    return true
  }
}

private func memoryTagStoppedSession() -> RemoteStop {
  var session = RemoteStop()
  let connected = session.connect(true, true, { true })
  #expect(connected)
  return session
}

private func runMemoryTagPacket(
  _ text: String,
  _ machine: MemoryTagMachine,
  completeSupport: Bool = true
) -> String? {
  let bytes = memoryTagPacketBytes(text)
  var output: [UInt8] = []
  var session = memoryTagStoppedSession()
  _ = handleDebugPacket(
    &session, UInt64(bytes.count), { bytes[Int($0)] },
    registerBytes: 0,
    getRegisterByte: { _ in 0 },
    setRegisterByte: { _, _ in false },
    readMemory: { _ in 0 },
    writeMemory: { _, _ in true },
    memoryTagGranuleBytes: completeSupport ? 16 : 0,
    memoryTagMaximum: 15,
    isMemoryTagged: { machine.tagged($0) },
    readMemoryTag: completeSupport ? { machine.read($0) } : nil,
    writeMemoryTag: completeSupport ? { address, tag in machine.write(address, tag) } : nil,
    continueAll: { false },
    stepAll: { false },
    send: { output.append($0) })
  return unpackMemoryTagReply(output)
}

@Test
func memoryTaggingCapabilityRequiresCompleteComposition() {
  let machine = MemoryTagMachine(tags: [0x100: 1])
  let complete = runMemoryTagPacket("qSupported", machine)
  #expect(complete?.contains(";memory-tagging+") == true)

  let incomplete = runMemoryTagPacket("qSupported", machine, completeSupport: false)
  #expect(incomplete?.contains(";memory-tagging+") == false)
}

@Test
func isAddressTaggedReportsExactOneByteBoolean() {
  let machine = MemoryTagMachine(tags: [0x100: 1])
  #expect(runMemoryTagPacket("qIsAddressTagged:104", machine) == "01")
  #expect(runMemoryTagPacket("qIsAddressTagged:200", machine) == "00")
  #expect(runMemoryTagPacket("qIsAddressTagged:", machine) == "E01")
  #expect(runMemoryTagPacket("qIsAddressTagged:104x", machine) == "E01")
}

@Test
func fetchMemoryTagsUsesTouchedGranuleSpan() {
  let machine = MemoryTagMachine(tags: [0x100: 1, 0x110: 2, 0x120: 3])
  #expect(runMemoryTagPacket("qMemTags:104,21:1", machine) == "m010203")
  #expect(runMemoryTagPacket("qMemTags:100,1:1", machine) == "m01")
  #expect(runMemoryTagPacket("qMemTags:100,0:1", machine) == "m")
}

@Test
func fetchMemoryTagsRejectsWrongTypeMalformedAndUntaggedMemory() {
  let machine = MemoryTagMachine(tags: [0x100: 1, 0x110: 2])
  #expect(runMemoryTagPacket("qMemTags:100,10:0", machine) == "E01")
  #expect(runMemoryTagPacket("qMemTags:100,10", machine) == "E01")
  #expect(runMemoryTagPacket("qMemTags:100,x:1", machine) == "E01")
  #expect(runMemoryTagPacket("qMemTags:180,10:1", machine) == "E01")
  machine.tags[0x100] = 16
  #expect(runMemoryTagPacket("qMemTags:100,1:1", machine) == "E01")
  machine.tags[0x100] = 1
  machine.failReads = true
  #expect(runMemoryTagPacket("qMemTags:100,10:1", machine) == "E01")
}

@Test
func storeMemoryTagsRepeatsAShortPatternAcrossGranules() {
  let machine = MemoryTagMachine(tags: [0x100: 1, 0x110: 2, 0x120: 3])
  #expect(runMemoryTagPacket("QMemTags:104,21:1:0a0b", machine) == "OK")
  #expect(machine.tags[0x100] == 10)
  #expect(machine.tags[0x110] == 11)
  #expect(machine.tags[0x120] == 10)
  #expect(machine.writes.map { $0.address } == [0x100, 0x110, 0x120])
}

@Test
func storeMemoryTagsTruncatesExcessPatternBytes() {
  let machine = MemoryTagMachine(tags: [0x100: 1, 0x110: 2, 0x120: 3])
  #expect(runMemoryTagPacket("QMemTags:100,21:1:0405060708", machine) == "OK")
  #expect(machine.tags[0x100] == 4)
  #expect(machine.tags[0x110] == 5)
  #expect(machine.tags[0x120] == 6)

  let oneGranule = MemoryTagMachine(tags: [0x200: 1])
  #expect(runMemoryTagPacket("QMemTags:200,1:1:0210", oneGranule) == "OK")
  #expect(oneGranule.tags[0x200] == 2)
}

@Test
func storeMemoryTagsValidatesBeforeWriting() {
  let machine = MemoryTagMachine(tags: [0x100: 1, 0x110: 2])
  #expect(runMemoryTagPacket("QMemTags:100,11:1:0210", machine) == "E01")
  #expect(machine.tags[0x100] == 1)
  #expect(machine.tags[0x110] == 2)
  #expect(machine.writes.isEmpty)

  #expect(runMemoryTagPacket("QMemTags:100,11:1:02f", machine) == "E01")
  #expect(machine.writes.isEmpty)

  #expect(runMemoryTagPacket("QMemTags:100,11:0:0203", machine) == "E01")
  #expect(machine.writes.isEmpty)

  machine.untagged.insert(0x110)
  #expect(runMemoryTagPacket("QMemTags:100,11:1:0203", machine) == "E01")
  #expect(machine.writes.isEmpty)
}

@Test
func storeMemoryTagsTreatsAnEmptyPatternAsASuccessfulNoAccessOperation() {
  let machine = MemoryTagMachine(tags: [0x100: 1])
  #expect(runMemoryTagPacket("QMemTags:100,0:1:", machine) == "OK")
  #expect(machine.writes.isEmpty)
  #expect(runMemoryTagPacket("QMemTags:100,1:1:", machine) == "OK")
  #expect(machine.writes.isEmpty)
  #expect(runMemoryTagPacket("QMemTags:200,1:1:", machine) == "OK")
  #expect(machine.writes.isEmpty)
  #expect(runMemoryTagPacket("QMemTags:100,0:1:zz", machine) == "E01")
}

@Test
func memoryTagPacketsRemainUnsupportedWithoutCompleteComposition() {
  let machine = MemoryTagMachine(tags: [0x100: 1])
  #expect(runMemoryTagPacket("qMemTags:100,1:1", machine, completeSupport: false) == "")
  #expect(runMemoryTagPacket("QMemTags:100,1:1:02", machine, completeSupport: false) == "")
  #expect(runMemoryTagPacket("qIsAddressTagged:100", machine, completeSupport: false) == "01")
}

@Test
func memoryTagGranuleSpanUsesInclusiveEndArithmetic() {
  #expect(debugMemoryTagSpan(address: 0x104, length: 0x21, granuleBytes: 16)?.granules == 3)
  #expect(debugMemoryTagSpan(address: 0x110, length: 1, granuleBytes: 16)?.granules == 1)
  #expect(debugMemoryTagSpan(address: 0x100, length: 0, granuleBytes: 16)?.granules == 0)
  #expect(debugMemoryTagSpan(address: 0xffff_ffff_ffff_ffff, length: 2, granuleBytes: 16) == nil)
  #expect(debugMemoryTagSpan(address: 0x100, length: 1, granuleBytes: 24) == nil)
}
