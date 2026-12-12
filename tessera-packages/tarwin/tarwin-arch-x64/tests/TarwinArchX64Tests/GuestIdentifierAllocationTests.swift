import Testing
import TarwinArchX64

@Test func vpidPoolAdmissionUsesArchitecturalLimitAndDenseProcessorNamespace() {
  #expect(X64VPIDPool(limit: 1, processor: 0) == nil)
  #expect(X64VPIDPool(limit: 65_537, processor: 0) == nil)
  #expect(X64VPIDPool(limit: 65_536, processor: X64LogicalProcessor.limit) == nil)
  #expect(X64VPIDPool(limit: 65_536, processor: X64LogicalProcessor.limit - 1) != nil)
}

@Test func vpidLeaseReusesOnlySamePoolGenerationAndOwner() {
  guard var pool = X64VPIDPool(limit: 4, processor: 2) else {
    Issue.record("vpid pool refused")
    return
  }
  guard case .assigned(let first) = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  else {
    Issue.record("first vpid lease refused")
    return
  }
  #expect(first.vpid == 1 && first.generation == 1 && first.owner == 2)

  guard case .assigned(let reused) = pool.assign(
    current: first.vpid, currentGeneration: first.generation, currentOwner: first.owner)
  else {
    Issue.record("same-pool vpid lease was not reused")
    return
  }
  #expect(reused == first)

  guard case .assigned(let migrated) = pool.assign(
    current: first.vpid, currentGeneration: first.generation, currentOwner: 1)
  else {
    Issue.record("migration replacement lease refused")
    return
  }
  #expect(migrated.vpid == 2 && migrated.generation == 1 && migrated.owner == 2)
}

