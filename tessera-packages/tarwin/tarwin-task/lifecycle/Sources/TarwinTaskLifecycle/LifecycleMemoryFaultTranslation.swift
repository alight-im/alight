import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinMM
import TarwinTaskCore

/// Architecture/memory-owner join for user page-fault evidence. The three
/// architecture packages deliberately stay below TarwinMM and decode their
/// memory faults into raw-value-compatible architecture enumerations; this is
/// the one lifecycle boundary that converts those values into the memory
/// owner's `PageFault` rather than restating the conversion at every trap
/// dispatcher. The conversion is validation-total before the memory owner is
/// entered: copy-fixup presence must agree with the decoded origin, and an
/// instruction fetch cannot be shadow-stack data access evidence.
///
/// The architecture's shadow-stack bit is retained beside the memory-owner
/// input because it is not itself a `PageFaultCause`. When the memory owner
/// cannot resolve the access, that bit changes the public exception to
/// `.shadowStack`; it never rewrites the memory owner's unmapped, permission,
/// guard or backing-failure evidence before resolution.
///
/// Trap dispatch must ask `terminalOutcomeIfProtectionKeyDenied` before
/// entering demand paging. Only when that answer is nil is `pageFault` valid
/// input to `UserAddressSpace.handlePageFault`; a protection-key denial is
/// already terminal permission evidence no frame refill can repair.
@safe
public enum LifecycleMemoryFaultTranslation {
  /// One validated architecture-neutral memory fault and the control-flow
  /// evidence the memory owner's input cannot carry.
  public struct Fault: Equatable, Sendable {
    /// Exact input the memory owner's `handlePageFault` consumes.
    public let pageFault: PageFault
    /// The access was one only a user shadow stack accepts, or an ordinary
    /// data access shadow-stack memory refuses.
    public let shadowStackAccess: Bool
    /// For a kernel user-copy fault, the exact instruction pointer at which
    /// the copy routine resumes after failure; otherwise zero.
    public let copyFixup: UInt64
    /// x64 evidence that the translation itself allowed the access and its
    /// protection key forbade it. Demand paging cannot repair that denial;
    /// only publication of a permission failure is a coherent memory outcome.
    public let protectionKeyDenied: Bool

    /// Validate architecture-neutral memory evidence before it can enter the
    /// memory owner. Nil means the input is contradictory machine evidence;
    /// trap dispatch must fail closed rather than choose a nearest meaning.
    @_semantics("tarwin.context.any")
    public init?(
      pageFault: PageFault,
      shadowStackAccess: Bool,
      copyFixup: UInt64,
      protectionKeyDenied: Bool = false
    ) {
      guard !(shadowStackAccess && pageFault.access == .execute) else { return nil }
      // x64 protection keys arbitrate data accesses, not instruction fetches.
      guard !(protectionKeyDenied && pageFault.access == .execute) else { return nil }
      guard !protectionKeyDenied || pageFault.cause == .permission else { return nil }
      if pageFault.origin == .kernelUserCopy {
        // A user-copy access instruction reads or writes data. Its fixup can
        // never be the resume address of an instruction fetch.
        guard copyFixup != 0, pageFault.access != .execute else { return nil }
      } else {
        guard copyFixup == 0 else { return nil }
      }
      self.pageFault = pageFault
      self.shadowStackAccess = shadowStackAccess
      self.copyFixup = copyFixup
      self.protectionKeyDenied = protectionKeyDenied
    }

    @_semantics("tarwin.context.any")
    private init?(
      address: UInt64,
      access rawAccess: UInt8,
      origin rawOrigin: UInt8,
      cause rawCause: UInt8,
      shadowStackAccess: Bool,
      copyFixup: UInt64,
      protectionKeyDenied: Bool = false
    ) {
      guard let access = PageFaultAccess(rawValue: rawAccess),
        let origin = PageFaultOrigin(rawValue: rawOrigin),
        let cause = PageFaultCause(rawValue: rawCause)
      else { return nil }
      self.init(
        pageFault: PageFault(
          address: address, access: access, origin: origin, cause: cause),
        shadowStackAccess: shadowStackAccess,
        copyFixup: copyFixup,
        protectionKeyDenied: protectionKeyDenied)
    }

    /// The terminal outcome protection-key denial already proves, when the
    /// faulting origin has one. User execution receives a permission
    /// exception and a user-copy routine receives the same failure at its
    /// fixup; demand paging is never entered because the translation already
    /// allowed the access. Kernel-origin evidence returns nil here because
    /// the memory owner still owns the kernel-address/copy-discipline panic
    /// classification and performs that classification before resolution.
    @_semantics("tarwin.context.any")
    public func terminalOutcomeIfProtectionKeyDenied() -> PageFaultOutcome? {
      guard protectionKeyDenied else { return nil }
      let exception = PageFaultException(kind: .permission, address: pageFault.address)
      switch pageFault.origin {
      case .user: return .exception(exception)
      case .kernelUserCopy: return .copyFault(exception)
      case .kernel: return nil
      }
    }

    /// Convert one aarch64 memory fault. `guardedControlStack` is the same
    /// architectural class of backward-edge memory evidence x64 and rv64 call
    /// shadow-stack access; the name changes at the architecture boundary,
    /// not the meaning.
    @_semantics("tarwin.context.any")
    public init?(_ fault: ArmMemoryFault) {
      self.init(
        address: fault.address,
        access: fault.access.rawValue,
        origin: fault.origin.rawValue,
        cause: fault.cause.rawValue,
        shadowStackAccess: fault.guardedControlStack,
        copyFixup: fault.copyFixup)
    }

