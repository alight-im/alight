import Foundation

/// One machine-readable problem found while preflighting physical-reference
/// evidence. Diagnostics are adapter-facing harness output, not acceptance
/// evidence: a valid archive still has to satisfy the controller's sealed
/// receipt and scorer without relying on anything printed here.
public struct ReferenceEvidenceDiagnostic: Equatable, Sendable {
  /// Canonical artifact or evidence component, for example
  /// `reference-isa-features` or `performance-method-artifacts`.
  public let component: String
  /// Stable machine-readable failure vocabulary suitable for adapter logs.
  public let issue: String

  public init(component: String, issue: String) {
    self.component = component
    self.issue = issue
  }
}

/// The method facts a laboratory adapter commits to one performance budget.
/// Configuration and compiler-option payloads are reviewable UTF-8 text. The
/// canonical serializer encodes those bytes as lowercase hexadecimal and binds
/// their SHA-256 digest, so adapters do not reimplement digest or TSV framing.
public struct PerformanceMethodInput: Equatable, Sendable {
  public let budget: String
  public let workload: String
  public let workloadVersion: String
  public let configurationUTF8: String
  /// nil is the canonical `-` no-toolchain form. Compiler-bound budgets reject
  /// it; other budgets may use it when the measurement has no toolchain.
  public let compiler: String?
  public let compilerOptionsUTF8: String

  public init(
    budget: String, workload: String, workloadVersion: String,
    configurationUTF8: String, compiler: String?, compilerOptionsUTF8: String
  ) {
    self.budget = budget
    self.workload = workload
    self.workloadVersion = workloadVersion
    self.configurationUTF8 = configurationUTF8
    self.compiler = compiler
    self.compilerOptionsUTF8 = compilerOptionsUTF8
  }
}

/// The three canonical performance-method artifacts in the physical-reference
/// evidence population. The adapter writes these exact byte strings beside the
/// other reference artifacts before collection seals them.
public struct PerformanceMethodArtifacts: Equatable, Sendable {
  public let workloadVersionsTSV: String
  public let workloadConfigurationTSV: String
  public let compilerOptionsTXT: String
}

/// Provenance of the Linux comparator kernel used by performance gates. The
/// references are reviewable UTF-8 provenance pointers (for example upstream
/// release and configuration locations); they are encoded but not digest-bound
/// because they identify inputs rather than replace the immutable archived
/// configuration and compiler-option bytes.
public struct LinuxComparatorInput: Equatable, Sendable {
  public let kernelVersion: String
  public let kernelConfigurationUTF8: String
  public let compiler: String
  public let compilerOptionsUTF8: String
  public let kernelReleaseReferenceUTF8: String
  public let kernelConfigurationReferenceUTF8: String

  public init(
    kernelVersion: String, kernelConfigurationUTF8: String, compiler: String,
    compilerOptionsUTF8: String, kernelReleaseReferenceUTF8: String,
    kernelConfigurationReferenceUTF8: String
  ) {
    self.kernelVersion = kernelVersion
    self.kernelConfigurationUTF8 = kernelConfigurationUTF8
    self.compiler = compiler
    self.compilerOptionsUTF8 = compilerOptionsUTF8
    self.kernelReleaseReferenceUTF8 = kernelReleaseReferenceUTF8
    self.kernelConfigurationReferenceUTF8 = kernelConfigurationReferenceUTF8
  }
}

/// The variable facts in one §5.2 platform capability artifact. Rows whose
/// vocabulary has only one conforming value (all-DMA IOMMU coverage,
/// monotonic root-of-trust counters and present sealed storage) are emitted by
/// the serializer rather than repeated as inputs. The production parser still
/// validates every conditional pairing, architecture-specific IOMMU and
/// entropy vocabulary, exact version floor and byte minimum before any bytes
/// are returned.
public struct PlatformCapabilityInput: Equatable, Sendable {
  public let firmwareKind: String
  public let firmwareVersion: String
  public let firmwareVerification: String
  public let tableKind: String
  public let tableVersion: String
  public let iommuKind: String
  public let rootOfTrust: String
  public let memoryBytes: UInt64
  public let storageKind: String
  public let storageVersion: String
  public let storageBytes: UInt64
  public let randomSource: String

  public init(
    firmwareKind: String, firmwareVersion: String, firmwareVerification: String,
    tableKind: String, tableVersion: String, iommuKind: String, rootOfTrust: String,
    memoryBytes: UInt64, storageKind: String, storageVersion: String,
    storageBytes: UInt64, randomSource: String
  ) {
    self.firmwareKind = firmwareKind
    self.firmwareVersion = firmwareVersion
    self.firmwareVerification = firmwareVerification
    self.tableKind = tableKind
    self.tableVersion = tableVersion
    self.iommuKind = iommuKind
    self.rootOfTrust = rootOfTrust
    self.memoryBytes = memoryBytes
    self.storageKind = storageKind
    self.storageVersion = storageVersion
    self.storageBytes = storageBytes
    self.randomSource = randomSource
  }
}

/// The observed completion facts of one finite behavioral conformance case.
/// Keys are catalog case keys; `outcomes` is keyed by the case's sealed
/// behavior names. The serializer emits those rows in catalog order and keeps
/// explicit `completed-failed` and `failed-incomplete` observations as durable
/// FAIL evidence. `incomplete` is deliberately not serializable: it means the
/// case never finished the observation sequence, so the archive has missing
/// evidence rather than a behavioral result to interpret.
public struct BehaviorCaptureInput: Equatable, Sendable {
  public let key: String
  public let outcomes: [String: String]

  public init(key: String, outcomes: [String: String]) {
    self.key = key
    self.outcomes = outcomes
  }
}

/// The observed facts in one strict §32 limit-health capture. Numeric fields
/// are split by rule shape so a maximum measurement cannot accidentally carry
/// ring-range rows, while boolean fields describe what the mechanism actually
/// did rather than what the laboratory hoped it would do. The serializer
/// canonicalizes failing measurements too: conformance needs durable FAIL
/// evidence, not only artifacts for already-passing systems.
public struct LimitCaptureInput: Equatable, Sendable {
  public let key: String
  public let machineProcessors: UInt64
  public let concurrentActors: UInt64
  public let overrideExercised: Bool
  public let cleanupComplete: Bool
  public let partialSuccessNone: Bool
  public let concurrentUseExercised: Bool
  public let concurrentOvercommitNone: Bool
  public let concurrentCleanupComplete: Bool
  public let maximumBoundaryAccepted: UInt64?
  public let maximumBeyondRejected: UInt64?
  public let rangeLowerAccepted: UInt64?
  public let rangeUpperAccepted: UInt64?
  public let rangeBelowRejected: UInt64?
  public let rangeAboveRejected: UInt64?
  public let rangeNonPowerRejected: UInt64?

