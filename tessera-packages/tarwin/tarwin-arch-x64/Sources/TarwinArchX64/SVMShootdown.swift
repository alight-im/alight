/// AMD SVM nested-paging translation retirement.
///
/// Intel retires guest-translation state with dedicated instructions
/// (`GuestShootdown.swift`); AMD has no INVEPT equivalent. The architectural
/// control is the VMCB's TLB_CONTROL field, consumed exactly once by the
/// next VMRUN on the logical CPU whose TLB is to be invalidated: the write
/// is an obligation the run path carries, not an operation a shootdown
/// performs at edit time. This file owns the exact encoding of that field,
/// the flush-by-ASID capability evidence that decides whether a scoped form
/// exists at all, the admission that broadens a scoped request when the
/// hardware cannot execute it, and the join that keeps concurrent
/// obligations instead of overwriting them.
///
/// Two correctness rules shape everything here. First, the encodings are a
/// coverage lattice, not independent commands: flushing every ASID covers
/// every narrower obligation, and flushing the current ASID completely
/// covers its non-global entries, because global guest entries may still be
/// cached translations of guest-physical memory. Joining two obligations
/// must therefore produce the narrowest operation covering both — never the
/// last writer, which would silently drop the broader one. Second, a
/// broadened flush is different evidence from a requested broad flush: when
/// the CPU has no flush-by-ASID support the all-ASIDs operation is correct
/// but conservative, and composition must be able to tell that it never
/// proved the selective form rather than confusing the two.

/// The exact TLB_CONTROL operations of one AMD VMRUN.
///
/// The values are the architectural encodings written to the VMCB control
/// field. 0x2, 0x4, 0x5 and 0x6 are reserved: the hardware definition is
/// deliberately sparse, so a value outside this enumeration is malformed
/// evidence rather than an operation to approximate.
public enum X64SVMTLBControlOperation: UInt8, Equatable, Sendable {
  /// VMRUN performs no TLB invalidation.
  case none = 0
  /// Flush every TLB entry of every ASID, including global entries. This is
  /// always implemented: it predates flush-by-ASID and is the architectural
  /// fallback for every scoped request.
  case allASIDs = 1
  /// Flush every TLB entry of the ASID the VMRUN enters with, including
  /// global entries tagged with that ASID.
  case currentASID = 3
  /// Flush only the non-global TLB entries of the entering ASID. Global
  /// entries survive, so this operation never covers a guest-physical table
  /// edit on its own.
  case currentASIDNonGlobal = 7
}

/// Decode one architectural TLB_CONTROL byte. Nil is reserved-encoding
/// evidence: composition must never store a nearest valid value into the
/// VMCB, because a reserved encoding has no architectural retirement
/// meaning — exactly the silent drop the lattice exists to prevent.
@_semantics("tarwin.context.any")
public func x64SVMTLBControlOperation(_ value: UInt8) -> X64SVMTLBControlOperation? {
  X64SVMTLBControlOperation(rawValue: value)
}

/// Coverage rank of one operation: every operation covers the obligations
/// of every lower-ranked one. The order is architectural, not ordinal
/// numeric: `currentASID` (3) outranks `currentASIDNonGlobal` (7) because
/// flushing the whole ASID retires its non-global entries as well.
@_semantics("tarwin.context.any")
private func x64SVMTLBCoverageRank(_ operation: X64SVMTLBControlOperation) -> UInt8 {
  switch operation {
  case .none: return 0
  case .currentASIDNonGlobal: return 1
  case .currentASID: return 2
  case .allASIDs: return 3
  }
}

/// The narrowest TLB_CONTROL operation covering both obligations. Joining
/// is associative, commutative and idempotent, with `none` the identity and
/// `allASIDs` the absorbing element: a generation-wrap flush obligation and
/// a live-edit flush obligation can be retired by one VMRUN only when the
/// operation it carries covers both, and no later obligation may overwrite
/// an earlier broader one.
@_semantics("tarwin.context.any")
public func x64SVMTLBControlJoin(
  _ first: X64SVMTLBControlOperation, _ second: X64SVMTLBControlOperation
) -> X64SVMTLBControlOperation {
  x64SVMTLBCoverageRank(first) >= x64SVMTLBCoverageRank(second) ? first : second
}

/// The raw-byte form of the join, for obligation storage that has not yet
/// been validated into the enumeration. Nil is malformed input evidence on
/// either side; valid operands always join exactly as the typed form.
@_semantics("tarwin.context.any")
public func x64SVMTLBControlJoin(_ first: UInt8, _ second: UInt8) -> UInt8? {
  guard let left = x64SVMTLBControlOperation(first),
    let right = x64SVMTLBControlOperation(second)
  else { return nil }
  return x64SVMTLBControlJoin(left, right).rawValue
}

