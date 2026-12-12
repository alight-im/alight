/// Per-logical-CPU generation pools for x64 guest translation identifiers.
///
/// Intel VPIDs and AMD ASIDs tag guest translations in one logical processor's
/// TLB. The numeric identifier is not a machine-wide translation namespace:
/// two different CPUs may use the same number for different guests at the same
/// time because their tags never interpret one another's TLB entries. The
/// freshness proof is therefore the triple of number, CPU-pool owner and pool
/// generation carried with a vCPU lease. Migration to another pool, or use
/// after that pool wraps its generation, requires a new identifier rather than
/// trusting the old number.
///
/// The pools are deliberately small value types. They do not scan bitmaps and
/// do not impose a machine-wide guest ceiling: identifier use is dense within
/// one CPU-local generation, and generation wrap is the point at which the
/// architecture requires covering invalidation evidence. Machine composition
/// owns the serialization of each pool with entries on its CPU.

/// One Intel VPID lease produced by a CPU-local pool.
public struct X64VPIDAssignment: Equatable, Sendable {
  /// Nonzero VMCS VPID below the pool's exclusive limit.
  public let vpid: UInt16
  /// Pool generation that allocated or retained the identifier.
  public let generation: UInt64
  /// Dense logical processor owning the pool. This is part of the freshness
  /// proof because another CPU's pool may choose the same numeric VPID in the
  /// same generation.
  public let owner: UInt64
}

/// The result of leasing a VPID for entry on one logical CPU.
public enum X64VPIDAssignmentResult: Equatable, Sendable {
  /// A lease whose number, generation and owner may be installed together.
  case assigned(X64VPIDAssignment)
  /// The pool is at the end of its numeric space. No identifier has been
  /// consumed; composition must complete covering INVVPID on this CPU and
  /// then call `completeGenerationInvalidation` before leasing again.
  case generationInvalidationRequired
  /// The generation counter itself is exhausted. Equality is the freshness
  /// proof, so the counter is never allowed to wrap.
  case generationsExhausted
}

/// Fixed-storage execution plan for a pending VPID generation transition.
///
/// All-contexts INVVPID is the single-instruction form when implemented. When
/// it is absent but single-context INVVPID exists, the plan instead names every
/// densely allocated nonzero VPID below the pool limit exactly once. The
/// retain-globals and individual-address extents are never retirement evidence:
/// one can leave tagged global translations behind and the other cannot prove
/// coverage of every linear address. Optional extensibility therefore does not
/// become either an undefined instruction or a skipped identifier.
public struct X64VPIDPoolInvalidationPlan: Equatable, Sendable {
  public let capabilities: X64VPIDInvalidationCapabilities
  public let la57: Bool
  public let limit: UInt32
  /// Dense logical processor whose tagged translations this plan retires.
  public let owner: UInt64
  /// Pool generation whose numeric space is being retired.
  public let generation: UInt64
  public let usesAllContexts: Bool
  private var nextVPID: UInt32 = 1
  private var allContextsStepPending: Bool
  private var completedVPIDCount: UInt32 = 0
  private var allContextsCompleted = false

  @_semantics("tarwin.context.any")
  init?(
    capabilities: X64VPIDInvalidationCapabilities,
    la57: Bool,
    limit: UInt32,
    owner: UInt64,
    generation: UInt64
  ) {
    guard capabilities.instruction, limit >= 2, limit <= 65_536 else { return nil }
    self.capabilities = capabilities
    self.la57 = la57
    self.limit = limit
    self.owner = owner
    self.generation = generation
    usesAllContexts = capabilities.supports(.allContexts)
    allContextsStepPending = usesAllContexts
    guard usesAllContexts || capabilities.supports(.singleContext) else { return nil }
  }

  /// Whether every required invalidation step has been produced. This is a
  /// production fact only: retirement evidence is `completionComplete`, never
  /// the mere fact that the caller has seen every step.
  @_semantics("tarwin.context.any")
  public var isFinished: Bool {
    usesAllContexts ? !allContextsStepPending : nextVPID >= limit
  }

