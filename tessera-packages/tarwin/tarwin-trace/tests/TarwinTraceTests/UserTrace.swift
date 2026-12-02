import Testing

@testable import TarwinTrace

private func cat(_ i: UInt64) -> UInt8 { UInt8(97 + Int(i)) }  // cpu...
private func name(_ i: UInt64) -> UInt8 { UInt8(110 + Int(i)) }  // work...
private func arg(_ i: UInt64) -> UInt8 { UInt8(1 + Int(i)) }

@Test
func userTraceRecordRoundTripsOpaqueCategoryNameAndArguments() {
  var bytes = [UInt8](repeating: 0, count: 256)
  #expect(encodeUserTraceRecord(
    0x0102_0304_0506_0708, .instant, 0, 0,
    3, cat, 4, name, 2, arg,
    { bytes[Int($0)] = $1 }))
  guard let parsed = parseUserTraceRecord({ bytes[Int($0)] }) else {
    Issue.record("parse")
    return
  }
  #expect(parsed.kind == .instant && parsed.phase == 0 && parsed.value == 0)
  #expect(parsed.monotonicNanos == 0x0102_0304_0506_0708)
  #expect(parsed.categoryBytes == 3 && parsed.nameBytes == 4 && parsed.argsBytes == 2)
  #expect(Array(bytes[32..<35]) == [97, 98, 99])
  #expect(Array(bytes[35..<39]) == [110, 111, 112, 113])
  #expect(Array(bytes[39..<41]) == [1, 2])
  #expect(bytes[41...].allSatisfy { $0 == 0 })
  bytes[255] = 1
  #expect(parseUserTraceRecord({ bytes[Int($0)] }) == nil)
  bytes[255] = 0
  bytes[2] = 1
  #expect(parseUserTraceRecord({ bytes[Int($0)] }) == nil)
  bytes[2] = 0
  bytes[5] = 3
  #expect(parseUserTraceRecord({ bytes[Int($0)] }) == nil)
  bytes[5] = 0
  bytes[16] = 1  // An instant event has no scalar value in LibTessera.
  #expect(parseUserTraceRecord({ bytes[Int($0)] }) == nil)
  bytes[16] = 0
  bytes[6] = 1
  bytes[40] = 0
  #expect(parseUserTraceRecord({ bytes[Int($0)] }) != nil)
  bytes[1] = UserTraceKind.counter.rawValue  // Counter events carry no argument payload.
  #expect(parseUserTraceRecord({ bytes[Int($0)] }) == nil)
  bytes[1] = UserTraceKind.instant.rawValue
  bytes[6] = 2
  bytes[40] = 2
  #expect(!encodeUserTraceRecord(
    0, .end, 0, 0, 3, cat, 1, name, 0, arg, { _, _ in }))
  #expect(!encodeUserTraceRecord(
    0, .instant, 0, 0, 65, cat, 1, name, 0, arg, { _, _ in }))
  #expect(!encodeUserTraceRecord(
    0, .flow, 1, 1, 3, cat, 4, name, 1, arg, { _, _ in }))
  #expect(!encodeUserTraceRecord(
    0, .instant, 1, 0, 3, cat, 4, name, 0, arg, { _, _ in }))
  #expect(!encodeUserTraceRecord(
    0, .counter, 1, 0, 3, cat, 4, name, 1, arg, { _, _ in }))
  #expect(!encodeUserTraceRecord(
    0, .end, 1, 0, 3, cat, 0, name, 0, arg, { _, _ in }))
  var flowBytes = [UInt8](repeating: 0, count: 256)
  #expect(encodeUserTraceRecord(
    0, .flow, 99, 2, 3, cat, 4, name, 0, arg, { flowBytes[Int($0)] = $1 }))
  #expect(parseUserTraceRecord({ flowBytes[Int($0)] })?.phase == 2)
}

@Test
func disabledUserTraceDoesNoWorkAndProducerPublishesWholeRecords() {
  switch UserTraceProducer(thread: 44, capacity: 63) {
  case .some: Issue.record("small user trace capacity accepted")
  case .none: break
  }
  switch UserTraceProducer(thread: 44, capacity: 65_537) {
  case .some: Issue.record("oversized user trace capacity accepted")
  case .none: break
  }
  switch UserTraceProducer(thread: 44, capacity: 96) {
  case .some: Issue.record("unaligned user trace capacity accepted")
  case .none: break
  }
  guard var producer = UserTraceProducer(thread: 44, capacity: 64) else {
    Issue.record("producer")
    return
  }
  var monotonicSamples = 0
  var reads = 0
  var writes = 0
  var head: UInt64 = 0
  var slots = [UInt8](repeating: 0xff, count: 64 * Int(UserTraceLayout.recordBytes))
  func write(enabled: Bool, thread: UInt64 = 44, tail: UInt64) -> UserTraceWriteResult {
    producer.write(
      enabled: enabled, currentThread: thread,
      {
        monotonicSamples += 1
        return 99
      },
      .counter, 44, 0,
      3, { i in reads += 1; return cat(i) },
      4, { i in reads += 1; return name(i) },
      0, { i in reads += 1; return arg(i) },
      tail: { tail },
      writeByte: { slot, index, byte in
        writes += 1
        #expect(slot == head && index < UserTraceLayout.recordBytes)
        slots[Int(slot) * Int(UserTraceLayout.recordBytes) + Int(index)] = byte
      },
      publish: {
        head = $0
      })
  }
  #expect(write(enabled: false, thread: 45, tail: 0) == .disabled)
  #expect(monotonicSamples == 0 && reads == 0 && writes == 0)
  #expect(write(enabled: true, thread: 45, tail: 0) == .wrongThread)
  #expect(monotonicSamples == 0 && reads == 0 && writes == 0)
  #expect(write(enabled: true, tail: 0) == .stored)
  #expect(monotonicSamples == 1 && reads == 7 && writes == Int(UserTraceLayout.recordBytes) && head == 1)
  #expect(slots[39..<Int(UserTraceLayout.recordBytes)].allSatisfy { $0 == 0 })
  #expect(write(enabled: true, tail: 2) == .full)
  #expect(producer.dropped == 1)
}
