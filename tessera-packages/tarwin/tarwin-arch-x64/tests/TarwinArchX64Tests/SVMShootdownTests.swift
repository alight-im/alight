import TarwinArchX64
import Testing

@Test func x64SVMTLBControlOperationsAreExactEncodings() {
  #expect(X64SVMTLBControlOperation.none.rawValue == 0)
  #expect(X64SVMTLBControlOperation.allASIDs.rawValue == 1)
  #expect(X64SVMTLBControlOperation.currentASID.rawValue == 3)
  #expect(X64SVMTLBControlOperation.currentASIDNonGlobal.rawValue == 7)
  for value in UInt8(0)...UInt8(8) {
    let expected: X64SVMTLBControlOperation? =
      switch value {
      case 0: X64SVMTLBControlOperation.none
      case 1: .allASIDs
      case 3: .currentASID
      case 7: .currentASIDNonGlobal
      default: nil
      }
    #expect(x64SVMTLBControlOperation(value) == expected)
  }
}

@Test func x64SVMTLBFlushEvidenceIsTheArchitecturalCPUIDBit() {
  #expect(X64SVMTLBFlushCapabilities.flushByASIDBit == UInt64(1) << 6)
  #expect(!X64SVMTLBFlushCapabilities(featuresEDX: ~(UInt64(1) << 6)).flushByASID)
  #expect(X64SVMTLBFlushCapabilities(featuresEDX: UInt64(1) << 6).flushByASID)
}

@Test func x64SVMTLBFlushAdmissionBroadensOnlyWithoutSelectiveEvidence() {
  let selective = X64SVMTLBFlushCapabilities(featuresEDX: UInt64(1) << 6)
  #expect(x64SVMTLBFlush(.currentASID, capabilities: selective) == .currentASID)
  #expect(
    x64SVMTLBFlush(.currentASIDNonGlobal, capabilities: selective)
      == .currentASIDNonGlobal)
  #expect(x64SVMTLBFlush(.allASIDs, capabilities: selective) == .allASIDs)

  let broadOnly = X64SVMTLBFlushCapabilities(featuresEDX: 0)
  for request in [X64SVMTLBFlushRequest.currentASID, .currentASIDNonGlobal] {
    let admitted = x64SVMTLBFlush(request, capabilities: broadOnly)
    #expect(admitted == .fallbackAllASIDs)
    #expect(admitted.operation == .allASIDs)
    #expect(admitted.control == 1)
  }
  #expect(x64SVMTLBFlush(.allASIDs, capabilities: broadOnly).control == 1)
  #expect(x64SVMTLBFlush(.currentASID, capabilities: selective).control == 3)
  #expect(x64SVMTLBFlush(.currentASIDNonGlobal, capabilities: selective).control == 7)
}

@Test func x64SVMTLBControlJoinKeepsTheBroadestObligation() {
  for operation in [
    X64SVMTLBControlOperation.none, .allASIDs, .currentASID, .currentASIDNonGlobal,
  ] {
    #expect(x64SVMTLBControlJoin(.none, operation) == operation)
    #expect(x64SVMTLBControlJoin(operation, .none) == operation)
    #expect(x64SVMTLBControlJoin(.allASIDs, operation) == .allASIDs)
    #expect(x64SVMTLBControlJoin(operation, .allASIDs) == .allASIDs)
  }
  #expect(x64SVMTLBControlJoin(.currentASID, .currentASIDNonGlobal) == .currentASID)
  #expect(x64SVMTLBControlJoin(.currentASIDNonGlobal, .currentASID) == .currentASID)
  #expect(
    x64SVMTLBControlJoin(.currentASIDNonGlobal, .currentASIDNonGlobal)
      == .currentASIDNonGlobal)

  #expect(x64SVMTLBControlJoin(UInt8(0), UInt8(7)) == 7)
  #expect(x64SVMTLBControlJoin(UInt8(1), UInt8(7)) == 1)
  #expect(x64SVMTLBControlJoin(UInt8(3), UInt8(7)) == 3)
  for malformed in [UInt8(2), 4, 5, 6, 8, 0xff] {
    #expect(x64SVMTLBControlJoin(malformed, 1) == nil)
    #expect(x64SVMTLBControlJoin(1, malformed) == nil)
  }
}

@Test func svmPendingTLBControlArmsAndConsumesTheExactLeaseControlOnce() {
  guard var pool = X64SVMASIDPool(count: 4, processor: 0),
    let assignment = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    var pending = X64SVMPendingTLBControl(assignment: assignment)
  else {
    Issue.record("asid pending-control setup refused")
    return
  }

  #expect(pending.operation == .none)
  #expect(!pending.generationWrapPending)
  #expect(!pending.armed)
  #expect(pending.matches(assignment: assignment))
  #expect(pending.coversAssignmentObligations(assignment))

  guard var foreignPool = X64SVMASIDPool(count: 4, processor: 1),
    let foreign = foreignPool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    var foreignPending = X64SVMPendingTLBControl(assignment: foreign),
    let foreignEntry = foreignPending.arm()
  else {
    Issue.record("foreign asid lease refused")
    return
  }
  #expect(!pending.matches(assignment: foreign))
  #expect(!pending.coversAssignmentObligations(foreign))

  guard let entry = pending.arm() else {
    Issue.record("pending control did not arm")
    return
  }
  #expect(entry.operation == .none)
  #expect(entry.control == 0)
  #expect(!entry.retiresGenerationWrap)
  #expect(pending.armed)
  let secondArm = pending.arm()
  #expect(secondArm == nil)
  let consumedForeign = pending.consume(foreignEntry)
  #expect(!consumedForeign)
  #expect(pending.armed)
  let consumed = pending.consume(entry)
  #expect(consumed)
  #expect(!pending.armed)
  #expect(pending.operation == .none)
  // The one-shot architectural consumption is never retired twice.
  let consumedAgain = pending.consume(entry)
  #expect(!consumedAgain)
}

