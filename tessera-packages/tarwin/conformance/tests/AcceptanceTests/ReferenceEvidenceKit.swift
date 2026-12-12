import Foundation
import QemuExecutionEvidence
import Testing

@testable import Acceptance

private func kitReference() throws -> Reference {
  try #require(reference("physical\taarch64\tpreflight-board\ttarwin-train\tlinux-train\tno\tno\tno\tstorage=none"))
}

private func kitMethodInputs(battery: Bool = false) -> [PerformanceMethodInput] {
  budgets(battery).map { budget in
    PerformanceMethodInput(
      budget: budget.name,
      workload: performanceRequiredWorkload(budget.name) ?? "laboratory-workload",
      workloadVersion: "1.0",
      configurationUTF8: "reviewable configuration for " + budget.name,
      compiler: performanceCompilerBound(budget.name) ? "laboratory-compiler" : nil,
      compilerOptionsUTF8: performanceCompilerBound(budget.name)
        ? "reviewable compiler options for " + budget.name : "")
  }
}

@Test func canonicalPerformanceMethodArtifactsSatisfyTheControllerParser() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  let artifacts = try #require(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: ref.row, collectionID: collection.uuidString,
      inputs: kitMethodInputs()))
  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try Data(artifacts.workloadVersionsTSV.utf8).write(
    to: directory.appendingPathComponent("workload-versions.tsv"))
  try Data(artifacts.workloadConfigurationTSV.utf8).write(
    to: directory.appendingPathComponent("workload-configuration.tsv"))
  try Data(artifacts.compilerOptionsTXT.utf8).write(
    to: directory.appendingPathComponent("compiler-options.txt"))

  let facts = try #require(
    performanceMethodFacts(root: root.path, ref: ref, collection: collection))
  #expect(facts.count == budgets(false).count)
  let explicit = try #require(budgets(false).first { performanceRequiredWorkload($0.name) != nil })
  #expect(facts[explicit.name]?.workload == performanceRequiredWorkload(explicit.name))
  let compilerBound = try #require(budgets(false).first { performanceCompilerBound($0.name) })
  #expect(facts[compilerBound.name]?.compiler == "laboratory-compiler")
}

@Test func largeMethodPayloadsRemainDigestBoundAtArtifactScale() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  var inputs = kitMethodInputs()
  let scaledIndex = 0
  let largeConfiguration = String(repeating: "0123456789abcdef", count: 65_536)
  inputs[scaledIndex] = PerformanceMethodInput(
    budget: inputs[scaledIndex].budget, workload: inputs[scaledIndex].workload,
    workloadVersion: inputs[scaledIndex].workloadVersion,
    configurationUTF8: largeConfiguration, compiler: inputs[scaledIndex].compiler,
    compilerOptionsUTF8: inputs[scaledIndex].compilerOptionsUTF8)
  let artifacts = try #require(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: ref.row, collectionID: collection.uuidString, inputs: inputs))
  #expect(artifacts.workloadConfigurationTSV.utf8.count > largeConfiguration.utf8.count * 2)

  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try Data(artifacts.workloadVersionsTSV.utf8).write(
    to: directory.appendingPathComponent("workload-versions.tsv"))
  try Data(artifacts.workloadConfigurationTSV.utf8).write(
    to: directory.appendingPathComponent("workload-configuration.tsv"))
  try Data(artifacts.compilerOptionsTXT.utf8).write(
    to: directory.appendingPathComponent("compiler-options.txt"))
  let facts = try #require(
    performanceMethodFacts(root: root.path, ref: ref, collection: collection))
  #expect(
    facts[inputs[scaledIndex].budget]?.configuration == referenceTestDigest(largeConfiguration))
}

@Test func performanceMethodSerializerRejectsSubstitutedOrIncompleteFacts() throws {
  let ref = try kitReference()
  let collection = UUID().uuidString
  let valid = kitMethodInputs()
  #expect(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: ref.row, collectionID: collection,
      inputs: valid) != nil)

  var substituted = valid
  let explicitIndex = try #require(
    substituted.firstIndex { performanceRequiredWorkload($0.budget) != nil })
  substituted[explicitIndex] = PerformanceMethodInput(
    budget: substituted[explicitIndex].budget, workload: "substituted-workload",
    workloadVersion: substituted[explicitIndex].workloadVersion,
    configurationUTF8: substituted[explicitIndex].configurationUTF8,
    compiler: substituted[explicitIndex].compiler,
    compilerOptionsUTF8: substituted[explicitIndex].compilerOptionsUTF8)
  #expect(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: ref.row, collectionID: collection,
      inputs: substituted) == nil)

  var compilerless = valid
  let compilerIndex = try #require(compilerless.firstIndex { $0.compiler != nil })
  compilerless[compilerIndex] = PerformanceMethodInput(
    budget: compilerless[compilerIndex].budget, workload: compilerless[compilerIndex].workload,
    workloadVersion: compilerless[compilerIndex].workloadVersion,
    configurationUTF8: compilerless[compilerIndex].configurationUTF8, compiler: nil,
    compilerOptionsUTF8: compilerless[compilerIndex].compilerOptionsUTF8)
  #expect(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: ref.row, collectionID: collection,
      inputs: compilerless) == nil)

  var orphanedOptions = valid
  let toolchainlessIndex = try #require(orphanedOptions.firstIndex { $0.compiler == nil })
  orphanedOptions[toolchainlessIndex] = PerformanceMethodInput(
    budget: orphanedOptions[toolchainlessIndex].budget,
    workload: orphanedOptions[toolchainlessIndex].workload,
    workloadVersion: orphanedOptions[toolchainlessIndex].workloadVersion,
    configurationUTF8: orphanedOptions[toolchainlessIndex].configurationUTF8, compiler: nil,
    compilerOptionsUTF8: "options without a toolchain")
  #expect(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: ref.row, collectionID: collection,
      inputs: orphanedOptions) == nil)

  var reservedCompiler = valid
  reservedCompiler[compilerIndex] = PerformanceMethodInput(
    budget: reservedCompiler[compilerIndex].budget, workload: reservedCompiler[compilerIndex].workload,
    workloadVersion: reservedCompiler[compilerIndex].workloadVersion,
    configurationUTF8: reservedCompiler[compilerIndex].configurationUTF8, compiler: "-",
    compilerOptionsUTF8: reservedCompiler[compilerIndex].compilerOptionsUTF8)
  #expect(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: ref.row, collectionID: collection,
      inputs: reservedCompiler) == nil)

  #expect(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: ref.row, collectionID: collection,
      inputs: Array(valid.dropFirst())) == nil)

  let batteryRow = "physical\taarch64\tbattery-board\tt\tl\tyes\tno\tno\tstorage=none"
  #expect(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: batteryRow, collectionID: collection,
      inputs: kitMethodInputs(battery: true)) != nil)
  #expect(
    ReferenceEvidenceKit.performanceMethodArtifacts(
      inventoryRow: batteryRow, collectionID: collection,
      inputs: valid) == nil)
}