@Test func vpidGenerationWrapClosesUntilExactCoveringCompletion() {
  guard var pool = X64VPIDPool(limit: 3, processor: 0) else {
    Issue.record("vpid pool refused")
    return
  }
  guard case .assigned(let first) = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    case .assigned(let second) = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  else {
    Issue.record("initial vpid leases refused")
    return
  }
  #expect(first.vpid == 1 && second.vpid == 2)

  let closed = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  #expect(closed == .generationInvalidationRequired && pool.generationInvalidationPending)
  let stillClosed = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  #expect(stillClosed == .generationInvalidationRequired && pool.generation == 1)

  let allCapabilities = X64VPIDInvalidationCapabilities(
    rawValue: X64VPIDInvalidationCapabilities.instructionBit
      | X64VPIDInvalidationCapabilities.allContextsBit)
  guard var allPlan = pool.pendingInvalidationPlan(capabilities: allCapabilities, la57: false)
  else {
    Issue.record("all-contexts generation invalidation plan refused")
    return
  }
  let allStep = allPlan.nextStep()
  let allFinishedStep = allPlan.nextStep()
  #expect(
    allPlan.usesAllContexts && allStep?.invalidation == .allContexts
      && allFinishedStep == nil && allPlan.isFinished)
  #expect(!allPlan.completionComplete)
  if let allStep {
    let failedAllCompletion = allPlan.recordCompletion(allStep, outcome: false)
    #expect(!failedAllCompletion)
    let allCompletion = allPlan.recordCompletion(allStep, outcome: true)
    #expect(allCompletion)
    #expect(allPlan.completionComplete)
  }

  let singleCapabilities = X64VPIDInvalidationCapabilities(
    rawValue: X64VPIDInvalidationCapabilities.instructionBit
      | X64VPIDInvalidationCapabilities.singleContextBit)
  guard var singlePlan = pool.pendingInvalidationPlan(capabilities: singleCapabilities, la57: false)
  else {
    Issue.record("single-context generation invalidation plan refused")
    return
  }
  let firstSingle = singlePlan.nextStep()
  let secondSingle = singlePlan.nextStep()
  let singleFinishedStep = singlePlan.nextStep()
  #expect(
    !singlePlan.usesAllContexts
      && firstSingle?.invalidation == .context(vpid: 1)
      && secondSingle?.invalidation == .context(vpid: 2)
      && singleFinishedStep == nil && singlePlan.isFinished)
  guard let firstStep = firstSingle, let secondStep = secondSingle else {
    Issue.record("single-context generation steps missing")
    return
  }
  // Completion is exact ordered evidence, not an unbound boolean. Out-of-
  // order or failed steps retire nothing, and producing every step is not
  // itself completion. A pinned record that has not completed is likewise
  // no evidence even when it names the correct first step.
  #expect(!singlePlan.completionComplete)
  let firstRecord = X64VPIDShootdownRecord(firstStep)
  let pendingRecordCompletion = singlePlan.recordCompletion(record: firstRecord)
  #expect(!pendingRecordCompletion)
  let outOfOrderCompletion = singlePlan.recordCompletion(secondStep, outcome: true)
  #expect(!outOfOrderCompletion)
  let failedFirstCompletion = singlePlan.recordCompletion(firstStep, outcome: false)
  #expect(!failedFirstCompletion)
  #expect(!singlePlan.completionComplete)
  let firstCompletion = singlePlan.recordCompletion(firstStep, outcome: true)
  #expect(firstCompletion)
  #expect(!singlePlan.completionComplete)
  let incompletePoolCompletion = pool.completeGenerationInvalidation(plan: singlePlan)
  #expect(!incompletePoolCompletion)
  let secondCompletion = singlePlan.recordCompletion(secondStep, outcome: true)
  #expect(secondCompletion)
  #expect(singlePlan.completionComplete)

  let noCoveringCapabilities = X64VPIDInvalidationCapabilities(
    rawValue: X64VPIDInvalidationCapabilities.instructionBit
      | X64VPIDInvalidationCapabilities.singleContextRetainingGlobalsBit)
  #expect(pool.pendingInvalidationPlan(capabilities: noCoveringCapabilities, la57: false) == nil)

  // A complete plan of another CPU pool covers that CPU's TLB, not this one.
  guard var foreignPool = X64VPIDPool(limit: 3, processor: 1),
    case .assigned = foreignPool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    case .assigned = foreignPool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    foreignPool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
      == .generationInvalidationRequired,
    var foreignPlan = foreignPool.pendingInvalidationPlan(
      capabilities: singleCapabilities, la57: false),
    let foreignFirst = foreignPlan.nextStep(),
    let foreignSecond = foreignPlan.nextStep()
  else {
    Issue.record("foreign vpid generation plan refused")
    return
  }
  let foreignFirstCompletion = foreignPlan.recordCompletion(foreignFirst, outcome: true)
  let foreignSecondCompletion = foreignPlan.recordCompletion(foreignSecond, outcome: true)
  #expect(foreignFirstCompletion && foreignSecondCompletion && foreignPlan.completionComplete)
  let foreignPoolCompletion = pool.completeGenerationInvalidation(plan: foreignPlan)
  #expect(!foreignPoolCompletion)
  #expect(pool.generationInvalidationPending)

  let completed = pool.completeGenerationInvalidation(plan: singlePlan)
  let repeatedCompletion = pool.completeGenerationInvalidation(plan: singlePlan)
  #expect(completed && !repeatedCompletion && pool.generation == 2)
  guard case .assigned(let renewed) = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  else {
    Issue.record("post-wrap vpid lease refused")
    return
  }
  #expect(renewed.vpid == 1 && renewed.generation == 2 && renewed.owner == 0)

  // The old generation's numerically identical lease is not freshness evidence.
  guard case .assigned(let replacement) = pool.assign(
    current: renewed.vpid, currentGeneration: 1, currentOwner: renewed.owner)
  else {
    Issue.record("old-generation replacement lease refused")
    return
  }
  #expect(replacement.vpid == 2 && replacement.generation == 2)
}

@Test func svmASIDPoolAdmissionUsesMachineCountAndDenseProcessorNamespace() {
  #expect(X64SVMASIDPool(count: 0, processor: 0) == nil)
  #expect(X64SVMASIDPool(count: 1, processor: 0) == nil)
  #expect(X64SVMASIDPool(count: 2, processor: X64LogicalProcessor.limit) == nil)
  #expect(X64SVMASIDPool(count: 2, processor: X64LogicalProcessor.limit - 1) != nil)
}

