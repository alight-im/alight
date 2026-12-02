import TarwinBoot
import Testing

// §34.1 boot/update suite: Appendix A boot-information wire validation,
// train-window admission, memory-map validation and protected slot-selection
// mechanics and anti-rollback admission. Counter advancement, recovery execution,
// soft reboot and update execution on target firmware remain target evidence;
// these hosted pins only cover the mechanism contracts already present in the tree.

private func conformanceBootInfo() -> BootInfo {
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x1_0000
  info.mapCount = 2
  info.deviceTree = 0x2_0000
  info.bootSet = 0x10_0000
  info.bootSetSize = 0x4000
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x20_0000
  info.slot = 1
  info.security = 1
  return info
}

@Test func bootInformationWireRoundTripsExactlyAndRejectsTampering() {
  let info = conformanceBootInfo()
  #expect(validBootInfo(info))
  #expect(bootBlockFits(0x3000, capacity: 4096))
  #expect(!bootBlockFits(0x3001, capacity: 4096))
  #expect(!bootBlockFits(0x3000, capacity: 4095))

  // Appendix A.1 is a byte wire format: the magic is TBIB little-endian, the
  // block is one 4 KiB page, and version 1 occupies the first word's top byte.
  #expect(bootInfoByte(info, offset: 0) == 0x54)
  #expect(bootInfoByte(info, offset: 1) == 0x42)
  #expect(bootInfoByte(info, offset: 2) == 0x49)
  #expect(bootInfoByte(info, offset: 3) == 0x42)
  #expect(bootInfoByte(info, offset: 4) == 26)
  #expect(bootInfoByte(info, offset: 5) == 11)
  #expect(bootInfoByte(info, offset: 6) == 1)
  #expect(bootInfoByte(info, offset: 7) == 1)
  #expect(bootInfoByte(info, offset: 8) == 0)
  #expect(bootInfoByte(info, offset: 9) == 0x10)

  var decoder = beginBootInfo(0x3000, capacity: 4096)
  for offset in 0..<UInt64(4096) {
    #expect(!completeBootInfo(decoder))
    #expect(acceptBootByte(&decoder, byte: bootInfoByte(info, offset: offset)))
  }
  #expect(completeBootInfo(decoder))
  #expect(decoder.decoded?.kernelVirtual == info.kernelVirtual)
  #expect(decoder.decoded?.slot == 1)
  // The block has no trailing byte and no implicit padding stream: once
  // complete, another byte is a protocol violation rather than harmless input.
  #expect(!acceptBootByte(&decoder, byte: 0))
  #expect(!completeBootInfo(decoder))

  var tampered = beginBootInfo(0x3000, capacity: 4096)
  var firstWordAccepted = true
  for offset in 0..<UInt64(4096) {
    var byte = bootInfoByte(info, offset: offset)
    if offset == 0 { byte ^= 1 }
    let accepted = acceptBootByte(&tampered, byte: byte)
    if offset == 7 { firstWordAccepted = accepted }
  }
  #expect(!firstWordAccepted)
  #expect(!completeBootInfo(tampered))
  #expect(tampered.decoded == nil)
}

@Test func bootInformationRejectsIncompleteAuthorityAndMalformedExtents() {
  var info = conformanceBootInfo()
  info.deviceTree = 0
  #expect(!validBootInfo(info))
  info.deviceTree = 0x2_0000

  info.mapAddress = 0
  #expect(!validBootInfo(info))
  info.mapAddress = 0x1_0000
  info.mapCount = 0
  #expect(!validBootInfo(info))
  info.mapCount = 2

  // The optional log is valid only as a coupled address/size extent; half a
  // log description is not a smaller feature set.
  info.logAddress = 0x30_000
  #expect(!validBootInfo(info))
  info.logSize = 0x100
  #expect(validBootInfo(info))
  info.logAddress = 0
  #expect(!validBootInfo(info))
  info.logSize = 0

  info.slot = 3
  #expect(!validBootInfo(info))
  info.slot = 1
  info.security = 0x80
  #expect(!validBootInfo(info))
  info.security = 1
  info.month = 0
  #expect(!validBootInfo(info))
  info.month = 13
  #expect(!validBootInfo(info))
}

@Test func bootTrainWindowIsExactlyTheApprovedHistoryEndingAtCurrent() throws {
  let current = TarwinTrainVersion.current
  #expect(current.year == 26 && current.month == 11 && current.week == 1)
  #expect(TarwinTrainVersion(year: 0, month: 11, week: 1) == nil)
  #expect(TarwinTrainVersion(year: 26, month: 13, week: 1) == nil)
  #expect(TarwinTrainVersion(year: 26, month: 11, week: 6) == nil)

  [current].withUnsafeBufferPointer { history in
    #expect(validBootTrainWindow(current: current, history: history))
    #expect(
      bootTrainAccepted(
        producerYear: 26, producerMonth: 11, producerWeek: 1,
        current: current, history: history))
    // Same train numbers outside the approved window, including a future
    // train, are never a compatible boot-information producer.
    #expect(
      !bootTrainAccepted(
        producerYear: 26, producerMonth: 11, producerWeek: 2,
        current: current, history: history))
    #expect(
      !bootTrainAccepted(
        producerYear: 27, producerMonth: 1, producerWeek: 1,
        current: current, history: history))
  }

  let unordered = try [
    #require(TarwinTrainVersion(year: 25, month: 12, week: 5)),
    #require(TarwinTrainVersion(year: 25, month: 12, week: 4)),
    current,
  ]
  unordered.withUnsafeBufferPointer {
    #expect(!validBootTrainWindow(current: current, history: $0))
  }
  let empty = UnsafeBufferPointer<TarwinTrainVersion>(start: nil, count: 0)
  #expect(!validBootTrainWindow(current: current, history: empty))
}

@Test func memoryMapValidationRequiresExactSortedCompleteDescriptors() {
  var map = beginMemoryMap(2, available: 64)
  #expect(!completeMemoryMap(map))
  #expect(acceptRegion(&map, base: 0, length: 0x1000, typeAndAttributes: 1, reserved: 0))
  #expect(acceptRegion(&map, base: 0x1000, length: 0x3000, typeAndAttributes: 10, reserved: 0))
  #expect(completeMemoryMap(map))

  // Available firmware bytes bound the declared descriptor count exactly.
  #expect(beginMemoryMap(3, available: 64).failed)
  #expect(beginMemoryMap(0, available: 64).failed)

  var overlapping = beginMemoryMap(2, available: 64)
  #expect(acceptRegion(&overlapping, base: 0, length: 0x2000, typeAndAttributes: 1, reserved: 0))
  #expect(!acceptRegion(&overlapping, base: 0x1000, length: 0x1000, typeAndAttributes: 1, reserved: 0))
  #expect(!completeMemoryMap(overlapping))

  for (type, reserved): (UInt64, UInt64) in [(11, 0), (1, 1)] {
    var bad = beginMemoryMap(1, available: 32)
    #expect(!acceptRegion(&bad, base: 0, length: 0x1000, typeAndAttributes: type, reserved: reserved))
    #expect(!completeMemoryMap(bad))
  }
  var wrapped = beginMemoryMap(1, available: 32)
  #expect(!acceptRegion(&wrapped, base: UInt64.max - 0xfff, length: 0x1000, typeAndAttributes: 1, reserved: 0))
}
