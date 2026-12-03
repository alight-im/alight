import TarwinGPU
import TarwinMM
import TarwinObject
import TarwinObserve
import TarwinProbe
import TarwinSecurity
import TarwinTrace

// Page faults, fence signals, interrupts and the security audit events, from
// the values the memory, GPU, object and security packages already produce
// where the event happens (decision OB-060). A site passes its value through
// unconditionally: an adapter reports nothing for a value that is not the
// event, and a disabled trace kind or an unattached hook costs one compare.

extension KernelFaultAccess {
  /// The trace name of a page fault's access.
  @inlinable
  public init(_ access: PageFaultAccess) {
    switch access {
    case .read: self = .read
    case .write: self = .write
    case .execute: self = .execute
    }
  }
}

extension KernelObserver {
  /// Behind an architecture trap handler's call of
  /// `UserAddressSpace.handlePageFault`: every decoded fault is one record
  /// on the faulting CPU's ring, whatever its outcome. `thread` is the
  /// thread that faulted. A kernel access made for a user-copy routine is a
  /// kernel fault: the user flag names the mode the instruction ran in.
  @inlinable @inline(__always)
  public borrowing func pageFault(_ fault: PageFault, cpu: UInt64, thread: UInt64) {
    pageFault(
      cpu: cpu, thread: thread, address: fault.address,
      access: KernelFaultAccess(fault.access), user: fault.origin == .user)
  }

  /// Around an interrupt's handling on `cpu`: the entry record, the handler,
  /// the exit record. `number` is the controller's number for the interrupt
  /// (the GIC INTID, the x64 vector, the rv64 cause code or external source).
  @inlinable @inline(__always)
  public borrowing func interrupt<R: ~Copyable>(
    cpu: UInt64, number: UInt64, _ handle: () -> R
  ) -> R {
    interrupt(cpu: cpu, number: number, phase: .entry)
    let result = handle()
    interrupt(cpu: cpu, number: number, phase: .exit)
    return result
  }

  /// Behind a fence signal (`FenceObject.perform(wait: false, …)` or the
  /// fence call): `reply` is what the signal answered, `fence` the fence's
  /// KOID and `value` the timeline value it asked for. Only a signal that
  /// advanced the timeline is a fence signal; a refused one (a value behind
  /// the timeline, a removed device, a bad handle) reports nothing.
  @inlinable @inline(__always)
  public borrowing func fenceSignal(
    _ reply: FenceReply, fence: UInt64, value: UInt64, cpu: UInt64
  ) {
    guard reply == .ready else { return }
    fenceSignal(cpu: cpu, fence: fence, status: value)
  }
}

/// The result word a security audit probe reads (context word 4).
public enum KernelAuditResult: UInt64, Sendable {
  /// The handle was created, the entitlement is held, the process exists.
  case allowed = 0
  /// Refused for missing authority: the source handle lacks the right, the
  /// entitlement is not held, the job forbids new processes.
  case denied = 1
  /// Refused because a limit or a pool is exhausted.
  case limit = 2
  /// Refused because the request named nothing valid.
  case invalid = 3
}

extension KernelAuditResult {
  /// The audit result of a handle-table mutation that creates a handle.
  @inlinable
  public init(_ mutation: HandleMutation) {
    switch mutation {
    case .installed: self = .allowed
    case .accessDenied: self = .denied
    case .limit: self = .limit
    case .invalidHandle: self = .invalid
    }
  }
}

extension KernelObserver {
  /// Behind a handle-table mutation that creates a handle in `process`
  /// (`install`, a duplicate, a replacement): `object` is the KOID of the
  /// object the handle was to name and `rights` the rights asked for.
  /// Refusals are audited as well as creations.
  @inlinable @inline(__always)
  public borrowing func auditHandleCreation(
    _ mutation: HandleMutation, cpu: UInt64, process: UInt64, object: UInt64, rights: UInt64
  ) {
    audit(
      cpu: cpu, .handleCreation, process: process, object: object, right: rights,
      result: KernelAuditResult(mutation).rawValue)
  }

  /// Behind a handle received through a channel or a call
  /// (`HandleTable.installMoved`), which either installs it or is at the
  /// process's handle limit.
  @inlinable @inline(__always)
  public borrowing func auditHandleCreation(
    moved result: borrowing MoveInstallResult, cpu: UInt64, process: UInt64, object: UInt64,
    rights: UInt64
  ) {
    let outcome: KernelAuditResult
    switch result {
    case .installed: outcome = .allowed
    case .limit: outcome = .limit
    }
    audit(
      cpu: cpu, .handleCreation, process: process, object: object, right: rights,
      result: outcome.rawValue)
  }

  /// An entitlement check of `process`: answers whether `held` includes
  /// `entitlement`, and audits the check with the entitlement's number in
  /// the kernel table as the right. `object` is the object the operation is
  /// about, zero when it has none.
  @inlinable @inline(__always)
  public borrowing func auditEntitlementCheck(
    _ entitlement: KernelEntitlement, in held: KernelEntitlements, cpu: UInt64,
    process: UInt64, object: UInt64 = 0
  ) -> Bool {
    let granted = held.contains(entitlement)
    audit(
      cpu: cpu, .entitlementCheck, process: process, object: object,
      right: entitlement.rawValue,
      result: (granted ? KernelAuditResult.allowed : .denied).rawValue)
    return granted
  }

  /// Behind process creation: `creator` is the process that asked, `job`
  /// the KOID of the job the process was to join and `created` the new
  /// process's KOID, nil when creation was refused.
  @inlinable @inline(__always)
  public borrowing func auditProcessCreation(
    cpu: UInt64, creator: UInt64, job: UInt64, created: UInt64?
  ) {
    audit(
      cpu: cpu, .processCreation, process: creator, object: created ?? 0, right: job,
      result: (created == nil ? KernelAuditResult.denied : .allowed).rawValue)
  }
}
