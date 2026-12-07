import Testing

@testable import LimitSearch

/// A small stateful mechanism with an exact capacity. It is intentionally
/// behavioral: the tests observe admissions, releases and final population,
/// not the private arithmetic of the search itself.
private struct Mechanism {
  private(set) var population: UInt64 = 0
  let capacity: UInt64
  let granule: UInt64
  let operationWidth: UInt64

  mutating func admit(_ amount: UInt64) -> Bool {
    guard amount % granule == 0 || amount == 1,
      amount <= operationWidth,
      population <= capacity, amount <= capacity &- population
    else { return false }
    population &+= amount
    return true
  }

  mutating func release(_ amount: UInt64) -> Bool {
    guard amount <= population else { return false }
    population &-= amount
    return true
  }
}

private func measure(capacity: UInt64, granule: UInt64, largestStep: UInt64 = 1 << 62)
  -> (SolitaryLimitMeasurement, UInt64)
{
  var mechanism = Mechanism(
    capacity: capacity, granule: granule, operationWidth: largestStep)
  let measurement = measureSolitaryLimit(
    LimitShape(granule: granule, largestStep: largestStep), unboundedSteps: 1 << 20,
    admit: { mechanism.admit($0) }, release: { mechanism.release($0) },
    population: { mechanism.population })
  return (measurement, mechanism.population)
}

@Test func geometricGrowthClosesOnExactNonPowerBoundaries() {
  for capacity: UInt64 in [1, 2, 3, 7, 8, 9, 10, 11, 15, 16, 17, 31, 63, 100, 1_000] {
    let (measurement, finalPopulation) = measure(capacity: capacity, granule: 1)
    #expect(measurement.bounded)
    #expect(measurement.accepted == capacity)
    #expect(measurement.rejected == capacity + 1)
    #expect(measurement.refusalLeftStateUnchanged)
    #expect(measurement.released)
    #expect(measurement.emptyAfterRelease)
    #expect(finalPopulation == 0)
  }
}

@Test func coarseGranulesStillCloseExactlyAtGranuleBoundaries() {
  for boundary in [4, 8, 12, 4096, 8192, 65_536] as [UInt64] {
    let (measurement, _) = measure(capacity: boundary, granule: 4, largestStep: 1 << 20)
    #expect(measurement.accepted == boundary)
    #expect(measurement.rejected == boundary + 1)
  }
}

@Test func operationWidthCapsDoNotTurnTheSearchIntoAGeometricApproximation() {
  let (measurement, _) = measure(capacity: 259, granule: 1, largestStep: 17)
  #expect(measurement.accepted == 259)
  #expect(measurement.rejected == 260)
  #expect(measurement.emptyAfterRelease)
}

@Test func nonAlignedMaximumOperationsPreserveTheExactGranuleBoundary() {
  // Thirteen is not a multiple of four. The mechanism can still be driven to
  // its exact four-unit boundary because the closing search probes amounts in
  // granules below the operation-width cap.
  let (measurement, _) = measure(capacity: 40, granule: 4, largestStep: 13)
  #expect(measurement.accepted == 40)
  #expect(measurement.rejected == 41)
  #expect(measurement.emptyAfterRelease)
}

@Test func anImmediatelyRefusingMechanismIsBoundedAtZero() {
  let (measurement, _) = measure(capacity: 0, granule: 1)
  #expect(measurement.bounded)
  #expect(measurement.accepted == 0)
  #expect(measurement.rejected == 1)
  #expect(measurement.refusalLeftStateUnchanged)
}

@Test func exactnessSweepsDenseSmallCapacitiesAcrossGranulesAndOperationWidths() {
  for granule in [1, 2, 4] as [UInt64] {
    for width in [granule, granule * 3 + 1, 17, 64] as [UInt64] {
      guard width >= granule else { continue }
      var capacity: UInt64 = 0
      while capacity < 180 {
        let (measurement, _) = measure(capacity: capacity, granule: granule, largestStep: width)
        #expect(measurement.accepted == capacity)
        #expect(measurement.rejected == capacity + 1)
        #expect(measurement.emptyAfterRelease)
        capacity &+= granule
      }
    }
  }
}

@Test func boundariesBeyondTheDefaultOperationWidthAreNotRoundedIntoUnboundedEvidence() {
  let width: UInt64 = 1 << 62
  for capacity in [width + 10, width * 2 + 37] {
    let (measurement, _) = measure(capacity: capacity, granule: 1)
    #expect(measurement.bounded)
    #expect(measurement.accepted == capacity)
    #expect(measurement.rejected == capacity + 1)
  }
}

@Test func residualSubGranuleCapacityDoesNotMasqueradeAsARefusedBoundary() {
  let (measurement, _) = measure(capacity: 11, granule: 4)
  #expect(measurement.accepted == 8)
  #expect(measurement.rejected == 0)
  #expect(!measurement.refusalLeftStateUnchanged)
  #expect(measurement.released)
  #expect(measurement.emptyAfterRelease)
}