@Test func referenceISASerializerProducesControllerAcceptedAllCoreEvidence() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  let x64NoBackend = "physical\tx64\tboard\tt\tl\tno\tno\tno\tstorage=none"
  let x64VMX = "physical\tx64\tboard\tt\tl\tno\tno\tno\tvmx\tstorage=none"
  let rv64 = "physical\trv64\tboard\tt\tl\tno\tno\tno\tstorage=none"
  let artifact = try #require(
    ReferenceEvidenceKit.referenceISAArtifact(
      inventoryRow: ref.row, logicalCPUs: 64, collectionID: collection.uuidString))
  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try Data(artifact.utf8).write(
    to: directory.appendingPathComponent("reference-isa-features.tsv"))
  #expect(referenceLogicalCPUs(root: root.path, ref: ref, collection: collection) == 64)

  #expect(
    ReferenceEvidenceKit.referenceISAArtifact(
      inventoryRow: x64NoBackend, logicalCPUs: 8, collectionID: collection.uuidString) == nil)
  #expect(
    ReferenceEvidenceKit.referenceISAArtifact(
      inventoryRow: x64VMX, logicalCPUs: 8, collectionID: collection.uuidString) != nil)
  #expect(
    ReferenceEvidenceKit.referenceISAArtifact(
      inventoryRow: rv64, logicalCPUs: 8, collectionID: collection.uuidString) != nil)
  #expect(
    ReferenceEvidenceKit.referenceISAArtifact(
      inventoryRow: rv64, logicalCPUs: referenceMaximumLogicalCPUs + 1,
      collectionID: collection.uuidString) == nil)
  let storageUnknown = "physical\taarch64\tboard\tt\tl\tno\tno\tno"
  #expect(
    ReferenceEvidenceKit.referenceISAArtifact(
      inventoryRow: storageUnknown, logicalCPUs: 8,
      collectionID: collection.uuidString) == nil)
  #expect(
    ReferenceEvidenceKit.evidenceRecord(
      inventoryRow: storageUnknown, collectionID: collection.uuidString) == nil)
}

@Test func platformSerializerRoundTripsAndRejectsContradictoryCapabilities() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  let valid = PlatformCapabilityInput(
    firmwareKind: "uefi", firmwareVersion: "2.10", firmwareVerification: "secure-boot",
    tableKind: "acpi", tableVersion: "6.5", iommuKind: "smmuv3", rootOfTrust: "tpm2",
    memoryBytes: 16 * (1 << 30), storageKind: "nvme", storageVersion: "1.4",
    storageBytes: 256_000_000_000, randomSource: "feat-rng")
  let artifact = try #require(
    ReferenceEvidenceKit.platformCapabilitiesArtifact(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: valid))
  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try Data(artifact.utf8).write(
    to: directory.appendingPathComponent("platform-capabilities.tsv"))
  #expect(platformCapabilityEvidence(root: root.path, ref: ref, collection: collection) != nil)

  let mismatched = PlatformCapabilityInput(
    firmwareKind: valid.firmwareKind, firmwareVersion: valid.firmwareVersion,
    firmwareVerification: valid.firmwareVerification, tableKind: valid.tableKind,
    tableVersion: valid.tableVersion, iommuKind: "intel-vtd-scalable",
    rootOfTrust: valid.rootOfTrust, memoryBytes: valid.memoryBytes,
    storageKind: valid.storageKind, storageVersion: valid.storageVersion,
    storageBytes: valid.storageBytes, randomSource: valid.randomSource)
  #expect(
    ReferenceEvidenceKit.platformCapabilitiesArtifact(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: mismatched) == nil)
  let insufficientMemory = PlatformCapabilityInput(
    firmwareKind: valid.firmwareKind, firmwareVersion: valid.firmwareVersion,
    firmwareVerification: valid.firmwareVerification, tableKind: valid.tableKind,
    tableVersion: valid.tableVersion, iommuKind: valid.iommuKind,
    rootOfTrust: valid.rootOfTrust, memoryBytes: platformPhoneOrTabletMemoryMinimumBytes - 1,
    storageKind: valid.storageKind, storageVersion: valid.storageVersion,
    storageBytes: valid.storageBytes, randomSource: valid.randomSource)
  #expect(
    ReferenceEvidenceKit.platformCapabilitiesArtifact(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: insufficientMemory) == nil)
}

@Test func approvedInventorySerializerAcceptsOnlyTheCanonicalCollectionManifest() throws {
  let ref = try kitReference()
  let collection = UUID().uuidString
  let canonical = collection + "\n" + ref.row + "\n"
  #expect(ReferenceEvidenceKit.approvedInventoryArtifact(collectionManifest: canonical) == canonical)
  #expect(
    ReferenceEvidenceKit.approvedInventoryArtifact(
      collectionManifest: collection.lowercased() + "\n" + ref.row + "\n") == nil)
  #expect(
    ReferenceEvidenceKit.approvedInventoryArtifact(
      collectionManifest: collection + "\n" + ref.row + " \n") == nil)
  #expect(
    ReferenceEvidenceKit.approvedInventoryArtifact(
      collectionManifest: collection + "\n" + ref.row + "\n\n") == nil)
}

