import TarwinMM
import Testing

private struct VictimOracle {
  var active = false
  var band: UInt8 = 0
  var bytes: UInt64 = 0
}

private func oracleVictim(_ oracle: [VictimOracle]) -> (koid: UInt64, band: UInt8, bytes: UInt64)? {
  var best: (koid: UInt64, band: UInt8, bytes: UInt64)?
  for i in oracle.indices where oracle[i].active {
    let next = (koid: UInt64(i + 1), band: oracle[i].band, bytes: oracle[i].bytes)
    guard let current = best else {
      best = next
      continue
    }
    if next.band < current.band
      || (next.band == current.band
        && (next.bytes > current.bytes
          || (next.bytes == current.bytes && next.koid < current.koid)))
    {
      best = next
    }
  }
  return best
}

private func expectVictim(
  _ actual: PressureCandidate?, _ expected: (koid: UInt64, band: UInt8, bytes: UInt64)?
) -> Bool {
  guard let expected else { return actual == nil }
  guard let actual else { return false }
  return actual.koid == expected.koid && actual.band == expected.band
    && actual.bytes == expected.bytes
}

@Test func pressureVictimIndexOrdersBandsFootprintsAndTokens() {
  var storage = [PressureVictimSlot](repeating: PressureVictimSlot(), count: 8)
  storage.withUnsafeMutableBufferPointer { slots in
    var index = PressureVictimIndex(slots: slots)
    let zeroKoid = index.insert(koid: 0, band: 0, bytes: 1)
    let systemCritical = index.insert(koid: 9, band: 6, bytes: 1)
    let emptyVictim = index.victimWithEvidence()
    #expect(zeroKoid == nil)
    #expect(systemCritical == nil)
    #expect(emptyVictim == nil)

    guard let foreground = index.insert(koid: 11, band: 5, bytes: 900),
      let cachedSmall = index.insert(koid: 12, band: 0, bytes: 300),
      let cachedLargeHighKoid = index.insert(koid: 30, band: 0, bytes: 700),
      let cachedLargeLowKoid = index.insert(koid: 20, band: 0, bytes: 700)
    else {
      Issue.record("initial victim candidates were not admitted")
      return
    }

    // Band wins before footprint, equal footprints choose the lower koid, and
    // system-critical band 6 was never representable in the index.
    var victim = index.victimWithEvidence()
    #expect(victim?.koid == 20 && victim?.band == 0 && victim?.bytes == 700)
    #expect(index.lastVictimProbes < 16)

    var orderedKoids: [UInt64] = []
    let presented = index.visitPressureOrder { candidate in
      orderedKoids.append(candidate.koid)
      return true
    }
    #expect(presented == 4)
    #expect(orderedKoids == [20, 30, 12, 11])
    var earlyStopKoids: [UInt64] = []
    let stoppedAt = index.visitPressureOrder { candidate in
      earlyStopKoids.append(candidate.koid)
      return false
    }
    #expect(stoppedAt == 1)
    #expect(earlyStopKoids == [20])

    let duplicate = index.insert(koid: 20, band: 1, bytes: 1)
    #expect(duplicate == nil)

    let foregroundUpdated = index.update(foreground, band: 0, bytes: 800)
    #expect(foregroundUpdated)
    victim = index.victimWithEvidence()
    #expect(victim?.koid == 11 && victim?.bytes == 800)
    let criticalUpdate = index.update(cachedSmall, band: 6, bytes: 1)
    #expect(criticalUpdate == false)

    let removed = index.remove(cachedLargeLowKoid)
    #expect(removed?.koid == 20 && removed?.bytes == 700)
    victim = index.victimWithEvidence()
    #expect(victim?.koid == 11 && victim?.bytes == 800)

    // Slot reuse advances generation evidence, so the removed token can never
    // mutate or remove the replacement candidate that reuses its fixed slot.
    guard let replacement = index.insert(koid: 40, band: 0, bytes: 100)
    else {
      Issue.record("replacement candidate was not admitted")
      return
    }
    #expect(replacement.slot == cachedLargeLowKoid.slot)
    let staleUpdate = index.update(cachedLargeLowKoid, band: 0, bytes: 9999)
    let staleRemove = index.remove(cachedLargeLowKoid)
    #expect(!staleUpdate)
    #expect(staleRemove == nil)
    victim = index.victimWithEvidence()
    #expect(victim?.koid == 11 && victim?.bytes == 800)

    let removedHighKoid = index.remove(cachedLargeHighKoid)
    let removedForeground = index.remove(foreground)
    let removedSmall = index.remove(cachedSmall)
    let removedReplacement = index.remove(replacement)
    let finalVictim = index.victimWithEvidence()
    #expect(removedHighKoid?.koid == 30)
    #expect(removedForeground?.koid == 11)
    #expect(removedSmall?.koid == 12)
    #expect(removedReplacement?.koid == 40)
    #expect(index.liveCount() == 0)
    #expect(finalVictim == nil)
  }
}