  public init(
    key: String, machineProcessors: UInt64, concurrentActors: UInt64,
    overrideExercised: Bool, cleanupComplete: Bool, partialSuccessNone: Bool,
    concurrentUseExercised: Bool, concurrentOvercommitNone: Bool,
    concurrentCleanupComplete: Bool, maximumBoundaryAccepted: UInt64? = nil,
    maximumBeyondRejected: UInt64? = nil, rangeLowerAccepted: UInt64? = nil,
    rangeUpperAccepted: UInt64? = nil, rangeBelowRejected: UInt64? = nil,
    rangeAboveRejected: UInt64? = nil, rangeNonPowerRejected: UInt64? = nil
  ) {
    self.key = key
    self.machineProcessors = machineProcessors
    self.concurrentActors = concurrentActors
    self.overrideExercised = overrideExercised
    self.cleanupComplete = cleanupComplete
    self.partialSuccessNone = partialSuccessNone
    self.concurrentUseExercised = concurrentUseExercised
    self.concurrentOvercommitNone = concurrentOvercommitNone
    self.concurrentCleanupComplete = concurrentCleanupComplete
    self.maximumBoundaryAccepted = maximumBoundaryAccepted
    self.maximumBeyondRejected = maximumBeyondRejected
    self.rangeLowerAccepted = rangeLowerAccepted
    self.rangeUpperAccepted = rangeUpperAccepted
    self.rangeBelowRejected = rangeBelowRejected
    self.rangeAboveRejected = rangeAboveRejected
    self.rangeNonPowerRejected = rangeNonPowerRejected
  }
}

/// The observed method facts of one strict performance capture. Configuration
/// and compiler options are supplied as reviewable UTF-8, exactly as in
/// `PerformanceMethodInput`; the canonical capture carries their SHA-256
/// digests. A nil compiler is the canonical no-toolchain form; options may
/// still be supplied when the laboratory needs durable evidence of that method
/// contradiction, because the parser represents the mismatched pair and health
/// evaluation fails it. Network flow and link-rate fields are meaningful only
/// for the sealed one-flow 100 GbE target and are rejected for every other key.
public struct PerformanceCaptureInput: Equatable, Sendable {
  public let budget: String
  public let system: String
  public let trial: Int
  public let execution: String
  public let machineProcessors: UInt64
  public let measurementCores: UInt64
  public let networkFlows: UInt64?
  public let networkLinkBitsPerSecond: UInt64?
  public let workload: String
  public let workloadVersion: String
  public let configurationUTF8: String
  public let compiler: String?
  public let compilerOptionsUTF8: String
  public let samples: UInt64
  public let independent: Bool
  public let isolated: Bool
  public let rawComplete: Bool

  public init(
    budget: String, system: String, trial: Int, execution: String,
    machineProcessors: UInt64, measurementCores: UInt64,
    networkFlows: UInt64? = nil, networkLinkBitsPerSecond: UInt64? = nil,
    workload: String, workloadVersion: String, configurationUTF8: String,
    compiler: String?, compilerOptionsUTF8: String, samples: UInt64,
    independent: Bool, isolated: Bool, rawComplete: Bool
  ) {
    self.budget = budget
    self.system = system
    self.trial = trial
    self.execution = execution
    self.machineProcessors = machineProcessors
    self.measurementCores = measurementCores
    self.networkFlows = networkFlows
    self.networkLinkBitsPerSecond = networkLinkBitsPerSecond
    self.workload = workload
    self.workloadVersion = workloadVersion
    self.configurationUTF8 = configurationUTF8
    self.compiler = compiler
    self.compilerOptionsUTF8 = compilerOptionsUTF8
    self.samples = samples
    self.independent = independent
    self.isolated = isolated
    self.rawComplete = rawComplete
  }
}

/// Measured target facts behind one trivial-probe overhead trial. The two
/// arrays are indexed by repetition: element zero is the first interleaved
/// unarmed-control/armed pair. Every total is the nanoseconds of one complete
/// 4,096-hit round, and its start/end clock values are the measurement's own
/// ordering evidence. The totals are measured facts, not derived best rows;
/// the canonical serializer computes the derivation so an adapter does not
/// transcribe it by hand. Clock values must be on one monotonic nanosecond
/// scale for the whole seven-pair series. The controller accepts either
/// unarmed-first or armed-first alternation, but not overlapping rounds or a
/// batch of every control round followed by every probe round.
public struct ProbeTrivialRawInput: Equatable, Sendable {
  public let verifiedWorstCaseInstructions: UInt64
  public let unarmedRoundTotalsNanoseconds: [UInt64]
  public let armedRoundTotalsNanoseconds: [UInt64]
  public let unarmedRoundStartsNanoseconds: [UInt64]
  public let unarmedRoundEndsNanoseconds: [UInt64]
  public let armedRoundStartsNanoseconds: [UInt64]
  public let armedRoundEndsNanoseconds: [UInt64]

  public init(
    verifiedWorstCaseInstructions: UInt64,
    unarmedRoundTotalsNanoseconds: [UInt64],
    armedRoundTotalsNanoseconds: [UInt64],
    unarmedRoundStartsNanoseconds: [UInt64],
    unarmedRoundEndsNanoseconds: [UInt64],
    armedRoundStartsNanoseconds: [UInt64],
    armedRoundEndsNanoseconds: [UInt64]
  ) {
    self.verifiedWorstCaseInstructions = verifiedWorstCaseInstructions
    self.unarmedRoundTotalsNanoseconds = unarmedRoundTotalsNanoseconds
    self.armedRoundTotalsNanoseconds = armedRoundTotalsNanoseconds
    self.unarmedRoundStartsNanoseconds = unarmedRoundStartsNanoseconds
    self.unarmedRoundEndsNanoseconds = unarmedRoundEndsNanoseconds
    self.armedRoundStartsNanoseconds = armedRoundStartsNanoseconds
    self.armedRoundEndsNanoseconds = armedRoundEndsNanoseconds
  }
}

/// Canonical raw trivial-probe figure evidence and the exact positional
/// decimal measurement its scored row must carry.
public struct ProbeTrivialRawArtifact: Equatable, Sendable {
  public let text: String
  public let overheadMeasurement: String

  public init(text: String, overheadMeasurement: String) {
    self.text = text
    self.overheadMeasurement = overheadMeasurement
  }
}

/// Preflight outcome for the cross-row method evidence of one performance
/// budget series. `.valid` means every planned measurement is present, exactly
/// represented and methodologically consistent; it does not mean the measured
/// geometric mean met the budget. Adverse measurements are valid evidence and
/// remain for final scoring. `.missingEvidence` covers absent or malformed
/// archive structure, while `.methodFailure` is durable contradictory evidence
/// such as shared interference, reused execution identities, inconsistent
/// workload configuration or a machine-population contradiction.
public enum PerformanceSeriesMethodPreflight: String, Equatable, Sendable {
  case valid
  case missingEvidence
  case methodFailure
}

/// Preflight outcome for one §32 limit capture. `.valid` means the archived
/// pair is interpretable, internally consistent method evidence and correctly
/// cross-bound to the machine-width artifact; it does not mean the measured
/// boundary met the specification. A wrong boundary remains durable FAIL
/// evidence for final scoring rather than a preflight format error.
public enum LimitCaptureMethodPreflight: String, Equatable, Sendable {
  case valid
  case missingEvidence
  case methodFailure
}

private func publicCollection(_ collectionID: String) -> UUID? {
  guard let collection = UUID(uuidString: collectionID), collectionID == collection.uuidString
  else { return nil }
  return collection
}

