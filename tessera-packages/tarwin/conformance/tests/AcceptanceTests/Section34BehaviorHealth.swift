import Foundation
import Testing

@testable import Acceptance

private struct Section34BehaviorSuite {
  let names: [String: String]
  let rowKind: String
  let health: String
}

private let section34BehaviorSuites = [
  Section34BehaviorSuite(
    names: objectIPCBehaviorNames, rowKind: "object-ipc-behavior",
    health: "tarwin-object-ipc-health"),
  Section34BehaviorSuite(
    names: schedulingBehaviorNames, rowKind: "scheduling-behavior",
    health: "tarwin-scheduling-health"),
  Section34BehaviorSuite(
    names: securityBehaviorNames, rowKind: "security-behavior",
    health: "tarwin-security-health"),
  Section34BehaviorSuite(
    names: platformBehaviorNames, rowKind: "platform-behavior",
    health: "tarwin-platform-health"),
  Section34BehaviorSuite(
    names: trainBehaviorNames, rowKind: "train-behavior",
    health: "tarwin-train-health"),
  Section34BehaviorSuite(
    names: traceBehaviorNames, rowKind: "trace-behavior",
    health: "tarwin-trace-health"),
  Section34BehaviorSuite(
    names: deviceBehaviorNames, rowKind: "device-behavior",
    health: "tarwin-device-health"),
  Section34BehaviorSuite(
    names: gpuBehaviorNames, rowKind: "gpu-behavior", health: "tarwin-gpu-health"),
  Section34BehaviorSuite(
    names: networkBehaviorNames, rowKind: "network-behavior",
    health: "tarwin-network-health"),
  Section34BehaviorSuite(
    names: hypervisorBehaviorNames, rowKind: "hypervisor-behavior",
    health: "tarwin-hypervisor-health"),
  Section34BehaviorSuite(
    names: powerBehaviorNames, rowKind: "power-behavior",
    health: "tarwin-power-health"),
  Section34BehaviorSuite(
    names: probeBehaviorNames, rowKind: "probe-behavior",
    health: "tarwin-probe-health"),
  Section34BehaviorSuite(
    names: tvmmBehaviorNames, rowKind: "tvmm-behavior",
    health: "tarwin-tvmm-health"),
  Section34BehaviorSuite(
    names: androidBehaviorNames, rowKind: "android-behavior",
    health: "tarwin-android-health"),
]

private func section34Fixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tsection34-health\ttrain\tno\tno"))
  return (root, ref, UUID())
}

private func writeSection34Capture(
  root: URL, ref: Reference, key: String, collection: UUID,
  suite: Section34BehaviorSuite, outcome: String = "completed-passed",
  result: String = "pass", extraRow: String? = nil
) throws {
  let behavior = try #require(suite.names[key])
  var lines = [
    suite.health + "\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    suite.rowKind + "\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\t" + suite.health)
  lines.append("raw target observations follow")
  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(lines.joined(separator: "\n").utf8).write(to: stem.appendingPathExtension("log"))
  let tsv = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin, "1", result,
  ].joined(separator: "\t")
  try Data(tsv.utf8).write(to: stem.appendingPathExtension("tsv"))
}

@Test func section34BehaviorCapturesPassEveryDefinedCase() throws {
  for suite in section34BehaviorSuites {
    for key in suite.names.keys.sorted() {
      let (root, ref, collection) = try section34Fixture()
      try writeSection34Capture(
        root: root, ref: ref, key: key, collection: collection, suite: suite)
      #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: collection) == .passed)
    }
  }
}

@Test func section34BehaviorOutcomeControlsPassFailAndVerification() throws {
  for suite in section34BehaviorSuites {
    let key = try #require(suite.names.keys.sorted().first)

    let failed = try section34Fixture()
    try writeSection34Capture(
      root: failed.0, ref: failed.1, key: key, collection: failed.2,
      suite: suite, outcome: "completed-failed")
    #expect(suiteVerdict(root: failed.0.path, ref: failed.1, key: key, collection: failed.2) == .missed)

    let failedEarly = try section34Fixture()
    try writeSection34Capture(
      root: failedEarly.0, ref: failedEarly.1, key: key, collection: failedEarly.2,
      suite: suite, outcome: "failed-incomplete")
    #expect(
      suiteVerdict(root: failedEarly.0.path, ref: failedEarly.1, key: key, collection: failedEarly.2)
        == .missed)

    let incomplete = try section34Fixture()
    try writeSection34Capture(
      root: incomplete.0, ref: incomplete.1, key: key, collection: incomplete.2,
      suite: suite, outcome: "incomplete")
    #expect(
      suiteVerdict(root: incomplete.0.path, ref: incomplete.1, key: key, collection: incomplete.2)
        == .missing)

    let wrongPopulation = try section34Fixture()
    let behavior = try #require(suite.names[key])
    try writeSection34Capture(
      root: wrongPopulation.0, ref: wrongPopulation.1, key: key, collection: wrongPopulation.2,
      suite: suite, extraRow: suite.rowKind + "\t" + behavior + "\tcompleted-passed")
    #expect(
      suiteVerdict(
        root: wrongPopulation.0.path, ref: wrongPopulation.1, key: key,
        collection: wrongPopulation.2) == .missing)
  }
}

