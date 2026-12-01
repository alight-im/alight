import Testing

@testable import TarwinTrace

private func cat(_ i: UInt64) -> UInt8 { UInt8(97 + Int(i)) }  // cpu...
private func name(_ i: UInt64) -> UInt8 { UInt8(110 + Int(i)) }  // work...
private func arg(_ i: UInt64) -> UInt8 { UInt8(1 + Int(i)) }

@Test
func userTraceRecordRoundTripsOpaqueCategoryNameAndArguments() {
  var bytes = [UInt8](repeating: 0, count: 256)
  #expect(encodeUserTraceRecord(
    0x0102_0304_0506_0708, .flow, 77, 1,
    3, cat, 4, name, 2, arg,
    { bytes[Int($0)] = $1 }))
  guard let parsed = parseUserTraceRecord({ bytes[Int($0)] }) else {
    Issue.record("parse")
    return
  }
  #expect(parsed.kind == .flow && parsed.phase == 1 && parsed.value == 77)
  #expect(parsed.monotonicNanos == 0x0102_0304_0506_0708)
  #expect(parsed.categoryBytes == 3 && parsed.nameBytes == 4 && parsed.argsBytes == 2)
  #expect(Array(bytes[32..<35]) == [97, 98, 99])
  #expect(Array(bytes[35..<39]) == [110, 111, 112, 113])
  #expect(Array(bytes[39..<41]) == [1, 2])
  bytes[2] = 1
  #expect(parseUserTraceRecord({ bytes[Int($0)] }) == nil)
  bytes[2] = 0
  bytes[5] = 3
  #expect(parseUserTraceRecord({ bytes[Int($0)] }) == nil)
  #expect(!encodeUserTraceRecord(
    0, .end, 0, 0, 3, cat, 1, name, 0, arg, { _, _ in }))
  #expect(!encodeUserTraceRecord(
    0, .instant, 0, 0, 65, cat, 1, name, 0, arg, { _, _ in }))
}

@Test
func disabledUserTraceDoesNoWorkAndProducerPublishesWholeRecords() {
  var producer = UserTraceProducer(capacity: 64)
  var monotonicSamples = 0
  var reads = 0
  var writes = 0
  var head: UInt64 = 0
  func write(enabled: Bool, tail: UInt64) -> UserTraceWriteResult {
    producer.write(
      enabled: enabled,
      {
        monotonicSamples += 1
        return 99
      },
      .counter, 44, 0,
      3, { i in reads += 1; return cat(i) },
      4, { i in reads += 1; return name(i) },
      2, { i in reads += 1; return arg(i) },
      tail: { tail },
      writeByte: { slot, index, _ in
        writes += 1
        #expect(slot == head && index < 41)
      },
      publish: {
        head = $0
      })
  }
  #expect(write(enabled: false, tail: 0) == .disabled)
  #expect(monotonicSamples == 0 && reads == 0 && writes == 0)
  #expect(write(enabled: true, tail: 0) == .stored)
  #expect(monotonicSamples == 1 && reads == 9 && writes == 41 && head == 1)
  #expect(write(enabled: true, tail: 2) == .full)
  #expect(producer.dropped == 1)
}