/// Physical reference evidence exists only for an inventory row complete
/// enough for the controller to collect it: native storage must be explicitly
/// inventoried (including the explicit `storage=none` form) and x64 must name
/// its VMX/SVM backend. Serialization uses the same admission rule as the
/// runner rather than producing artifacts for a machine row that can never
/// enter a valid collection.
private func admissiblePhysicalReference(row: String) -> Reference? {
  guard let ref = reference(row), admissiblePhysicalReference(ref) else { return nil }
  return ref
}

/// Behavioral catalog evidence is planned both for physical references and
/// for the full three-ISA QEMU-suite rehearsal. The narrower milestone-only
/// `qemu` target is not a §34.1 behavior collection and cannot form these
/// rows. Physical rows use exactly the controller's inventory admission rule.
private func admissibleBehaviorReference(row: String) -> Reference? {
  guard let ref = canonicalInventoryReference(row) else { return nil }
  switch ref.target {
  case .physical:
    return admissiblePhysicalReference(ref) ? ref : nil
  case .qemuSuite:
    return ref
  case .qemu:
    return nil
  }
}


/// A serializer must never produce a file the controller will reject solely
/// for exceeding the sealed artifact bound. Inputs already live in memory, but
/// the byte-size check is part of canonical artifact construction rather than
/// a later preflight surprise.
private func boundedReferenceArtifact(_ text: String) -> String? {
  text.utf8.count <= referenceEvidenceArtifactMaximumBytes ? text : nil
}

private func methodArtifactText(
  name: String, ref: Reference, collection: UUID, rows: [String]
) -> String {
  ([
    name + "\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "arch\t" + ref.arch,
    "serial\t" + ref.serial,
  ] + rows + ["end\t" + name]).joined(separator: "\n") + "\n"
}

/// Canonicalizes one inventory row using the same parsers as the controller.
/// Returning the canonical row rather than merely a boolean catches whitespace
/// or field-order drift before it is copied into per-machine evidence.
private func canonicalInventoryReference(_ row: String) -> Reference? {
  if let physical = reference(row) { return physical }
  if let qemu = qemuReference(row) { return qemu }
  if let suite = qemuSuiteReference(row) { return suite }
  return nil
}

private func canonicalInventoryRow(_ row: String) -> String? {
  canonicalInventoryReference(row)?.row
}

/// Validates and canonicalizes the controller-owned collection manifest. The
/// uppercase collection identifier and sorted canonical rows are part of the
/// evidence format; laboratory convenience orderings are malformed input, not
/// equivalent inventories.
private func canonicalCollectionManifest(_ text: String) -> (id: UUID, rows: [String], text: String)? {
  guard text.hasSuffix("\n"), !text.contains("\r") else { return nil }
  var lines = text.components(separatedBy: "\n")
  lines.removeLast()
  guard let idText = lines.first, lines.count >= 2,
    let collection = UUID(uuidString: idText), idText == collection.uuidString
  else { return nil }
  let rows = Array(lines.dropFirst())
  let parsedRows = rows.map(canonicalInventoryReference)
  let references = parsedRows.compactMap { $0 }
  guard references.count == rows.count else { return nil }
  var serials = Set<String>()
  guard references.allSatisfy({ serials.insert($0.serial.lowercased()).inserted })
  else { return nil }
  let canonical = references.map(\.row)
  guard rows == canonical.sorted() else { return nil }
  return (collection, rows, idText + "\n" + rows.joined(separator: "\n") + "\n")
}

/// The systems for which one budget has planned evidence rows. Absolute
/// gates have only Tarwin rows, best-filesystem gates have the two independent
/// Linux comparator populations and every other comparative gate has Tarwin
/// plus its one named baseline.
private func performanceEvidenceSystems(_ budget: Budget) -> [String] {
  if budget.baseline == "absolute" { return ["tarwin"] }
  if budget.baseline == "best-fs" { return ["tarwin", "linux-ext4", "linux-btrfs"] }
  return ["tarwin", budget.baseline]
}

