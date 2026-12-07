import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinMM
import TarwinMMVirt
import TarwinObject

// Tarwin sections 13.5 and 11.4: the composition join the architecture
// ports cannot make themselves. Their fault decoders intentionally use
// TarwinMM's raw access/origin/cause tags while remaining below the memory
// manager. These conversions are the single place those representations are
// revalidated and joined; every value is converted through the canonical
// raw-value constructor rather than assumed.

/// Convert one decoded aarch64 memory fault into TarwinMM's page-fault
/// input. Nil means architectural evidence arrived in a form the canonical
/// memory-fault contract does not know; because the architecture enumerations
/// are closed this is future-version evidence, never a silently coerced user
/// exception.
@_semantics("tarwin.context.any")
public func tarwinPageFault(_ fault: ArmMemoryFault) -> PageFault? {
  guard let access = PageFaultAccess(rawValue: fault.access.rawValue),
    let origin = PageFaultOrigin(rawValue: fault.origin.rawValue),
    let cause = PageFaultCause(rawValue: fault.cause.rawValue)
  else { return nil }
  return PageFault(address: fault.address, access: access, origin: origin, cause: cause)
}

/// Convert one decoded x64 memory fault into TarwinMM's page-fault input.
/// Shadow-stack and protection-key facts are architecture-only refinement
/// evidence; they do not alter the address/access/origin/cause tuple the
/// memory manager resolves, but the shadow-stack fact is carried onward by
/// `tarwinExceptionCause(for:x64Fault:guardedMappingIsFaultingThreadStack:)`.
@_semantics("tarwin.context.any")
public func tarwinPageFault(_ fault: X64MemoryFault) -> PageFault? {
  guard let access = PageFaultAccess(rawValue: fault.access.rawValue),
    let origin = PageFaultOrigin(rawValue: fault.origin.rawValue),
    let cause = PageFaultCause(rawValue: fault.cause.rawValue)
  else { return nil }
  return PageFault(address: fault.address, access: access, origin: origin, cause: cause)
}

/// Convert one decoded rv64 memory fault into TarwinMM's page-fault input.
/// rv64 has no memory-tag fault cause in the baseline port; if a future
/// architecture port adds one the raw-value revalidation here either joins it
/// exactly when TarwinMM knows it or fails closed.
@_semantics("tarwin.context.any")
public func tarwinPageFault(_ fault: RvMemoryFault) -> PageFault? {
  guard let access = PageFaultAccess(rawValue: fault.access.rawValue),
    let origin = PageFaultOrigin(rawValue: fault.origin.rawValue),
    let cause = PageFaultCause(rawValue: fault.cause.rawValue)
  else { return nil }
  return PageFault(address: fault.address, access: access, origin: origin, cause: cause)
}

/// The composition-visible resolution of a fault the memory manager could
/// not satisfy. `exception` is exact user fault evidence. `backingFailure`
/// is a permanent backing supply failure that must be routed to backing-error
/// or memory-error policy rather than blamed on the faulting thread.
/// `malformedEvidence` is future-version or inconsistent join evidence and
/// must fail closed in trap composition.
public enum MemoryFaultExceptionResolution: Equatable, Sendable {
  case exception(ExceptionCause)
  case backingFailure
  case malformedEvidence
}

/// Revalidate the virt fault coordinator's exception value in TarwinMM's
/// canonical exception form. The coordinator is intentionally independent of
/// the object/exception layer and repeats the same kind encoding; this join is
/// where that encoding becomes canonical evidence. Nil is future-version or
/// malformed coordination evidence, never a guessed user exception.
@_semantics("tarwin.context.any")
public func tarwinPageFaultException(_ exception: VirtFaultException) -> PageFaultException? {
  guard let kind = PageFaultExceptionKind(rawValue: exception.kind.rawValue) else { return nil }
  return PageFaultException(
    kind: kind, address: exception.address, guardedMappingBase: exception.guardedMappingBase)
}

/// Resolve one unresolved user-memory fault without conflating unlike
/// failure authority. `backingFailure` deliberately is not an
/// `ExceptionCause`: the mapping permitted the access, but backing supply
/// failed permanently. The owning composition must route that outcome through
/// backing-error/memory-error policy instead of blaming the user thread or
/// inventing hardware evidence. A shadow-stack rule violation takes
/// precedence because the architecture has already proved a control-flow
/// violation. For a guard below a mapping, only the faulting thread's own
/// stack mapping is §11.4's stack-overflow cause; every other guard is an
/// unmapped user-memory access.
@_semantics("tarwin.context.any")
public func tarwinExceptionResolution(
  for exception: PageFaultException,
  shadowStackRuleViolation: Bool = false,
  guardedMappingIsFaultingThreadStack: Bool = false
) -> MemoryFaultExceptionResolution {
  if shadowStackRuleViolation { return .exception(.shadowStack) }
  switch exception.kind {
  case .pageNotMapped:
    return .exception(.pageNotMapped)
  case .permission:
    return .exception(.permission)
  case .guardBelow:
    return .exception(guardedMappingIsFaultingThreadStack ? .stackOverflowGuard : .pageNotMapped)
  case .guardAbove:
    return .exception(.pageNotMapped)
  case .tagCheck:
    return .exception(.tagCheck)
  case .backingFailure:
    return .backingFailure
  }
}

