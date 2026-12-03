// Section 35's security and hypervisor diagnostics, from the values the
// security, memory and hypervisor packages already produce where they
// detect the condition (decision OB-049). Each initializer answers nil for
// a value that is not that diagnostic, so a site passes its outcome through
// unconditionally and only the diagnosed case costs a log entry.

import TarwinHV
import TarwinHVCalls
import TarwinMM
import TarwinSecurity
import TarwinTrace

extension TarwinDiagnosticReport {
  /// `TARWIN-S0002`: a code page of `process` failed its signature proof at
  /// page-in. Reported for the failure that invalidates the image, which is
  /// the one the process is terminated for; later page-ins of the same image
  /// are not reported again. The detail is the page's index in the image.
  @inlinable
  public init?(_ result: NativeCodePageResult, process: UInt64, page: UInt64) {
    guard case .invalidated(.codeSignatureInvalid) = result else { return nil }
    self.init(.codeSignatureFailureAtPageIn, subject: process, detail: page)
  }

  /// `TARWIN-S0003`: `process` asked the memory calls for a mapping whose
  /// protection has both write and execute. The detail is the address the
  /// mapping was asked for.
  @inlinable
  public init?(mappingProtection bits: UInt64, process: UInt64, address: UInt64) {
    let both = MemoryCallConstants.protectionWrite | MemoryCallConstants.protectionExecute
    guard bits & both == both else { return nil }
    self.init(.writableExecutableMapping, subject: process, detail: address)
  }

  /// `TARWIN-S0003` at the gated page-table writer: rights that are both
  /// writable and executable, which no page role allows.
  @inlinable
  public init?(refused rights: MappingRights, process: UInt64, address: UInt64) {
    guard rights.writable, rights.executable else { return nil }
    self.init(.writableExecutableMapping, subject: process, detail: address)
  }

  /// `TARWIN-S0004`: an operation of `process` needs `entitlement` and the
  /// process's entitlements do not include it. The detail is the
  /// entitlement's number in the kernel table.
  @inlinable
  public init?(
    missing entitlement: KernelEntitlement, from held: KernelEntitlements, process: UInt64
  ) {
    guard !held.contains(entitlement) else { return nil }
    self.init(.entitlementMissing, subject: process, detail: entitlement.rawValue)
  }

  /// `TARWIN-S0004`: sealed dynamic code was refused a mapping in `process`
  /// because the process lacks `tessera.tir.dynamic`.
  @inlinable
  public init?(_ result: SealedCodeMapResult, process: UInt64) {
    guard result == .entitlementMissing else { return nil }
    self.init(
      .entitlementMissing, subject: process, detail: KernelEntitlement.dynamicTIR.rawValue)
  }

  /// `TARWIN-S0010`: the jetsam event of a process terminated for exceeding
  /// its footprint limit. The detail is the footprint it had, in bytes. A
  /// memory-pressure jetsam is not this diagnostic.
  @inlinable
  public init?(_ event: JetsamEvent) {
    guard event.reason == .footprintLimit, event.serial != 0 else { return nil }
    self.init(.footprintLimitExceeded, subject: event.koid, detail: event.bytes)
  }

  /// `TARWIN-H0001`: a hypervisor operation of `process` needs a feature
  /// this hardware does not have. `feature` is what the site knows of the
  /// request (the configuration's feature word, an assignment's slot).
  @inlinable
  public init?(_ error: HvError, process: UInt64, feature: UInt64 = 0) {
    guard case .featureUnavailable = error else { return nil }
    self.init(.hypervisorFeatureUnavailable, subject: process, detail: feature)
  }

  /// `TARWIN-H0001` from the creation of a VirtualMachine or VirtualCpu.
  @inlinable
  public init?(_ outcome: VirtualObjectCreateOutcome, process: UInt64, feature: UInt64 = 0) {
    guard case .featureUnavailable = outcome else { return nil }
    self.init(.hypervisorFeatureUnavailable, subject: process, detail: feature)
  }
}

extension KernelLog {
  /// Log the report a site's outcome made, if it made one: nil when the
  /// outcome was not a diagnostic.
  @inlinable
  @discardableResult
  public borrowing func report(
    raised report: TarwinDiagnosticReport?, cpu: UInt64, at: () -> UInt64
  ) -> KernelLogWriteResult? {
    guard let report else { return nil }
    return self.report(report, cpu: cpu, at: at)
  }
}