@Test func linuxComparatorSerializerRoundTripsThroughTheStrictParser() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  let input = LinuxComparatorInput(
    kernelVersion: "6.17.8", kernelConfigurationUTF8: "CONFIG_SMP=y\n",
    compiler: "laboratory-clang", compilerOptionsUTF8: "-O2 -fno-strict-aliasing",
    kernelReleaseReferenceUTF8: "https://kernel.org/release",
    kernelConfigurationReferenceUTF8: "https://kernel.org/configuration")
  let artifact = try #require(
    ReferenceEvidenceKit.linuxComparatorArtifact(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: input))
  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let url = directory.appendingPathComponent("linux-comparator-build.tsv")
  try Data(artifact.utf8).write(to: url)
  #expect(linuxComparatorEvidence(root: root.path, ref: ref, collection: collection) != nil)

  try Data(artifact.replacingOccurrences(of: "mainline-stable", with: "distribution").utf8)
    .write(to: url)
  #expect(linuxComparatorEvidence(root: root.path, ref: ref, collection: collection) == nil)
  #expect(
    ReferenceEvidenceKit.linuxComparatorArtifact(
      inventoryRow: ref.row, collectionID: collection.uuidString,
      input: LinuxComparatorInput(
        kernelVersion: "6.18-rc1", kernelConfigurationUTF8: input.kernelConfigurationUTF8,
        compiler: input.compiler, compilerOptionsUTF8: input.compilerOptionsUTF8,
        kernelReleaseReferenceUTF8: input.kernelReleaseReferenceUTF8,
        kernelConfigurationReferenceUTF8: input.kernelConfigurationReferenceUTF8)) == nil)
}

@Test func referencePreflightAcceptsACompleteFixtureAndDiagnosesMissingArtifacts() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  let recordURL = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
    .appendingPathComponent("evidence.tsv")
  let archivedRecord = try String(contentsOf: recordURL, encoding: .utf8)
  #expect(
    ReferenceEvidenceKit.evidenceRecord(
      inventoryRow: ref.row, collectionID: collection.uuidString) == archivedRecord)
  #expect(
    ReferenceEvidenceKit.validateArchive(archiveRoot: root.path, serial: ref.serial).isEmpty)
  #expect(validReferenceEvidence(root: root.path, ref: ref, collection: collection))
  #expect(
    ReferenceEvidenceKit.validate(
      archiveRoot: root.path, inventoryRow: ref.row, collectionID: collection.uuidString).isEmpty)
  let storageUnknown = ref.row.replacingOccurrences(of: "\tstorage=none", with: "")
  #expect(
    ReferenceEvidenceKit.validate(
      archiveRoot: root.path, inventoryRow: storageUnknown,
      collectionID: collection.uuidString)
      == [ReferenceEvidenceDiagnostic(component: "inventory-row", issue: "missing-native-storage-inventory")])

  let isa = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
    .appendingPathComponent("reference-isa-features.tsv")
  try FileManager.default.removeItem(at: isa)
  #expect(!validReferenceEvidence(root: root.path, ref: ref, collection: collection))
  let missing = ReferenceEvidenceKit.validateArchive(archiveRoot: root.path, serial: ref.serial)
  #expect(
    missing.contains(
      ReferenceEvidenceDiagnostic(
        component: "reference-artifact/reference-isa-features",
        issue: "missing-nonregular-empty-oversize-or-linked")))
}

@Test func referencePreflightSeparatesMethodArtifactDamageFromApprovedInventoryDamage() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent("reference")
  try Data("damaged\n".utf8).write(
    to: directory.appendingPathComponent("workload-configuration.tsv"))
  var diagnostics = ReferenceEvidenceKit.validateArchive(
    archiveRoot: root.path, serial: ref.serial)
  #expect(
    diagnostics.contains(
      ReferenceEvidenceDiagnostic(
        component: "performance-method-artifacts",
        issue: "malformed-incomplete-inconsistent-or-digest-mismatched")))
  #expect(!diagnostics.contains { $0.component == "approved-inventory" })

  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  try Data("not the approved inventory\n".utf8).write(
    to: directory.appendingPathComponent("approved-inventory.tsv"))
  diagnostics = ReferenceEvidenceKit.validateArchive(archiveRoot: root.path, serial: ref.serial)
  #expect(
    diagnostics.contains(
      ReferenceEvidenceDiagnostic(
        component: "approved-inventory", issue: "not-byte-identical-to-collection-manifest")))
  #expect(!diagnostics.contains { $0.component == "performance-method-artifacts" })
}

@Test func archivePreflightRequiresExactlyOnePhysicalInventoryRowForTheSerial() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try Data("not-a-uuid\n".utf8).write(to: root.appendingPathComponent("collection.tsv"))
  #expect(
    ReferenceEvidenceKit.validateArchive(archiveRoot: root.path, serial: "board")
      == [ReferenceEvidenceDiagnostic(component: "collection-manifest", issue: "malformed-collection-id")])

  let collection = UUID().uuidString
  let ref = try kitReference()
  try Data((collection + "\n" + ref.row + "\n" + ref.row + "\n").utf8).write(
    to: root.appendingPathComponent("collection.tsv"))
  #expect(
    ReferenceEvidenceKit.validateArchive(archiveRoot: root.path, serial: ref.serial)
      == [
        ReferenceEvidenceDiagnostic(
          component: "collection-manifest", issue: "noncanonical-or-malformed-inventory-rows")
      ])
  try Data((collection + "\n" + ref.row + "\n").utf8).write(
    to: root.appendingPathComponent("collection.tsv"))
  #expect(
    ReferenceEvidenceKit.validateArchive(archiveRoot: root.path, serial: "absent")
      == [
        ReferenceEvidenceDiagnostic(
          component: "collection-manifest", issue: "serial-not-exactly-one-physical-row")
      ])
}