    /// Convert one x64 memory fault. Protection-key evidence stays beside
    /// the memory-owner input because demand paging cannot repair it: the
    /// translation already allowed the access and the key forbade it.
    @_semantics("tarwin.context.any")
    public init?(_ fault: X64MemoryFault) {
      self.init(
        address: fault.address,
        access: fault.access.rawValue,
        origin: fault.origin.rawValue,
        cause: fault.cause.rawValue,
        shadowStackAccess: fault.shadowStack,
        copyFixup: fault.copyFixup,
        protectionKeyDenied: fault.protectionKey)
    }

    /// Convert one rv64 memory fault.
    @_semantics("tarwin.context.any")
    public init?(_ fault: RvMemoryFault) {
      self.init(
        address: fault.address,
        access: fault.access.rawValue,
        origin: fault.origin.rawValue,
        cause: fault.cause.rawValue,
        shadowStackAccess: fault.shadowStack,
        copyFixup: fault.copyFixup)
    }
  }
}

/// Projection of the memory owner's terminal page-fault outcome into the
/// action trap dispatch owns. Publication, waiting, copy fixup and kernel
/// panic remain memory/architecture evidence unchanged; only an unresolved
/// user exception crosses into section 11.4 meaning. The projection also
/// proves consistency between the input fault and outcome shape: a user-copy
/// outcome must belong to a user-copy origin with its nonzero fixup, an
/// exception outcome must belong to user execution and name the same faulting
/// address, and tag-check evidence cannot change into another memory cause.
@safe
public enum LifecycleMemoryFaultOutcomeProjection {
  public enum Decision: Equatable, Sendable {
    /// Publish exactly the translation the memory owner produced.
    case publish(PageFaultPublication)
    /// Resume the user-copy routine at its validated fixup. The exception is
    /// retained as exact copy-failure evidence for the copy routine's caller.
    case copyFault(resumePC: UInt64, exception: PageFaultException)
    /// No frame was free; wait for reclamation and retry the same fault.
    case waitForMemory
    /// The memory owner proved a kernel-fault panic class.
    case kernelPanic(KernelPageFaultPanic)
    /// The memory owner proved backing failure. The trap composition must use
    /// `ProcessExecutionLifecycle.terminateForBackingFailure`, not exception
    /// lanes.
    case backingFailure
    /// Deliver the exact synchronous fault kind through section 11.4 lanes.
    case synchronousFault(SynchronousFaultKind)
    /// A guard projection needed exact-generation stack geometry and the
    /// supplied token did not name that live generation.
    case invalidToken
    /// Input fault and memory-owner outcome contradict one another. This is
    /// machine/composition corruption and must fail closed rather than be
    /// delivered as a plausible user exception.
    case invalidMachineEvidence
  }

  @_semantics("tarwin.context.any")
  private static func wellFormed(
    _ exception: PageFaultException,
    fault: LifecycleMemoryFaultTranslation.Fault
  ) -> Bool {
    guard exception.address == fault.pageFault.address else { return false }
    switch exception.kind {
    case .guardBelow, .guardAbove:
      guard exception.guardedMappingBase != 0 else { return false }
    case .pageNotMapped, .permission, .tagCheck, .backingFailure:
      guard exception.guardedMappingBase == 0 else { return false }
    }
    if fault.pageFault.cause == .tagCheck {
      return exception.kind == .tagCheck
    }
    return exception.kind != .tagCheck
  }

  /// Project one memory-owner outcome for one exact faulting thread. The
  /// lifecycle is consulted only where guard meaning depends on immutable
  /// user-stack geometry; token, running-state and capture validation for the
  /// eventual exception remain the core lifecycle delivery edge.
  @_semantics("tarwin.context.any")
  public static func project(
    outcome: PageFaultOutcome,
    fault: LifecycleMemoryFaultTranslation.Fault,
    faulting token: ThreadExecutionToken,
    lifecycle: borrowing ProcessExecutionLifecycle
  ) -> Decision {
    switch outcome {
    case .publish(let publication):
      // Demand paging cannot repair a protection-key denial: the translation
      // already allowed the access. A publication or retry outcome means the
      // composition dropped that architectural evidence before entering the
      // memory owner. Kernel-origin faults never reach resolution at all.
      guard fault.pageFault.origin != .kernel,
        !fault.protectionKeyDenied
      else { return .invalidMachineEvidence }
      return .publish(publication)
    case .waitForMemory:
      guard fault.pageFault.origin != .kernel,
        !fault.protectionKeyDenied
      else { return .invalidMachineEvidence }
      return .waitForMemory
    case .kernelPanic(let panic):
      // Once contradictory copy-execute input has been refused, only a
      // kernel-origin fault can reach the memory owner's panic classification.
      guard fault.pageFault.origin == .kernel else { return .invalidMachineEvidence }
      return .kernelPanic(panic)
    case .copyFault(let exception):
      guard fault.pageFault.origin == .kernelUserCopy,
        fault.pageFault.access != .execute,
        fault.copyFixup != 0,
        !fault.protectionKeyDenied || exception.kind == .permission,
        wellFormed(exception, fault: fault)
      else { return .invalidMachineEvidence }
      return .copyFault(resumePC: fault.copyFixup, exception: exception)
    case .exception(let exception):
      guard fault.pageFault.origin == .user,
        !fault.protectionKeyDenied || exception.kind == .permission,
        wellFormed(exception, fault: fault)
      else { return .invalidMachineEvidence }
      if fault.shadowStackAccess { return .synchronousFault(.shadowStack) }
      switch LifecyclePageFaultExceptionProjection.project(
        exception, faulting: token, lifecycle: lifecycle)
      {
      case .synchronousFault(let kind):
        return .synchronousFault(kind)
      case .backingFailure:
        return .backingFailure
      case .invalidToken:
        return .invalidToken
      }
    }
  }
}
