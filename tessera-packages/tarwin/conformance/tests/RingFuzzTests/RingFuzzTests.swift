import Foundation
import RingFuzz
import Testing

@testable import Acceptance

@Test func ringFuzzMutationsAreTheSealedContractPopulation() throws {
  let requirement = try #require(fuzzRequirements.first { $0.key == "ring.continuous-fuzz" })
  #expect(
    RingFuzzMutation.allCases.map(\.rawValue)
      == requirement.mutations.components(separatedBy: ","))
}

@Test func ringFuzzEngineExercisesValidAndHostileRingBehaviorWithoutCounterexamples() {
  var engine = RingFuzzEngine(seed: 0x5eed)
  let seedExecutions = engine.executions
  #expect(seedExecutions > 0)
  engine.run(iterations: 256)
  #expect(engine.executions > seedExecutions)
  #expect(engine.coverageEdgeCount > 0)
  #expect(engine.corpusEntryCount > 0)
  #expect(engine.counterexamples == 0)
  #expect(engine.failures.isEmpty)
  #expect(engine.knownEdges.contains("geometry.valid"))
  #expect(engine.knownEdges.contains("geometry.invalid"))
  #expect(engine.knownEdges.contains("cursor.invalid-producer"))
  #expect(engine.knownEdges.contains("cursor.invalid-consumer"))
  #expect(engine.knownEdges.contains("cursor.invalid-latched"))
  #expect(engine.knownEdges.contains("completion-capacity.hit"))
}

@Test func ringFuzzHealthPrefixIsAcceptedByTheStrictConformanceParser() throws {
  var engine = RingFuzzEngine(seed: 1)
  engine.run(iterations: 16)
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(qemuSuiteReference("qemu-suite\trv64\tvirt\ttrain\tyes\tno"))
  let collection = UUID()
  let directory = root.appendingPathComponent(ref.serial)
    .appendingPathComponent("ring.continuous-fuzz")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let health = engine.healthPrefix(
    collection: collection.uuidString, arch: ref.arch, build: ref.tarwin, run: "host-ring-fuzz",
    active: true)
  try Data(health.utf8).write(to: directory.appendingPathComponent("tarwin-1.log"))

  let parsed = try #require(
    continuousFuzzHealth(
      root: root.path, ref: ref, key: "ring.continuous-fuzz", collection: collection))
  #expect(parsed.healthy)
  #expect(parsed.counterexamples == 0)
  #expect(parsed.disabledMutations.isEmpty)
}

@Test func ringFuzzEvaluationIsFixedSizeAndReplayable() {
  var bytes = [UInt8](repeating: 0, count: RingFuzzInput.byteCount)
  bytes[1] = 3  // exact minimum legal ring entries through the structural decoder
  bytes[2] = 3  // 64-byte records
  bytes[6] = 20
  let input = RingFuzzInput(bytes: bytes)
  let first = evaluateRingFuzzInput(input)
  let second = evaluateRingFuzzInput(input)
  #expect(first == second)
  #expect(!first.counterexample)
  #expect(first.operations > 0)
}
