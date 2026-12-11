import TarwinTaskCore
import Testing

private func withWords<T>(
  _ words: [UInt64], _ body: (UnsafeBufferPointer<UInt64>) throws -> T
) rethrows -> T {
  try words.withUnsafeBufferPointer(body)
}

private func writeReport(
  cause: CrashReportCause = .exception(.tagCheck),
  threadKoid: UInt64 = 0x1122,
  faultingAddress: UInt64 = 0x3344_5566_7788_99AA,
  registers: [UInt64] = [UInt64](repeating: 0, count: 34),
  backtrace: [UInt64] = [0x1000, 0x2000],
  outputSize: Int? = nil
) -> (outcome: CrashReportWireWriteOutcome, bytes: [UInt8]) {
  let size = outputSize
    ?? CrashReportWire.byteCount(registerCount: registers.count, backtraceCount: backtrace.count)
    ?? 0
  var bytes = [UInt8](repeating: 0xA5, count: size)
  let outcome = withWords(registers) { registerBuffer in
    withWords(backtrace) { backtraceBuffer in
      bytes.withUnsafeMutableBytes { output in
        CrashReportWire.write(
          cause: cause, threadKoid: threadKoid, faultingAddress: faultingAddress,
          registers: registerBuffer, backtrace: backtraceBuffer, into: output)
      }
    }
  }
  return (outcome, bytes)
}

private func packedReason(_ low: UInt32, _ runtime: UInt32 = 0) -> UInt32 {
  low | (runtime << 16)
}

private func load32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

private func load64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

@Test func crashReportRoundtripPreservesExactEvidence() {
  var registers = [UInt64](repeating: 0, count: 34)
  for index in registers.indices { registers[index] = UInt64(index) << 32 | UInt64(index + 1) }
  let backtrace: [UInt64] = [0x1000, 0x2000, 0x3000]
  let (outcome, bytes) = writeReport(
    cause: .exception(.stackOverflowGuard), registers: registers, backtrace: backtrace)
  #expect(outcome == .written(64 + 34 * 8 + 3 * 8))

  let parsed = bytes.withUnsafeBytes { CrashReportWire.parse($0) }
  guard case .valid(let report) = parsed else {
    Issue.record("parse refused: \(parsed)")
    return
  }
  #expect(report.cause == .exception(.stackOverflowGuard))
  #expect(report.reason == 10 | (UInt32(TIRRuntimeFault.stackOverflowGuard) << 16))
  #expect(report.threadKoid == 0x1122)
  #expect(report.faultingAddress == 0x3344_5566_7788_99AA)
  #expect(report.registerCount == 34)
  #expect(report.backtraceCount == 3)
  bytes.withUnsafeBytes { wire in
    #expect(report.registerWord(in: wire, at: 0) == registers[0])
    #expect(report.registerWord(in: wire, at: 33) == registers[33])
    #expect(report.registerWord(in: wire, at: 34) == nil)
    #expect(report.backtraceWord(in: wire, at: 0) == 0x1000)
    #expect(report.backtraceWord(in: wire, at: 2) == 0x3000)
    #expect(report.backtraceWord(in: wire, at: 3) == nil)
  }
}

@Test func crashReportLayoutMatchesLibTesseraByteContractExactly() {
  var registers = [UInt64](repeating: 0, count: 27)
  registers[16] = 0x0102_0304_0506_0708
  let (outcome, bytes) = writeReport(
    cause: .exception(.tagCheck), threadKoid: 0x0102_0304_0506_0708,
    faultingAddress: 0x1122_3344_5566_7788,
    registers: registers, backtrace: [0xCAFE_BABE_DEAD_BEEF])
  guard case .written(let count) = outcome else {
    Issue.record("write refused: \(outcome)")
    return
  }
  #expect(count == 64 + 27 * 8 + 8)
  #expect(load64(bytes, 0) == 0)
  #expect(load64(bytes, 8) == 0x440D_E9BC_7110_32CC)
  #expect(load32(bytes, 16) == 4)
  #expect(load32(bytes, 20) == 202_612)
  #expect(load64(bytes, 24) == 0x0102_0304_0506_0708)
  #expect(load32(bytes, 32) == .some(packedReason(11, 32)))
  #expect(load32(bytes, 36) == 0)
  #expect(load64(bytes, 40) == 0x1122_3344_5566_7788)
  #expect(load64(bytes, 48) == UInt64(27 * 8))
  #expect(load64(bytes, 56 + 16 * 8) == 0x0102_0304_0506_0708)
  let countOffset = 56 + 27 * 8
  #expect(load64(bytes, countOffset) == 1)
  #expect(load64(bytes, countOffset + 8) == 0xCAFE_BABE_DEAD_BEEF)
}