  /// Produce the next exact invalidation. Nil means the plan is finished; all
  /// requests are validated when constructed, so there is no malformed-step
  /// case hidden in the same nil result.
  @_semantics("tarwin.context.any")
  public mutating func nextStep() -> X64VPIDShootdown? {
    if usesAllContexts {
      guard allContextsStepPending else { return nil }
      allContextsStepPending = false
      return X64VPIDShootdown(.allContexts, capabilities: capabilities, la57: la57)
    }
    guard nextVPID < limit else { return nil }
    let vpid = UInt16(nextVPID)
    nextVPID += 1
    return X64VPIDShootdown(.context(vpid: vpid), capabilities: capabilities, la57: la57)
  }

  /// Record the architectural outcome of one produced step. Completion order
  /// is the plan's production order. That ordering is conservative rather than
  /// architectural, but it makes completion exact fixed-size evidence for a
  /// rare generation transition; a missing, failed, foreign or out-of-order
  /// step retires nothing. Equivalent step values are indistinguishable and
  /// therefore interchangeable evidence, while broadened or narrower forms are
  /// not.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func recordCompletion(
    _ step: X64VPIDShootdown,
    outcome: Bool
  ) -> Bool {
    guard outcome, step.la57 == la57 else { return false }
    if usesAllContexts {
      guard allContextsStepPending == false,
        step.request == .allContexts,
        step.invalidation == .allContexts,
        !allContextsCompleted
      else { return false }
      allContextsCompleted = true
      return true
    }
    let expected = completedVPIDCount + 1
    guard expected < limit,
      let vpid = UInt16(exactly: expected),
      step.request == .context(vpid: vpid),
      step.invalidation == .context(vpid: vpid)
    else { return false }
    completedVPIDCount = expected
    return true
  }

  /// Record the outcome pinned in one remote or local shootdown record. The
  /// record binds the boolean to the exact admitted step value; pending,
  /// failed, malformed or out-of-order outcomes retire nothing. As with every
  /// remote shootdown, composition must present the record only after the
  /// matching remote call is idle.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func recordCompletion(
    record: borrowing X64VPIDShootdownRecord
  ) -> Bool {
    guard let outcome = record.outcome() else { return false }
    return recordCompletion(record.shootdown, outcome: outcome)
  }

  /// Whether every step needed to cover the pool's retiring generation has
  /// both been produced and reported successful architectural completion.
  /// Production alone or an unbound boolean is never generation-completion
  /// evidence.
  @_semantics("tarwin.context.any")
  public var completionComplete: Bool {
    isFinished && (usesAllContexts ? allContextsCompleted : completedVPIDCount + 1 == limit)
  }
}

/// CPU-local allocator for VMX virtual-processor identifiers.
///
/// The pool's creation contract is exact: either the logical CPU has never
/// used VPIDs, or machine composition has already completed covering INVVPID
/// there. Creating a fresh object on a CPU with unknown tagged
/// translations is not safe because a low identifier can collide with those
/// translations. Keeping one pool alive for the CPU avoids that ambiguity.
///
/// `limit` is the exclusive allocation bound: the default allocates
/// 1...65535, the architecturally useful nonzero sixteen-bit space. A smaller
/// limit is useful for machines or tests that deliberately cap identifiers.
/// Dense allocation is not a security boundary; correctness comes from the
/// owner/generation/invalidation proof.
public struct X64VPIDPool: Equatable, Sendable {
  public private(set) var generation: UInt64 = 1
  private var next: UInt32 = 1
  /// True after numeric wrap until composition supplies exact covering
  /// invalidation evidence. No lease is issued while this obligation exists.
  private var invalidationPending = false
  public let limit: UInt32
  /// Dense logical processor that owns this pool.
  public let owner: UInt64

