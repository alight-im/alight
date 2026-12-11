import TarwinMM
import TarwinTaskCore

/// Projection from the memory owner's exact page-fault exception to the
/// section-11.4 exception kind a trapping thread may receive. The memory
/// owner has already resolved demand paging and proved why resolution failed;
/// this projection must not replace that answer with an address scan or with
/// a generic page fault. In particular a guard hit is stack-overflow evidence
/// only when the guarded mapping is the faulting generation's immutable user
/// stack. A guard around any other mapping remains an unmapped access.
///
/// Backing failure is deliberately not squeezed into `.unmappedPage` or
/// `.permission`: the mapping and access rights may both be valid while the
/// pager, signature, decompression or swap owner failed to supply the page.
/// Preserving that distinction lets the machine composition route the trap to
/// `ProcessExecutionLifecycle.terminateForBackingFailure`, whose crash cause
/// is `memoryError`, without falsely accusing user access rights.
@safe
public enum LifecyclePageFaultExceptionProjection {
  public enum Decision: Equatable, Sendable {
    /// A synchronous user fault with the exact section-11.4 kind. The
    /// faulting address remains `PageFaultException.address`.
    case synchronousFault(SynchronousFaultKind)
    /// The token does not name a resident execution generation of the
    /// lifecycle supplied for the trap. Machine evidence must not be routed
    /// through a stale or foreign thread identity.
    case invalidToken
    /// The memory owner proved backing failure rather than a user-access
    /// fault. This is terminal memory evidence, not `.unmappedPage`.
    case backingFailure
  }

  /// Project one already-terminal memory exception for one exact faulting
  /// thread. Only guard kinds need lifecycle geometry; every other kind is
  /// already exact memory-owner evidence. The lookup is fixed-cost registry
  /// token validation plus one integer comparison and reads no user memory.
  @_semantics("tarwin.context.any")
  public static func project(
    _ exception: PageFaultException,
    faulting token: ThreadExecutionToken,
    lifecycle: borrowing ProcessExecutionLifecycle
  ) -> Decision {
    switch exception.kind {
    case .pageNotMapped:
      return .synchronousFault(.unmappedPage)
    case .permission:
      return .synchronousFault(.permission)
    case .tagCheck:
      return .synchronousFault(.tagCheck)
    case .backingFailure:
      return .backingFailure
    case .guardBelow, .guardAbove:
      guard let ownsStack = lifecycle.isUserStackMappingBase(
        of: token, mappingBase: exception.guardedMappingBase)
      else { return .invalidToken }
      return .synchronousFault(ownsStack ? .stackOverflowGuard : .unmappedPage)
    }
  }
}
