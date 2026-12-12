import TarwinTaskCore
import Testing

private func transportVector(
  isa: TaskISA,
  base: UInt64 = 0x7000
) -> PublicCrashRegisterVector {
  var words = [UInt64](repeating: 0, count: PublicCrashRegisterShape.wordCount(for: isa))
  for index in words.indices { words[index] = base + UInt64(index) }
  return words.withUnsafeBufferPointer { PublicCrashRegisterVector(isa: isa, words: $0)! }
}

private func withTransportMessage<T>(
  isa: TaskISA = .aarch64,
  kind: SynchronousFaultKind = .tagCheck,
  faultingAddress: UInt64 = 0xdead_beef,
  backtrace: [UInt64] = [0x100, 0x200],
  _ body: (ExceptionMessage) throws -> T
) rethrows -> T? {
  var registers = [UInt64](
    repeating: 0,
    count: ExceptionRegisterSnapshotShape.wordCount(for: isa))
  for index in registers.indices { registers[index] = UInt64(0x5000 + index) }
  return try registers.withUnsafeBufferPointer { registerBuffer -> T? in
    try backtrace.withUnsafeBufferPointer { backtraceBuffer -> T? in
      guard let message = ExceptionMessage(
        kind: kind,
        faultingAddress: faultingAddress,
        registers: registerBuffer,
        backtrace: backtraceBuffer)
      else { return nil }
      return try body(message)
    }
  }
}

