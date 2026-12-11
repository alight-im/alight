import TarwinTaskCore
import Testing

private func withOfferWords<T>(
  _ words: [UInt64], _ body: (UnsafeBufferPointer<UInt64>) throws -> T
) rethrows -> T {
  try words.withUnsafeBufferPointer(body)
}

private func writeOffer(
  exchange: UInt64 = 0xAA55,
  kind: SynchronousFaultKind = .tagCheck,
  lane: ExceptionOfferLane = .thread(threadKoid: 0x1111),
  threadKoid: UInt64 = 0x1111,
  processKoid: UInt64 = 0x2222,
  faultingAddress: UInt64 = 0x3344_5566_7788_99AA,
  registers: [UInt64] = [UInt64](repeating: 0, count: 34),
  backtrace: [UInt64] = [0x1000, 0x2000],
  outputSize: Int? = nil
) -> (outcome: ExceptionOfferWireWriteOutcome, bytes: [UInt8]) {
  let size = outputSize
    ?? ExceptionOfferWire.byteCount(registerCount: registers.count, backtraceCount: backtrace.count)
    ?? 0
  var bytes = [UInt8](repeating: 0xA5, count: size)
  let outcome = withOfferWords(registers) { registerBuffer in
    withOfferWords(backtrace) { backtraceBuffer in
      bytes.withUnsafeMutableBytes { output in
        ExceptionOfferWire.write(
          exchange: exchange, kind: kind, lane: lane,
          threadKoid: threadKoid, processKoid: processKoid,
          faultingAddress: faultingAddress,
          registers: registerBuffer, backtrace: backtraceBuffer,
          into: output)
      }
    }
  }
  return (outcome, bytes)
}

private func loadOffer32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

private func loadOffer64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

@Test func exceptionOfferRoundtripPreservesExactEvidence() {
  var registers = [UInt64](repeating: 0, count: 34)
  for index in registers.indices { registers[index] = UInt64(0x5000 + index) }
  let backtrace: [UInt64] = [0x1000, 0x2000, 0x3000]
  let (outcome, bytes) = writeOffer(
    kind: .returnAddressIntegrity,
    lane: .job(jobKoid: 0x7777),
    registers: registers,
    backtrace: backtrace)
  #expect(outcome == .written(88 + 34 * 8 + 3 * 8))

  let parsed = bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) }
  guard case .valid(let offer) = parsed else {
    Issue.record("parse refused: \(parsed)")
    return
  }
  #expect(offer.kind == .returnAddressIntegrity)
  #expect(offer.runtimeCode == TIRRuntimeFault.returnAddressIntegrity)
  #expect(offer.exchange == 0xAA55)
  #expect(offer.lane == .job(jobKoid: 0x7777))
  #expect(offer.threadKoid == 0x1111)
  #expect(offer.processKoid == 0x2222)
  #expect(offer.faultingAddress == 0x3344_5566_7788_99AA)
  #expect(offer.registerCount == 34)
  #expect(offer.backtraceCount == 3)
  bytes.withUnsafeBytes { wire in
    #expect(offer.registerWord(in: wire, at: 0) == registers[0])
    #expect(offer.registerWord(in: wire, at: 33) == registers[33])
    #expect(offer.registerWord(in: wire, at: 34) == nil)
    #expect(offer.backtraceWord(in: wire, at: 0) == 0x1000)
    #expect(offer.backtraceWord(in: wire, at: 2) == 0x3000)
    #expect(offer.backtraceWord(in: wire, at: 3) == nil)
  }
}

@Test func exceptionOfferLayoutMatchesLibTesseraByteContractExactly() {
  var registers = [UInt64](repeating: 0, count: 27)
  registers[0] = 0x0102_0304_0506_0708
  let (outcome, bytes) = writeOffer(
    exchange: 0xFEDC_BA98_7654_3210,
    kind: .tagCheck,
    lane: .process(processKoid: 0x2222),
    registers: registers,
    backtrace: [0xCAFE_BABE_DEAD_BEEF])
  guard case .written(let count) = outcome else {
    Issue.record("write refused: \(outcome)")
    return
  }
  #expect(count == 88 + 27 * 8 + 8)
  #expect(loadOffer64(bytes, 0) == 0xFEDC_BA98_7654_3210)
  #expect(loadOffer64(bytes, 8) == 0x79FE_6133_41F7_A5FA)
  #expect(loadOffer32(bytes, 16) == 4)
  #expect(loadOffer32(bytes, 20) == 202_612)
  #expect(loadOffer32(bytes, 24) == 11)
  #expect(loadOffer32(bytes, 28) == 2)
  #expect(loadOffer32(bytes, 32) == 32)
  #expect(loadOffer32(bytes, 36) == 0)
  #expect(loadOffer64(bytes, 40) == 0x1111)
  #expect(loadOffer64(bytes, 48) == 0x2222)
  #expect(loadOffer64(bytes, 56) == 0x3344_5566_7788_99AA)
  #expect(loadOffer64(bytes, 64) == 0x2222)
  #expect(loadOffer64(bytes, 72) == 27)
  #expect(loadOffer64(bytes, 80) == 0x0102_0304_0506_0708)
  let countOffset = 80 + 27 * 8
  #expect(loadOffer64(bytes, countOffset) == 1)
  #expect(loadOffer64(bytes, countOffset + 8) == 0xCAFE_BABE_DEAD_BEEF)
}