/// CPUID Fn8000_000A_EDX evidence for selective SVM translation retirement.
///
/// Only bit 6 matters here: flush-by-ASID. Without it the architecture
/// offers exactly one invalidation form — flush everything — and every
/// scoped request must broaden. The word is carried whole rather than
/// reduced to one bit so the evidence remains the exact register read.
public struct X64SVMTLBFlushCapabilities: Equatable, Sendable {
  /// CPUID Fn8000_000A_EDX bit 6: selective flush-by-ASID is implemented.
  public static let flushByASIDBit: UInt64 = 1 << 6

  /// The exact CPUID feature word this evidence was read from.
  public let featuresEDX: UInt64

  @_semantics("tarwin.context.any")
  public init(featuresEDX: UInt64) {
    self.featuresEDX = featuresEDX
  }

  /// Whether the scoped operations `currentASID` and `currentASIDNonGlobal`
  /// exist on this CPU at all.
  @_semantics("tarwin.context.any")
  public var flushByASID: Bool { featuresEDX & Self.flushByASIDBit != 0 }
}

/// The translation retirement one composition action asks for.
///
/// This is intent, not yet architectural evidence: whether the CPU can
/// execute the scoped forms is decided only against its capability word.
public enum X64SVMTLBFlushRequest: Equatable, Sendable {
  /// Retire every guest translation on the CPU, whatever its ASID. This is
  /// the generation-wrap obligation of the identifier pool.
  case allASIDs
  /// Retire every translation of the entering ASID, including its global
  /// entries: the correct scope for a guest-physical table edit, because an
  /// NPT walker may cache global-scope translations of guest memory.
  case currentASID
  /// Retire only the non-global translations of the entering ASID. Tarwin's
  /// guest-table live edits never request this form; it exists for
  /// completeness of the architectural contract.
  case currentASIDNonGlobal
}

/// The admitted TLB flush one next VMRUN will perform.
///
/// The exact cases are requests the hardware proved it can execute. The
/// fallback case is distinct evidence: the operation performed is the same
/// all-ASIDs flush, but the admission never proved the selective form, and
/// composition accounting or diagnostics must not confuse a proven scoped
/// flush with a broadened one.
public enum X64SVMTLBFlush: Equatable, Sendable {
  /// An explicit all-ASIDs flush, requested as such.
  case allASIDs
  /// A scoped whole-ASID flush the CPU proved it implements.
  case currentASID
  /// A scoped non-global flush the CPU proved it implements.
  case currentASIDNonGlobal
  /// A scoped request broadened to all-ASIDs because the CPU implements no
  /// flush-by-ASID form. The retirement is correct and conservative; it is
  /// never evidence that the selective operation ran.
  case fallbackAllASIDs

  /// The TLB_CONTROL operation this flush carries into the VMRUN.
  @_semantics("tarwin.context.any")
  public var operation: X64SVMTLBControlOperation {
    switch self {
    case .allASIDs, .fallbackAllASIDs: return .allASIDs
    case .currentASID: return .currentASID
    case .currentASIDNonGlobal: return .currentASIDNonGlobal
    }
  }

  /// The exact architectural control byte of `operation`.
  @_semantics("tarwin.context.any")
  public var control: UInt8 { operation.rawValue }
}

/// Admit one flush request against the CPU's capability evidence.
///
/// Admission is total: a request is never refused, because the all-ASIDs
/// form is architecturally always implemented and covers every obligation.
/// What admission decides is whether the selective operation itself is the
/// evidence or the fallback is — a wrong answer in either direction is a
/// correctness hole: claiming the scoped form on hardware without it runs
/// no flush at all, while silently widening forever hides that the machine
/// cannot do better.
@_semantics("tarwin.context.any")
public func x64SVMTLBFlush(
  _ request: X64SVMTLBFlushRequest, capabilities: X64SVMTLBFlushCapabilities
) -> X64SVMTLBFlush {
  switch request {
  case .allASIDs:
    return .allASIDs
  case .currentASID:
    return capabilities.flushByASID ? .currentASID : .fallbackAllASIDs
  case .currentASIDNonGlobal:
    return capabilities.flushByASID ? .currentASIDNonGlobal : .fallbackAllASIDs
  }
}

/// Admit one flush request against a machine's intersected processor
/// evidence. Nil means the machine has no uniform SVM interface at all —
/// mixed VMX/SVM populations and machines where SVM is not mandatory on
/// every CPU publish no machine-wide flush capability, and no flush encoding
/// is valid evidence for them. When the interface is uniform the per-CPU
/// admission above decides the operation, including its fallback widening.
@_semantics("tarwin.context.any")
public func x64SVMTLBFlush(
  _ request: X64SVMTLBFlushRequest, machine: X64ProcessorSetFeatures
) -> X64SVMTLBFlush? {
  guard let capabilities = machine.machineWideSVMTLBFlushCapabilities
  else { return nil }
  return x64SVMTLBFlush(request, capabilities: capabilities)
}

