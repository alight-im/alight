// Section 35 diagnostics as the packages that detect them raise them, turned
// into reports on the kernel log (section 28.1). Each package names its
// condition in its own type; here that value becomes the catalogue code, the
// thing it happened to and one detail word, logged under the diagnostic's own
// category and level. Nothing here allocates, so the panic path reports too.

import TarwinDevice
import TarwinPanic
import TarwinSyscall
import TarwinTrace

extension DriverRestartCause {
  /// The cause a restart is reported with, from the failure the device
  /// package saw.
  @inlinable
  public init(_ failure: DriverFailure) {
    switch failure {
    case .terminated: self = .processTerminated
    case .hung: self = .watchdogHung
    case .dmaFault: self = .dmaFault
    }
  }
}

/// The reports one device diagnostic makes, in the order they are logged.
///
/// A device without IOMMU coverage and a DMA fault are reported about the
/// device's IOMMU group, with the restart epoch as detail. A DMA fault
/// restarts the driver, so it is followed by the restart report whose cause
/// is the fault. A restart the device package gives no failure for has no
/// cause to report and makes no report: `TARWIN-D0002` is never unexplained.
public struct DeviceDiagnosticReports: Equatable, Sendable {
  public let first: TarwinDiagnosticReport
  public let second: TarwinDiagnosticReport?

  @inlinable
  public init?(_ diagnostic: DeviceDiagnostic) {
    switch diagnostic.code {
    case .deviceWithoutIommuCoverage:
      guard
        let report = TarwinDiagnosticReport(
          .deviceWithoutIommuCoverage, subject: diagnostic.group, detail: diagnostic.epoch)
      else { return nil }
      first = report
      second = nil
    case .driverRestart:
      guard let failure = diagnostic.failure else { return nil }
      first = .driverRestart(device: diagnostic.group, cause: DriverRestartCause(failure))
      second = nil
    case .dmaFault:
      guard
        let report = TarwinDiagnosticReport(
          .dmaFault, subject: diagnostic.group, detail: diagnostic.epoch)
      else { return nil }
      first = report
      second = .driverRestart(device: diagnostic.group, cause: .dmaFault)
    }
  }
}

extension TarwinDiagnostic {
  /// The catalogue diagnostic a panic code names.
  @inlinable
  public init(_ code: PanicCode) {
    switch code {
    case .unexpectedKernelFault: self = .unexpectedKernelFault
    case .assertionFailed: self = .kernelAssertionFailed
    case .memoryCorruption: self = .kernelMemoryCorruption
    case .lockOrderCycle: self = .lockOrderCycle
    case .systemCriticalProcessLost: self = .systemCriticalProcessLost
    case .lockupDetected: self = .lockupDetected
    case .uncorrectableMemoryError: self = .uncorrectableMemoryError
    }
  }
}

extension TarwinDiagnosticReport {
  /// The log's report of a panic: the cause's code, the kernel program
  /// counter of the failure and the faulting or damaged address. The panic
  /// record (section 28.4) carries the whole cause; the log entry is what a
  /// reader of the log tail sees last.
  @inlinable
  public init?(_ cause: PanicCause) {
    self.init(TarwinDiagnostic(cause.code), subject: cause.pc, detail: cause.address)
  }
}

extension KernelLog {
  /// Log what the device package reported. The result is `.stored` when
  /// every report the diagnostic makes was recorded, otherwise why the first
  /// one that was not recorded was dropped. A restart without a cause is not
  /// logged and answers `.filtered`.
  @inlinable
  @discardableResult
  public borrowing func report(
    _ diagnostic: DeviceDiagnostic, cpu: UInt64, at: () -> UInt64
  ) -> KernelLogWriteResult {
    guard let reports = DeviceDiagnosticReports(diagnostic) else { return .filtered }
    let first = report(reports.first, cpu: cpu, at: at)
    guard let second = reports.second else { return first }
    let restart = report(second, cpu: cpu, at: at)
    return first == .stored ? restart : first
  }

  /// Log `TARWIN-S0001` when the dispatcher refused a call for its origin:
  /// `process` is the process the trap path is about to terminate and `pc`
  /// the address the call came from. Any other dispatch result logs nothing
  /// and answers nil.
  @inlinable
  @discardableResult
  public borrowing func report(
    _ result: DispatchResult, process: UInt64, pc: UInt64, cpu: UInt64,
    at: () -> UInt64
  ) -> KernelLogWriteResult? {
    guard case .terminateBadOrigin = result,
      let entry = TarwinDiagnosticReport(
        .systemCallOutsideLibTessera, subject: process, detail: pc)
    else { return nil }
    return report(entry, cpu: cpu, at: at)
  }

  /// Log a panic's cause on the CPU that is panicking, before the panic
  /// record copies the log tail.
  @inlinable
  @discardableResult
  public borrowing func report(
    _ cause: PanicCause, cpu: UInt64, at: () -> UInt64
  ) -> KernelLogWriteResult {
    guard let entry = TarwinDiagnosticReport(cause) else { return .filtered }
    return report(entry, cpu: cpu, at: at)
  }
}
