import TarwinTaskCore
import Testing

private func realtimeTransactionPolicy(realtimePpb: UInt64 = .max) -> JobPolicy {
  JobPolicy(
    memoryLimit: 1_000_000, jetsamBand: 3, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000, ioCeiling: 5,
    maximumProcesses: 8, maximumThreadsPerProcess: 4, maximumHandlesPerProcess: 8,
    entitlementCeiling: .max, killOnClose: false, realtimeLimitPpb: realtimePpb)!
}

private func withRealtimeTransactionJobTable(_ body: (inout JobTable) throws -> Void) throws {
  var storage = [JobSlot](repeating: JobSlot(), count: 16)
  try storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    try body(&table)
  }
}

private func makeRealtimeTransactionTree(_ table: inout JobTable) {
  let rootCreated = table.createRoot(id: 1, policy: realtimeTransactionPolicy(realtimePpb: 500_000_000))
  let childCreated = table.createJob(parent: 1, id: 2, policy: realtimeTransactionPolicy(realtimePpb: 300_000_000))
  let siblingCreated = table.createJob(parent: 1, id: 3, policy: realtimeTransactionPolicy(realtimePpb: 300_000_000))
  #expect(rootCreated)
  #expect(childCreated)
  #expect(siblingCreated)
}

@Test func realtimeAdmissionTermsExcludeTheReplacementAndUseTightestRemainingRoom() throws {
  try withRealtimeTransactionJobTable { table in
    makeRealtimeTransactionTree(&table)

    #expect(
      table.realtimeAdmissionTerms(in: 2)
        == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: 300_000_000))
    let initialReplacement = table.replaceRealtimeReservation(in: 2, old: 0, with: 200_000_000)
    #expect(initialReplacement)
    #expect(table.realtimeUsedPpb(for: 1) == 200_000_000)
    #expect(table.realtimeUsedPpb(for: 2) == 200_000_000)

    // Ordinary admission measures the 100M-parts-per-billion room left under the
    // child cap. Replacing the existing 200M charge excludes it first, so the
    // child again has its full 300M cap available even though the root still
    // accounts the charge while the exchange is being validated.
    #expect(
      table.realtimeAdmissionTerms(in: 2)
        == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: 100_000_000))
    #expect(
      table.realtimeAdmissionTerms(in: 2, replacing: 200_000_000)
        == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: 300_000_000))
    #expect(table.realtimeAdmissionTerms(in: 2, replacing: 200_000_001) == nil)
    #expect(table.realtimeAdmissionTerms(in: 99) == nil)

    let siblingReplacement = table.replaceRealtimeReservation(in: 3, old: 0, with: 300_000_000)
    #expect(siblingReplacement)
    #expect(table.realtimeUsedPpb(for: 1) == 500_000_000)
    // The child itself has 100M of local room, but the root's aggregate is
    // full, so both descendants expose zero admission room.
    #expect(
      table.realtimeAdmissionTerms(in: 2)
        == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: 0))
    #expect(
      table.realtimeAdmissionTerms(in: 3)
        == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: 0))
    // Exact replacement evidence on the child still excludes only the child's
    // own charge; the sibling's root charge continues to constrain it.
    #expect(
      table.realtimeAdmissionTerms(in: 2, replacing: 200_000_000)
        == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: 200_000_000))
  }
}

@Test func realtimeTransactionInvokesSchedulerMutationOnceAndCommitsOnlyWithIt() throws {
  try withRealtimeTransactionJobTable { table in
    makeRealtimeTransactionTree(&table)
    var mutations = 0

    let uncommitted = table.transactRealtimeReservation(in: 2, old: 0, with: 100_000_000) {
      mutations += 1
      return (result: 17, commit: false)
    }
    #expect(uncommitted == 17)
    #expect(mutations == 1)
    #expect(table.realtimeUsedPpb(for: 1) == 0)
    #expect(table.realtimeUsedPpb(for: 2) == 0)

    let overCap = table.transactRealtimeReservation(in: 2, old: 0, with: 300_000_001) {
      mutations += 1
      return (result: 18, commit: true)
    }
    #expect(overCap == nil)
    #expect(mutations == 1)
    #expect(table.realtimeUsedPpb(for: 2) == 0)

    let admitted = table.transactRealtimeReservation(in: 2, old: 0, with: 100_000_000) {
      mutations += 1
      return (result: 19, commit: true)
    }
    #expect(admitted == 19)
    #expect(mutations == 2)
    #expect(table.realtimeUsedPpb(for: 1) == 100_000_000)
    #expect(table.realtimeUsedPpb(for: 2) == 100_000_000)

    let replaced = table.transactRealtimeReservation(
      in: 2, old: 100_000_000, with: 250_000_000
    ) {
      mutations += 1
      return (result: 20, commit: true)
    }
    #expect(replaced == 20)
    #expect(mutations == 3)
    #expect(table.realtimeUsedPpb(for: 1) == 250_000_000)
    #expect(table.realtimeUsedPpb(for: 2) == 250_000_000)

    let impossibleOld = table.transactRealtimeReservation(
      in: 2, old: 250_000_001, with: 0
    ) {
      mutations += 1
      return (result: 21, commit: true)
    }
    #expect(impossibleOld == nil)
    #expect(mutations == 3)
    #expect(table.realtimeUsedPpb(for: 2) == 250_000_000)

    let released = table.transactRealtimeReservation(in: 2, old: 250_000_000, with: 0) {
      mutations += 1
      return (result: 22, commit: true)
    }
    #expect(released == 22)
    #expect(mutations == 4)
    #expect(table.realtimeUsedPpb(for: 1) == 0)
    #expect(table.realtimeUsedPpb(for: 2) == 0)
  }
}