@Test func limitCaptureSerializerRoundTripsMaximumAndFailureEvidence() throws {
  let ref = try kitReference()
  let collection = UUID()
  let requirement = try #require(limitRequirements.first { $0.rule == "maximum" })
  let expected = try #require(UInt64(requirement.first))
  let passing = LimitCaptureInput(
    key: requirement.key, machineProcessors: 8, concurrentActors: 8,
    overrideExercised: false, cleanupComplete: true, partialSuccessNone: true,
    concurrentUseExercised: true, concurrentOvercommitNone: true,
    concurrentCleanupComplete: true, maximumBoundaryAccepted: expected,
    maximumBeyondRejected: expected + 1)
  let text = try #require(
    ReferenceEvidenceKit.limitCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: passing))
  let parsed = try #require(limitHealth(text: text, ref: ref, key: requirement.key, collection: collection))
  #expect(parsed.healthy(requirement))
  let prefixRows = text.components(separatedBy: "\n").dropFirst().prefix {
    $0 != "end\ttarwin-limit-health"
  }
  #expect(
    prefixRows.map { $0.components(separatedBy: "\t").first ?? "" }
      == limitEvidenceFields(requirement.rule).components(separatedBy: ","))

  // A boundary one below the specification is not rewritten or hidden. It is
  // still canonical evidence whose health evaluation is a real failure.
  let failing = LimitCaptureInput(
    key: requirement.key, machineProcessors: 8, concurrentActors: 8,
    overrideExercised: false, cleanupComplete: true, partialSuccessNone: true,
    concurrentUseExercised: true, concurrentOvercommitNone: true,
    concurrentCleanupComplete: true, maximumBoundaryAccepted: expected - 1,
    maximumBeyondRejected: expected)
  let failingText = try #require(
    ReferenceEvidenceKit.limitCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: failing))
  let failingHealth = try #require(
    limitHealth(text: failingText, ref: ref, key: requirement.key, collection: collection))
  #expect(!failingHealth.healthy(requirement))

  let wrongShape = LimitCaptureInput(
    key: requirement.key, machineProcessors: 8, concurrentActors: 8,
    overrideExercised: false, cleanupComplete: true, partialSuccessNone: true,
    concurrentUseExercised: true, concurrentOvercommitNone: true,
    concurrentCleanupComplete: true, maximumBoundaryAccepted: expected,
    maximumBeyondRejected: expected + 1, rangeLowerAccepted: 64)
  #expect(
    ReferenceEvidenceKit.limitCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: wrongShape) == nil)
}

@Test func limitCaptureSerializerUsesTheRangeWireShapeForRingEntries() throws {
  let suiteRow = "qemu-suite\taarch64\tsuite-lab\ttrain\tno\tno"
  let ref = try #require(qemuSuiteReference(suiteRow))
  let collection = UUID()
  let input = LimitCaptureInput(
    key: "limits.ring-range-and-power-of-two", machineProcessors: 4, concurrentActors: 4,
    overrideExercised: false, cleanupComplete: true, partialSuccessNone: true,
    concurrentUseExercised: true, concurrentOvercommitNone: true,
    concurrentCleanupComplete: true, rangeLowerAccepted: 64, rangeUpperAccepted: 65_536,
    rangeBelowRejected: 63, rangeAboveRejected: 65_537, rangeNonPowerRejected: 96)
  let text = try #require(
    ReferenceEvidenceKit.limitCapturePrefix(
      inventoryRow: suiteRow, collectionID: collection.uuidString, input: input))
  let health = try #require(
    limitHealth(
      text: text, ref: ref, key: "limits.ring-range-and-power-of-two", collection: collection))
  let requirement = try #require(limitRequirements.first { $0.key == input.key })
  let prefixRows = text.components(separatedBy: "\n").dropFirst().prefix {
    $0 != "end\ttarwin-limit-health"
  }
  #expect(
    prefixRows.map { $0.components(separatedBy: "\t").first ?? "" }
      == limitEvidenceFields(requirement.rule).components(separatedBy: ","))
  #expect(health.healthy(requirement))
  #expect(text.contains("lower-boundary-accepted\t64"))
  #expect(!text.contains("\nboundary-accepted\t"))
}

@Test func performanceCaptureSerializerRoundTripsDigestsAndControllerBinding() throws {
  let ref = try kitReference()
  let collection = UUID()
  let key = "swiftpm.tarwin-corpus"
  let input = PerformanceCaptureInput(
    budget: key, system: "tarwin", trial: 3, execution: "execution-0003",
    machineProcessors: 8, measurementCores: 8, workload: "swiftpm",
    workloadVersion: "6.2", configurationUTF8: "parallel build corpus configuration",
    compiler: "laboratory-swift", compilerOptionsUTF8: "-O -swift-version 6", samples: 1,
    independent: true, isolated: true, rawComplete: true)
  let text = try #require(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: input))
  let budget = try #require(budgets(false).first { $0.name == key })
  let parsed = try #require(
    performanceHealth(
      text: text, ref: ref, key: key, system: "tarwin", trial: 3, unit: budget.unit,
      collection: collection))
  #expect(parsed.configuration == referenceTestDigest(input.configurationUTF8))
  #expect(parsed.compilerOptions == referenceTestDigest(input.compilerOptionsUTF8))
  #expect(parsed.healthy(key: key))
  #expect(text.contains("build\t" + ref.tarwin))
  #expect(text.contains("unit\t" + budget.unit))

  // A mismatched no-compiler/options pair is still representable. The strict
  // parser accepts the wire shape while health evaluation records the method
  // contradiction instead of the serializer erasing the evidence.
  let mismatched = PerformanceCaptureInput(
    budget: key, system: input.system, trial: input.trial, execution: input.execution,
    machineProcessors: input.machineProcessors, measurementCores: input.measurementCores,
    workload: input.workload, workloadVersion: input.workloadVersion,
    configurationUTF8: input.configurationUTF8, compiler: nil,
    compilerOptionsUTF8: input.compilerOptionsUTF8, samples: input.samples,
    independent: input.independent, isolated: input.isolated, rawComplete: input.rawComplete)
  let mismatchedText = try #require(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: mismatched))
  let mismatchedHealth = try #require(
    performanceHealth(
      text: mismatchedText, ref: ref, key: key, system: input.system, trial: input.trial,
      unit: budget.unit, collection: collection))
  #expect(!mismatchedHealth.healthy(key: key))
}

@Test func performanceCaptureSerializerRejectsForeignSystemsAndWrongNetworkShape() throws {
  let ref = try kitReference()
  let collection = UUID().uuidString
  func input(budget: String, system: String, flows: UInt64? = nil, link: UInt64? = nil)
    -> PerformanceCaptureInput
  {
    PerformanceCaptureInput(
      budget: budget, system: system, trial: 1, execution: "execution-1",
      machineProcessors: 8, measurementCores: 1, networkFlows: flows,
      networkLinkBitsPerSecond: link, workload: "laboratory", workloadVersion: "1",
      configurationUTF8: "configuration", compiler: nil, compilerOptionsUTF8: "",
      samples: 1, independent: true, isolated: true, rawComplete: true)
  }
  #expect(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection,
      input: input(budget: "switch.same-process-us", system: "linux")) == nil)
  #expect(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection,
      input: input(budget: "iperf3.tcp", system: "linux")) != nil)
  #expect(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection,
      input: input(budget: "metadata.create", system: "linux-io_uring")) == nil)
  #expect(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection,
      input: input(budget: "switch.same-process-us", system: "tarwin", flows: 1)) == nil)
  #expect(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection,
      input: input(budget: performanceOneFlowLineRateKey, system: "tarwin")) == nil)
  #expect(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection,
      input: input(budget: performanceOneFlowLineRateKey, system: "tarwin", flows: 1,
                   link: performance100GbELineRateBitsPerSecond)) != nil)
}