@Test func exceptionOfferLaneShapeIsExact() {
  for (lane, expectedNumber, expectedSubject) in [
    (ExceptionOfferLane.thread(threadKoid: 0x1111), UInt32(1), UInt64(0x1111)),
    (.process(processKoid: 0x2222), UInt32(2), UInt64(0x2222)),
    (.job(jobKoid: 0x7777), UInt32(3), UInt64(0x7777)),
    (.systemCrashHandler, UInt32(4), UInt64(0)),
  ] {
    let (outcome, bytes) = writeOffer(lane: lane, registers: [1], backtrace: [])
    guard case .written = outcome else {
      Issue.record("write refused: \(outcome)")
      continue
    }
    #expect(loadOffer32(bytes, 28) == expectedNumber)
    #expect(loadOffer64(bytes, 64) == expectedSubject)
    let parsed = bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) }
    guard case .valid(let offer) = parsed else {
      Issue.record("parse refused: \(parsed)")
      continue
    }
    #expect(offer.lane == lane)
  }

  let mismatchedThread = writeOffer(
    lane: .thread(threadKoid: 0x9999), registers: [1], backtrace: [])
  #expect(mismatchedThread.outcome == .refused(.invalidLane))
  #expect(mismatchedThread.bytes.allSatisfy { $0 == 0xA5 })
}

@Test func invalidOfferWritesRefuseBeforeByteOne() {
  for invalid in [
    writeOffer(exchange: 0),
    writeOffer(kind: .tirTrap(code: 0)),
    writeOffer(threadKoid: 0),
    writeOffer(processKoid: 0),
    writeOffer(registers: [], outputSize: 96),
    writeOffer(outputSize: 8),
  ] {
    guard case .refused = invalid.outcome else {
      Issue.record("invalid write unexpectedly succeeded")
      continue
    }
    #expect(invalid.bytes.allSatisfy { $0 == 0xA5 })
  }
}

@Test func malformedExceptionOffersRefuseWithoutPartialDecode() {
  let (_, validBytes) = writeOffer(registers: [1, 2, 3], backtrace: [4])

  #expect(validBytes.withUnsafeBytes { ExceptionOfferWire.parse($0, handleCount: 1) }
    == .refused(.handlesPresent(count: 1)))

  var bytes = validBytes
  for offset in 0..<8 { bytes[offset] = 0 }
  #expect(bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) } == .refused(.zeroExchange))

  bytes = validBytes
  bytes[24] = 15
  bytes[25] = 0
  bytes[26] = 0
  bytes[27] = 0
  #expect(bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) }
    == .refused(.invalidCause(number: 15, runtimeCode: TIRRuntimeFault.tagCheck)))

  bytes = validBytes
  bytes[36] = 1
  #expect(bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) }
    == .refused(.nonzeroPadding(offset: 36, value: 1)))

  bytes = validBytes
  for offset in 40..<48 { bytes[offset] = 0 }
  #expect(bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) } == .refused(.zeroThreadKoid))

  bytes = validBytes
  for offset in 48..<56 { bytes[offset] = 0 }
  #expect(bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) } == .refused(.zeroProcessKoid))

  bytes = validBytes
  bytes[28] = 9
  #expect(bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) }
    == .refused(.invalidLane(number: 9, subject: 0x1111)))

  bytes = validBytes
  bytes[64] = 0x99
  #expect(bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) }
    == .refused(.laneSubjectMismatch(number: 1, subject: 0x1199, expected: 0x1111)))

  bytes = validBytes
  bytes[72] = 0
  #expect(bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) }
    == .refused(.invalidRegisterCount(0)))

  let trailing = validBytes + [0]
  #expect(trailing.withUnsafeBytes { ExceptionOfferWire.parse($0) }
    == .refused(.trailingBytes(expectedEnd: validBytes.count, actualEnd: validBytes.count + 1)))

  #expect(Array(validBytes.prefix(79)).withUnsafeBytes { ExceptionOfferWire.parse($0) }
    == .refused(.messageTooShort(count: 79)))
}