/// Canonical serialization and preflight support for physical-reference
/// evidence. These operations implement the same wire contracts as the
/// acceptance controller rather than a parallel laboratory dialect, including
/// positional capture prefixes and cross-row performance-method inspection.
/// They do not make evidence true: the laboratory adapter still owns hardware
/// discovery, measurement execution and immutable archival review.
public enum ReferenceEvidenceKit {
  /// The exact `reference/evidence.tsv` record binding a collection and
  /// inventory row to the canonical artifact population. The optional x64
  /// backend is not part of this record; it is bound by the ISA artifact.
  public static func evidenceRecord(
    inventoryRow: String, collectionID: String
  ) -> String? {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow)
    else { return nil }
    var lines = [
      "tarwin-reference-evidence\tv1\t26.11.1",
      "collection\t" + collection.uuidString,
      "arch\t" + ref.arch,
      "isa-target\t" + referenceISATarget(ref.arch),
      "serial\t" + ref.serial,
      "tarwin-build\t" + ref.tarwin,
      "linux-build\t" + ref.linux,
    ]
    lines += referenceEvidenceArtifacts.map { "artifact\t" + $0.role }
    lines.append("end\ttarwin-reference-evidence")
    return lines.joined(separator: "\n") + "\n"
  }

  /// The canonical positive reference-ISA feature inventory for a machine
  /// whose hardware discovery has established every mandatory facility on
  /// every logical processor. If discovery has not established that fact the
  /// machine is not a reference machine; emitting a weaker artifact is not a
  /// supported operation. x64 evidence must name exactly one VMX or SVM
  /// backend because their facility populations are architecturally distinct.
  public static func referenceISAArtifact(
    inventoryRow: String, logicalCPUs: UInt64, collectionID: String
  ) -> String? {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow),
      logicalCPUs >= 1, logicalCPUs <= referenceMaximumLogicalCPUs,
      !referenceISAFeatures(arch: ref.arch, backend: ref.backend).isEmpty
    else { return nil }
    return boundedReferenceArtifact(
      requiredReferenceISAFeatureEvidence(
        ref: ref, collection: collection, logicalCPUs: logicalCPUs))
  }

  /// Serializes strict §5.2 platform capability evidence and immediately
  /// round-trips it through the controller parser. Returning nil therefore
  /// means the claimed platform itself does not satisfy the machine-checkable
  /// minima or conditional vocabulary; the serializer never emits a weakened
  /// artifact for the laboratory to repair by hand.
  public static func platformCapabilitiesArtifact(
    inventoryRow: String, collectionID: String, input: PlatformCapabilityInput
  ) -> String? {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow)
    else { return nil }
    let text = [
      "tarwin-platform-capabilities\tv1\t26.11.1",
      "collection\t" + collection.uuidString,
      "arch\t" + ref.arch,
      "serial\t" + ref.serial,
      "firmware-kind\t" + input.firmwareKind,
      "firmware-version\t" + input.firmwareVersion,
      "firmware-verification\t" + input.firmwareVerification,
      "table-kind\t" + input.tableKind,
      "table-version\t" + input.tableVersion,
      "iommu-kind\t" + input.iommuKind,
      "iommu-coverage\tall-dma-capable",
      "root-of-trust\t" + input.rootOfTrust,
      "root-of-trust-counters\tmonotonic",
      "root-of-trust-sealed-storage\tpresent",
      "memory-bytes\t" + String(input.memoryBytes),
      "storage-kind\t" + input.storageKind,
      "storage-version\t" + input.storageVersion,
      "storage-bytes\t" + String(input.storageBytes),
      "random-source\t" + input.randomSource,
      "end\ttarwin-platform-capabilities",
    ].joined(separator: "\n") + "\n"
    guard platformCapabilityEvidence(text, ref: ref, collection: collection) != nil
    else { return nil }
    return boundedReferenceArtifact(text)
  }

  /// Validates the exact approved-inventory artifact payload. The payload is
  /// byte-for-byte the controller's collection manifest, so this operation is
  /// a canonicalization check rather than an opportunity to rewrite inventory
  /// rows inside one machine's evidence directory.
  public static func approvedInventoryArtifact(collectionManifest: String) -> String? {
    guard let manifest = canonicalCollectionManifest(collectionManifest) else { return nil }
    return boundedReferenceArtifact(manifest.text)
  }

  /// The complete physical machine-role population admitted by the controller.
  /// Laboratory adapters should choose from this list instead of carrying a
  /// second copy that can drift from the definitions sealed into a collection.
  public static let formFactorRoles: [String] = platformFormFactorRoles

  /// Serializes the canonical strict prefix of one physical form-factor
  /// capture. The adapter appends its raw physical-inventory observation bytes
  /// after this prefix and writes the same `role` as the final field of the
  /// capture's TSV result row. Returning nil is deliberate: an unknown role,
  /// malformed collection identifier or inadmissible inventory row cannot be
  /// canonicalized into evidence.
  public static func formFactorCapturePrefix(
    inventoryRow: String, collectionID: String, role: String
  ) -> String? {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow),
      platformFormFactorRoles.contains(role)
    else { return nil }
    return requiredFormFactorEvidence(ref: ref, collection: collection, role: role)
  }

  /// Revalidates the archived form-factor capture pair with the controller's
  /// exact acceptance parser. This is a preflight convenience for adapters:
  /// it detects stale collection binding, serial substitution, contradictory
  /// TSV/capture roles, header-only captures and malformed canonical row order
  /// before an expensive boot campaign, while final acceptance still reparses
  /// the sealed archive independently.
  public static func validFormFactorCapturePair(
    archiveRoot: String, inventoryRow: String, collectionID: String
  ) -> Bool {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow)
    else { return false }
    return formFactorEvidence(root: archiveRoot, ref: ref, collection: collection) != nil
  }

  /// Serializes the three strict performance-method artifacts in controller
  /// budget order. The input population must be exactly the budget population
  /// for the machine's battery inventory flag, keyed by canonical budget.
  /// Explicitly named workloads cannot be substituted, and compiler-bound
  /// budgets must carry a real compiler plus reviewable options. The returned
  /// artifacts are deterministic byte strings suitable for archival.
  public static func performanceMethodArtifacts(
    inventoryRow: String, collectionID: String, inputs: [PerformanceMethodInput]
  ) -> PerformanceMethodArtifacts? {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow)
    else { return nil }
    let keys = budgets(ref.battery).map(\.name)
    guard inputs.count == keys.count, Set(inputs.map(\.budget)).count == inputs.count,
      Set(inputs.map(\.budget)) == Set(keys)
    else { return nil }
    var byBudget: [String: PerformanceMethodInput] = [:]
    for input in inputs {
      guard safeID(input.workload), safeID(input.workloadVersion),
        performanceRequiredWorkload(input.budget).map({ $0 == input.workload }) ?? true
      else { return nil }
      if performanceCompilerBound(input.budget) {
        guard let compiler = input.compiler, compiler != "-", safeID(compiler) else { return nil }
      } else if let compiler = input.compiler {
        guard compiler != "-", safeID(compiler) else { return nil }
      } else {
        // The canonical no-toolchain row has `-` in every compiler field.
        // Discarding nonempty options here would silently erase a method fact.
        guard input.compilerOptionsUTF8.isEmpty else { return nil }
      }
      byBudget[input.budget] = input
    }

    var versionRows: [String] = []
    var configurationRows: [String] = []
    var compilerRows: [String] = []
    for key in keys {
      guard let input = byBudget[key] else { return nil }
      versionRows.append([
        "budget", key, input.workload, input.workloadVersion,
      ].joined(separator: "\t"))
      let configurationBytes = Array(input.configurationUTF8.utf8)
      let configurationDigest = configurationBytes.withUnsafeBytes {
        performanceSHA256Hex($0)
      }
      configurationRows.append([
        "budget", key, configurationDigest, referenceLowerHex(configurationBytes),
        "configuration-utf8-hex",
      ].joined(separator: "\t"))
      if let compiler = input.compiler {
        let optionBytes = Array(input.compilerOptionsUTF8.utf8)
        let optionsDigest = optionBytes.withUnsafeBytes { performanceSHA256Hex($0) }
        compilerRows.append([
          "budget", key, compiler, optionsDigest, referenceLowerHex(optionBytes),
          "options-utf8-hex",
        ].joined(separator: "\t"))
      } else {
        compilerRows.append([
          "budget", key, "-", "-", "-", "options-utf8-hex",
        ].joined(separator: "\t"))
      }
    }
    let versions = methodArtifactText(
      name: "tarwin-workload-versions", ref: ref, collection: collection,
      rows: versionRows)
    let configurations = methodArtifactText(
      name: "tarwin-workload-configuration", ref: ref, collection: collection,
      rows: configurationRows)
    let compilers = methodArtifactText(
      name: "tarwin-compiler-options", ref: ref, collection: collection,
      rows: compilerRows)
    guard let versions = boundedReferenceArtifact(versions),
      let configurations = boundedReferenceArtifact(configurations),
      let compilers = boundedReferenceArtifact(compilers),
      performanceMethodFacts(
        versionsText: versions, configurationsText: configurations,
        compilersText: compilers, ref: ref, collection: collection) != nil
    else { return nil }
    return PerformanceMethodArtifacts(
      workloadVersionsTSV: versions, workloadConfigurationTSV: configurations,
      compilerOptionsTXT: compilers)
  }

  /// Serializes the strict Linux comparator provenance artifact. The version
  /// must be a canonical upstream mainline release rather than a distribution
  /// label or release candidate; currency of "latest" remains laboratory
  /// review because an offline serializer cannot know the publication date.
  public static func linuxComparatorArtifact(
    inventoryRow: String, collectionID: String, input: LinuxComparatorInput
  ) -> String? {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow),
      validLinuxMainlineVersion(input.kernelVersion), safeID(input.compiler)
    else { return nil }
    let configuration = Array(input.kernelConfigurationUTF8.utf8)
    let options = Array(input.compilerOptionsUTF8.utf8)
    let releaseReference = Array(input.kernelReleaseReferenceUTF8.utf8)
    let configurationReference = Array(input.kernelConfigurationReferenceUTF8.utf8)
    let configurationDigest = configuration.withUnsafeBytes { performanceSHA256Hex($0) }
    let optionsDigest = options.withUnsafeBytes { performanceSHA256Hex($0) }
    let text = [
      "tarwin-linux-comparator-evidence\tv1\t26.11.1",
      "collection\t" + collection.uuidString,
      "arch\t" + ref.arch,
      "serial\t" + ref.serial,
      "linux-build\t" + ref.linux,
      "kernel-series\tmainline-stable",
      "kernel-version\t" + input.kernelVersion,
      "kernel-configuration\t" + configurationDigest + "\t" + referenceLowerHex(configuration)
        + "\tconfiguration-utf8-hex",
      "compiler\t" + input.compiler,
      "compiler-options\t" + optionsDigest + "\t" + referenceLowerHex(options)
        + "\toptions-utf8-hex",
      "kernel-release-reference\t" + referenceLowerHex(releaseReference)
        + "\treference-utf8-hex",
      "kernel-configuration-reference\t" + referenceLowerHex(configurationReference)
        + "\treference-utf8-hex",
      "end\ttarwin-linux-comparator-evidence",
    ].joined(separator: "\n") + "\n"
    // The serializer and parser are one contract, not merely adjacent text
    // formats. Never emit bytes the controller's own evidence parser would
    // reject, even if a future edit accidentally weakens one side first.
    guard linuxComparatorEvidence(text, ref: ref, collection: collection) != nil
    else { return nil }
    return boundedReferenceArtifact(text)
  }

  /// Serializes the canonical strict prefix of one finite behavioral §34.1
  /// capture. The adapter appends raw target observations after the
  /// terminator; those bytes are review evidence and are required by the
  /// archival parser. Behavior rows are emitted in the catalog's canonical
  /// order from typed outcomes, so a laboratory adapter cannot transpose the
  /// row kind, health prefix, behavior spelling or completion vocabulary.
  /// Failing observations are valid durable evidence; unknown behaviors,
  /// missing rows, incomplete sequences and cases outside the inventory row's
  /// required catalog cannot be canonicalized.
  public static func behaviorCapturePrefix(
    inventoryRow: String, collectionID: String, input: BehaviorCaptureInput
  ) -> String? {
    guard let collection = publicCollection(collectionID),
      let ref = admissibleBehaviorReference(row: inventoryRow),
      let format = behaviorEvidenceFormat(key: input.key),
      requiredCases(ref).contains(input.key),
      Set(input.outcomes.keys) == Set(format.behaviors)
    else { return nil }
    let outcomes = ["completed-passed", "completed-failed", "failed-incomplete"]
    var rows = [
      format.header,
      "collection\t" + collection.uuidString,
      "key\t" + input.key,
      "arch\t" + ref.arch,
      "build\t" + ref.tarwin,
    ]
    for behavior in format.behaviors {
      guard let outcome = input.outcomes[behavior], outcomes.contains(outcome)
      else { return nil }
      rows.append([format.rowKind, behavior, outcome].joined(separator: "\t"))
    }
    rows.append(format.terminator)
    let text = rows.joined(separator: "\n") + "\n"
    // Generated evidence and archived evidence are the same contract. The
    // parser intentionally returns a health object for explicit failure rows
    // as well as passing rows; both are meaningful measurements, while an
    // incomplete or malformed capture is not canonical evidence at all.
    guard behaviorCoverageHealth(
      lines: text.components(separatedBy: "\n"), key: input.key, ref: ref,
      collection: collection, format: format) != nil
    else { return nil }
    return text
  }

  /// Serializes the canonical TSV result row for one finite behavioral case.
  /// The adapter chooses only the observed `pass`/`fail` outcome; target,
  /// architecture, serial, build, system and trial binding are controller-
  /// owned fields. The key must belong to the inventory row's required
  /// catalog, preventing a well-formed row for an architecture-foreign or
  /// conditional facility from entering a collection.
  public static func behaviorResultRecord(
    inventoryRow: String, key: String, result: String
  ) -> String? {
    guard let ref = admissibleBehaviorReference(row: inventoryRow),
      behaviorEvidenceFormat(key: key) != nil,
      requiredCases(ref).contains(key), result == "pass" || result == "fail"
    else { return nil }
    return [
      "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin,
      "1", result,
    ].joined(separator: "\t") + "\n"
  }

  /// Revalidates one archived behavior result/capture pair with the exact
  /// controller parsers. The boolean covers interpretability only: explicit
  /// `completed-failed` or `failed-incomplete` behavior is valid FAIL
  /// evidence and therefore true here, while malformed binding, an incomplete
  /// sequence, a missing result row or a header-only capture is false. Final
  /// PASS/FAIL/NOT VERIFIED scoring remains the controller's independent
  /// decision over the sealed archive.
  public static func validBehaviorCapturePair(
    archiveRoot: String, inventoryRow: String, collectionID: String, key: String
  ) -> Bool {
    guard let collection = publicCollection(collectionID),
      let ref = admissibleBehaviorReference(row: inventoryRow),
      behaviorEvidenceFormat(key: key) != nil,
      requiredCases(ref).contains(key),
      ["pass", "fail"].contains(evidence(archiveRoot, ref, key, "tarwin", 1) ?? ""),
      catalogBehaviorCoverageHealth(
        root: archiveRoot, ref: ref, key: key, collection: collection) != nil
    else { return false }
    return true
  }

  /// Serializes the canonical strict prefix of one Tarwin §32 limit capture.
  /// The adapter appends the target's raw output bytes after the terminator;
  /// a prefix alone is deliberately not a complete capture. Physical rows
  /// must satisfy the controller's inventory admission rule, while QEMU-suite
  /// rows are accepted because the same on-target limit evidence is required
  /// there. Numeric rows must exactly match the key's rule shape, but their
  /// values are observations: a mechanism that misses the sealed boundary is
  /// serialized as valid FAIL evidence rather than silently corrected.
  public static func limitCapturePrefix(
    inventoryRow: String, collectionID: String, input: LimitCaptureInput
  ) -> String? {
    guard let collection = publicCollection(collectionID),
      let ref = canonicalInventoryReference(inventoryRow),
      let requirement = limitRequirements.first(where: { $0.key == input.key })
    else { return nil }
    switch ref.target {
    case .physical:
      guard admissiblePhysicalReference(ref) else { return nil }
    case .qemuSuite:
      break
    case .qemu:
      return nil
    }

    var rows = [
      "tarwin-limit-health\tv3\t26.11.1",
      "collection\t" + collection.uuidString,
      "key\t" + input.key,
      "arch\t" + ref.arch,
      "build\t" + ref.tarwin,
      "rule\t" + requirement.rule,
      "unit\t" + requirement.unit,
    ]
    if requirement.rule == "maximum" {
      guard let accepted = input.maximumBoundaryAccepted,
        let rejected = input.maximumBeyondRejected,
        input.rangeLowerAccepted == nil, input.rangeUpperAccepted == nil,
        input.rangeBelowRejected == nil, input.rangeAboveRejected == nil,
        input.rangeNonPowerRejected == nil
      else { return nil }
      rows += [
        "boundary-accepted\t" + String(accepted),
        "beyond-rejected\t" + String(rejected),
      ]
    } else {
      guard input.maximumBoundaryAccepted == nil, input.maximumBeyondRejected == nil,
        let lower = input.rangeLowerAccepted, let upper = input.rangeUpperAccepted,
        let below = input.rangeBelowRejected, let above = input.rangeAboveRejected,
        let nonPower = input.rangeNonPowerRejected
      else { return nil }
      rows += [
        "lower-boundary-accepted\t" + String(lower),
        "upper-boundary-accepted\t" + String(upper),
        "below-range-rejected\t" + String(below),
        "above-range-rejected\t" + String(above),
        "non-power-rejected\t" + String(nonPower),
      ]
    }
    rows += [
      "override\t" + (input.overrideExercised ? "exercised" : "not-applicable"),
      "cleanup\t" + (input.cleanupComplete ? "complete" : "incomplete"),
      "partial-success\t" + (input.partialSuccessNone ? "none" : "present"),
      "machine-processors\t" + String(input.machineProcessors),
      "concurrent-actors\t" + String(input.concurrentActors),
      "concurrent-use\t" + (input.concurrentUseExercised ? "exercised" : "not-exercised"),
      "concurrent-overcommit\t" + (input.concurrentOvercommitNone ? "none" : "present"),
      "concurrent-cleanup\t" + (input.concurrentCleanupComplete ? "complete" : "incomplete"),
    ]
    rows.append("end\ttarwin-limit-health")
    let text = rows.joined(separator: "\n") + "\n"
    // Round-trip the exact production parser before handing bytes to an
    // adapter. Canonical generation must never become a second wire format.
    guard limitHealth(text: text, ref: ref, key: input.key, collection: collection) != nil
    else { return nil }
    return text
  }

  /// Serializes measured trivial-probe round totals into the exact raw figure
  /// evidence the performance contract machine-checks. The adapter supplies
  /// measured totals, their start/end clock rows and the probe's verified cost;
  /// this operation derives best rows, integer per-hit quotient diagnostics
  /// and the exact decimal overhead measurement, rejects incomplete or
  /// clock-inconclusive input,
  /// and round-trips its output through the controller parser before exposing
  /// it. Zero round totals or a zero best-round difference mean the clock did
  /// not resolve the sealed experiment, so they are not serializable passing
  /// evidence.
  public static func probeTrivialRawArtifact(
    input: ProbeTrivialRawInput
  ) -> ProbeTrivialRawArtifact? {
    let repetitions = Int(probeTrivialOverheadMinimumSamples)
    guard input.verifiedWorstCaseInstructions != 0,
      input.unarmedRoundTotalsNanoseconds.count == repetitions,
      input.armedRoundTotalsNanoseconds.count == repetitions,
      input.unarmedRoundStartsNanoseconds.count == repetitions,
      input.unarmedRoundEndsNanoseconds.count == repetitions,
      input.armedRoundStartsNanoseconds.count == repetitions,
      input.armedRoundEndsNanoseconds.count == repetitions,
      input.unarmedRoundTotalsNanoseconds.allSatisfy({ $0 != 0 }),
      input.armedRoundTotalsNanoseconds.allSatisfy({ $0 != 0 }),
      let unarmedBest = input.unarmedRoundTotalsNanoseconds.min(),
      let armedBest = input.armedRoundTotalsNanoseconds.min()
    else { return nil }
    let difference = armedBest > unarmedBest ? armedBest - unarmedBest : 0
    let overhead = difference / probeTrivialOverheadRounds
    guard difference != 0 else { return nil }
    let measurement = probeTrivialExactMeasurement(differenceNanoseconds: difference)

    var rows = [
      "rounds \(probeTrivialOverheadRounds)",
      "repetitions \(probeTrivialOverheadMinimumSamples)",
      "verified-worst-case-instructions \(input.verifiedWorstCaseInstructions)",
      "unarmed-total-nanoseconds \(unarmedBest)",
      "unarmed-hit-nanoseconds \(unarmedBest / probeTrivialOverheadRounds)",
      "armed-total-nanoseconds \(armedBest)",
      "armed-hit-nanoseconds \(armedBest / probeTrivialOverheadRounds)",
      "hit-overhead-nanoseconds \(overhead)",
    ]
    for repetition in 0..<repetitions {
      let row = repetition + 1
      rows.append(
        "unarmed-repetition-\(row)-start-nanoseconds \(input.unarmedRoundStartsNanoseconds[repetition])")
      rows.append(
        "unarmed-repetition-\(row)-end-nanoseconds \(input.unarmedRoundEndsNanoseconds[repetition])")
      rows.append(
        "unarmed-repetition-\(row)-total-nanoseconds \(input.unarmedRoundTotalsNanoseconds[repetition])")
      rows.append(
        "armed-repetition-\(row)-start-nanoseconds \(input.armedRoundStartsNanoseconds[repetition])")
      rows.append(
        "armed-repetition-\(row)-end-nanoseconds \(input.armedRoundEndsNanoseconds[repetition])")
      rows.append(
        "armed-repetition-\(row)-total-nanoseconds \(input.armedRoundTotalsNanoseconds[repetition])")
    }
    let text = rows.joined(separator: "\n") + "\n"
    guard let roundTrip = probeTrivialRawEvidence(rawText: text),
      roundTrip.overheadNanoseconds == overhead,
      roundTrip.overheadDifferenceNanoseconds == difference,
      roundTrip.verifiedWorstCaseInstructions == input.verifiedWorstCaseInstructions
    else { return nil }
    return ProbeTrivialRawArtifact(text: text, overheadMeasurement: measurement)
  }

  /// Serializes the canonical strict prefix of one performance capture. The
  /// budget, system, trial and build identity are controller-owned facts; the
  /// adapter supplies only measured/provenance facts. Configuration and
  /// compiler options are digest-bound using the same SHA-256 and lowercase
  /// hexadecimal encoding as the sealed method artifacts. The result is
  /// round-tripped through the production parser, but observed booleans and
  /// counts are not forced to pass: a method failure should become durable
  /// FAIL evidence, not a serializer crash or a hand-edited capture.
  public static func performanceCapturePrefix(
    inventoryRow: String, collectionID: String, input: PerformanceCaptureInput
  ) -> String? {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow),
      let budget = budgets(ref.battery).first(where: { $0.name == input.budget }),
      (1...10).contains(input.trial), safeID(input.execution), safeID(input.workload),
      safeID(input.workloadVersion)
    else { return nil }
    guard performanceEvidenceSystems(budget).contains(input.system) else { return nil }
    if input.budget == performanceOneFlowLineRateKey {
      guard input.networkFlows != nil, input.networkLinkBitsPerSecond != nil else { return nil }
    } else {
      guard input.networkFlows == nil, input.networkLinkBitsPerSecond == nil else { return nil }
    }
    if let compiler = input.compiler {
      guard compiler != "-", safeID(compiler) else { return nil }
    }

    let configurationBytes = Array(input.configurationUTF8.utf8)
    let configurationDigest = configurationBytes.withUnsafeBytes { performanceSHA256Hex($0) }
    let compiler = input.compiler ?? "-"
    let compilerOptionsDigest: String
    if input.compiler == nil, input.compilerOptionsUTF8.isEmpty {
      compilerOptionsDigest = "-"
    } else {
      let optionBytes = Array(input.compilerOptionsUTF8.utf8)
      compilerOptionsDigest = optionBytes.withUnsafeBytes { performanceSHA256Hex($0) }
    }

    var rows = [
      "tarwin-performance-health\tv4\t26.11.1",
      "collection\t" + collection.uuidString,
      "key\t" + input.budget,
      "arch\t" + ref.arch,
      "serial\t" + ref.serial,
      "machine-processors\t" + String(input.machineProcessors),
      "measurement-cores\t" + String(input.measurementCores),
    ]
    if input.budget == performanceOneFlowLineRateKey {
      // The schema guard above proves these fields exist for the one budget
      // whose vocabulary carries them.
      rows += [
        "network-flows\t" + String(input.networkFlows ?? 0),
        "network-link-bits-per-second\t" + String(input.networkLinkBitsPerSecond ?? 0),
      ]
    }
    rows += [
      "system\t" + input.system,
      "build\t" + evidenceBuild(ref, system: input.system),
      "trial\t" + String(input.trial),
      "execution\t" + input.execution,
      "workload\t" + input.workload,
      "workload-version\t" + input.workloadVersion,
      "configuration\t" + configurationDigest,
      "compiler\t" + compiler,
      "compiler-options\t" + compilerOptionsDigest,
      "statistic\t" + performanceStatistic(input.budget),
      "unit\t" + budget.unit,
      "samples\t" + String(input.samples),
      "independent\t" + (input.independent ? "yes" : "no"),
      "interference\t" + (input.isolated ? "isolated" : "shared"),
      "raw-evidence\t" + (input.rawComplete ? "complete" : "incomplete"),
      "end\ttarwin-performance-health",
    ]
    let text = rows.joined(separator: "\n") + "\n"
    guard performanceHealth(
      text: text, ref: ref, key: input.budget, system: input.system, trial: input.trial,
      unit: budget.unit, collection: collection) != nil
    else { return nil }
    return text
  }

  /// Serializes the canonical TSV result row for one limit case. The adapter
  /// chooses only the observed `pass`/`fail` outcome; target, architecture,
  /// serial, build and trial binding are controller-owned fields. The row has
  /// one terminal newline, matching the archive's canonical single-record TSV
  /// representation.
  public static func limitResultRecord(
    inventoryRow: String, key: String, result: String
  ) -> String? {
    guard let ref = canonicalInventoryReference(inventoryRow),
      limitRequirements.contains(where: { $0.key == key }),
      result == "pass" || result == "fail"
    else { return nil }
    switch ref.target {
    case .physical:
      guard admissiblePhysicalReference(ref) else { return nil }
    case .qemuSuite:
      break
    case .qemu:
      return nil
    }
    return [
      "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin,
      "1", result,
    ].joined(separator: "\t") + "\n"
  }

  /// Serializes the canonical TSV measurement row for one performance sample.
  /// The value must already be exact positive positional decimal text in the
  /// budget's sealed unit; the serializer never converts through binary
  /// floating point and never changes units. Unknown comparator systems and
  /// trials outside the ten-run series cannot form planned evidence.
  public static func performanceMeasurementRecord(
    inventoryRow: String, key: String, system: String, trial: Int, value: String
  ) -> String? {
    guard let ref = admissiblePhysicalReference(row: inventoryRow),
      let budget = budgets(ref.battery).first(where: { $0.name == key }),
      performanceEvidenceSystems(budget).contains(system), (1...10).contains(trial),
      exactPositiveMeasurement(value) != nil
    else { return nil }
    return [
      "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, system,
      evidenceBuild(ref, system: system), String(trial), value, budget.unit,
    ].joined(separator: "\t") + "\n"
  }

  /// Revalidates one archived limit result/capture pair with the exact
  /// controller parsers. The boolean deliberately covers only the pair: the
  /// physical reference artifact preflight remains responsible for machine
  /// inventory cross-binding, and final scoring independently decides whether
  /// the observed behavior passes or fails. Raw bytes after the health prefix
  /// are required by the production parser, so a header-only capture is false.
  public static func validLimitCapturePair(
    archiveRoot: String, inventoryRow: String, collectionID: String, key: String
  ) -> Bool {
    guard let collection = publicCollection(collectionID),
      let ref = canonicalInventoryReference(inventoryRow),
      limitRequirements.contains(where: { $0.key == key }),
      ["pass", "fail"].contains(evidence(archiveRoot, ref, key, "tarwin", 1) ?? ""),
      limitHealth(root: archiveRoot, ref: ref, key: key, collection: collection) != nil
    else { return false }
    switch ref.target {
    case .physical: return admissiblePhysicalReference(ref)
    case .qemuSuite: return true
    case .qemu: return false
    }
  }

  /// Preflights one archived §32 limit capture with the same machine-width
  /// cross-binding final scoring uses. This is deliberately not the case
  /// verdict: a capture whose mechanism measured the wrong boundary is
  /// `.valid` when it is complete, internally consistent, clean and bound to
  /// the machine it ran on, because adverse behavior must remain reviewable
  /// FAIL evidence. Missing or malformed pairs and missing width artifacts
  /// are `.missingEvidence`; incomplete cleanup, partial success, unused or
  /// overcommitted concurrency, a wrong actor population, inconsistent
  /// one-beyond rows, an inapplicable override claim or contradiction of the
  /// sealed reference-ISA/QEMU machine width are `.methodFailure`.
  public static func limitCaptureMethodPreflight(
    archiveRoot: String, inventoryRow: String, collectionID: String, key: String
  ) -> LimitCaptureMethodPreflight {
    guard let collection = publicCollection(collectionID),
      let ref = canonicalInventoryReference(inventoryRow),
      let requirement = limitRequirements.first(where: { $0.key == key }),
      validLimitCapturePair(
        archiveRoot: archiveRoot, inventoryRow: inventoryRow,
        collectionID: collectionID, key: key),
      let health = limitHealth(root: archiveRoot, ref: ref, key: key, collection: collection)
    else { return .missingEvidence }
    guard health.methodConsistent(requirement) else { return .methodFailure }
    switch ref.target {
    case .physical:
      guard let machineProcessors = referenceLogicalCPUs(
        root: archiveRoot, ref: ref, collection: collection)
      else { return .missingEvidence }
      return health.machineProcessors == machineProcessors ? .valid : .methodFailure
    case .qemuSuite:
      // The full transcript-binding pass is archive admission. Method
      // preflight still reparses the strict execution artifact and verifies
      // every digest it carries, while avoiding a second O(transcript) scan
      // for every limit case in the same run.
      guard let execution = qemuExecutionEvidence(
        root: archiveRoot, ref: ref, collection: collection, validateTranscript: false)
      else { return .missingEvidence }
      return health.machineProcessors == execution.machineProcessors ? .valid : .methodFailure
    case .qemu:
      return .missingEvidence
    }
  }

  /// Revalidates one archived performance measurement/capture pair with the
  /// exact controller parsers, including the sealed unit and positive
  /// positional-decimal measurement representation. This is preflight only:
  /// a false result identifies a pair the controller cannot even interpret,
  /// while method correctness and budget outcome remain scorer decisions.
  public static func validPerformanceCapturePair(
    archiveRoot: String, inventoryRow: String, collectionID: String, key: String,
    system: String, trial: Int
  ) -> Bool {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow),
      let budget = budgets(ref.battery).first(where: { $0.name == key }),
      performanceEvidenceSystems(budget).contains(system), (1...10).contains(trial),
      let text = measurementEvidence(archiveRoot, ref, key, system, trial, unit: budget.unit),
      exactPositiveMeasurement(text) != nil,
      performanceHealth(
        root: archiveRoot, ref: ref, key: key, system: system, trial: trial,
        unit: budget.unit, collection: collection) != nil
    else { return false }
    return true
  }

  /// Preflights the complete ten-trial method series of one performance
  /// budget with the same cross-row inspection final scoring uses. This is
  /// deliberately not a budget verdict: a series whose exact measurements miss
  /// the threshold is still `.valid` when its evidence and method are complete,
  /// because adverse measurements must remain reviewable FAIL evidence. Use it
  /// before sealing an archive to catch absent captures, malformed exact rows,
  /// missing workload-method or Linux-comparator provenance, contradictory
  /// machine widths, inconsistent workload or compiler inputs,
  /// explicit interference/dependence, insufficient samples and reused
  /// execution identities without duplicating controller logic in the adapter. A
  /// malformed inventory row, a nonphysical target, an unknown budget key or a
  /// battery-only budget absent from this machine's population cannot form the
  /// requested series and is reported as `.missingEvidence` rather than as a
  /// measurement-method contradiction.
  public static func performanceSeriesMethodPreflight(
    archiveRoot: String, inventoryRow: String, collectionID: String, key: String
  ) -> PerformanceSeriesMethodPreflight {
    guard let collection = publicCollection(collectionID),
      let ref = admissiblePhysicalReference(row: inventoryRow),
      let budget = budgets(ref.battery).first(where: { $0.name == key })
    else { return .missingEvidence }
    switch inspectPerformanceSeries(
      root: archiveRoot, ref: ref, budget: budget, collection: collection)
    {
    case .missing: return .missingEvidence
    case .methodFailed: return .methodFailure
    case .valid: return .valid
    }
  }

  /// Preflights one physical inventory row and its archived reference
  /// evidence without treating the diagnostics as evidence. The empty array
  /// means every machine-checkable component is present and internally
  /// consistent; any nonempty array is an adapter/workflow problem to repair
  /// before an expensive collection or after a controller NOT VERIFIED row.
  public static func validate(
    archiveRoot: String, inventoryRow: String, collectionID: String
  ) -> [ReferenceEvidenceDiagnostic] {
    guard let collection = publicCollection(collectionID) else {
      return [ReferenceEvidenceDiagnostic(component: "collection", issue: "malformed-uuid")]
    }
    guard let ref = reference(inventoryRow) else {
      return [ReferenceEvidenceDiagnostic(component: "inventory-row", issue: "malformed-or-nonphysical")]
    }
    var diagnostics: [ReferenceEvidenceDiagnostic] = []
    func add(_ component: String, _ issue: String) {
      diagnostics.append(ReferenceEvidenceDiagnostic(component: component, issue: issue))
    }
    if ref.storage == nil {
      add("inventory-row", "missing-native-storage-inventory")
    }
    if ref.arch == "x64" && ref.backend == nil {
      add("inventory-row", "unidentified-x64-virtualization-backend")
    }

    let rootURL = URL(fileURLWithPath: archiveRoot).standardizedFileURL.resolvingSymlinksInPath()
    let directory = rootURL.appendingPathComponent(ref.serial).appendingPathComponent("reference")
    if !validReferenceEvidenceRecord(root: archiveRoot, ref: ref, collection: collection) {
      add("evidence-record", "missing-malformed-or-wrongly-bound")
    }

    var presentArtifacts: Set<String> = []
    for artifact in referenceEvidenceArtifacts {
      let url = directory.appendingPathComponent(artifact.file)
      if referenceArtifactExists(url) {
        presentArtifacts.insert(artifact.role)
      } else {
        add("reference-artifact/" + artifact.role, "missing-nonregular-empty-oversize-or-linked")
      }
    }

    if presentArtifacts.contains("reference-isa-features"),
      referenceLogicalCPUs(root: archiveRoot, ref: ref, collection: collection) == nil
    {
      add("reference-isa-features", "malformed-partial-or-inconsistent-all-core-population")
    }
    if presentArtifacts.contains("platform-capabilities"),
      platformCapabilityEvidence(root: archiveRoot, ref: ref, collection: collection) == nil
    {
      add("platform-capabilities", "malformed-or-contradicts-platform-minima")
    }
    if presentArtifacts.contains("workload-versions")
      && presentArtifacts.contains("workload-configuration")
      && presentArtifacts.contains("compiler-options")
      && performanceMethodFacts(root: archiveRoot, ref: ref, collection: collection) == nil
    {
      add("performance-method-artifacts", "malformed-incomplete-inconsistent-or-digest-mismatched")
    }
    if presentArtifacts.contains("linux-comparator-build"),
      linuxComparatorEvidence(root: archiveRoot, ref: ref, collection: collection) == nil
    {
      add("linux-comparator-build", "malformed-nonmainline-or-digest-mismatched")
    }
    if presentArtifacts.contains("approved-inventory"),
      !validApprovedInventoryArtifact(root: archiveRoot, ref: ref)
    {
      add("approved-inventory", "not-byte-identical-to-collection-manifest")
    }
    return diagnostics
  }

  /// Preflights one serial inside a physical collection archive. The archive
  /// manifest supplies the collection identifier and canonical inventory row,
  /// so the adapter cannot accidentally validate one machine against another
  /// machine's row. Exactly one physical row must name the serial.
  public static func validateArchive(
    archiveRoot: String, serial: String
  ) -> [ReferenceEvidenceDiagnostic] {
    let rootURL = URL(fileURLWithPath: archiveRoot).standardizedFileURL.resolvingSymlinksInPath()
    let manifestURL = rootURL.appendingPathComponent("collection.tsv")
    guard regularUnlinkedFile(manifestURL, maximum: 16 * 1024 * 1024),
      let text = try? String(contentsOf: manifestURL, encoding: .utf8),
      text.hasSuffix("\n"), !text.contains("\r")
    else {
      return [ReferenceEvidenceDiagnostic(component: "collection-manifest", issue: "missing-or-unreadable")]
    }
    var lines = text.components(separatedBy: "\n")
    lines.removeLast()
    guard let idText = lines.first, lines.count >= 2,
      let collection = UUID(uuidString: idText), idText == collection.uuidString
    else {
      return [ReferenceEvidenceDiagnostic(component: "collection-manifest", issue: "malformed-collection-id")]
    }
    guard let manifest = canonicalCollectionManifest(text) else {
      return [
        ReferenceEvidenceDiagnostic(
          component: "collection-manifest", issue: "noncanonical-or-malformed-inventory-rows")
      ]
    }
    let rows = manifest.rows
    let matches = rows.compactMap(reference).filter { $0.serial == serial }
    guard matches.count == 1 else {
      return [ReferenceEvidenceDiagnostic(component: "collection-manifest", issue: "serial-not-exactly-one-physical-row")]
    }
    return validate(archiveRoot: archiveRoot, inventoryRow: rows.first {
      reference($0)?.serial == serial
    } ?? "", collectionID: idText)
  }
}