@Test func capturePairPreflightUsesTheSameArchivalParsersAsScoring() throws {
  let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  let key = "limits.cpus"
  let expected = try #require(UInt64(limitRequirements.first { $0.key == key }?.first ?? ""))
  let input = LimitCaptureInput(
    key: key, machineProcessors: 8, concurrentActors: 8, overrideExercised: false,
    cleanupComplete: true, partialSuccessNone: true, concurrentUseExercised: true,
    concurrentOvercommitNone: true, concurrentCleanupComplete: true,
    maximumBoundaryAccepted: expected, maximumBeyondRejected: expected + 1)
  let prefix = try #require(
    ReferenceEvidenceKit.limitCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: input))
  let stem = rootURL.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data((prefix + "raw limit observations\n").utf8).write(to: stem.appendingPathExtension("log"))
  let result = try #require(
    ReferenceEvidenceKit.limitResultRecord(inventoryRow: ref.row, key: key, result: "pass"))
  try Data(result.utf8).write(to: stem.appendingPathExtension("tsv"))
  #expect(ReferenceEvidenceKit.limitResultRecord(inventoryRow: ref.row, key: key, result: "maybe") == nil)

  #expect(
    ReferenceEvidenceKit.validLimitCapturePair(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key))
  let wrongCollection = UUID().uuidString
  #expect(
    !ReferenceEvidenceKit.validLimitCapturePair(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: wrongCollection,
      key: key))

  // Header-only output is not an observation even when the prefix itself is
  // canonical.
  try Data(prefix.utf8).write(to: stem.appendingPathExtension("log"))
  #expect(
    !ReferenceEvidenceKit.validLimitCapturePair(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key))
}

@Test func limitCaptureMethodPreflightCrossBindsPhysicalMachineWidthAndPreservesAdverseEvidence() throws {
  let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  let key = "limits.cpus"
  let expected = try #require(UInt64(limitRequirements.first { $0.key == key }?.first ?? ""))
  let referenceDirectory = rootURL.appendingPathComponent(ref.serial).appendingPathComponent("reference")
  try FileManager.default.createDirectory(at: referenceDirectory, withIntermediateDirectories: true)
  try Data(requiredReferenceISAFeatureEvidence(ref: ref, collection: collection, logicalCPUs: 8).utf8)
    .write(to: referenceDirectory.appendingPathComponent("reference-isa-features.tsv"))

  func writeCapture(
    accepted: UInt64, rejected: UInt64, machineProcessors: UInt64 = 8,
    cleanupComplete: Bool = true, partialSuccessNone: Bool = true, result: String = "fail"
  ) throws {
    let input = LimitCaptureInput(
      key: key, machineProcessors: machineProcessors, concurrentActors: machineProcessors,
      overrideExercised: false, cleanupComplete: cleanupComplete,
      partialSuccessNone: partialSuccessNone, concurrentUseExercised: true,
      concurrentOvercommitNone: true, concurrentCleanupComplete: true,
      maximumBoundaryAccepted: accepted, maximumBeyondRejected: rejected)
    let prefix = try #require(
      ReferenceEvidenceKit.limitCapturePrefix(
        inventoryRow: ref.row, collectionID: collection.uuidString, input: input))
    let stem = rootURL.appendingPathComponent(ref.serial).appendingPathComponent(key)
      .appendingPathComponent("tarwin-1")
    try FileManager.default.createDirectory(
      at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data((prefix + "raw limit observations\n").utf8).write(to: stem.appendingPathExtension("log"))
    let row = try #require(ReferenceEvidenceKit.limitResultRecord(inventoryRow: ref.row, key: key, result: result))
    try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
  }

  // One below the specification is adverse behavior, not malformed evidence:
  // preflight remains valid when the one-beyond probe and method rows are
  // internally consistent and the machine width is the sealed ISA width.
  try writeCapture(accepted: expected - 1, rejected: expected)
  #expect(
    ReferenceEvidenceKit.limitCaptureMethodPreflight(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key) == .valid)

  try writeCapture(accepted: expected, rejected: expected + 1, machineProcessors: 4)
  #expect(
    ReferenceEvidenceKit.limitCaptureMethodPreflight(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key) == .methodFailure)
  try writeCapture(accepted: expected, rejected: expected + 2)
  #expect(
    ReferenceEvidenceKit.limitCaptureMethodPreflight(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key) == .methodFailure)
  try writeCapture(accepted: expected, rejected: expected + 1, partialSuccessNone: false)
  #expect(
    ReferenceEvidenceKit.limitCaptureMethodPreflight(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key) == .methodFailure)

  try FileManager.default.removeItem(at: referenceDirectory.appendingPathComponent("reference-isa-features.tsv"))
  #expect(
    ReferenceEvidenceKit.limitCaptureMethodPreflight(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key) == .missingEvidence)
}