@Test func realtimeTransactionValidationPreservesTerminalAndTightenedCeilingEdges() throws {
  try withRealtimeTransactionJobTable { table in
    makeRealtimeTransactionTree(&table)
    let terminalReservation = table.replaceRealtimeReservation(in: 2, old: 0, with: 100_000_000)
    let killTransition = table.kill(2)
    #expect(terminalReservation)
    #expect(killTransition == .changed)

    var mutations = 0
    let terminalGrowthAllowed = table.canReplaceRealtimeReservation(
      in: 2, old: 100_000_000, with: 150_000_000)
    let terminalShrinkAllowed = table.canReplaceRealtimeReservation(
      in: 2, old: 100_000_000, with: 50_000_000)
    let terminalReleaseAllowed = table.canReplaceRealtimeReservation(
      in: 2, old: 100_000_000, with: 0)
    #expect(!terminalGrowthAllowed)
    #expect(terminalShrinkAllowed)
    #expect(terminalReleaseAllowed)
    let terminalShrink = table.replaceRealtimeReservation(in: 2, old: 100_000_000, with: 50_000_000)
    #expect(terminalShrink)
    #expect(table.realtimeUsedPpb(for: 2) == 50_000_000)

    let refusedGrowth = table.transactRealtimeReservation(
      in: 2, old: 50_000_000, with: 75_000_000
    ) {
      mutations += 1
      return (result: true, commit: true)
    }
    #expect(refusedGrowth == nil)
    #expect(mutations == 0)
    #expect(table.realtimeUsedPpb(for: 2) == 50_000_000)

    // Tightening beneath current use is valid policy but leaves no admission
    // room. It does not rewrite accounting or make exact release impossible.
    let tightened = realtimeTransactionPolicy(realtimePpb: 25_000_000)
    let tightening = table.tightenPolicy(of: 2, to: tightened)
    #expect(tightening == .tightened)
    #expect(
      table.realtimeAdmissionTerms(in: 2)
        == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: 0))
    let tightenedReleaseAllowed = table.canReplaceRealtimeReservation(
      in: 2, old: 50_000_000, with: 0)
    #expect(tightenedReleaseAllowed)
    let terminalRelease = table.replaceRealtimeReservation(in: 2, old: 50_000_000, with: 0)
    #expect(terminalRelease)
    #expect(table.realtimeUsedPpb(for: 1) == 0)
    #expect(table.realtimeUsedPpb(for: 2) == 0)

    // Zero-to-zero is exact no-op evidence for a live job, but remains exact
    // evidence: a missing job cannot use it as an existence oracle bypass.
    let zeroNoop = table.replaceRealtimeReservation(in: 3, old: 0, with: 0)
    #expect(zeroNoop)
    let missingZeroNoop = table.replaceRealtimeReservation(in: 99, old: 0, with: 0)
    let oversizedReservation = table.replaceRealtimeReservation(in: 3, old: 0, with: 1_000_000_001)
    #expect(!missingZeroNoop)
    #expect(!oversizedReservation)
  }
}

@Test func realtimeAggregateTeardownReleaseIsNotLimitedToOneReservation() throws {
  try withRealtimeTransactionJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: realtimeTransactionPolicy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: realtimeTransactionPolicy())
    #expect(rootCreated)
    #expect(childCreated)

    let firstCore = table.reserveRealtime(in: 2, request: 1_000_000_000)
    let secondCore = table.reserveRealtime(in: 2, request: 1_000_000_000)
    #expect(firstCore)
    #expect(secondCore)
    #expect(table.realtimeUsedPpb(for: 1) == 2_000_000_000)
    #expect(table.realtimeUsedPpb(for: 2) == 2_000_000_000)

    // Ending two whole-core generations in one lifecycle sweep releases their
    // aggregate charge. The single-reservation transaction bound must not be
    // reused for this aggregate teardown debit.
    let aggregateRelease = table.releaseRealtime(in: 2, request: 2_000_000_000)
    #expect(aggregateRelease)
    #expect(table.realtimeUsedPpb(for: 1) == 0)
    #expect(table.realtimeUsedPpb(for: 2) == 0)
  }
}