/// The exact control obligation one VMRUN is armed with.
///
/// `operation` is the architectural byte the composition writes to the
/// VMCB's TLB_CONTROL field. `retiresGenerationWrap` is provenance rather
/// than architecture: an all-ASIDs operation may be the identifier pool's
/// generation-wrap obligation or only the conservative widening of a scoped
/// live-edit flush. The pool may be told that its generation obligation was
/// consumed only in the first case; treating the second as the first would
/// make numeric ASID reuse visible before old translations were retired.
///
/// Values of this type are produced by `X64SVMPendingTLBControl.arm()`.
/// The constructor is module-internal so composition cannot fabricate
/// provenance apart from the serialized pending-control state.
public struct X64SVMEntryTLBControl: Equatable, Sendable {
  /// Exact ASID lease whose pending state produced this entry control. The
  /// lease is part of the evidence because all-ASIDs retirement is valid only
  /// for the CPU-local pool generation whose entry consumed it; the byte alone
  /// cannot prove either fact.
  public let lease: X64SVMLiveEditContext
  /// Operation the next VMRUN must consume.
  public let operation: X64SVMTLBControlOperation
  /// Whether this operation carries the owning ASID pool's generation-wrap
  /// flush obligation, as opposed to merely having the same architectural
  /// encoding because a scoped request broadened.
  public let retiresGenerationWrap: Bool

  @_semantics("tarwin.context.any")
  init(
    lease: X64SVMLiveEditContext,
    operation: X64SVMTLBControlOperation,
    retiresGenerationWrap: Bool
  ) {
    self.lease = lease
    self.operation = operation
    self.retiresGenerationWrap = retiresGenerationWrap
  }

  /// Exact byte for the VMCB TLB_CONTROL field.
  @_semantics("tarwin.context.any")
  public var control: UInt8 { operation.rawValue }
}

/// Why an SVM live-edit flush could not be joined into one pending entry
/// control.
public enum X64SVMTLBControlJoinOutcome: Equatable, Sendable {
  /// The pending operation now covers the edit.
  case joined
  /// The flush belongs to another ASID lease, CPU pool or generation. Since
  /// TLB_CONTROL has no ASID operand it would retire the wrong context.
  case leaseMismatch
  /// The control has already been armed for a VMRUN. Composition must keep
  /// the edit ordered behind that entry rather than racing the architectural
  /// field write.
  case armed
}

/// Serialized pending TLB_CONTROL state of one exact SVM lease.
///
/// The architectural field is consumed once by VMRUN, while invalidation
/// obligations arise independently from identifier generation wrap and live
/// guest-table edits. This value is the ownership boundary between those
/// facts. It is bound to one lease triple because the control executes
/// against whichever ASID VMRUN enters: a selective flush for lease A is not
/// evidence about numerically identical or different lease B.
///
/// The state machine is deliberately exact about the atomic entry window:
///
/// 1. obligations are joined while the state is unarmed;
/// 2. `arm()` returns the exact byte and provenance to write into the VMCB;
/// 3. if VMRUN is not executed the composition calls `disarm()`, preserving
///    every obligation;
/// 4. only after a VMRUN that executed with that byte does the composition
///    call `consume(_:)`, retiring exactly the armed operation.
///
/// Joining is refused while armed. This is conservative ordering, not loss:
/// an edit that arrives after the architectural control write cannot prove
/// the next VMRUN's already-selected operation was made after its table
/// store, so it must wait for the following entry under composition's
/// serialization. `disarm()` is valid only when no VMRUN happened; if entry
/// execution is uncertain the flush may already have been consumed and the
/// vCPU/lease evidence cannot continue as though it were still pending.
public struct X64SVMPendingTLBControl: Equatable, Sendable {
  /// Exact CPU-local ASID lease this control retires translations for.
  public let lease: X64SVMLiveEditContext
  /// Narrowest operation covering every obligation joined so far.
  public private(set) var operation: X64SVMTLBControlOperation
  /// Whether the operation includes the issuing pool's generation-wrap
  /// obligation. This survives joining broader or narrower edit evidence and
  /// is never inferred from `operation == .allASIDs`.
  public private(set) var generationWrapPending: Bool
  /// Whether `arm()` has produced the control of a not-yet-accounted entry.
  public private(set) var armed: Bool