@Test func limitCaptureMethodPreflightCrossBindsQemuExecutionMachineWidth() throws {
  let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let row = "qemu-suite\taarch64\tsuite-lab\ttrain\tno\tno"
  let ref = try #require(qemuSuiteReference(row))
  let collection = UUID()
  let key = "limits.cpus"
  let expected = try #require(UInt64(limitRequirements.first { $0.key == key }?.first ?? ""))
  let qemuDirectory = rootURL.appendingPathComponent(ref.serial).appendingPathComponent("qemu")
  try FileManager.default.createDirectory(at: qemuDirectory, withIntermediateDirectories: true)
  let machineText = "tarwin-qemu-machine\tv1\nnested\tno\nconfidential\tno\nend\ttarwin-qemu-machine\n"
  let machineData = Data(machineText.utf8)
  let transcriptData = Data("transcript bytes\n".utf8)
  let processData = Data()
  try machineData.write(to: qemuDirectory.appendingPathComponent("machine.tsv"))
  try transcriptData.write(to: qemuDirectory.appendingPathComponent("serial.log"))
  try processData.write(to: qemuDirectory.appendingPathComponent("process.log"))
  let plan = samples(ref).map(\.row).joined()
  let definitions = requiredDefinitions(ref, run: collection)
  let record = QemuExecutionEvidenceRecord(
    machineProcessors: 4, startedProcessors: 4, memoryMiB: 512, accelerator: "tcg",
    nested: false, confidential: false, backend: nil,
    imageSHA256: String(repeating: "0", count: 64),
    machineDescriptionSHA256: QemuExecutionEvidenceFormat.sha256Hex(machineData),
    planSHA256: QemuExecutionEvidenceFormat.sha256Hex(Data(plan.utf8)),
    definitionsSHA256: QemuExecutionEvidenceFormat.sha256Hex(Data(definitions.utf8)),
    transcriptSHA256: QemuExecutionEvidenceFormat.sha256Hex(transcriptData),
    processLogSHA256: QemuExecutionEvidenceFormat.sha256Hex(processData))
  try Data(QemuExecutionEvidenceFormat.artifactText(
    collection: collection, arch: ref.arch, serial: ref.serial, build: ref.tarwin,
    record: record).utf8).write(to: qemuDirectory.appendingPathComponent("execution.tsv"))

  let input = LimitCaptureInput(
    key: key, machineProcessors: 4, concurrentActors: 4, overrideExercised: false,
    cleanupComplete: true, partialSuccessNone: true, concurrentUseExercised: true,
    concurrentOvercommitNone: true, concurrentCleanupComplete: true,
    maximumBoundaryAccepted: expected, maximumBeyondRejected: expected + 1)
  let prefix = try #require(
    ReferenceEvidenceKit.limitCapturePrefix(
      inventoryRow: row, collectionID: collection.uuidString, input: input))
  let stem = rootURL.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data((prefix + "raw limit observations\n").utf8).write(to: stem.appendingPathExtension("log"))
  let result = try #require(ReferenceEvidenceKit.limitResultRecord(inventoryRow: row, key: key, result: "pass"))
  try Data(result.utf8).write(to: stem.appendingPathExtension("tsv"))

  #expect(
    ReferenceEvidenceKit.limitCaptureMethodPreflight(
      archiveRoot: rootURL.path, inventoryRow: row, collectionID: collection.uuidString,
      key: key) == .valid)
  let mismatchedPrefix = prefix.replacingOccurrences(
    of: "machine-processors\t4", with: "machine-processors\t8")
    .replacingOccurrences(of: "concurrent-actors\t4", with: "concurrent-actors\t8")
  try Data((mismatchedPrefix + "raw limit observations\n").utf8)
    .write(to: stem.appendingPathExtension("log"))
  #expect(
    ReferenceEvidenceKit.limitCaptureMethodPreflight(
      archiveRoot: rootURL.path, inventoryRow: row, collectionID: collection.uuidString,
      key: key) == .methodFailure)
}

private func probeInterleavingClocks(
  unarmed: [UInt64], armed: [UInt64], armedFirst: Bool = false
) -> (
  unarmedStarts: [UInt64], unarmedEnds: [UInt64], armedStarts: [UInt64], armedEnds: [UInt64]
) {
  var unarmedStarts: [UInt64] = []
  var unarmedEnds: [UInt64] = []
  var armedStarts: [UInt64] = []
  var armedEnds: [UInt64] = []
  var clock: UInt64 = 1_000_000
  for index in unarmed.indices {
    if armedFirst {
      let armedStart = clock
      let armedEnd = armedStart + armed[index]
      let unarmedStart = armedEnd + 97
      let unarmedEnd = unarmedStart + unarmed[index]
      clock = unarmedEnd + 97
      armedStarts.append(armedStart)
      armedEnds.append(armedEnd)
      unarmedStarts.append(unarmedStart)
      unarmedEnds.append(unarmedEnd)
    } else {
      let unarmedStart = clock
      let unarmedEnd = unarmedStart + unarmed[index]
      let armedStart = unarmedEnd + 97
      let armedEnd = armedStart + armed[index]
      clock = armedEnd + 97
      unarmedStarts.append(unarmedStart)
      unarmedEnds.append(unarmedEnd)
      armedStarts.append(armedStart)
      armedEnds.append(armedEnd)
    }
  }
  return (unarmedStarts, unarmedEnds, armedStarts, armedEnds)
}

private func probeRawInput(
  cost: UInt64 = 12, unarmed: [UInt64], armed: [UInt64], armedFirst: Bool = false
) -> ProbeTrivialRawInput {
  let clocks = probeInterleavingClocks(unarmed: unarmed, armed: armed, armedFirst: armedFirst)
  return ProbeTrivialRawInput(
    verifiedWorstCaseInstructions: cost,
    unarmedRoundTotalsNanoseconds: unarmed,
    armedRoundTotalsNanoseconds: armed,
    unarmedRoundStartsNanoseconds: clocks.unarmedStarts,
    unarmedRoundEndsNanoseconds: clocks.unarmedEnds,
    armedRoundStartsNanoseconds: clocks.armedStarts,
    armedRoundEndsNanoseconds: clocks.armedEnds)
}