@Test func pressureVictimIndexReadsAndRemovesTheLargestCandidateOfOneBand() {
  var storage = [PressureVictimSlot](repeating: PressureVictimSlot(), count: 8)
  storage.withUnsafeMutableBufferPointer { slots in
    var index = PressureVictimIndex(slots: slots)
    #expect(index.insert(koid: 10, band: 0, bytes: 650) != nil)
    #expect(index.insert(koid: 11, band: 0, bytes: 100) != nil)
    #expect(index.insert(koid: 30, band: 4, bytes: 900) != nil)
    #expect(index.insert(koid: 20, band: 4, bytes: 900) != nil)
    #expect(index.insert(koid: 31, band: 4, bytes: 100) != nil)

    // Inside one band the tree's right spine is largest footprint, with the
    // lowest koid winning an exact footprint tie. Another band's occupants
    // are neither reported nor consumed.
    #expect(index.largest(in: 0)?.koid == 10)
    #expect(index.largest(in: 4)?.koid == 20)
    #expect(index.largest(in: 1) == nil)
    #expect(index.largest(in: 6) == nil)
    #expect(index.removeLargest(in: 4)?.koid == 20)
    #expect(index.largest(in: 4)?.koid == 30)
    #expect(index.largest(in: 0)?.koid == 10)
    #expect(index.removeLargest(in: 1) == nil)
    #expect(index.liveCount() == 4)
    #expect(index.victim()?.koid == 10)
  }
}


@Test func pressureCompositionSignalsLimitsAndJetsamsExactly() {
  var storage = [PressureVictimSlot](repeating: PressureVictimSlot(), count: 8)
  storage.withUnsafeMutableBufferPointer { slots in
    var index = PressureVictimIndex(slots: slots)
    guard index.insert(koid: 11, band: 5, bytes: 900) != nil,
      index.insert(koid: 12, band: 0, bytes: 300) != nil,
      index.insert(koid: 30, band: 0, bytes: 700) != nil,
      index.insert(koid: 20, band: 0, bytes: 700) != nil
    else {
      Issue.record("victim candidates")
      return
    }

    var delivered: [(UInt64, MemoryPressureLevel)] = []
    let report = signalMemoryPressure(level: .critical, victims: index) { koid, level in
      delivered.append((koid, level))
      return true
    }
    #expect(report.completed)
    #expect(report.presented == 4)
    #expect(delivered.map { $0.0 } == [20, 30, 12, 11])
    #expect(delivered.allSatisfy { $0.1 == .critical })

    var failureDeliveries: [UInt64] = []
    let failed = signalMemoryPressure(level: .warning, victims: index) { koid, _ in
      failureDeliveries.append(koid)
      return koid != 20
    }
    #expect(!failed.completed)
    #expect(failed.firstFailure == 20)
    #expect(failed.presented == 1)
    #expect(failureDeliveries == [20])

    var eventStorage = [JetsamEvent](repeating: JetsamEvent(), count: 2)
    eventStorage.withUnsafeMutableBufferPointer { eventBuffer in
      var events = JetsamEventLedger(entries: eventBuffer)
      var terminated: [UInt64] = []
      let first = criticalPressureAction(
        freeMemory: 128, criticalThreshold: 128,
        victims: &index, events: &events
      ) { candidate in
        terminated.append(candidate.koid)
        return true
      }
      #expect(first == .terminated(koid: 20, serial: 1))
      #expect(terminated == [20])
      #expect(index.liveCount() == 3)
      #expect(events.event(1)?.koid == 20)
      #expect(events.event(1)?.reason == .memoryPressure)
      #expect(index.victim()?.koid == 30)

      // A victim already terminated for another reason is consumed without a
      // fabricated jetsam event; the next selection moves to the next victim.
      let alreadyGone = criticalPressureAction(
        freeMemory: 0, criticalThreshold: 1,
        victims: &index, events: &events
      ) { _ in false }
      #expect(alreadyGone == .terminationDidNotApply(30))
      #expect(events.count() == 1)
      #expect(index.liveCount() == 2)
      #expect(index.victim()?.koid == 12)
    }
  }
}

