import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinLoader
import TarwinTaskCore

/// Projection from architecture-owned user exception evidence to the exact
/// synchronous-fault kind section 11.4 may route. The architecture packages
/// classify machine traps but deliberately do not know TIR policy, while the
/// loader owns the process's registered `.tirtrap` tables but does not know
/// trap dispatch. This projection is the narrow join of those two truths.
///
/// Instruction aborts and owner-domain data aborts are never decoded here as
/// unmapped or permission faults: only the memory owner can prove that
/// terminal meaning. They therefore return `.memoryOwnerRequired`, which the
/// trap composition resolves through `LifecyclePageFaultExceptionProjection`
/// after demand paging. Memory-carried MTE and shadow-stack evidence is in
/// the same owner domain even when the architecture dispatcher has a coarse
/// tag-check or shadow-stack kind for it; only their non-memory control-flow
/// forms are direct synchronous faults here. Exact aarch64 data-abort
/// alignment evidence is the one abort form section 11.4 names without that
/// memory-owner decision. Architectural evidence outside section 11.4's
/// synchronous-fault vocabulary, contradicted control-flow evidence,
/// lazy-vector residue that was not lifted by the architecture dispatcher,
/// or a malformed coarse kind is `.invalidMachineEvidence` rather than being
/// coerced into a false user exception.
///
/// A registered `.tirtrap` site overrides only the architectural evidence an
/// intentional trap instruction can produce: aarch64/rv64 debug exceptions
/// and x64 undefined instructions. A page fault, control-flow fault or other
/// machine exception at the same program counter remains its original machine
/// fault because the registered instruction never executed. Trap-table lookup
/// is logarithmic in the exact process's registered table and reads no user
/// memory.
@safe
public enum LifecycleUserExceptionProjection {
  /// The section-11.4 meaning of one user exception.
  public enum Decision: Equatable, Sendable {
    /// Route the exact synchronous fault kind through exception delivery.
    case synchronousFault(SynchronousFaultKind)
    /// The architecture proved an instruction or data abort inside the memory
    /// owner's translation, access-flag, permission or tag-check domain.
    /// Demand paging and then the owner's terminal page-fault projection must
    /// decide unmapped, permission, tag-check, backing-failure or guard meaning.
    case memoryOwnerRequired
    /// The machine evidence is absent, contradictory or outside the user
    /// exception contract. It must fail closed rather than be routed as a
    /// nearest-named fault.
    case invalidMachineEvidence
  }

  private enum TrapSiteProjection: Equatable, Sendable {
    case absentOrIneligible
    case malformed
    case kind(SynchronousFaultKind)
  }

  /// Resolve an intentional trap site. A zero table code is malformed TIR
  /// evidence because `ExceptionMessage` has no representable runtime code
  /// for it; the loader's table validation normally prevents the shape, but
  /// this boundary still fails closed if a composition supplies one.
  @_semantics("tarwin.context.any")
  private static func trapSiteKind(
    eligibleInstructionTrap: Bool,
    interruptedPC: UInt64,
    trapCodeAt: (UInt64) -> UInt16?
  ) -> TrapSiteProjection {
    guard eligibleInstructionTrap, let code = trapCodeAt(interruptedPC)
    else { return .absentOrIneligible }
    guard code != 0 else { return .malformed }
    return .kind(.tirTrap(code: code))
  }

  /// Whether one aarch64 abort status is evidence the memory owner can
  /// answer. This mirrors the architecture decoder's demand-paging domain
  /// without repeating its address/access conversion: translation, access-flag
  /// and permission faults are owner evidence, as is a data tag-check fault;
  /// external, alignment, address-size, TLB-conflict, unsupported-atomic and
  /// unknown statuses are not. FAR-invalid and external-abort syndrome bits are
  /// contradictory for every owner-mediated form.
  @_semantics("tarwin.context.any")
  private static func aarch64AbortIsMemoryOwnerEvidence(
    _ syndrome: ArmExceptionSyndrome,
    instructionFetch: Bool
  ) -> Bool {
    guard !syndrome.hasReservedBits else { return false }
    let iss = syndrome.syndrome
    if instructionFetch {
      guard syndrome.isInstructionAbort, iss & ~UInt32(0x5ebf) == 0 else { return false }
    } else {
      guard syndrome.isDataAbort else { return false }
    }
    guard iss & (1 << 10) == 0, iss & (1 << 9) == 0 else { return false }
    let status = ArmFaultStatus(rawValue: UInt8(iss & 0x3f))
    if status.isTranslationFault || status.isAccessFlagFault || status.rawValue == 0x2b
      || status.isPermissionFault
    {
      return true
    }
    return !instructionFetch && status.isSynchronousTagCheckFault
  }

