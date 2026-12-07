import TarwinProbeEntries
import TarwinProbeVerified
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct ArchitectureTestFrame: ProbeTrapFrameRepair {
  var accepts: Bool
  var applications = 0
  var programCounter: UInt64 = 0
  var argument: UInt64 = 0

  mutating func applyProbeTrapRecovery(_ recovery: ProbeTrapResume) -> Bool {
    guard accepts else { return false }
    applications += 1
    programCounter = recovery.programCounter
    argument = recovery.argument
    return true
  }
}

/// Architecture trap frames are bounded views of pinned interrupted state,
/// not copyable values. This fixture has the same ownership shape and proves
/// the probe repair contract admits that shape rather than forcing an
/// architecture port to copy live exception state merely to satisfy the
/// protocol.
private struct NonCopyableArchitectureTestFrame: ~Copyable, ProbeTrapFrameRepair {
  var programCounter: UInt64 = 0
  var argument: UInt64 = 0

  mutating func applyProbeTrapRecovery(_ recovery: ProbeTrapResume) -> Bool {
    programCounter = recovery.programCounter
    argument = recovery.argument
    return true
  }
}

@Test func trapResumeTransportRejectsStructurallyInvalidPairs() {
  #expect(ProbeTrapResume(programCounter: 0, argument: 8) == nil)
  #expect(ProbeTrapResume(programCounter: 0x1000, argument: 0) == nil)
  #expect(ProbeTrapResume(programCounter: 0x1000, argument: 9) == nil)
  let recovery = ProbeTrapResume(programCounter: 0x1000, argument: 0x2000)
  #expect(recovery?.programCounter == 0x1000)
  #expect(recovery?.argument == 0x2000)
}

@Test func trapRecoveryApplicationAdmitsNoncopyableArchitectureFrameViews() throws {
  let recovery = try #require(ProbeTrapResume(programCounter: 0x5000, argument: 0x9000))
  var frame = NonCopyableArchitectureTestFrame()
  #expect(applyProbeTrapRecovery(recovery, to: &frame) == .recovered)
  #expect(frame.programCounter == 0x5000)
  #expect(frame.argument == 0x9000)
}

@Test func trapRecoveryApplicationPreservesTheThreeOutcomeDistinctions() throws {
  var foreign = ArchitectureTestFrame(accepts: true)
  #expect(applyProbeTrapRecovery(nil, to: &foreign) == .notProbe)
  #expect(foreign.applications == 0)

  let recovery = try #require(ProbeTrapResume(programCounter: 0x4000, argument: 0x8000))
  var repaired = ArchitectureTestFrame(accepts: true)
  #expect(applyProbeTrapRecovery(recovery, to: &repaired) == .recovered)
  #expect(repaired.applications == 1)
  #expect(repaired.programCounter == 0x4000)
  #expect(repaired.argument == 0x8000)

  var refused = ArchitectureTestFrame(accepts: false)
  #expect(applyProbeTrapRecovery(recovery, to: &refused) == .repairRefused)
  #expect(refused.applications == 0)
  #expect(refused.programCounter == 0)
}

private func architectureBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Cost per frame repair across an independently sized frame population.
/// The operation is dispatcher answer plus one frame mutation and must not
/// scan frames, hooks or attached probes as a machine grows.
private func trapRepairCost(frames: Int) -> Double {
  var storage = [ArchitectureTestFrame](repeating: ArchitectureTestFrame(accepts: true), count: frames)
  guard let recovery = ProbeTrapResume(programCounter: 0x4000, argument: 0x8000)
  else { return .infinity }
  let iterations = 20_000
  var best = Double.infinity
  var observed = 0
  for round in 0..<5 {
    let start = architectureBenchmarkNanoseconds()
    for step in 0..<iterations {
      let index = (step &* 7919 + round) % frames
      if applyProbeTrapRecovery(recovery, to: &storage[index]) == .recovered {
        observed += 1
      }
    }
    best = min(
      best, Double(architectureBenchmarkNanoseconds() - start) / Double(iterations))
  }
  #expect(observed == iterations * 5)
  return best
}

@Test func trapRepairCostDoesNotGrowWithFramePopulation() {
  let small = trapRepairCost(frames: 8)
  let large = trapRepairCost(frames: 4096)
  print("probe trap repair: \(Int(small)) ns at 8 frames, \(Int(large)) ns at 4,096")
  #expect(large < small * 4 + 100)
}