@Test func footprintLimitAndPressureServiceBoundariesFailClosed() {
  var eventStorage = [JetsamEvent](repeating: JetsamEvent(), count: 1)
  eventStorage.withUnsafeMutableBufferPointer { eventBuffer in
    var events = JetsamEventLedger(entries: eventBuffer)
    let candidate = PressureCandidate(koid: 77, band: 3, bytes: 4097)
    var terminated: [UInt64] = []
    let over = enforceFootprintLimit(
      candidate, limit: 4096, events: &events
    ) { victim in
      terminated.append(victim.koid)
      return true
    }
    #expect(over == .terminated(koid: 77, serial: 1))
    #expect(terminated == [77])
    #expect(events.event(1)?.reason == .footprintLimit)

    let atLimit = enforceFootprintLimit(
      PressureCandidate(koid: 78, band: 3, bytes: 4096), limit: 4096,
      events: &events
    ) { _ in
      Issue.record("at-limit process was terminated")
      return true
    }
    #expect(atLimit == .withinLimit)
    let systemCritical = enforceFootprintLimit(
      PressureCandidate(koid: 79, band: 6, bytes: UInt64.max), limit: 4096,
      events: &events
    ) { _ in
      Issue.record("system-critical process was terminated")
      return true
    }
    #expect(systemCritical == .withinLimit)

    var fullLedgerTerminations = 0
    let ledgerFull = enforceFootprintLimit(
      candidate, limit: 4096, events: &events
    ) { _ in
      fullLedgerTerminations += 1
      return true
    }
    #expect(ledgerFull == .eventRecordingFailed(77))
    // Event evidence is preflighted: an unrecordable jetsam never becomes a
    // process termination without the event §13.10 requires.
    #expect(fullLedgerTerminations == 0)
  }

  var storage = [PressureVictimSlot](repeating: PressureVictimSlot(), count: 2)
  storage.withUnsafeMutableBufferPointer { slots in
    var index = PressureVictimIndex(slots: slots)
    #expect(index.insert(koid: 88, band: 0, bytes: 100) != nil)
    var oneEvent = [JetsamEvent](repeating: JetsamEvent(), count: 1)
    oneEvent.withUnsafeMutableBufferPointer { eventBuffer in
      var events = JetsamEventLedger(entries: eventBuffer)
      var reclaimCalls = 0
      let unavailable = memoryPressureServiceStep(
        freeMemory: 0, criticalThreshold: 1,
        victims: &index, events: &events,
        reclaim: {
          reclaimCalls += 1
          return nil
        },
        terminate: { _ in
          Issue.record("missing reclamation ownership escalated to jetsam")
          return true
        })
      #expect(unavailable == .reclamationUnavailable)
      #expect(reclaimCalls == 1)
      #expect(index.liveCount() == 1)

      let progress = memoryPressureServiceStep(
        freeMemory: 0, criticalThreshold: 1,
        victims: &index, events: &events,
        reclaim: { .compress },
        terminate: { _ in false })
      #expect(progress == .reclaimed(.compress))
      #expect(index.liveCount() == 1)

      let exhausted = memoryPressureServiceStep(
        freeMemory: 0, criticalThreshold: 1,
        victims: &index, events: &events,
        reclaim: { .exhausted },
        terminate: { _ in true })
      #expect(exhausted == .jetsam(.terminated(koid: 88, serial: 1)))
      #expect(index.liveCount() == 0)

      // Once the only event slot is full, critical pressure neither terminates
      // the next victim nor consumes it. The victim remains available after the
      // caller supplies event evidence capacity.
      #expect(index.insert(koid: 89, band: 0, bytes: 100) != nil)
      var unrecordableTerminations = 0
      let unrecordable = memoryPressureServiceStep(
        freeMemory: 0, criticalThreshold: 1,
        victims: &index, events: &events,
        reclaim: { .exhausted },
        terminate: { _ in
          unrecordableTerminations += 1
          return true
        })
      #expect(unrecordable == .jetsam(.eventRecordingFailed(89)))
      #expect(unrecordableTerminations == 0)
      #expect(index.liveCount() == 1)
      #expect(index.removeVictim()?.koid == 89)

      let panic = memoryPressureServiceStep(
        freeMemory: 0, criticalThreshold: 1,
        victims: &index, events: &events,
        reclaim: { .exhausted },
        terminate: { _ in true })
      #expect(panic == .jetsam(.panicMisconfigured))
    }
  }
}