  /// Whether one aarch64 data abort is the exact user alignment fault that
  /// needs no memory-owner decision. DFSC 0x21 is the architectural alignment
  /// status. Faulting-address-invalid, external-abort and table-walk bits
  /// contradict that meaning; guarded-control-stack evidence instead changes
  /// the architecture dispatcher's coarse user kind, so this projection cannot
  /// prove which section-11.4 meaning such a mixed encoding names. The
  /// encoding is interpreted here because the architecture package exposes the
  /// status as exact raw evidence but does not know section 11.4's fault
  /// vocabulary.
  @_semantics("tarwin.context.any")
  static func aarch64DataAbortIsDirectAlignment(_ syndrome: ArmExceptionSyndrome) -> Bool {
    guard !syndrome.hasReservedBits, syndrome.isDataAbort,
      let abort = syndrome.dataAbort, !abort.hasOutOfRangeBits
    else { return false }
    return abort.faultStatus.rawValue == 0x21 && !abort.faultNotValid && !abort.externalAbort
      && !abort.stageOneTranslationTableWalk && !abort.guardedControlStackAccess
  }

  /// Project one aarch64 user exception. `syndrome` must be the same ESR
  /// evidence from which the architecture dispatcher derived `kind`; passing
  /// unrelated words is invalid machine input. Branch-target exceptions are
  /// exact forward-edge integrity failures and therefore carry TIR-RT-0012.
  /// Generic pointer-authentication failures remain uncoded because the coarse
  /// architectural class does not by itself prove which TIR check failed.
  @_semantics("tarwin.context.any")
  public static func projectAarch64(
    kind: ArmUserExceptionKind,
    syndrome: ArmExceptionSyndrome,
    interruptedPC: UInt64,
    trapCodeAt: (UInt64) -> UInt16?
  ) -> Decision {
    switch kind {
    case .instructionAbort:
      guard aarch64AbortIsMemoryOwnerEvidence(syndrome, instructionFetch: true)
      else { return .invalidMachineEvidence }
      return .memoryOwnerRequired
    case .dataAbort:
      guard !syndrome.hasReservedBits, syndrome.isDataAbort,
        let abort = syndrome.dataAbort
      else { return .invalidMachineEvidence }
      // The architecture dispatcher gives tag-check and guarded-control-stack
      // aborts their own coarse kinds. Accepting either under `.dataAbort`
      // would mean the syndrome passed here was not the evidence from which
      // `kind` was derived.
      guard !abort.faultStatus.isSynchronousTagCheckFault,
        !abort.guardedControlStackAccess
      else { return .invalidMachineEvidence }
      if Self.aarch64DataAbortIsDirectAlignment(syndrome) {
        return .synchronousFault(.alignment)
      }
      guard aarch64AbortIsMemoryOwnerEvidence(syndrome, instructionFetch: false)
      else { return .invalidMachineEvidence }
      return .memoryOwnerRequired
    case .alignment:
      guard !syndrome.hasReservedBits,
        syndrome.exceptionClass == .pcAlignment || syndrome.exceptionClass == .spAlignment
      else { return .invalidMachineEvidence }
      return .synchronousFault(.alignment)
    case .tagCheck:
      // MTE evidence is still a data abort: TarwinMM owns whether the fault
      // can be resolved and TA-089 projects the terminal tag-check meaning
      // only after that owner answer. The coarse kind must nevertheless agree
      // with the same syndrome, so wrong-status or FAR-invalid/external input
      // is machine corruption rather than owner evidence.
      guard !syndrome.hasReservedBits, syndrome.isDataAbort,
        let abort = syndrome.dataAbort, abort.faultStatus.isSynchronousTagCheckFault,
        !abort.faultNotValid, !abort.externalAbort,
        aarch64AbortIsMemoryOwnerEvidence(syndrome, instructionFetch: false)
      else { return .invalidMachineEvidence }
      return .memoryOwnerRequired
    case .controlFlow:
      guard !syndrome.hasReservedBits else { return .invalidMachineEvidence }
      if syndrome.exceptionClass == .branchTarget {
        return .synchronousFault(.forwardEdgeIntegrity)
      }
      if syndrome.exceptionClass == .pointerAuthentication
        || syndrome.exceptionClass == .floatingPointPointerAuthentication
      {
        return .synchronousFault(.pointerAuthentication)
      }
      return .invalidMachineEvidence
    case .shadowStack:
      guard !syndrome.hasReservedBits else { return .invalidMachineEvidence }
      if syndrome.exceptionClass == .guardedControlStack {
        // The dedicated GCS exception class is control-flow evidence rather
        // than a demand-paging abort.
        return .synchronousFault(.shadowStack)
      }
      // A data-abort GCS access is memory evidence first. Only TA-089 may
      // turn the owner's terminal failure into the public shadow-stack kind;
      // projecting it directly would bypass demand paging, copy-on-write and
      // backing-failure ownership.
      guard syndrome.isDataAbort, let abort = syndrome.dataAbort,
        abort.guardedControlStackAccess, !abort.faultStatus.isSynchronousTagCheckFault,
        aarch64AbortIsMemoryOwnerEvidence(syndrome, instructionFetch: false)
      else { return .invalidMachineEvidence }
      return .memoryOwnerRequired
    case .debug:
      // Hardware breakpoints, watchpoints, vector catch and software step are
      // debug-machine evidence, not the synchronous breakpoint instruction
      // section 11.4 routes as a user fault. Only the 64-bit BRK class can be
      // either an ordinary user breakpoint or an intentional TIR trap.
      guard !syndrome.hasReservedBits,
        syndrome.exceptionClass == .breakpointInstruction64
      else { return .invalidMachineEvidence }
      switch trapSiteKind(
        eligibleInstructionTrap: true, interruptedPC: interruptedPC, trapCodeAt: trapCodeAt)
      {
      case .kind(let trap): return .synchronousFault(trap)
      case .malformed: return .invalidMachineEvidence
      case .absentOrIneligible: return .synchronousFault(.breakpoint)
      }
    case .undefinedInstruction:
      guard !syndrome.hasReservedBits,
        syndrome.exceptionClass == .trappedWait
          || syndrome.exceptionClass == .illegalExecutionState
          || syndrome.exceptionClass == .svc32
          || syndrome.exceptionClass == .hvc64
          || syndrome.exceptionClass == .smc64
          || syndrome.exceptionClass == .systemInstruction64
          || syndrome.exceptionClass == .eretTrap
          || syndrome.exceptionClass == .mopsException
          || syndrome.exceptionClass == .breakpointInstruction32
      else { return .invalidMachineEvidence }
      return .synchronousFault(.undefinedInstruction)
    case .floatingPointAccess, .unsupportedAArch32, .unknown:
      return .invalidMachineEvidence
    }
  }