@Test func crashReportTransportSendsCompleteCanonicalExceptionReport() throws {
  let outcome = withTransportMessage(kind: .tagCheck, faultingAddress: 0xfeed) { message in
    var bytes = [UInt8](repeating: 0, count: 1024)
    var transported: [UInt8] = []
    var calls = 0
    let result = bytes.withUnsafeMutableBytes { output in
      CrashReportTransportPublication.sendProjectingDiagnostic(
        message: message,
        isa: .aarch64,
        threadKoid: 0x1111,
        output: output,
        transport: { report in
          calls += 1
          transported = Array(report)
          return true
        })
    }
    return (result, bytes, transported, calls)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  let expectedCount = 64 + 34 * 8 + 2 * 8
  #expect(outcome.0 == .sent(byteCount: expectedCount))
  #expect(outcome.3 == 1)
  #expect(outcome.2.count == expectedCount)
  let parsed = outcome.2.withUnsafeBytes { CrashReportWire.parse($0) }
  guard case .valid(let report) = parsed else {
    Issue.record("parse refused: \(parsed)")
    return
  }
  #expect(report.cause == .exception(.tagCheck))
  #expect(report.threadKoid == 0x1111)
  #expect(report.faultingAddress == 0xfeed)
  #expect(report.registerCount == 34)
  #expect(report.backtraceCount == 2)
  outcome.2.withUnsafeBytes { wire in
    #expect(report.registerWord(in: wire, at: 0) == 0x5000)
    #expect(report.registerWord(in: wire, at: 33) == 0x5021)
    #expect(report.backtraceWord(in: wire, at: 0) == 0x100)
    #expect(report.backtraceWord(in: wire, at: 1) == 0x200)
  }
}

@Test func crashReportTransportRefusalKeepsCompleteByteEvidence() throws {
  let outcome = withTransportMessage(kind: .breakpoint, backtrace: [0x900]) { message in
    var bytes = [UInt8](repeating: 0, count: 1024)
    var observedCount: Int?
    let result = bytes.withUnsafeMutableBytes { output in
      CrashReportTransportPublication.sendProjectingDiagnostic(
        message: message,
        isa: .aarch64,
        threadKoid: 0x1111,
        output: output,
        transport: { report in
          observedCount = report.count
          return false
        })
    }
    return (result, observedCount)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  let expectedCount = 64 + 34 * 8 + 8
  #expect(outcome.0 == .transportRefused(byteCount: expectedCount))
  #expect(outcome.1 == expectedCount)
}

@Test func crashReportTransportDoesNotEnterTransportForShortOutput() throws {
  let outcome = withTransportMessage(backtrace: [0x900]) { message in
    var bytes = [UInt8](repeating: 0xA5, count: 100)
    var calls = 0
    let result = bytes.withUnsafeMutableBytes { output in
      CrashReportTransportPublication.sendProjectingDiagnostic(
        message: message,
        isa: .aarch64,
        threadKoid: 0x1111,
        output: output,
        transport: { _ in
          calls += 1
          return true
        })
    }
    return (result, bytes, calls)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  let required = 64 + 34 * 8 + 8
  #expect(outcome.0 == .publicationRefused(.outputTooSmall(required: required, actual: 100)))
  #expect(outcome.2 == 0)
  #expect(outcome.1.allSatisfy { $0 == 0xA5 })
}

@Test func crashReportTransportRejectsX64DiagnosticProjectionBeforeTransport() throws {
  let outcome = withTransportMessage(isa: .x64) { message in
    var bytes = [UInt8](repeating: 0xA5, count: 1024)
    var calls = 0
    let result = bytes.withUnsafeMutableBytes { output in
      CrashReportTransportPublication.sendProjectingDiagnostic(
        message: message,
        isa: .x64,
        threadKoid: 0x1111,
        output: output,
        transport: { _ in
          calls += 1
          return true
        })
    }
    return (result, bytes, calls)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  #expect(outcome.0 == .diagnosticNotProjectable)
  #expect(outcome.2 == 0)
  #expect(outcome.1.allSatisfy { $0 == 0xA5 })
}

@Test func crashReportTransportProjectsRv64DiagnosticOrderExactly() throws {
  let outcome = withTransportMessage(isa: .rv64, kind: .alignment, backtrace: [0x777]) { message in
    var transported: [UInt8] = []
    var bytes = [UInt8](repeating: 0, count: 1024)
    let result = bytes.withUnsafeMutableBytes { output in
      CrashReportTransportPublication.sendProjectingDiagnostic(
        message: message,
        isa: .rv64,
        threadKoid: 0x1111,
        output: output,
        transport: { report in
          transported = Array(report)
          return true
        })
    }
    return (result, transported)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  #expect(outcome.0 == .sent(byteCount: 64 + 32 * 8 + 8))
  let parsed = outcome.1.withUnsafeBytes { CrashReportWire.parse($0) }
  guard case .valid(let report) = parsed else {
    Issue.record("parse refused: \(parsed)")
    return
  }
  #expect(report.cause == .exception(.alignment))
  #expect(report.registerCount == 32)
  outcome.1.withUnsafeBytes { wire in
    // rv64 public word zero is diagnostic pc at index 31; public x1 follows
    // from diagnostic index zero, preserving TA-086's order rather than the
    // diagnostic storage order.
    #expect(report.registerWord(in: wire, at: 0) == 0x501f)
    #expect(report.registerWord(in: wire, at: 1) == 0x5000)
    #expect(report.registerWord(in: wire, at: 31) == 0x501e)
  }
}

@Test func crashReportTransportSendsCollectorVectorOnX64() throws {
  let outcome = withTransportMessage(isa: .x64, kind: .controlFlow, backtrace: []) { message in
    let vector = transportVector(isa: .x64, base: 0x9100)
    var bytes = [UInt8](repeating: 0, count: 1024)
    var transported: [UInt8] = []
    let result = bytes.withUnsafeMutableBytes { output in
      CrashReportTransportPublication.send(
        message: message,
        registers: vector,
        isa: .x64,
        threadKoid: 0x1111,
        output: output,
        transport: { report in
          transported = Array(report)
          return true
        })
    }
    return (result, transported)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  let expectedCount = 64 + 27 * 8
  #expect(outcome.0 == .sent(byteCount: expectedCount))
  #expect(outcome.1.count == expectedCount)
  let parsed = outcome.1.withUnsafeBytes { CrashReportWire.parse($0) }
  guard case .valid(let report) = parsed else {
    Issue.record("parse refused: \(parsed)")
    return
  }
  #expect(report.cause == .exception(.controlFlow))
  #expect(report.registerCount == 27)
  #expect(report.backtraceCount == 0)
  outcome.1.withUnsafeBytes { wire in
    #expect(report.registerWord(in: wire, at: 0) == 0x9100)
    #expect(report.registerWord(in: wire, at: 26) == 0x911a)
  }
}

@Test func backingFailureTransportPublishesMemoryErrorReport() throws {
  let vector = transportVector(isa: .aarch64, base: 0x8100)
  let backtrace: [UInt64] = [0xabc, 0xdef]
  let outcome = backtrace.withUnsafeBufferPointer { frames in
    let evidence = BackingFailureEvidence(
      faultingAddress: 0xbad0,
      registers: vector,
      backtrace: frames)
    var bytes = [UInt8](repeating: 0, count: 1024)
    var transported: [UInt8] = []
    let result = bytes.withUnsafeMutableBytes { output in
      CrashReportTransportPublication.sendBackingFailure(
        evidence,
        isa: .aarch64,
        threadKoid: 0x1111,
        output: output,
        transport: { report in
          transported = Array(report)
          return true
        })
    }
    return (result, transported)
  }
  let expectedCount = 64 + 34 * 8 + 2 * 8
  #expect(outcome.0 == .sent(byteCount: expectedCount))
  let parsed = outcome.1.withUnsafeBytes { CrashReportWire.parse($0) }
  guard case .valid(let report) = parsed else {
    Issue.record("parse refused: \(parsed)")
    return
  }
  #expect(report.cause == .memoryError)
  #expect(report.threadKoid == 0x1111)
  #expect(report.faultingAddress == 0xbad0)
  #expect(report.registerCount == 34)
  #expect(report.backtraceCount == 2)
  outcome.1.withUnsafeBytes { wire in
    #expect(report.registerWord(in: wire, at: 0) == 0x8100)
    #expect(report.backtraceWord(in: wire, at: 0) == 0xabc)
    #expect(report.backtraceWord(in: wire, at: 1) == 0xdef)
  }
}

@Test func backingFailureISAMismatchRefusesBeforeTransportOrByteOne() throws {
  let vector = transportVector(isa: .x64, base: 0x8100)
  let backtrace: [UInt64] = [0xabc]
  let outcome = backtrace.withUnsafeBufferPointer { frames in
    let evidence = BackingFailureEvidence(
      faultingAddress: 0xbad0,
      registers: vector,
      backtrace: frames)
    var bytes = [UInt8](repeating: 0xA5, count: 1024)
    var calls = 0
    let result = bytes.withUnsafeMutableBytes { output in
      CrashReportTransportPublication.sendBackingFailure(
        evidence,
        isa: .aarch64,
        threadKoid: 0x1111,
        output: output,
        transport: { _ in
          calls += 1
          return true
        })
    }
    return (result, bytes, calls)
  }
  #expect(outcome.0 == .publicationRefused(.registerWidthMismatch(expected: 34, actual: 27)))
  #expect(outcome.2 == 0)
  #expect(outcome.1.allSatisfy { $0 == 0xA5 })
}