@Test func svmPendingTLBControlKeepsGenerationWrapProvenance() {
  guard var pool = X64SVMASIDPool(count: 2, processor: 0),
    pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) != nil,
    let wrapped = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    var pending = X64SVMPendingTLBControl(assignment: wrapped)
  else {
    Issue.record("generation-wrap pending-control setup refused")
    return
  }
  #expect(wrapped.control == .allASIDs)
  #expect(pending.operation == .allASIDs)
  #expect(pending.generationWrapPending)
  #expect(pending.coversAssignmentObligations(wrapped))

  guard let entry = pending.arm() else {
    Issue.record("generation-wrap control did not arm")
    return
  }
  #expect(entry.control == X64SVMTLBControlOperation.allASIDs.rawValue)
  #expect(entry.retiresGenerationWrap)

  // A foreign pool's generation token cannot change either half of this
  // serialized consumption state, even though its architectural byte matches.
  guard var foreignPool = X64SVMASIDPool(count: 2, processor: 1),
    foreignPool.assign(current: 0, currentGeneration: 0, currentOwner: 0) != nil,
    let foreignWrapped = foreignPool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    var foreignPending = X64SVMPendingTLBControl(assignment: foreignWrapped),
    let foreignEntry = foreignPending.arm()
  else {
    Issue.record("foreign generation token setup refused")
    return
  }
  let foreignConsumed = pending.consume(foreignEntry, pool: &pool)
  #expect(!foreignConsumed)
  #expect(pending.armed)
  #expect(pool.allASIDsFlushPending)

  let consumed = pending.consume(entry, pool: &pool)
  #expect(consumed)
  #expect(!pending.generationWrapPending)
  #expect(pending.operation == .none)
  #expect(!pool.allASIDsFlushPending)
  // After the VMRUN consumption the old assignment's all-ASIDs obligation is
  // no longer pending evidence in this lease state.
  #expect(!pending.coversAssignmentObligations(wrapped))
}

@Test func svmPendingTLBControlJoinsOnlyTheSameLeaseBeforeArming() {
  guard var pool = X64SVMASIDPool(count: 4, processor: 0),
    let assignment = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    var pending = X64SVMPendingTLBControl(assignment: assignment),
    let flush = X64SVMLiveEditFlush(context: pending.lease, flush: .currentASID)
  else {
    Issue.record("live-edit pending-control setup refused")
    return
  }

  guard var foreignPool = X64SVMASIDPool(count: 4, processor: 1),
    let foreignAssignment = foreignPool.assign(
      current: 0, currentGeneration: 0, currentOwner: 0),
    let foreignLease = X64SVMLiveEditContext(assignment: foreignAssignment),
    let foreignFlush = X64SVMLiveEditFlush(context: foreignLease, flush: .currentASID)
  else {
    Issue.record("foreign live-edit setup refused")
    return
  }
  let foreignJoin = pending.joinLiveEdit(foreignFlush)
  #expect(foreignJoin == .leaseMismatch)
  #expect(pending.operation == .none)

  let firstJoin = pending.joinLiveEdit(flush)
  #expect(firstJoin == .joined)
  #expect(pending.operation == .currentASID)
  #expect(!pending.generationWrapPending)

  guard let firstArm = pending.arm() else {
    Issue.record("live-edit control did not arm")
    return
  }
  #expect(firstArm.control == X64SVMTLBControlOperation.currentASID.rawValue)
  #expect(!firstArm.retiresGenerationWrap)
  // Once the architectural field write is atomic with entry, later edits
  // must be ordered behind it rather than racing the write.
  let armedJoin = pending.joinLiveEdit(flush)
  #expect(armedJoin == .armed)
  let disarmed = pending.disarm()
  #expect(disarmed)
  let rejoined = pending.joinLiveEdit(flush)
  #expect(rejoined == .joined)
  guard let secondArm = pending.arm() else {
    Issue.record("live-edit control did not rearm")
    return
  }
  let consumed = pending.consume(secondArm)
  #expect(consumed)
  #expect(pending.operation == .none)
  #expect(!pending.armed)
}

@Test func svmPendingTLBControlDoesNotTurnFallbackIntoGenerationEvidence() {
  guard var pool = X64SVMASIDPool(count: 4, processor: 0),
    let assignment = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    var pending = X64SVMPendingTLBControl(assignment: assignment),
    let fallback = X64SVMLiveEditFlush(context: pending.lease, flush: .fallbackAllASIDs)
  else {
    Issue.record("fallback pending-control setup refused")
    return
  }

  let joined = pending.joinLiveEdit(fallback)
  #expect(joined == .joined)
  #expect(pending.operation == .allASIDs)
  #expect(!pending.generationWrapPending)
  // The same lease's empty assignment obligation is architecturally covered
  // by the broader fallback flush.
  #expect(pending.coversAssignmentObligations(assignment))
  guard let entry = pending.arm() else {
    Issue.record("fallback control did not arm")
    return
  }
  // The architectural byte is the broad flush, but its provenance is only a
  // conservative live-edit widening. It must never clear the identifier
  // pool's separate generation-wrap obligation.
  #expect(entry.control == X64SVMTLBControlOperation.allASIDs.rawValue)
  #expect(!entry.retiresGenerationWrap)
  let consumed = pending.consume(entry)
  #expect(consumed)
}