  /// Project one x64 user exception. The architecture dispatcher has already
  /// decoded the control-protection error class: its `.controlFlow` output is
  /// exact forward-edge evidence, while backward-edge failures arrive as
  /// `.shadowStack`. `vector` must be the same architectural vector from
  /// which the dispatcher derived `kind`; contradictory evidence fails closed.
  /// `#NM` evidence that represents first-use AMX must already have been
  /// lifted by the architecture dispatcher; residual floating-point access
  /// evidence is not a section-11.4 fault kind.
  @_semantics("tarwin.context.any")
  public static func projectX64(
    kind: X64UserExceptionKind,
    vector: X64ExceptionVector,
    interruptedPC: UInt64,
    trapCodeAt: (UInt64) -> UInt16?
  ) -> Decision {
    switch kind {
    case .instructionAbort, .dataAbort:
      guard vector == .pageFault else { return .invalidMachineEvidence }
      return .memoryOwnerRequired
    case .alignment:
      guard vector == .alignmentCheck else { return .invalidMachineEvidence }
      return .synchronousFault(.alignment)
    case .controlFlow:
      guard vector == .controlProtection else { return .invalidMachineEvidence }
      return .synchronousFault(.forwardEdgeIntegrity)
    case .shadowStack:
      // #CP backward-edge evidence is a direct control-flow exception. A #PF
      // shadow-stack access is memory evidence first and acquires its public
      // shadow-stack meaning only through TA-089 after memory resolution
      // fails, so it must enter the owner rather than bypass it here.
      if vector == .controlProtection { return .synchronousFault(.shadowStack) }
      guard vector == .pageFault else { return .invalidMachineEvidence }
      return .memoryOwnerRequired
    case .debug:
      // #DB is hardware-debug evidence, while #BP is the synchronous
      // breakpoint instruction. The coarse architecture kind does not carry
      // that distinction, so exact projection requires the vector.
      return vector == .breakpoint
        ? .synchronousFault(.breakpoint) : .invalidMachineEvidence
    case .undefinedInstruction:
      guard vector == .invalidOpcode else { return .invalidMachineEvidence }
      switch trapSiteKind(
        eligibleInstructionTrap: true, interruptedPC: interruptedPC, trapCodeAt: trapCodeAt)
      {
      case .kind(let trap): return .synchronousFault(trap)
      case .malformed: return .invalidMachineEvidence
      case .absentOrIneligible: return .synchronousFault(.undefinedInstruction)
      }
    case .floatingPointAccess, .arithmeticTrap, .securityViolation, .unknown:
      return .invalidMachineEvidence
    }
  }