@Test func probeTrivialRawArtifactDerivesAndRoundTripsTheSealedRepetitionEvidence() throws {
  let unarmed = (0..<7).map { UInt64(4_096_000 + $0 * 4096) }
  let armed = unarmed.map { $0 + 40 * probeTrivialOverheadRounds }
  let artifact = try #require(
    ReferenceEvidenceKit.probeTrivialRawArtifact(
      input: probeRawInput(unarmed: unarmed, armed: armed)))
  #expect(artifact.overheadMeasurement == "40")
  #expect(probeTrivialRawEvidence(rawText: artifact.text)?.overheadNanoseconds == 40)
  #expect(
    probeTrivialRawEvidence(rawText: artifact.text)?.overheadDifferenceNanoseconds
      == 40 * probeTrivialOverheadRounds)
  #expect(probeTrivialRawEvidence(rawText: artifact.text)?.verifiedWorstCaseInstructions == 12)
  #expect(artifact.text.contains("unarmed-repetition-7-total-nanoseconds"))
  #expect(artifact.text.contains("armed-repetition-7-total-nanoseconds"))
  #expect(artifact.text.contains("unarmed-repetition-1-start-nanoseconds"))
  #expect(artifact.text.contains("armed-repetition-7-end-nanoseconds"))

  // Figure-shaped rows are machine evidence even when their delimiter or
  // index is malformed. They cannot be hidden as prose beside an otherwise
  // valid capture: a repeated name without a value, a tab-delimited shape row
  // or an out-of-range repetition row all contradict the sealed experiment.
  for malformedRow in [
    "rounds",
    "rounds\t4096",
    "unarmed-repetition-1-start-nanoseconds",
    "unarmed-repetition-8-start-nanoseconds 123",
    "unarmed-repetition-x-end-nanoseconds 123",
  ] {
    #expect(probeTrivialRawEvidence(rawText: artifact.text + malformedRow + "\n") == nil)
  }
  // Every figure is a singleton fact. A second copy, even byte-identical, is
  // a contradictory transcription rather than redundant evidence.
  #expect(
    probeTrivialRawEvidence(
      rawText: artifact.text.replacingOccurrences(
        of: "rounds 4096\n", with: "rounds 4096\nrounds 4096\n")) == nil)

  // Armed-first alternation is the same interleaved experiment. The clock
  // rows, not adapter prose, determine which of the two valid orders was run.
  let reversed = try #require(
    ReferenceEvidenceKit.probeTrivialRawArtifact(
      input: probeRawInput(unarmed: unarmed, armed: armed, armedFirst: true)))
  #expect(probeTrivialRawEvidence(rawText: reversed.text) != nil)

  let fractionalArmed = unarmed.map { $0 + 40 * probeTrivialOverheadRounds + 1 }
  let fractional = try #require(
    ReferenceEvidenceKit.probeTrivialRawArtifact(
      input: probeRawInput(unarmed: unarmed, armed: fractionalArmed)))
  #expect(fractional.overheadMeasurement == "40.000244140625")
  #expect(probeTrivialRawEvidence(rawText: fractional.text)?.overheadNanoseconds == 40)

  let subnanosecondArmed = unarmed.map { $0 + 1 }
  let subnanosecond = try #require(
    ReferenceEvidenceKit.probeTrivialRawArtifact(
      input: probeRawInput(unarmed: unarmed, armed: subnanosecondArmed)))
  #expect(subnanosecond.overheadMeasurement == "0.000244140625")
  #expect(probeTrivialRawEvidence(rawText: subnanosecond.text)?.overheadNanoseconds == 0)

  #expect(
    ReferenceEvidenceKit.probeTrivialRawArtifact(
      input: probeRawInput(
        unarmed: Array(unarmed.dropLast()), armed: armed)) == nil)
  #expect(
    ReferenceEvidenceKit.probeTrivialRawArtifact(
      input: probeRawInput(cost: 0, unarmed: unarmed, armed: armed)) == nil)
  #expect(
    ReferenceEvidenceKit.probeTrivialRawArtifact(
      input: probeRawInput(unarmed: unarmed, armed: unarmed)) == nil)

  // A timestamp row is evidence only when its exact subtraction is the round
  // total. Dropping one nanosecond from the clock interval falsifies that
  // arithmetic even when every total row is otherwise internally consistent.
  var inconsistent = probeRawInput(unarmed: unarmed, armed: armed)
  inconsistent = ProbeTrivialRawInput(
    verifiedWorstCaseInstructions: 12,
    unarmedRoundTotalsNanoseconds: unarmed,
    armedRoundTotalsNanoseconds: armed,
    unarmedRoundStartsNanoseconds: inconsistent.unarmedRoundStartsNanoseconds,
    unarmedRoundEndsNanoseconds: inconsistent.unarmedRoundEndsNanoseconds.enumerated().map {
      $0.offset == 0 ? $0.element - 1 : $0.element
    },
    armedRoundStartsNanoseconds: inconsistent.armedRoundStartsNanoseconds,
    armedRoundEndsNanoseconds: inconsistent.armedRoundEndsNanoseconds)
  #expect(ReferenceEvidenceKit.probeTrivialRawArtifact(input: inconsistent) == nil)

  // Rounds whose clock intervals overlap are not alternating measurements.
  // Move the first armed start inside the first unarmed round while leaving
  // every interval's subtraction exact.
  let interleavedClocks = probeInterleavingClocks(unarmed: unarmed, armed: armed)
  var overlappingArmedStarts = interleavedClocks.armedStarts
  overlappingArmedStarts[0] = interleavedClocks.unarmedStarts[0] + 1
  let overlapping = ProbeTrivialRawInput(
    verifiedWorstCaseInstructions: 12,
    unarmedRoundTotalsNanoseconds: unarmed,
    armedRoundTotalsNanoseconds: armed,
    unarmedRoundStartsNanoseconds: interleavedClocks.unarmedStarts,
    unarmedRoundEndsNanoseconds: interleavedClocks.unarmedEnds,
    armedRoundStartsNanoseconds: overlappingArmedStarts,
    armedRoundEndsNanoseconds: overlappingArmedStarts.enumerated().map {
      $0.element + armed[$0.offset]
    })
  #expect(ReferenceEvidenceKit.probeTrivialRawArtifact(input: overlapping) == nil)

  // Seven control rounds followed by seven probe rounds is a batch experiment,
  // not interleaving, even though each indexed pair does not overlap. The
  // cross-repetition clock chain rejects it.
  var clock: UInt64 = 1_000_000
  var batchUnarmedStarts: [UInt64] = []
  var batchUnarmedEnds: [UInt64] = []
  var batchArmedStarts: [UInt64] = []
  var batchArmedEnds: [UInt64] = []
  for total in unarmed {
    batchUnarmedStarts.append(clock)
    clock += total
    batchUnarmedEnds.append(clock)
    clock += 97
  }
  for total in armed {
    batchArmedStarts.append(clock)
    clock += total
    batchArmedEnds.append(clock)
    clock += 97
  }
  let batched = ProbeTrivialRawInput(
    verifiedWorstCaseInstructions: 12,
    unarmedRoundTotalsNanoseconds: unarmed,
    armedRoundTotalsNanoseconds: armed,
    unarmedRoundStartsNanoseconds: batchUnarmedStarts,
    unarmedRoundEndsNanoseconds: batchUnarmedEnds,
    armedRoundStartsNanoseconds: batchArmedStarts,
    armedRoundEndsNanoseconds: batchArmedEnds)
  #expect(ReferenceEvidenceKit.probeTrivialRawArtifact(input: batched) == nil)
}