/// The §11.4 cause of an ordinary user exception, or nil when resolution is
/// backing-error policy or malformed evidence rather than a user exception.
@_semantics("tarwin.context.any")
public func tarwinExceptionCause(
  for exception: PageFaultException,
  shadowStackRuleViolation: Bool = false,
  guardedMappingIsFaultingThreadStack: Bool = false
) -> ExceptionCause? {
  guard case .exception(let cause) = tarwinExceptionResolution(
    for: exception, shadowStackRuleViolation: shadowStackRuleViolation,
    guardedMappingIsFaultingThreadStack: guardedMappingIsFaultingThreadStack)
  else { return nil }
  return cause
}

/// Resolve one unresolved virt-coordinated fault after canonical
/// revalidation, preserving backing failure as evidence distinct from
/// malformed or future-version coordination input.
@_semantics("tarwin.context.any")
public func tarwinExceptionResolution(
  forVirt exception: VirtFaultException,
  shadowStackRuleViolation: Bool = false,
  guardedMappingIsFaultingThreadStack: Bool = false
) -> MemoryFaultExceptionResolution {
  guard let canonical = tarwinPageFaultException(exception) else { return .malformedEvidence }
  return tarwinExceptionResolution(
    for: canonical, shadowStackRuleViolation: shadowStackRuleViolation,
    guardedMappingIsFaultingThreadStack: guardedMappingIsFaultingThreadStack)
}

/// The §11.4 cause of an ordinary virt-coordinated user exception, or nil
/// when resolution is backing-error policy or malformed evidence.
@_semantics("tarwin.context.any")
public func tarwinExceptionCause(
  forVirt exception: VirtFaultException,
  shadowStackRuleViolation: Bool = false,
  guardedMappingIsFaultingThreadStack: Bool = false
) -> ExceptionCause? {
  guard case .exception(let cause) = tarwinExceptionResolution(
    forVirt: exception, shadowStackRuleViolation: shadowStackRuleViolation,
    guardedMappingIsFaultingThreadStack: guardedMappingIsFaultingThreadStack)
  else { return nil }
  return cause
}

/// Resolve the exception cause of an aarch64 user-memory fault, preserving
/// the architecture decoder's guarded-control-stack refinement.
@_semantics("tarwin.context.any")
public func tarwinExceptionCause(
  for exception: PageFaultException, armFault: ArmMemoryFault,
  guardedMappingIsFaultingThreadStack: Bool = false
) -> ExceptionCause? {
  tarwinExceptionCause(
    for: exception, shadowStackRuleViolation: armFault.guardedControlStack,
    guardedMappingIsFaultingThreadStack: guardedMappingIsFaultingThreadStack)
}

/// Resolve the exception cause of an x64 user-memory fault, preserving the
/// architecture decoder's shadow-stack refinement. A protection-key-only
/// refusal remains the canonical `permission` memory exception because the
/// thread's access was forbidden by memory protection rather than by a
/// control-flow rule.
@_semantics("tarwin.context.any")
public func tarwinExceptionCause(
  for exception: PageFaultException, x64Fault: X64MemoryFault,
  guardedMappingIsFaultingThreadStack: Bool = false
) -> ExceptionCause? {
  tarwinExceptionCause(
    for: exception, shadowStackRuleViolation: x64Fault.shadowStack,
    guardedMappingIsFaultingThreadStack: guardedMappingIsFaultingThreadStack)
}

/// Resolve the exception cause of an rv64 user-memory fault, preserving the
/// architecture decoder's Zicfiss shadow-stack refinement.
@_semantics("tarwin.context.any")
public func tarwinExceptionCause(
  for exception: PageFaultException, rvFault: RvMemoryFault,
  guardedMappingIsFaultingThreadStack: Bool = false
) -> ExceptionCause? {
  tarwinExceptionCause(
    for: exception, shadowStackRuleViolation: rvFault.shadowStack,
    guardedMappingIsFaultingThreadStack: guardedMappingIsFaultingThreadStack)
}
