import TarwinSyscall
import TarwinTrace

/// The kernel log as owned by the diagnostics composition (Tarwin §28.1,
/// §35). `KernelLog` already supplies the bounded writer and canonical shared
/// ring; this type is the explicit lifecycle boundary a kernel composes. It
/// keeps three facts that are easy to split incorrectly in one place: how much
/// boot-pinned storage the object needs, which bytes may be published to the
/// logger service, and whether a live logger currently consumes that ring.
///
/// The state word and producer cursors remain kernel-private. Only
/// `ringRegion` may become the backing of the Memory object the logger maps.
/// Publishing the whole storage allocation would expose mutable producer state
/// to user code and destroy the ring's one-writer invariant.
@safe
public struct KernelDiagnosticsLog: ~Copyable, @unchecked Sendable {
  /// The bounded kernel log itself.
  public let log: KernelLog

  /// Bytes of page-aligned pinned storage needed for a log of `capacity`
  /// records. The value includes kernel-private state, so it is deliberately
  /// larger than the service-visible ring region.
  public static func storageBytes(capacity: UInt64) -> UInt64? {
    KernelLog.storageBytes(capacity: capacity)
  }

  /// Initialize the kernel log in boot-pinned storage. `storage` must be
  /// page-aligned, at least `storageBytes(capacity:)`, remain mapped for the
  /// life of the kernel and contain nothing else. `filter` is the boot log
  /// list. Nil when the capacity or storage cannot describe the canonical log.
  // Invariant: the initializer's checked storage promise is the same promise
  // `KernelLog.init` requires; no additional bytes are touched here.
  @_semantics("tarwin.context.any")
  public init?(storage: UnsafeMutableRawBufferPointer, capacity: UInt64, filter: KernelLogFilter) {
    guard let log = unsafe KernelLog(storage: storage, capacity: capacity, filter: filter) else {
      return nil
    }
    self.log = log
  }

  /// The only bytes the logger service may map: the canonical ring, never the
  /// private producer state that precedes it.
  // Invariant: `KernelLog.ringRegion` already returns exactly the checked ring
  // extent initialized for publication.
  public var serviceRingRegion: UnsafeMutableRawBufferPointer {
    unsafe log.ringRegion
  }

  /// Record that the logger service is attached and consuming the ring. While
  /// attached, a full ring loses the new entry rather than overwriting evidence
  /// the service has not taken. False means the bounded log writer could not be
  /// taken and the attendance state is unchanged.
  @discardableResult
  public func loggerAttached(cpu: UInt64) -> Bool {
    log.setUnattended(false, cpu: cpu)
  }

  /// Record that no live logger consumes the ring. While detached the kernel
  /// consumes the oldest record itself, so the ring always keeps the newest
  /// evidence for a replacement logger or panic tail rather than preserving an
  /// unreadable oldest entry. False means the bounded log writer could not be
  /// taken and the attendance state is unchanged.
  @discardableResult
  public func loggerDetached(cpu: UInt64) -> Bool {
    log.setUnattended(true, cpu: cpu)
  }

  /// Report one §35 diagnostic through the kernel log. The diagnostic's
  /// catalogue entry owns the category and response-derived level; callers
  /// supply only the subject and detail evidence.
  @discardableResult
  public func report(
    _ report: TarwinDiagnosticReport, cpu: UInt64, at: () -> UInt64
  ) -> KernelLogWriteResult {
    log.report(report, cpu: cpu, at: at)
  }

  /// Report TARWIN-S0001 for a system-call instruction outside the calling
  /// process's LibTessera range. `process` is the process the trap path is
  /// terminating and `pc` the instruction address that was refused. This is
  /// the exact run-time subject/detail pair §35 requires; termination remains
  /// with the trap path and is never performed here.
  @discardableResult
  public func reportSystemCallOutsideLibTessera(
    process: UInt64, pc: UInt64, cpu: UInt64, at: () -> UInt64
  ) -> KernelLogWriteResult {
    guard let report = TarwinDiagnosticReport(
      .systemCallOutsideLibTessera, subject: process, detail: pc)
    else { return .filtered }
    return log.report(report, cpu: cpu, at: at)
  }

  /// Report the syscall-dispatch result when it is the bad-origin terminal
  /// outcome. Any resumable or ordinary terminal-exit result is not a §35
  /// diagnostic and produces nil, letting trap code use one linear path
  /// without logging normal calls.
  @discardableResult
  public func reportDispatch(
    _ result: DispatchResult, process: UInt64, pc: UInt64, cpu: UInt64,
    at: () -> UInt64
  ) -> KernelLogWriteResult? {
    guard case .terminateBadOrigin = result else { return nil }
    return reportSystemCallOutsideLibTessera(process: process, pc: pc, cpu: cpu, at: at)
  }

  /// Replace the log list with an already decoded filter. False means the
  /// bounded writer could not be taken; the previous list remains installed.
  @discardableResult
  public func install(_ filter: KernelLogFilter, cpu: UInt64) -> Bool {
    log.install(filter, cpu: cpu)
  }

  /// Install one canonical `TKLL` wire list from immutable input already
  /// copied out of user memory. Malformed input installs nothing; a busy log
  /// also installs nothing and may be retried with the same bytes.
  @discardableResult
  public func installListWire(
    length: UInt64, byte: (UInt64) -> UInt8, cpu: UInt64
  ) -> KernelLogListInstallResult {
    log.installListWire(length: length, byte: byte, cpu: cpu)
  }
}