@Test func performanceCapturePairPreflightRequiresAnExactDecimalMeasurementAndRawSuffix() throws {
  let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let ref = try kitReference()
  let collection = UUID()
  let key = "switch.same-process-us"
  let input = PerformanceCaptureInput(
    budget: key, system: "tarwin", trial: 1, execution: "execution-0001",
    machineProcessors: 8, measurementCores: 8, workload: "laboratory-context-switch",
    workloadVersion: "1.0", configurationUTF8: "same process switch configuration",
    compiler: nil, compilerOptionsUTF8: "", samples: 128, independent: true,
    isolated: true, rawComplete: true)
  let prefix = try #require(
    ReferenceEvidenceKit.performanceCapturePrefix(
      inventoryRow: ref.row, collectionID: collection.uuidString, input: input))
  let stem = rootURL.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data((prefix + "raw performance observations\n").utf8).write(
    to: stem.appendingPathExtension("log"))
  let row = try #require(
    ReferenceEvidenceKit.performanceMeasurementRecord(
      inventoryRow: ref.row, key: key, system: "tarwin", trial: 1, value: "0.75"))
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
  #expect(
    ReferenceEvidenceKit.performanceMeasurementRecord(
      inventoryRow: ref.row, key: key, system: "tarwin", trial: 1, value: "0") == nil)
  #expect(
    ReferenceEvidenceKit.performanceMeasurementRecord(
      inventoryRow: ref.row, key: key, system: "linux", trial: 1, value: "0.75") == nil)
  #expect(
    ReferenceEvidenceKit.validPerformanceCapturePair(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key, system: "tarwin", trial: 1))

  let wrongUnitRow = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin, "1",
    "0.75", "nanoseconds",
  ].joined(separator: "\t")
  try Data(wrongUnitRow.utf8).write(to: stem.appendingPathExtension("tsv"))
  #expect(
    !ReferenceEvidenceKit.validPerformanceCapturePair(
      archiveRoot: rootURL.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: key, system: "tarwin", trial: 1))
}

private func performanceSeriesFixture() throws -> (URL, Reference, Budget, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let ref = try kitReference()
  let budget = try #require(budgets(false).first { $0.name == "metadata.lookup" })
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  return (root, ref, budget, collection)
}

@Test func performanceSeriesPreflightAcceptsCompleteMethodEvidenceEvenWhenAdverse() throws {
  let (root, ref, budget, collection) = try performanceSeriesFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeFullPerformanceSeries(
    root: root, ref: ref, budget: budget, collection: collection,
    tarwinValue: "80", comparatorValue: "100")
  #expect(
    ReferenceEvidenceKit.performanceSeriesMethodPreflight(
      archiveRoot: root.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: budget.name) == .valid)
}

@Test func performanceSeriesPreflightTreatsAQemuSeriesAsInapplicableMissingEvidence() throws {
  let row = "qemu-suite\tx64\tvm\timage\tno\tno\tvmx"
  #expect(
    ReferenceEvidenceKit.performanceSeriesMethodPreflight(
      archiveRoot: FileManager.default.temporaryDirectory.path, inventoryRow: row,
      collectionID: UUID().uuidString, key: "metadata.lookup") == .missingEvidence)
}

@Test func performanceSeriesPreflightReportsAnIncompleteSeriesAsMissingEvidence() throws {
  let (root, ref, budget, collection) = try performanceSeriesFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeFullPerformanceSeries(
    root: root, ref: ref, budget: budget, collection: collection,
    tarwinValue: "96", comparatorValue: "100")
  try FileManager.default.removeItem(
    at: root.appendingPathComponent(ref.serial + "/" + budget.name + "/linux-ext4-10.log"))
  #expect(
    ReferenceEvidenceKit.performanceSeriesMethodPreflight(
      archiveRoot: root.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: budget.name) == .missingEvidence)
}

@Test func performanceSeriesPreflightRequiresComparatorProvenance() throws {
  let (root, ref, budget, collection) = try performanceSeriesFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeFullPerformanceSeries(
    root: root, ref: ref, budget: budget, collection: collection,
    tarwinValue: "96", comparatorValue: "100")
  try FileManager.default.removeItem(
    at: root.appendingPathComponent(
      ref.serial + "/reference/linux-comparator-build.tsv"))
  #expect(
    ReferenceEvidenceKit.performanceSeriesMethodPreflight(
      archiveRoot: root.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: budget.name) == .missingEvidence)
}

@Test func performanceSeriesPreflightDetectsAReusedExecutionIdentity() throws {
  let (root, ref, budget, collection) = try performanceSeriesFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeFullPerformanceSeries(
    root: root, ref: ref, budget: budget, collection: collection,
    tarwinValue: "96", comparatorValue: "100")
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "tarwin", trial: 4, value: 96,
    collection: collection, execution: "execution-linux-ext4-4")
  #expect(
    ReferenceEvidenceKit.performanceSeriesMethodPreflight(
      archiveRoot: root.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: budget.name) == .methodFailure)
}

@Test func performanceSeriesPreflightDetectsAnInconsistentWorkloadConfiguration() throws {
  let (root, ref, budget, collection) = try performanceSeriesFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeFullPerformanceSeries(
    root: root, ref: ref, budget: budget, collection: collection,
    tarwinValue: "96", comparatorValue: "100")
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "linux-ext4", trial: 6, value: 100,
    collection: collection, configuration: referenceTestDigest("mutated comparator configuration"))
  #expect(
    ReferenceEvidenceKit.performanceSeriesMethodPreflight(
      archiveRoot: root.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: budget.name) == .methodFailure)
}

@Test func performanceSeriesPreflightDetectsAContradictoryMachinePopulation() throws {
  let (root, ref, budget, collection) = try performanceSeriesFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  try writeFullPerformanceSeries(
    root: root, ref: ref, budget: budget, collection: collection,
    tarwinValue: "96", comparatorValue: "100")
  try writePerformanceCapture(
    root: root, ref: ref, budget: budget, system: "linux-btrfs", trial: 2, value: 100,
    collection: collection, machineProcessors: 7, measurementCores: 7)
  #expect(
    ReferenceEvidenceKit.performanceSeriesMethodPreflight(
      archiveRoot: root.path, inventoryRow: ref.row, collectionID: collection.uuidString,
      key: budget.name) == .methodFailure)
}