@Test func pressureVictimIndexMatchesOracleThroughRandomizedLifecycleAtScale() {
  let capacity = 1024
  var storage = [PressureVictimSlot](repeating: PressureVictimSlot(), count: capacity)
  storage.withUnsafeMutableBufferPointer { slots in
    var index = PressureVictimIndex(slots: slots)
    var oracle = [VictimOracle](repeating: VictimOracle(), count: capacity)
    var tokens = [PressureVictimToken?](repeating: nil, count: capacity)
    var random: UInt64 = 0x243f_6a88_85a3_08d3

    func draw(_ upper: UInt64) -> UInt64 {
      random ^= random << 13
      random ^= random >> 7
      random ^= random << 17
      return random % upper
    }

    // Begin with a substantial live population in insertion order that does
    // not match victim order, then mix inserts, footprint updates, band moves
    // and removals. The oracle intentionally scans; production evidence is
    // that the index itself remains probe-bounded while matching it exactly.
    for step in 0..<512 {
      let koidIndex = (step * 389) % capacity
      let band = UInt8(draw(6))
      let bytes = UInt64(1 + draw(1_000_000)) * 4096
      tokens[koidIndex] = index.insert(
        koid: UInt64(koidIndex + 1), band: band, bytes: bytes)
      #expect(tokens[koidIndex] != nil)
      oracle[koidIndex].active = true
      oracle[koidIndex].band = band
      oracle[koidIndex].bytes = bytes
    }

    var maximumMutationProbes = 0
    var maximumVictimProbes = 0
    for step in 0..<3000 {
      let koidIndex = Int(draw(UInt64(capacity)))
      if oracle[koidIndex].active {
        guard let token = tokens[koidIndex] else {
          Issue.record("live oracle entry lost its token")
          return
        }
        if draw(5) == 0 {
          let removedToken = index.remove(token)
          #expect(removedToken != nil)
          oracle[koidIndex].active = false
          oracle[koidIndex].bytes = 0
          tokens[koidIndex] = nil
        } else {
          let band = UInt8(draw(6))
          let bytes = UInt64(draw(1_200_000)) * 4096
          let updatedToken = index.update(token, band: band, bytes: bytes)
          #expect(updatedToken)
          oracle[koidIndex].band = band
          oracle[koidIndex].bytes = bytes
        }
      } else {
        let band = UInt8(draw(6))
        let bytes = UInt64(1 + draw(1_000_000)) * 4096
        if let token = index.insert(koid: UInt64(koidIndex + 1), band: band, bytes: bytes) {
          tokens[koidIndex] = token
          oracle[koidIndex].active = true
          oracle[koidIndex].band = band
          oracle[koidIndex].bytes = bytes
        }
      }
      maximumMutationProbes = max(maximumMutationProbes, index.lastMutationProbes)
      if step % 37 == 0 {
        let victim = index.victimWithEvidence()
        maximumVictimProbes = max(maximumVictimProbes, index.lastVictimProbes)
        #expect(expectVictim(victim, oracleVictim(oracle)))
      }
    }

    let finalScaledVictim = index.victimWithEvidence()
    #expect(expectVictim(finalScaledVictim, oracleVictim(oracle)))
    var firstSignalled: PressureCandidate?
    let firstPassCount = index.visitPressureOrder { candidate in
      firstSignalled = candidate
      return false
    }
    #expect(firstPassCount == (finalScaledVictim == nil ? 0 : 1))
    #expect(expectVictim(firstSignalled, oracleVictim(oracle)))
    // One victim query follows only the right spine of one AVL. Mutations may
    // remove and reinsert within that same tree and inspect a small exact-hash
    // collision chain, but must never approach the live population size.
    #expect(maximumVictimProbes < 32)
    #expect(maximumMutationProbes < 80)
  }
}
