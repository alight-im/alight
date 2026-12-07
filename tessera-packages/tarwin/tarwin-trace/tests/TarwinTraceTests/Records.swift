import Testing

@testable import TarwinTrace

nonisolated(unsafe) private var panicBytes: [UInt8] = []
func putByte(_ at: UInt64, _ value: UInt8) { panicBytes[Int(at)] = UInt8(value) }
func readByte(_ at: UInt64) -> UInt8 { return UInt8(panicBytes[Int(at)]) }
func payload(_ at: UInt64) -> UInt8 { return UInt8(at + 40) }
func persist() {}

@Test
func panicCommitIsBoundedAndTornRecordsAreRejected() {
  panicBytes = []
  for _ in 0..<63 { panicBytes.append(0) }
  var writer = PanicWriter(capacity: 63)
  let writerBegan = writer.begin(cpuCount: 1, putByte, persist)
  #expect(writerBegan)
  let causeWritten = writer.section(
    PanicLayout.causeKind, PanicLayout.causeBytes,
    { TarwinDiagnostic.kernelAssertionFailed.codeByte($0) }, putByte)
  #expect(causeWritten)
  let cpuZero: (UInt64) -> UInt8 = { _ in 0 }
  let registers: (UInt64) -> UInt8 = { index in
    if index < 4 { return 0 }
    return index == 4 ? 1 : 0x52
  }
  let oversized = writer.section(1, 30, payload, putByte)
  let fitting = writer.section(1, 6, registers, putByte)
  let backtrace = writer.section(2, 4, cpuZero, putByte)
  let log = writer.section(3, 0, payload, putByte)
  let trace = writer.section(4, 0, payload, putByte)
  #expect(!oversized)
  #expect(fitting && backtrace && log && trace)
  #expect(panicSize(63, readByte) == 0)
  let writerCommitted = writer.commit(putByte, persist)
  #expect(writerCommitted)
  #expect(panicSize(63, readByte) == 59)
  #expect(panicRecordCause(63, readByte) == .kernelAssertionFailed)
  #expect(panicSize(57, readByte) == 0)
  panicBytes[38] = 0
  #expect(panicSize(63, readByte) == 0)
}

nonisolated(unsafe) private var lastSlot: UInt64 = 99
nonisolated(unsafe) private var lastHead: UInt64 = 0
func storeRecord(_ slot: UInt64, _ value: TraceRecord) { lastSlot = slot }
func headRelease(_ head: UInt64) { lastHead = head }

@Test
func traceProducerCapacityIsTheKernelRingLimit() {
  for capacity: UInt64 in [0, 63, 96, 65_537] {
    switch TraceProducer(capacity: capacity) {
    case .some: Issue.record("invalid trace ring capacity accepted")
    case .none: break
    }
  }
  switch TraceProducer(capacity: 65_536) {
  case .some: break
  case .none: Issue.record("maximum valid trace ring rejected")
  }
}

@Test
func invalidSharedTailCannotAdvancePrivateRingHead() {
  guard var producer = TraceProducer(capacity: 64) else {
    Issue.record("trace producer")
    return
  }
  let event = TraceRecord(monotonicNanos: 3, kind: .contextSwitch, subject: 1, value: 4)
  for _ in 0..<64 { _ = producer.push(event, 0, storeRecord, headRelease) }
  #expect(producer.push(event, 0, storeRecord, headRelease) == false)
  #expect(producer.push(event, 65, storeRecord, headRelease) == false)
  #expect(producer.push(event, 1, storeRecord, headRelease) == true)
  #expect(lastSlot == 0)
  #expect(lastHead == 65)
  #expect(producer.dropped == 2)
  #expect(!counterAccess(.system, 4, 4, false))
}

@Test
func panicValidationRequiresCanonicalCpuPairsBeforeTheTails() {
  func record(
    reordered: Bool = false, mismatchedCPU: Bool = false, missingBacktrace: Bool = false,
    declaredCPUs: UInt64 = 1, registerStatus: UInt8 = 1,
    registerBytes: UInt64 = 1
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 128)
    var writer = PanicWriter(capacity: 128)
    var ok = writer.begin(cpuCount: declaredCPUs, { bytes[Int($0)] = $1 }, {})
    ok = writer.section(
      PanicLayout.causeKind, PanicLayout.causeBytes,
      { TarwinDiagnostic.kernelAssertionFailed.codeByte($0) }, { bytes[Int($0)] = $1 }) && ok
    let registers: (UInt64) -> UInt8 = { index in
      if index < 4 { return 0 }
      return index == 4 ? registerStatus : 0x52
    }
    let backtraceCPU: (UInt64) -> UInt8 = { index in
      index == 0 && mismatchedCPU ? 1 : 0
    }
    if reordered {
      ok = writer.section(2, 4, backtraceCPU, { bytes[Int($0)] = $1 }) && ok
      ok = writer.section(1, 5 + registerBytes, registers, { bytes[Int($0)] = $1 }) && ok
    } else {
      ok = writer.section(1, 5 + registerBytes, registers, { bytes[Int($0)] = $1 }) && ok
      if !missingBacktrace {
        ok = writer.section(2, 4, backtraceCPU, { bytes[Int($0)] = $1 }) && ok
      }
    }
    ok = writer.section(3, 0, { _ in 0 }, { bytes[Int($0)] = $1 }) && ok
    ok = writer.section(4, 0, { _ in 0 }, { bytes[Int($0)] = $1 }) && ok
    ok = writer.commit({ bytes[Int($0)] = $1 }, {}) && ok
    #expect(ok)
    return bytes
  }

  #expect(panicSize(128, { record()[Int($0)] }) != 0)
  #expect(
    panicSize(
      128,
      { record(registerStatus: 0xfe, registerBytes: 0)[Int($0)] }) != 0)
  for variant in [
    record(reordered: true), record(mismatchedCPU: true), record(missingBacktrace: true),
    record(declaredCPUs: 2), record(registerStatus: 0), record(registerStatus: 5),
    record(registerStatus: 0x52), record(registerBytes: 0),
    record(registerStatus: 0xfe, registerBytes: 1),
    record(registerStatus: 0xff, registerBytes: 1),
  ] {
    #expect(panicSize(128, { variant[Int($0)] }) == 0)
  }

  // The writer cannot even start a record outside the architecture's CPU limit,
  // so an impossible machine description never reaches reserved panic memory.
  var forbidden = [UInt8](repeating: 0, count: 128)
  var writes = 0
  var writer = PanicWriter(capacity: 128)
  let zeroStarted = writer.begin(cpuCount: 0, { index, byte in
    writes += 1
    forbidden[Int(index)] = byte
  }, {})
  let tooManyStarted = writer.begin(cpuCount: 4097, { index, byte in
    writes += 1
    forbidden[Int(index)] = byte
  }, {})
  #expect(!zeroStarted && !tooManyStarted)
  #expect(writes == 0 && forbidden.allSatisfy { $0 == 0 })
}