  @_semantics("tarwin.context.any")
  public init?(limit: UInt32 = 65_536, processor: UInt64) {
    guard limit >= 2, limit <= 65_536, X64LogicalProcessor.valid(processor) else { return nil }
    self.limit = limit
    owner = processor
  }

  /// Whether the pool is waiting for covering invalidation evidence.
  @_semantics("tarwin.context.any")
  public var generationInvalidationPending: Bool { invalidationPending }

  /// Lease an identifier for a vCPU entering on this pool's CPU. `current`,
  /// `currentGeneration` and `currentOwner` are the assignment stored with
  /// that vCPU. Only a lease of this exact CPU pool in its current generation
  /// is reused. A first wrap does not consume an identifier or increment the
  /// generation: it publishes the invalidation requirement, and the lease is
  /// retried after `completeGenerationInvalidation` succeeds.
  @_semantics("tarwin.context.any")
  public mutating func assign(
    current: UInt16, currentGeneration: UInt64, currentOwner: UInt64
  ) -> X64VPIDAssignmentResult {
    if current != 0, UInt32(current) < limit,
      currentGeneration == generation, currentOwner == owner
    {
      return .assigned(X64VPIDAssignment(vpid: current, generation: generation, owner: owner))
    }
    guard !invalidationPending else { return .generationInvalidationRequired }
    if next >= limit {
      guard generation != UInt64.max else { return .generationsExhausted }
      invalidationPending = true
      return .generationInvalidationRequired
    }
    let value = next
    next += 1
    return .assigned(
      X64VPIDAssignment(vpid: UInt16(value), generation: generation, owner: owner))
  }

  /// The fixed plan needed for a pending generation transition. Nil means
  /// either no transition is pending or the machine has no uniform INVVPID
  /// extent that can cover the generation; the pool remains closed in both
  /// cases. Successful completion of every produced step is the input to
  /// `completeGenerationInvalidation`.
  @_semantics("tarwin.context.any")
  public func pendingInvalidationPlan(
    machine: X64ProcessorSetFeatures,
    la57: Bool
  ) -> X64VPIDPoolInvalidationPlan? {
    guard invalidationPending,
      let capabilities = machine.machineWideVPIDInvalidationCapabilities
    else { return nil }
    return pendingInvalidationPlan(capabilities: capabilities, la57: la57)
  }

  /// The same pending transition plan admitted against the exact CPU's
  /// decoded INVVPID capability word. This is the low-level form used when the
  /// composition is already executing on the pool's CPU.
  @_semantics("tarwin.context.any")
  public func pendingInvalidationPlan(
    capabilities: X64VPIDInvalidationCapabilities,
    la57: Bool
  ) -> X64VPIDPoolInvalidationPlan? {
    guard invalidationPending else { return nil }
    return X64VPIDPoolInvalidationPlan(
      capabilities: capabilities, la57: la57, limit: limit,
      owner: owner, generation: generation)
  }

  /// Consume exact covering INVVPID evidence for a pending generation
  /// transition. The plan must belong to this pool's CPU, current generation
  /// and numeric limit, and every step it produced must have reported success
  /// through `recordCompletion`. False means either no transition was pending
  /// or the evidence is incomplete or foreign; in both cases the numeric space
  /// remains closed. True advances the generation exactly once and reopens
  /// identifiers at one.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func completeGenerationInvalidation(
    plan: borrowing X64VPIDPoolInvalidationPlan
  ) -> Bool {
    guard invalidationPending,
      plan.completionComplete,
      plan.owner == owner,
      plan.generation == generation,
      plan.limit == limit,
      generation != UInt64.max
    else { return false }
    generation += 1
    next = 1
    invalidationPending = false
    return true
  }
}