@Test func reachingTheConfiguredStepCapStillCleansUpWithoutInventingAResult() {
  final class UnboundedMechanism {
    private(set) var population: UInt64 = 0
    func admit(_ amount: UInt64) -> Bool {
      population &+= amount
      return true
    }
    func release(_ amount: UInt64) -> Bool {
      guard amount <= population else { return false }
      population &-= amount
      return true
    }
  }
  let mechanism = UnboundedMechanism()
  let measurement = measureSolitaryLimit(
    LimitShape(granule: 1, largestStep: 64), unboundedSteps: 3,
    admit: { mechanism.admit($0) }, release: { mechanism.release($0) },
    population: { mechanism.population })
  #expect(!measurement.bounded)
  #expect(measurement.accepted == 7)
  #expect(measurement.rejected == 0)
  #expect(!measurement.refusalLeftStateUnchanged)
  #expect(measurement.released)
  #expect(measurement.emptyAfterRelease)
  #expect(mechanism.population == 0)
}

@Test func aSuccessfulAdmissionThatMovesNothingCannotManufactureABoundary() {
  final class NoOpAdmission {
    func admit(_ amount: UInt64) -> Bool {
      // The operation claims success but never admits the amount. The search
      // may report the mechanism as broken; it may not count the requested
      // units as live evidence and print a boundary they never reached.
      amount > 0
    }
    func release(_ amount: UInt64) -> Bool { amount == 0 }
    func population() -> UInt64 { 0 }
  }
  let mechanism = NoOpAdmission()
  let measurement = measureSolitaryLimit(
    LimitShape(granule: 1, largestStep: 64), unboundedSteps: 8,
    admit: { mechanism.admit($0) }, release: { mechanism.release($0) },
    population: { mechanism.population() })
  #expect(!measurement.bounded)
  #expect(measurement.accepted == 0)
  #expect(measurement.rejected == 0)
  #expect(!measurement.admissionOperationsExact)
  #expect(!measurement.refusalLeftStateUnchanged)
  #expect(measurement.released)
  #expect(measurement.emptyAfterRelease)
}

@Test func aPartialSuccessfulAdmissionReportsOnlyObservedLiveState() {
  final class PartialSuccess {
    private(set) var population: UInt64 = 0
    let capacity: UInt64 = 10
    func admit(_ amount: UInt64) -> Bool {
      let room = capacity &- population
      let moved = min(amount, room, 1)
      population &+= moved
      // Claim the whole operation succeeded even when only one unit moved.
      return true
    }
    func release(_ amount: UInt64) -> Bool {
      guard amount <= population else { return false }
      population &-= amount
      return true
    }
  }
  let mechanism = PartialSuccess()
  let measurement = measureSolitaryLimit(
    LimitShape(granule: 1, largestStep: 64), unboundedSteps: 16,
    admit: { mechanism.admit($0) }, release: { mechanism.release($0) },
    population: { mechanism.population })
  #expect(measurement.accepted == 2)
  #expect(!measurement.bounded)
  #expect(measurement.rejected == 0)
  #expect(!measurement.admissionOperationsExact)
  #expect(measurement.released)
  #expect(measurement.emptyAfterRelease)
  #expect(mechanism.population == 0)
}

@Test func partialAdmissionDuringIntervalClosingAlsoStopsTheBoundaryProof() {
  final class PartialDuringClosing {
    private(set) var population: UInt64 = 0
    let capacity: UInt64 = 10
    func admit(_ amount: UInt64) -> Bool {
      let room = capacity &- population
      if amount <= room {
        population &+= amount
        return true
      }
      // Growth reaches seven and then cleanly refuses eight. The first binary
      // probe of four has only three units of room; consume them while reporting
      // refusal, after the interval proof has started rather than during growth.
      if population == 7 && amount == 4 {
        population = capacity
      }
      return false
    }
    func release(_ amount: UInt64) -> Bool {
      guard amount <= population else { return false }
      population &-= amount
      return true
    }
  }
  let mechanism = PartialDuringClosing()
  let measurement = measureSolitaryLimit(
    LimitShape(granule: 1, largestStep: 64), unboundedSteps: 1 << 20,
    admit: { mechanism.admit($0) }, release: { mechanism.release($0) },
    population: { mechanism.population })
  #expect(measurement.bounded)
  #expect(measurement.accepted == 10)
  #expect(measurement.rejected == 0)
  #expect(!measurement.admissionOperationsExact)
  #expect(!measurement.refusalLeftStateUnchanged)
  #expect(measurement.released)
  #expect(measurement.emptyAfterRelease)
  #expect(mechanism.population == 0)
}

@Test func partialAdmissionFailureIsEvidenceButDoesNotLeakIntoLaterCases() {
  final class PartialMechanism {
    private(set) var population: UInt64 = 0
    let capacity: UInt64 = 10
    func admit(_ amount: UInt64) -> Bool {
      let room = capacity &- population
      if amount <= room {
        population &+= amount
        return true
      }
      // A nonconforming partial admission: the operation reports refusal but
      // still consumes the remaining capacity. The measurement must fail as
      // partial-success evidence while cleanup still releases those units.
      population = capacity
      return false
    }
    func release(_ amount: UInt64) -> Bool {
      guard amount <= population else { return false }
      population &-= amount
      return true
    }
  }
  let mechanism = PartialMechanism()
  let measurement = measureSolitaryLimit(
    LimitShape(granule: 1, largestStep: 64), unboundedSteps: 1 << 20,
    admit: { mechanism.admit($0) }, release: { mechanism.release($0) },
    population: { mechanism.population })
  #expect(measurement.bounded)
  #expect(measurement.accepted == 10)
  #expect(measurement.rejected == 0)
  #expect(!measurement.admissionOperationsExact)
  #expect(!measurement.refusalLeftStateUnchanged)
  #expect(measurement.released)
  #expect(measurement.emptyAfterRelease)
  #expect(mechanism.population == 0)
}
