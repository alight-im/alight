// §35 diagnostics as they are reported at run time. The catalogue names a
// code and what the kernel does about it; a report adds what it happened to
// (a process, device, slot or other identifier the reporting package knows)
// and one detail word, and goes to the logger service through the kernel log
// ring under the diagnostic's own category. Nothing here allocates, so a
// panic path can report too.

/// Why a driver was restarted (§19.6, and §35's DMA fault). `TARWIN-D0002`
/// is reported "with cause": one of these, never an unexplained restart.
public enum DriverRestartCause: UInt8, Sendable {
  case processTerminated = 1
  case watchdogHung = 2
  case dmaFault = 3
}

extension TarwinDiagnostic {
  /// The level a run-time report of this diagnostic is logged at, by what
  /// the kernel does in response. Nil for the build errors, which a compiler
  /// reports and a running kernel never does.
  public var logLevel: KernelLogLevel? {
    switch response {
    case .buildError: return nil
    case .panicKernel: return .fault
    case .terminateProcess, .jetsamProcess, .rejectBootSet, .refuseBoot,
      .refuseDeviceGrant, .restartDriver:
      return .error
    case .refuseOperation, .fallBackToOtherSlot: return .warning
    case .reportFeatureUnavailable: return .notice
    }
  }
}

public struct TarwinDiagnosticReport: Equatable, Sendable {
  public let diagnostic: TarwinDiagnostic
  public let subject: UInt64
  public let detail: UInt64

  /// A report of a run-time diagnostic. A build error cannot be reported,
  /// and a driver restart must carry a `DriverRestartCause` as its detail.
  public init?(_ diagnostic: TarwinDiagnostic, subject: UInt64, detail: UInt64 = 0) {
    guard diagnostic.logLevel != nil else { return nil }
    if diagnostic == .driverRestart {
      guard detail < 256, DriverRestartCause(rawValue: UInt8(detail)) != nil else { return nil }
    }
    self.diagnostic = diagnostic
    self.subject = subject
    self.detail = detail
  }

  public static func driverRestart(
    device: UInt64, cause: DriverRestartCause
  ) -> TarwinDiagnosticReport {
    TarwinDiagnosticReport(
      validated: .driverRestart, subject: device, detail: UInt64(cause.rawValue))
  }

  init(validated diagnostic: TarwinDiagnostic, subject: UInt64, detail: UInt64) {
    self.diagnostic = diagnostic
    self.subject = subject
    self.detail = detail
  }

  /// The cause of a driver restart report; nil for every other diagnostic.
  public var driverRestartCause: DriverRestartCause? {
    diagnostic == .driverRestart ? DriverRestartCause(rawValue: UInt8(detail & 0xff)) : nil
  }

  /// The report's log payload: the twelve-byte code, a space, the subject as
  /// sixteen lowercase hexadecimal digits, a space, and the detail likewise.
  /// It reads as text in a log viewer and parses back exactly.
  public static let byteCount: UInt64 = 46

  public func byte(_ index: UInt64) -> UInt8 {
    if index < 12 { return diagnostic.codeByte(index) }
    if index == 12 || index == 29 { return 32 }
    if index < 29 { return hexDigit(subject, index - 13) }
    if index < 46 { return hexDigit(detail, index - 30) }
    return 0
  }

  private func hexDigit(_ word: UInt64, _ position: UInt64) -> UInt8 {
    let nibble = UInt8((word >> ((15 - position) * 4)) & 15)
    return nibble < 10 ? 48 + nibble : 87 + nibble
  }
}

/// Parse one report payload. Only the exact canonical form is a report:
/// a catalogue code, single spaces, and two sixteen-digit lowercase words
/// that the diagnostic accepts.
public func parseTarwinDiagnosticReport(
  length: UInt64, byte: (UInt64) -> UInt8
) -> TarwinDiagnosticReport? {
  guard length == TarwinDiagnosticReport.byteCount,
    let diagnostic = parseTarwinDiagnosticCode(length: 12, byte: byte),
    byte(12) == 32, byte(29) == 32
  else { return nil }
  var subject: UInt64 = 0
  var detail: UInt64 = 0
  var index: UInt64 = 0
  while index < 16 {
    guard let high = hexValue(byte(13 + index)), let low = hexValue(byte(30 + index)) else {
      return nil
    }
    subject = subject << 4 | high
    detail = detail << 4 | low
    index += 1
  }
  return TarwinDiagnosticReport(diagnostic, subject: subject, detail: detail)
}

private func hexValue(_ byte: UInt8) -> UInt64? {
  if byte >= 48 && byte <= 57 { return UInt64(byte - 48) }
  if byte >= 97 && byte <= 102 { return UInt64(byte - 87) }
  return nil
}

extension KernelLogEntry {
  /// The diagnostic report this log entry carries, if it is one logged under
  /// the category and level its diagnostic owns.
  public var diagnosticReport: TarwinDiagnosticReport? {
    guard !truncated,
      let report = parseTarwinDiagnosticReport(
        length: UInt64(length), byte: { bytes[Int($0)] }),
      report.diagnostic.logCategory == category, report.diagnostic.logLevel == level
    else { return nil }
    return report
  }
}

extension KernelLogProducer {
  /// Log a diagnostic report under its own category and level. The log list
  /// decides whether it is recorded, as for any other entry.
  public mutating func report(
    _ report: TarwinDiagnosticReport, filter: borrowing KernelLogFilter,
    monotonic: () -> UInt64, tail: () -> UInt64,
    writeByte: (UInt64, UInt64, UInt8) -> Void, publish: (UInt64) -> Void
  ) -> LogResult {
    guard let level = report.diagnostic.logLevel else { return .filtered }
    return recordBytes(
      report.diagnostic.logCategory, level, filter: filter, monotonic: monotonic,
      length: TarwinDiagnosticReport.byteCount, readByte: { report.byte(UInt64($0)) },
      tail: tail, writeByte: writeByte, publish: publish)
  }
}