  /// Start the pending state of one freshly admitted lease. The pool's own
  /// contract issues only `.none` or `.allASIDs` in an assignment; carrying
  /// any other byte here would mean selective provenance had been fabricated
  /// before there was any live-edit evidence.
  @_semantics("tarwin.context.any")
  public init?(assignment: X64SVMASIDAssignment) {
    guard let lease = X64SVMLiveEditContext(assignment: assignment),
      assignment.control == .none || assignment.control == .allASIDs
    else { return nil }
    self.lease = lease
    operation = assignment.control
    generationWrapPending = assignment.control == .allASIDs
    armed = false
  }

  /// Whether `assignment` is the same exact lease triple this state is bound
  /// to and follows the pool's assignment-control contract. A newer or older
  /// generation is never a match even when the numeric ASID is unchanged.
  @_semantics("tarwin.context.any")
  public func matches(assignment: X64SVMASIDAssignment) -> Bool {
    guard let lease = X64SVMLiveEditContext(assignment: assignment) else { return false }
    return lease == self.lease
      && (assignment.control == .none || assignment.control == .allASIDs)
  }

  /// Whether the pending state covers the obligation carried by a fresh
  /// assignment of the same lease. Coverage is architectural and provenance
  /// exact: the operation lattice must already cover the assignment control,
  /// and an assignment carrying the pool's generation-wrap all-ASIDs
  /// obligation is covered only when this state still marks that same
  /// obligation. A live-edit flush widened to all-ASIDs has the same control
  /// byte but is never evidence that numeric-identifier reuse was retired.
  @_semantics("tarwin.context.any")
  public func coversAssignmentObligations(_ assignment: X64SVMASIDAssignment) -> Bool {
    guard matches(assignment: assignment),
      x64SVMTLBControlJoin(operation, assignment.control) == operation
    else { return false }
    return assignment.control != .allASIDs || generationWrapPending
  }

  /// Join one admitted live-edit flush. The flush must belong to this exact
  /// lease; otherwise the byte has no operand that could re-scope it. The
  /// covering lattice means repeated independent edits of the same lease can
  /// share one VMRUN invalidation without overwriting a broader obligation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func joinLiveEdit(
    _ flush: X64SVMLiveEditFlush
  ) -> X64SVMTLBControlJoinOutcome {
    guard flush.context == lease else { return .leaseMismatch }
    guard !armed else { return .armed }
    operation = x64SVMTLBControlJoin(operation, flush.flush.operation)
    return .joined
  }

  /// Produce the exact control to write before one VMRUN and close the
  /// mutation window. Nil means a previous armed control has not been either
  /// consumed or explicitly disarmed; silently replacing it could drop the
  /// only evidence of whether the architectural flush ran.
  @_semantics("tarwin.context.any")
  public mutating func arm() -> X64SVMEntryTLBControl? {
    guard !armed else { return nil }
    armed = true
    return X64SVMEntryTLBControl(
      lease: lease, operation: operation, retiresGenerationWrap: generationWrapPending)
  }

  /// Abandon an armed entry after proving no VMRUN consumed it. Obligations
  /// are preserved bit for bit. False means the state was not armed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func disarm() -> Bool {
    guard armed else { return false }
    armed = false
    return true
  }

  @_semantics("tarwin.context.any")
  private func canConsume(_ entry: X64SVMEntryTLBControl) -> Bool {
    armed && entry.lease == lease && entry.operation == operation
      && entry.retiresGenerationWrap == generationWrapPending
  }

  /// Retire the obligations of one armed control after a VMRUN executed with
  /// it. `entry` must be exactly the current armed value: byte equality alone
  /// is not enough because all-ASIDs fallback evidence and generation-wrap
  /// provenance differ. False retires nothing. True leaves a clean unarmed
  /// state; independent obligations joined later start from `.none` because
  /// everything present at the successful VMRUN is covered by the consumed
  /// architectural operation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func consume(_ entry: X64SVMEntryTLBControl) -> Bool {
    guard canConsume(entry) else { return false }
    operation = .none
    generationWrapPending = false
    armed = false
    return true
  }

  /// Consume one entry and retire the issuing ASID pool's generation-wrap
  /// obligation in the same serialized accounting step when the entry carries
  /// that provenance. The pool is validated before either state changes:
  /// another CPU's flush, another generation's lease, a fallback broadening or
  /// an entry without generation provenance retires nothing here. When the
  /// entry does not carry generation-wrap provenance the pool is deliberately
  /// untouched, while the lease's own obligations still retire exactly as in
  /// `consume(_:)`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func consume(
    _ entry: X64SVMEntryTLBControl,
    pool: inout X64SVMASIDPool
  ) -> Bool {
    guard canConsume(entry) else { return false }
    if entry.retiresGenerationWrap {
      guard pool.allASIDsFlushPending,
        entry.operation == .allASIDs,
        entry.lease.owner == pool.owner,
        entry.lease.generation == pool.generation,
        pool.flushConsumed(entry: entry)
      else { return false }
    }
    return consume(entry)
  }
}