  /// Project one rv64 user exception. `RvUserExceptionKind.controlFlow` is
  /// exact forward-edge software-check evidence and `.shadowStack` exact
  /// backward-edge evidence because the architecture dispatcher derives both
  /// from the software-check type. `cause` must be the same `scause` evidence
  /// from which the dispatcher derived `kind`; contradictory evidence fails
  /// closed. Physical memory-access faults are not demand-page input and
  /// cannot be represented as section-11.4 user-access faults without the
  /// memory owner's own terminal evidence.
  @_semantics("tarwin.context.any")
  public static func projectRv64(
    kind: RvUserExceptionKind,
    cause: RvTrapCause,
    interruptedPC: UInt64,
    trapCodeAt: (UInt64) -> UInt16?
  ) -> Decision {
    switch kind {
    case .instructionAbort:
      guard cause == .instructionPageFault else { return .invalidMachineEvidence }
      return .memoryOwnerRequired
    case .dataAbort:
      guard cause == .loadPageFault || cause == .storePageFault
      else { return .invalidMachineEvidence }
      return .memoryOwnerRequired
    case .memoryAccess:
      return .invalidMachineEvidence
    case .alignment:
      guard cause == .instructionAddressMisaligned || cause == .loadAddressMisaligned
        || cause == .storeAddressMisaligned
      else { return .invalidMachineEvidence }
      return .synchronousFault(.alignment)
    case .controlFlow:
      guard cause == .softwareCheck else { return .invalidMachineEvidence }
      return .synchronousFault(.forwardEdgeIntegrity)
    case .shadowStack:
      guard cause == .softwareCheck else { return .invalidMachineEvidence }
      return .synchronousFault(.shadowStack)
    case .debug:
      guard cause == .breakpoint else { return .invalidMachineEvidence }
      switch trapSiteKind(
        eligibleInstructionTrap: true, interruptedPC: interruptedPC, trapCodeAt: trapCodeAt)
      {
      case .kind(let trap): return .synchronousFault(trap)
      case .malformed: return .invalidMachineEvidence
      case .absentOrIneligible: return .synchronousFault(.breakpoint)
      }
    case .undefinedInstruction:
      guard cause == .illegalInstruction else { return .invalidMachineEvidence }
      return .synchronousFault(.undefinedInstruction)
    case .unknown:
      return .invalidMachineEvidence
    }
  }

  /// Project aarch64 evidence using the process image table registered by
  /// the loader. This is the production composition spelling of
  /// `projectAarch64`; the table lookup answers only for addresses inside
  /// this process's registered images and never scans another process.
  @_semantics("tarwin.context.any")
  public static func projectAarch64(
    kind: ArmUserExceptionKind,
    syndrome: ArmExceptionSyndrome,
    interruptedPC: UInt64,
    images: borrowing ProcessImageTables
  ) -> Decision {
    projectAarch64(
      kind: kind, syndrome: syndrome, interruptedPC: interruptedPC,
      trapCodeAt: { images.trapCode(at: $0) })
  }

  /// Project x64 evidence using the process image table registered by the
  /// loader.
  @_semantics("tarwin.context.any")
  public static func projectX64(
    kind: X64UserExceptionKind,
    vector: X64ExceptionVector,
    interruptedPC: UInt64,
    images: borrowing ProcessImageTables
  ) -> Decision {
    projectX64(
      kind: kind, vector: vector, interruptedPC: interruptedPC,
      trapCodeAt: { images.trapCode(at: $0) })
  }

  /// Project rv64 evidence using the process image table registered by the
  /// loader.
  @_semantics("tarwin.context.any")
  public static func projectRv64(
    kind: RvUserExceptionKind,
    cause: RvTrapCause,
    interruptedPC: UInt64,
    images: borrowing ProcessImageTables
  ) -> Decision {
    projectRv64(
      kind: kind, cause: cause, interruptedPC: interruptedPC,
      trapCodeAt: { images.trapCode(at: $0) })
  }
}