@Test func svmASIDLeaseReusesOnlySamePoolGenerationAndOwner() {
  guard var pool = X64SVMASIDPool(count: 4, processor: 2) else {
    Issue.record("asid pool refused")
    return
  }
  guard let first = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) else {
    Issue.record("first asid lease refused")
    return
  }
  #expect(
    first.asid == 1 && first.generation == 1 && first.owner == 2 && first.control == .none)

  guard let reused = pool.assign(
    current: first.asid, currentGeneration: first.generation, currentOwner: first.owner)
  else {
    Issue.record("same-pool asid lease was not reused")
    return
  }
  #expect(reused == first)

  guard let migrated = pool.assign(
    current: first.asid, currentGeneration: first.generation, currentOwner: 1)
  else {
    Issue.record("migration replacement lease refused")
    return
  }
  #expect(migrated.asid == 2 && migrated.generation == 1 && migrated.owner == 2)
}

@Test func svmASIDGenerationWrapCarriesFlushUntilVMRUNConsumesIt() {
  guard var pool = X64SVMASIDPool(count: 3, processor: 0) else {
    Issue.record("asid pool refused")
    return
  }
  guard let first = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    let second = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  else {
    Issue.record("initial asid leases refused")
    return
  }
  #expect(first.asid == 1 && second.asid == 2 && first.control == .none)

  guard let wrapped = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) else {
    Issue.record("generation-wrap asid lease refused")
    return
  }
  #expect(
    wrapped.asid == 1 && wrapped.generation == 2 && wrapped.owner == 0
      && wrapped.control == .allASIDs && pool.allASIDsFlushPending)

  // Reusing the new-generation lease still carries the obligation: the wrap
  // flush must survive descheduling of the first vCPU that happened to carry it.
  guard let reused = pool.assign(
    current: wrapped.asid, currentGeneration: wrapped.generation, currentOwner: wrapped.owner)
  else {
    Issue.record("pending-flush reuse lease refused")
    return
  }
  #expect(reused.control == .allASIDs)

  // A token of another CPU-local pool has the same architectural byte but is
  // not retirement evidence for this pool. Producing it through the pending
  // control path also proves the evidence cannot be fabricated apart from a
  // serialized lease.
  guard var foreignPool = X64SVMASIDPool(count: 2, processor: 1),
    foreignPool.assign(current: 0, currentGeneration: 0, currentOwner: 0) != nil,
    let foreignWrapped = foreignPool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    var foreignPending = X64SVMPendingTLBControl(assignment: foreignWrapped),
    let foreignEntry = foreignPending.arm()
  else {
    Issue.record("foreign generation-wrap control setup refused")
    return
  }
  let foreignFlushConsumed = pool.flushConsumed(entry: foreignEntry)
  #expect(!foreignFlushConsumed)
  #expect(pool.allASIDsFlushPending)

  guard var pending = X64SVMPendingTLBControl(assignment: reused),
    let entry = pending.arm()
  else {
    Issue.record("pending generation-wrap control refused")
    return
  }
  #expect(entry.lease.owner == pool.owner && entry.lease.generation == pool.generation)
  let consumed = pool.flushConsumed(entry: entry)
  #expect(consumed)
  let consumedAgain = pool.flushConsumed(entry: entry)
  #expect(!consumedAgain && !pool.allASIDsFlushPending)
  guard let clean = pool.assign(
    current: wrapped.asid, currentGeneration: wrapped.generation, currentOwner: wrapped.owner)
  else {
    Issue.record("post-flush reuse lease refused")
    return
  }
  #expect(clean.control == .none)
}

@Test func svmASIDOldGenerationNeverReusesANumericallyEqualASID() {
  guard var pool = X64SVMASIDPool(count: 3, processor: 0) else {
    Issue.record("asid pool refused")
    return
  }
  guard let old = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) != nil,
    let wrapped = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  else {
    Issue.record("asid generation setup refused")
    return
  }
  #expect(old.asid == wrapped.asid && old.generation == 1 && wrapped.generation == 2)
  guard let replacement = pool.assign(
    current: old.asid, currentGeneration: old.generation, currentOwner: old.owner)
  else {
    Issue.record("old-generation replacement lease refused")
    return
  }
  #expect(replacement.asid == 2 && replacement.generation == 2 && replacement.control == .allASIDs)
}
