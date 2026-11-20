import Testing

@testable import TarwinTrace

@Test func kernelTraceWireIsCanonicalAndRoundTripsOnlyKernelKinds() {
  let record = TraceRecord(
    monotonicNanos: 0x0102_0304_0506_0708, kind: .network,
    subject: 0x1112_1314_1516_1718, value: 0x2122_2324_2526_2728)
  var bytes = [UInt8](repeating: 0, count: Int(KernelTraceWireLayout.recordBytes))
  #expect(encodeKernelTraceRecord(record, { bytes[Int($0)] = $1 }))
  #expect(bytes[0] == 1 && bytes[1] == TraceKind.network.rawValue)
  #expect(bytes[2...7].allSatisfy { $0 == 0 })
  #expect(bytes[8] == 8 && bytes[15] == 1)
  #expect(bytes[16] == 0x18 && bytes[23] == 0x11)
  #expect(bytes[24] == 0x28 && bytes[31] == 0x21)
  guard let parsed = parseKernelTraceRecord({ bytes[Int($0)] }) else {
    Issue.record("parse")
    return
  }
  #expect(parsed.monotonicNanos == record.monotonicNanos)
  #expect(parsed.kind == record.kind && parsed.subject == record.subject)
  #expect(parsed.value == record.value)

  bytes[2] = 1
  #expect(parseKernelTraceRecord({ bytes[Int($0)] }) == nil)
  bytes[2] = 0
  bytes[1] = TraceKind.userInstant.rawValue
  #expect(parseKernelTraceRecord({ bytes[Int($0)] }) == nil)
  #expect(!encodeKernelTraceRecord(kernelUserRecord, { _, _ in }))
}

private var kernelUserRecord: TraceRecord {
  TraceRecord(monotonicNanos: 1, kind: .userBegin, subject: 0, value: 0)
}

@Test func kernelTraceByteProducerPublishesCanonicalWholeSlotsOnlyAfterValidation() {
  guard var ring = KernelTraceProducer(cpu: 0, capacity: 64) else {
    Issue.record("init")
    return
  }
  var slots = [UInt8](repeating: 0xff, count: 64 * Int(KernelTraceWireLayout.recordBytes))
  var writes = 0
  var heads: [UInt64] = []
  func write(_ record: TraceRecord, cpu: UInt64 = 0) -> KernelTraceWriteResult {
    ring.recordBytes(
      currentCpu: cpu, record, consumed: 0,
      writeByte: { slot, index, byte in
        writes += 1
        slots[Int(slot) * Int(KernelTraceWireLayout.recordBytes) + Int(index)] = byte
      },
      releaseHead: { heads.append($0) })
  }

  #expect(write(TraceRecord(monotonicNanos: 1, kind: .userCounter, subject: 0, value: 0)) == .userRecord)
  #expect(write(TraceRecord(monotonicNanos: 1, kind: .fence, subject: 9, value: 8), cpu: 1) == .wrongCPU)
  #expect(writes == 0 && heads.isEmpty && slots.allSatisfy { $0 == 0xff })

  #expect(write(TraceRecord(monotonicNanos: 7, kind: .fence, subject: 9, value: 8)) == .stored)
  #expect(writes == 32 && heads == [1])
  let first = Array(slots[0..<32])
  guard let parsed = parseKernelTraceRecord({ first[Int($0)] }) else {
    Issue.record("parse")
    return
  }
  #expect(parsed.monotonicNanos == 7 && parsed.kind == .fence)
  #expect(parsed.subject == 9 && parsed.value == 8)
  #expect(slots[32...].allSatisfy { $0 == 0xff })
}