@Test func memoryErrorReasonHasNoRuntimeDiagnostic() {
  #expect(CrashReportCause.memoryError.packedReason == 15)
  #expect(CrashReportCause.decode(packedReason: 15) == .memoryError)
  #expect(CrashReportCause.decode(packedReason: 15 | (1 << 16)) == nil)

  let (outcome, bytes) = writeReport(cause: .memoryError, registers: [1], backtrace: [])
  guard case .written = outcome else {
    Issue.record("write refused: \(outcome)")
    return
  }
  #expect(load32(bytes, 32) == 15)
}

@Test func backingFailureWriteFixesMemoryErrorAndPreservesTrapEvidence() {
  var registers = [UInt64](repeating: 0, count: PublicCrashRegisterShape.wordCount(for: .x64))
  registers[0] = 0x1122
  registers[26] = 0x3344
  let backtrace: [UInt64] = [0xA000, 0xB000]
  let size = CrashReportWire.byteCount(registerCount: registers.count, backtraceCount: backtrace.count)!
  var bytes = [UInt8](repeating: 0xA5, count: size)
  let outcome = withWords(registers) { registerBuffer in
    withWords(backtrace) { backtraceBuffer in
      let vector = PublicCrashRegisterVector(isa: .x64, words: registerBuffer)!
      let evidence = BackingFailureEvidence(
        faultingAddress: 0xCAFE_0000,
        registers: vector,
        backtrace: backtraceBuffer)
      return bytes.withUnsafeMutableBytes { output in
        CrashReportWire.write(
          backingFailure: evidence, isa: .x64, threadKoid: 77, into: output)
      }
    }
  }

  guard case .written(let count) = outcome else {
    Issue.record("backing-failure write refused: \(outcome)")
    return
  }
  #expect(count == size)
  #expect(load64(bytes, 24) == 77)
  #expect(load32(bytes, 32) == 15)
  #expect(load64(bytes, 40) == 0xCAFE_0000)
  #expect(load64(bytes, 56) == 0x1122)
  let parsed = bytes.withUnsafeBytes { CrashReportWire.parse($0) }
  guard case .valid(let report) = parsed else {
    Issue.record("backing-failure report parse refused: \(parsed)")
    return
  }
  #expect(report.cause == .memoryError)
  #expect(report.registerCount == registers.count)
  #expect(report.backtraceCount == backtrace.count)
}

@Test func crashCausePackedReasonUsesCrashReportNumbering() {
  #expect(CrashReportCause.exception(.unmappedPage).packedReason == 1)
  #expect(CrashReportCause.exception(.permission).packedReason == 2)
  #expect(CrashReportCause.exception(.alignment).packedReason == 3)
  #expect(CrashReportCause.exception(.undefinedInstruction).packedReason == 4)
  #expect(CrashReportCause.exception(.breakpoint).packedReason == 5)
  #expect(CrashReportCause.exception(.tirTrap(code: 99)).packedReason == .some(packedReason(6, 99)))
  #expect(CrashReportCause.exception(.forwardEdgeIntegrity).packedReason == .some(packedReason(7, 12)))
  #expect(CrashReportCause.exception(.returnAddressIntegrity).packedReason == .some(packedReason(8, 13)))
  #expect(CrashReportCause.exception(.stackProtector).packedReason == .some(packedReason(9, 14)))
  #expect(CrashReportCause.exception(.stackOverflowGuard).packedReason == .some(packedReason(10, 21)))
  #expect(CrashReportCause.exception(.tagCheck).packedReason == .some(packedReason(11, 32)))
  #expect(CrashReportCause.exception(.pointerAuthentication).packedReason == 12)
  #expect(CrashReportCause.exception(.controlFlow).packedReason == 13)
  #expect(CrashReportCause.exception(.shadowStack).packedReason == .some(packedReason(14, 13)))
  #expect(CrashReportCause.exception(.tirTrap(code: 0)).packedReason == nil)
}

