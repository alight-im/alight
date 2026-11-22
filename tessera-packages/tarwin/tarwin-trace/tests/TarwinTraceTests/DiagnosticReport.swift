import Testing

@testable import TarwinTrace

private let runtimeDiagnostics: [TarwinDiagnostic] = [
  .systemCallOutsideLibTessera, .codeSignatureFailureAtPageIn, .writableExecutableMapping,
  .entitlementMissing, .footprintLimitExceeded, .bootSetSignatureInvalid,
  .bootSetBelowAntiRollback, .slotTriesExhausted, .mandatoryHardwareMissing,
  .deviceWithoutIommuCoverage, .driverRestart, .dmaFault, .hypervisorFeatureUnavailable,
  .unexpectedKernelFault, .kernelAssertionFailed, .kernelMemoryCorruption, .lockOrderCycle,
  .systemCriticalProcessLost, .lockupDetected, .uncorrectableMemoryError,
]

private func payload(_ report: TarwinDiagnosticReport) -> [UInt8] {
  (0..<TarwinDiagnosticReport.byteCount).map { report.byte($0) }
}

private func parse(_ bytes: [UInt8]) -> TarwinDiagnosticReport? {
  parseTarwinDiagnosticReport(length: UInt64(bytes.count), byte: { bytes[Int($0)] })
}

/// Log one report and hand back what the logger service drains.
private func logged(
  _ report: TarwinDiagnosticReport, filter: borrowing KernelLogFilter
) -> (LogResult, KernelLogEntry?) {
  guard var producer = KernelLogProducer(capacity: 64), var drain = KernelLogDrain(capacity: 64)
  else { return (.full, nil) }
  var slots = [UInt8](repeating: 0, count: 64 * Int(KernelLogWireLayout.recordBytes))
  var head: UInt64 = 0
  let result = producer.report(
    report, filter: filter, monotonic: { 9 }, tail: { 0 },
    writeByte: { slot, index, byte in
      slots[Int(slot) * Int(KernelLogWireLayout.recordBytes) + Int(index)] = byte
    }, publish: { head = $0 })
  var entry: KernelLogEntry?
  _ = drain.step(
    head: head,
    copyByte: { slot, index in
      slots[Int(slot) * Int(KernelLogWireLayout.recordBytes) + Int(index)]
    },
    sink: { drained in
      entry = copy drained
      return true
    }, releaseTail: { _ in })
  return (result, entry)
}

@Test func everyRuntimeDiagnosticReachesTheLoggerAsTheSameReportInItsOwnCategory() throws {
  let filter = KernelLogFilter(defaultLevel: .trace)
  for diagnostic in runtimeDiagnostics {
    let detail: UInt64 =
      diagnostic == .driverRestart
      ? UInt64(DriverRestartCause.watchdogHung.rawValue) : 0xfeed_0000_0000_0001
    let report = try #require(
      TarwinDiagnosticReport(diagnostic, subject: 0x0123_4567_89ab_cdef, detail: detail))
    let (result, drained) = logged(report, filter: filter)
    let entry = try #require(drained)
    #expect(result == .stored)
    #expect(entry.category == diagnostic.logCategory && !entry.truncated)
    #expect(entry.diagnosticReport == report)
    // The entry starts with the diagnostic's §35 code, so it reads as one.
    let code = parseTarwinDiagnosticCode(length: 12, byte: { entry.bytes[Int($0)] })
    #expect(code == diagnostic)
  }
}

@Test func buildErrorDiagnosticsAreNeverRuntimeReports() {
  for diagnostic: TarwinDiagnostic in [
    .kernelSleepInAnyContext, .kernelStackDepth, .unsafeWithoutInvariant,
  ] {
    #expect(TarwinDiagnosticReport(diagnostic, subject: 1) == nil)
    // Nor can a log payload spelling one be read back as a report.
    var bytes = payload(TarwinDiagnosticReport(.dmaFault, subject: 1)!)
    var index = 0
    diagnostic.writeCode {
      bytes[index] = $0
      index += 1
    }
    #expect(parse(bytes) == nil)
  }
}