/// One AMD SVM ASID lease produced by a CPU-local pool.
public struct X64SVMASIDAssignment: Equatable, Sendable {
  /// Nonzero VMCB ASID below the pool's architectural count.
  public let asid: UInt32
  /// Pool generation that allocated or retained the identifier.
  public let generation: UInt64
  /// Dense logical processor owning the pool.
  public let owner: UInt64
  /// Exact TLB_CONTROL operation the next VMRUN on this CPU must carry. This
  /// is `.allASIDs` while a generation-wrap flush remains unconsumed and
  /// `.none` otherwise; selective edit flushes are joined by composition in
  /// the lease-bound `X64SVMPendingTLBControl` state rather than overwritten.
  public let control: X64SVMTLBControlOperation
}

/// CPU-local allocator for AMD SVM address-space identifiers.
///
/// `count` is the machine-intersected CPUID ASID count and includes the
/// host-reserved zero ASID, so guests use `1 ..< count`. When numeric
/// allocation wraps, the pool increments its generation immediately but keeps
/// an all-ASIDs flush obligation. Every lease issued under that obligation
/// carries TLB_CONTROL all-ASIDs, so the first successful VMRUN on this CPU
/// retires every old-generation translation before guest execution. The
/// obligation is retained in the pool rather than in one vCPU: migration or
/// descheduling cannot lose it.
public struct X64SVMASIDPool: Equatable, Sendable {
  public private(set) var generation: UInt64 = 1
  private var next: UInt32 = 1
  private var flushPending = false
  /// Architectural ASID count, including reserved zero.
  public let count: UInt32
  /// Dense logical processor that owns this pool.
  public let owner: UInt64

  @_semantics("tarwin.context.any")
  public init?(count: UInt32, processor: UInt64) {
    guard count >= 2, X64LogicalProcessor.valid(processor) else { return nil }
    self.count = count
    self.owner = processor
  }

  /// Create a pool using the narrowest implemented ASID count of a uniform
  /// machine-wide SVM interface. Nil means that interface is absent or the
  /// processor namespace is invalid; no capacity is guessed from one CPU.
  @_semantics("tarwin.context.any")
  public init?(machine: X64ProcessorSetFeatures, processor: UInt64) {
    guard let count = machine.machineWideSVMASIDCount else { return nil }
    self.init(count: count, processor: processor)
  }

  /// Whether every lease currently carries the all-ASIDs generation-wrap
  /// flush obligation.
  @_semantics("tarwin.context.any")
  public var allASIDsFlushPending: Bool { flushPending }

  /// Lease an ASID for a vCPU entering on this pool's CPU. Only the exact
  /// current-generation lease of this CPU pool is reused. Numeric wrap starts
  /// a new generation and marks the all-ASIDs flush pending; nil means the
  /// generation counter itself is exhausted, which is terminal evidence rather
  /// than permission to wrap equality.
  @_semantics("tarwin.context.any")
  public mutating func assign(
    current: UInt32, currentGeneration: UInt64, currentOwner: UInt64
  ) -> X64SVMASIDAssignment? {
    if current != 0, current < count,
      currentGeneration == generation, currentOwner == owner
    {
      return X64SVMASIDAssignment(
        asid: current, generation: generation, owner: owner,
        control: flushPending ? .allASIDs : .none)
    }
    if next >= count {
      guard generation != UInt64.max else { return nil }
      generation += 1
      next = 1
      flushPending = true
    }
    let asid = next
    next += 1
    return X64SVMASIDAssignment(
      asid: asid, generation: generation, owner: owner,
      control: flushPending ? .allASIDs : .none)
  }

  /// Record that VMRUN on this CPU consumed the generation-wrap all-ASIDs
  /// flush. The entry evidence must carry that exact operation and provenance
  /// for a lease of this pool in the current generation. False means no flush
  /// was pending or the evidence belongs to another CPU, generation or merely
  /// broadened live-edit flush; composition must not use this as a way to
  /// clear uncertainty after a failed or unproven entry.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func flushConsumed(entry: X64SVMEntryTLBControl) -> Bool {
    guard flushPending,
      entry.operation == .allASIDs,
      entry.retiresGenerationWrap,
      entry.lease.owner == owner,
      entry.lease.generation == generation
    else { return false }
    flushPending = false
    return true
  }
}