@Test func section34DefinitionsSealEveryBehaviorPopulation() throws {
  // Architecture-specific and optional-facility cases are sealed only into
  // the inventories that require them. Union the exact machine populations
  // instead of pretending one emulator row covers every CPU architecture or
  // both branches of nested/confidential virtualization.
  let rows = [
    "qemu-suite\taarch64\tsection34-arm-pos\ttrain\tyes\tyes",
    "qemu-suite\taarch64\tsection34-arm-neg\ttrain\tno\tno",
    "qemu-suite\trv64\tsection34-rv-pos\ttrain\tyes\tyes",
    "qemu-suite\tx64\tsection34-vmx-pos\ttrain\tyes\tyes\tvmx",
    "qemu-suite\tx64\tsection34-svm-pos\ttrain\tyes\tyes\tsvm",
  ]
  let texts = try rows.map {
    requiredDefinitions(try #require(qemuSuiteReference($0)), run: UUID())
  }
  var allKeys = Set<String>()
  for suite in section34BehaviorSuites {
    for (key, behavior) in suite.names {
      #expect(allKeys.insert(key).inserted)
      let coverage =
        "coverage\t" + key + "\t" + suite.health + "\tv1\t" + suite.rowKind
        + ":completed-passed\n"
      let behaviorRow = suite.rowKind + "\t" + behavior + "\trequired\n"
      #expect(
        texts.contains { text in
          text.contains(coverage) && text.contains(behaviorRow)
        })
    }
    #expect(Set(suite.names.values).count == suite.names.count)
  }

  // These behavior definitions cover the functional §34.1 catalog rows in
  // their suites. Exclusions have separate strict evidence contracts: object
  // type/right/signal population, syscall populations, continuous fuzzing,
  // the hard preemption trace bound, allocator/memory/storage/loader/boot/time
  // behavior, diagnostic rows and the ten-thousand-cycle power counter.
  let excluded = Set(cases()).filter {
    $0 == "objects.types-rights-signals" || $0.hasPrefix("syscall.")
      || $0 == "ring.continuous-fuzz" || $0 == "sched.preemption-critical-section"
      || $0.hasPrefix("allocator.") || $0.hasPrefix("memory.")
      || $0.hasPrefix("storage.power-cut") || $0.hasPrefix("storage.encryption")
      || $0.hasPrefix("storage.qos") || $0.hasPrefix("loader.")
      || $0.hasPrefix("boot.") || $0.hasPrefix("time.")
      || $0.hasPrefix("diagnostic.") || $0 == "power.10000-cycles"
  }
  let requiredFunctionalKeys = Set(
    Array(objectIPCBehaviorNames.keys) + Array(schedulingBehaviorNames.keys)
      + Array(securityBehaviorNames.keys) + Array(platformBehaviorNames.keys)
      + Array(trainBehaviorNames.keys) + Array(traceBehaviorNames.keys)
      + Array(deviceBehaviorNames.keys) + Array(gpuBehaviorNames.keys)
      + Array(networkBehaviorNames.keys)
      + Array(powerBehaviorNames.keys) + Array(probeBehaviorNames.keys)
      + Array(tvmmBehaviorNames.keys) + Array(androidBehaviorNames.keys))
  for key in requiredFunctionalKeys {
    #expect(cases().contains(key))
    #expect(!excluded.contains(key))
  }

  // These two catalogs have no architecture-specific conditional rows: every
  // catalogued case and only those cases carries the suite's behavior contract.
  // Drift in either direction would otherwise leave a prose-only acceptance row
  // or seal evidence for a case that no longer exists.
  let catalog = Set(cases())
  #expect(Set(tvmmBehaviorNames.keys) == catalog.filter { $0.hasPrefix("tvmm.") })
  #expect(Set(androidBehaviorNames.keys) == catalog.filter { $0.hasPrefix("android.") })
  #expect(Set(platformBehaviorNames.keys) == catalog.filter { $0.hasPrefix("platform.") })
  #expect(Set(trainBehaviorNames.keys) == catalog.filter { $0.hasPrefix("train.") })
  #expect(Set(traceBehaviorNames.keys) == catalog.filter { $0.hasPrefix("trace.") })
  #expect(catalog.filter { $0.hasPrefix("storage.") }.allSatisfy { storageBehaviorName($0) != nil })
}