@Test func driverRestartIsReportedOnlyWithACause() throws {
  #expect(TarwinDiagnosticReport(.driverRestart, subject: 7) == nil)
  #expect(TarwinDiagnosticReport(.driverRestart, subject: 7, detail: 200) == nil)
  #expect(TarwinDiagnosticReport(.driverRestart, subject: 7, detail: 1 << 8 | 1) == nil)
  for cause: DriverRestartCause in [.processTerminated, .watchdogHung, .dmaFault] {
    let report = TarwinDiagnosticReport.driverRestart(device: 7, cause: cause)
    #expect(report.driverRestartCause == cause && report.subject == 7)
    #expect(parse(payload(report)) == report)
    #expect(
      TarwinDiagnosticReport(.driverRestart, subject: 7, detail: UInt64(cause.rawValue))
        == report)
  }
  // A causeless restart payload is not a report either.
  var bytes = payload(.driverRestart(device: 7, cause: .dmaFault))
  bytes[bytes.count - 1] = UInt8(ascii: "0")
  #expect(parse(bytes) == nil)
  let other = try #require(TarwinDiagnosticReport(.dmaFault, subject: 7, detail: 1))
  #expect(other.driverRestartCause == nil)
}

@Test func onlyTheCanonicalPayloadParsesAsAReport() throws {
  let report = try #require(
    TarwinDiagnosticReport(.entitlementMissing, subject: 0xabc, detail: 0xdef))
  let good = payload(report)
  #expect(parse(good) == report)
  #expect(parse(Array(good.dropLast())) == nil)
  #expect(parse(good + [32]) == nil)
  for (index, replacement): (Int, Character) in [
    (0, "t"), (7, "X"), (11, "9"), (12, "="), (29, "_"), (20, "G"), (40, "A"), (45, " "),
  ] {
    var bytes = good
    bytes[index] = replacement.asciiValue!
    #expect(parse(bytes) == nil, "accepted a payload altered at byte \(index)")
  }
}

@Test func logListDecidesWhetherADiagnosticIsRecordedAndMislabelledEntriesAreNotReports()
  throws
{
  let report = try #require(TarwinDiagnosticReport(.writableExecutableMapping, subject: 3))
  var filter = KernelLogFilter(defaultLevel: .trace)
  filter.set(report.diagnostic.logCategory, minimum: nil)
  let (filtered, none) = logged(report, filter: filter)
  #expect(filtered == .filtered && none == nil)

  // The same bytes logged by someone else under another category or level
  // are an ordinary message, not a kernel diagnostic.
  let bytes = payload(report)
  let level = try #require(report.diagnostic.logLevel)
  func entry(_ category: KernelCategory, _ level: KernelLogLevel) -> KernelLogEntry? {
    guard var producer = KernelLogProducer(capacity: 64) else { return nil }
    var stored: KernelLogEntry?
    _ = producer.record(
      category, level, filter: KernelLogFilter(defaultLevel: .trace), monotonic: { 1 },
      length: UInt64(bytes.count), readByte: { bytes[Int($0)] }, tail: { 0 },
      write: { _, written in stored = copy written }, publish: { _ in })
    return stored
  }
  #expect(entry(report.diagnostic.logCategory, level)?.diagnosticReport == report)
  #expect(entry(.gpu, level)?.diagnosticReport == nil)
  #expect(entry(report.diagnostic.logCategory, .trace)?.diagnosticReport == nil)
}

@Test func diagnosticSeverityFollowsWhatTheKernelDoesAboutIt() throws {
  func level(_ diagnostic: TarwinDiagnostic) throws -> UInt8 {
    try #require(diagnostic.logLevel).rawValue
  }
  // A panic outranks ending a process, which outranks refusing one request,
  // which outranks reporting a missing optional feature.
  #expect(try level(.unexpectedKernelFault) > level(.systemCallOutsideLibTessera))
  #expect(try level(.systemCallOutsideLibTessera) > level(.entitlementMissing))
  #expect(try level(.entitlementMissing) > level(.hypervisorFeatureUnavailable))
  for diagnostic in runtimeDiagnostics where diagnostic.response == .panicKernel {
    #expect(try level(diagnostic) == level(.unexpectedKernelFault))
  }
}