@Test func invalidWritesRefuseBeforeByteOne() {
  let template = writeReport().bytes
  for invalid in [
    writeReport(cause: .exception(.tirTrap(code: 0))),
    writeReport(threadKoid: 0),
    writeReport(registers: [], outputSize: 80),
    writeReport(outputSize: 8),
  ] {
    guard case .refused = invalid.outcome else {
      Issue.record("invalid write unexpectedly succeeded")
      continue
    }
    #expect(invalid.bytes.allSatisfy { $0 == 0xA5 })
  }
  #expect(template.count == CrashReportWire.byteCount(registerCount: 34, backtraceCount: 2))
}

@Test func malformedReportsRefuseWithoutPartialDecode() {
  let (_, validBytes) = writeReport(registers: [1, 2, 3], backtrace: [4])

  #expect(validBytes.withUnsafeBytes { CrashReportWire.parse($0, handleCount: 1) }
    == .refused(.handlesPresent(count: 1)))

  var bytes = validBytes
  bytes[0] = 1
  #expect(bytes.withUnsafeBytes { CrashReportWire.parse($0) }
    == .refused(.nonzeroTransaction(1)))

  bytes = validBytes
  bytes[8] ^= 1
  #expect(bytes.withUnsafeBytes { CrashReportWire.parse($0) }
    == .refused(.ordinalMismatch(expected: CrashReportWire.ordinal, actual: CrashReportWire.ordinal ^ 1)))

  bytes = validBytes
  bytes[16] = 0
  #expect(bytes.withUnsafeBytes { CrashReportWire.parse($0) }
    == .refused(.flagsMismatch(expected: 4, actual: 0)))

  bytes = validBytes
  bytes[24] = 0
  bytes[25] = 0
  bytes[26] = 0
  bytes[27] = 0
  bytes[28] = 0
  bytes[29] = 0
  bytes[30] = 0
  bytes[31] = 0
  #expect(bytes.withUnsafeBytes { CrashReportWire.parse($0) } == .refused(.zeroThreadKoid))

  bytes = validBytes
  bytes[32] = 0
  bytes[33] = 0
  bytes[34] = 0
  bytes[35] = 0
  #expect(bytes.withUnsafeBytes { CrashReportWire.parse($0) } == .refused(.invalidReason(0)))

  bytes = validBytes
  bytes[36] = 1
  #expect(bytes.withUnsafeBytes { CrashReportWire.parse($0) }
    == .refused(.nonzeroPadding(offset: 36, value: 1)))

  bytes = validBytes
  bytes[48] = 0
  #expect(bytes.withUnsafeBytes { CrashReportWire.parse($0) }
    == .refused(.invalidRegisterByteCount(0)))

  bytes = validBytes
  bytes[48] = 7
  #expect(bytes.withUnsafeBytes { CrashReportWire.parse($0) }
    == .refused(.invalidRegisterByteCount(7)))

  let trailing = validBytes + [0]
  #expect(trailing.withUnsafeBytes { CrashReportWire.parse($0) }
    == .refused(.trailingBytes(expectedEnd: validBytes.count, actualEnd: validBytes.count + 1)))

  #expect(Array(validBytes.prefix(63)).withUnsafeBytes { CrashReportWire.parse($0) }
    == .refused(.messageTooShort(count: 63)))
}
