import Foundation
import Testing

@testable import Acceptance

private func writeCoverageCapture(
  root: URL, ref: Reference, key: String, result: String, lines: [String]
) throws {
  let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1")
  try FileManager.default.createDirectory(
    at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data((lines + ["raw target coverage transcript follows"]).joined(separator: "\n").utf8)
    .write(to: stem.appendingPathExtension("log"))
  let row = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, key, "tarwin", ref.tarwin, "1", result,
  ].joined(separator: "\t")
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
}

func makeObjectCoverageCapture(
  root: URL, ref: Reference, collection: UUID, result: String = "pass",
  collectionField: String? = nil, outcomeOverride: String? = nil, omitFirst: Bool = false,
  terminator: Bool = true
) throws {
  let key = "objects.types-rights-signals"
  var lines = [
    "tarwin-object-coverage\tv1\t26.11.1",
    "collection\t" + (collectionField ?? collection.uuidString),
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
  ]
  var rows = objectTypeDefinitions.map {
    "object-type\t\($0.code)\t" + ($0.disposition == "defined" ? "defined-pass" : "reserved-rejected")
  }
  rows += objectRightDefinitions.map { "object-right\t\($0.bit)\tenforced" }
  rows += objectSignalDefinitions.map { "object-signal\t\($0.bit)\tobserved" }
  if omitFirst { rows.removeFirst() }
  if let outcomeOverride, !rows.isEmpty {
    var fields = rows[0].components(separatedBy: "\t")
    fields[2] = outcomeOverride
    rows[0] = fields.joined(separator: "\t")
  }
  lines += rows
  if terminator { lines.append("end\ttarwin-object-coverage") }
  try writeCoverageCapture(root: root, ref: ref, key: key, result: result, lines: lines)
}

func makeSyscallCoverageCapture(
  root: URL, ref: Reference, key: String, collection: UUID, result: String = "pass",
  collectionField: String? = nil, outcomeOverride: String? = nil, omitFirst: Bool = false,
  wrongFirstSymbol: Bool = false, terminator: Bool = true
) throws {
  let wanted = key == "syscall.valid-index" ? "valid-executed" : "invalid-rejected"
  var lines = [
    "tarwin-syscall-coverage\tv1\t26.11.1",
    "collection\t" + (collectionField ?? collection.uuidString),
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
  ]
  var rows = syscallCallDefinitions.map {
    "call\t\($0.number)\t\($0.symbol)\t\(wanted)"
  }
  if omitFirst { rows.removeFirst() }
  if wrongFirstSymbol, !rows.isEmpty {
    var fields = rows[0].components(separatedBy: "\t")
    fields[2] = "wrongSymbol"
    rows[0] = fields.joined(separator: "\t")
  }
  if let outcomeOverride, !rows.isEmpty {
    var fields = rows[0].components(separatedBy: "\t")
    fields[3] = outcomeOverride
    rows[0] = fields.joined(separator: "\t")
  }
  lines += rows
  if terminator { lines.append("end\ttarwin-syscall-coverage") }
  try writeCoverageCapture(root: root, ref: ref, key: key, result: result, lines: lines)
}

func makeDiagnosticCoverageCapture(
  root: URL, ref: Reference, key: String, collection: UUID, result: String = "pass",
  collectionField: String? = nil, responseOverride: String? = nil, wrongCode: Bool = false,
  extraRow: Bool = false, terminator: Bool = true
) throws {
  let definition = try #require(diagnosticDefinition(forKey: key))
  var lines = [
    "tarwin-diagnostic-health\tv1\t26.11.1",
    "collection\t" + (collectionField ?? collection.uuidString),
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    "diagnostic\t\(wrongCode ? "TARWIN-P0007" : definition.code)\t\(responseOverride ?? definition.response)",
  ]
  if extraRow { lines.append(definition.row) }
  if terminator { lines.append("end\ttarwin-diagnostic-health") }
  try writeCoverageCapture(root: root, ref: ref, key: key, result: result, lines: lines)
}

func makeLoaderRelocationCoverageCapture(
  root: URL, ref: Reference, collection: UUID, result: String = "pass",
  collectionField: String? = nil, authenticatedOutcomeOverride: String? = nil,
  omitFirst: Bool = false, terminator: Bool = true
) throws {
  let key = "loader.relocations"
  var lines = [
    "tarwin-loader-relocation-coverage\tv1\t26.11.1",
    "collection\t" + (collectionField ?? collection.uuidString),
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
  ]
  var rows = loaderRelocationDefinitions.map {
    "loader-relocation\t\($0.kind)\t\($0.outcome(arch: ref.arch))"
  }
  if omitFirst { rows.removeFirst() }
  if let authenticatedOutcomeOverride, rows.count > 1 {
    var fields = rows[1].components(separatedBy: "\t")
    fields[2] = authenticatedOutcomeOverride
    rows[1] = fields.joined(separator: "\t")
  }
  lines += rows
  if terminator { lines.append("end\ttarwin-loader-relocation-coverage") }
  try writeCoverageCapture(root: root, ref: ref, key: key, result: result, lines: lines)
}

private func coverageFixture() throws -> (URL, Reference, UUID) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tvirt\ttrain\tno\tno"))
  return (root, ref, UUID())
}

@Test func objectCoveragePassRequiresEveryTypeRightAndSignal() throws {
  let (root, ref, id) = try coverageFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "objects.types-rights-signals"
  try makeObjectCoverageCapture(root: root, ref: ref, collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)
}

@Test func objectCoverageMissingStructureIsNotVerifiedAndWrongOutcomeFails() throws {
  let (root, ref, id) = try coverageFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "objects.types-rights-signals"
  try makeObjectCoverageCapture(root: root, ref: ref, collection: id, omitFirst: true)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeObjectCoverageCapture(root: root, ref: ref, collection: id, terminator: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeObjectCoverageCapture(
    root: root, ref: ref, collection: id, collectionField: UUID().uuidString)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeObjectCoverageCapture(root: root, ref: ref, collection: id, outcomeOverride: "missing")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)

  try makeObjectCoverageCapture(root: root, ref: ref, collection: id)
  let log = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
    .appendingPathComponent("tarwin-1.log")
  let text = try String(contentsOf: log, encoding: .utf8)
  try Data(text.replacingOccurrences(
    of: "end\ttarwin-object-coverage\n", with: "end\ttarwin-object-coverage-junk\n").utf8)
    .write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)

  // A fake end-prefixed row is not coverage data and must not make the
  // parser stop before malformed or missing rows ahead of the real terminator.
  try makeObjectCoverageCapture(root: root, ref: ref, collection: id)
  let validText = try String(contentsOf: log, encoding: .utf8)
  try Data(validText.replacingOccurrences(
    of: "end\ttarwin-object-coverage\n",
    with: "end\tnot-the-object-terminator\nend\ttarwin-object-coverage\n").utf8)
    .write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)

  // Raw target output may follow the terminated machine-readable prefix, but
  // the terminator itself still requires its LF.
  try Data((validText + "guest-controlled trailing output\n").utf8).write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)

  // Raw target output is opaque audit material, not UTF-8 evidence structure.
  // Invalid UTF-8 after the terminator cannot make an otherwise complete
  // capture malformed.
  var binaryRaw = Data(validText.utf8)
  binaryRaw.append(contentsOf: [0xff, 0xfe, 0x00, 0x1b])
  try binaryRaw.write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)

  try Data(validText.replacingOccurrences(
    of: "\nraw target coverage transcript follows", with: "").utf8).write(to: log)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)

  try makeObjectCoverageCapture(root: root, ref: ref, collection: id, result: "fail")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}

@Test func syscallCoveragePassRequiresEveryCallInEachMode() throws {
  let (root, ref, id) = try coverageFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  for key in ["syscall.valid-index", "syscall.invalid-index"] {
    try makeSyscallCoverageCapture(root: root, ref: ref, key: key, collection: id)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)
  }
}

@Test func syscallCoverageMissingStructureIsNotVerifiedAndWrongOutcomeFails() throws {
  let (root, ref, id) = try coverageFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "syscall.invalid-index"
  try makeSyscallCoverageCapture(root: root, ref: ref, key: key, collection: id, omitFirst: true)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeSyscallCoverageCapture(root: root, ref: ref, key: key, collection: id, wrongFirstSymbol: true)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeSyscallCoverageCapture(root: root, ref: ref, key: key, collection: id, terminator: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)

  for noncanonical in ["+1", "01"] {
    try makeSyscallCoverageCapture(root: root, ref: ref, key: key, collection: id)
    let log = root.appendingPathComponent(ref.serial).appendingPathComponent(key)
      .appendingPathComponent("tarwin-1.log")
    let text = try String(contentsOf: log, encoding: .utf8)
    try Data(text.replacingOccurrences(
      of: "call\t1\tauthorizationRequest",
      with: "call\t\(noncanonical)\tauthorizationRequest").utf8)
      .write(to: log)
    #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  }

  try makeSyscallCoverageCapture(root: root, ref: ref, key: key, collection: id, outcomeOverride: "accepted")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeSyscallCoverageCapture(root: root, ref: ref, key: key, collection: id, result: "fail")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}

@Test func loaderRelocationDefinitionsAreSpecExactAndArchitectureSpecific() throws {
  #expect(loaderRelocationDefinitions.map(\.kind) == ["relative", "authenticated-relative"])
  let arm = try #require(qemuSuiteReference("qemu-suite\taarch64\tvirt\ttrain\tno\tno"))
  let x64 = try #require(qemuSuiteReference("qemu-suite\tx64\tvirt\ttrain\tno\tno\tvmx"))
  let rv64 = try #require(qemuSuiteReference("qemu-suite\trv64\tvirt\ttrain\tno\tno"))
  #expect(loaderRelocationDefinitions[0].row(arch: arm.arch)
    == "loader-relocation\trelative\tnonempty-relr-decoded-image-base-added")
  #expect(loaderRelocationDefinitions[1].row(arch: arm.arch)
    == "loader-relocation\tauthenticated-relative\tnonempty-type-tag-validated-image-base-added-storage-signed")
  #expect(loaderRelocationDefinitions[1].row(arch: x64.arch)
    == "loader-relocation\tauthenticated-relative\tnonempty-type-tag-validated-image-base-added")
  #expect(loaderRelocationDefinitions[1].row(arch: rv64.arch)
    == "loader-relocation\tauthenticated-relative\tnonempty-type-tag-validated-image-base-added")

  let text = requiredDefinitions(arm, run: UUID())
  #expect(text.contains(
    "coverage\tloader.relocations\ttarwin-loader-relocation-coverage\tv1\tloader-relocation:executed\n"))
  for definition in loaderRelocationDefinitions {
    #expect(text.contains(definition.row(arch: arm.arch) + "\n"))
  }
}

@Test func loaderRelocationCoverageRequiresEveryKindAndExactArchitectureOutcome() throws {
  let (root, ref, id) = try coverageFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "loader.relocations"
  try makeLoaderRelocationCoverageCapture(root: root, ref: ref, collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)

  try makeLoaderRelocationCoverageCapture(root: root, ref: ref, collection: id, omitFirst: true)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeLoaderRelocationCoverageCapture(root: root, ref: ref, collection: id, terminator: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeLoaderRelocationCoverageCapture(
    root: root, ref: ref, collection: id, collectionField: UUID().uuidString)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)

  // On aarch64 an unsigned plain rebased authenticated relocation is a real
  // failure, not merely missing structure: the population row is present with
  // the wrong outcome.
  try makeLoaderRelocationCoverageCapture(
    root: root, ref: ref, collection: id,
    authenticatedOutcomeOverride: "nonempty-type-tag-validated-image-base-added")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeLoaderRelocationCoverageCapture(root: root, ref: ref, collection: id, result: "fail")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}

@Test func diagnosticDefinitionsAreSpecExactAndSealed() throws {
  #expect(diagnosticDefinitions.count == 23)
  #expect(diagnosticDefinitions.map(\.code) == [
    "TARWIN-K0001", "TARWIN-K0002", "TARWIN-K0003",
    "TARWIN-S0001", "TARWIN-S0002", "TARWIN-S0003", "TARWIN-S0004", "TARWIN-S0010",
    "TARWIN-B0001", "TARWIN-B0002", "TARWIN-B0003", "TARWIN-B0004",
    "TARWIN-D0001", "TARWIN-D0002", "TARWIN-D0003", "TARWIN-H0001",
    "TARWIN-P0001", "TARWIN-P0002", "TARWIN-P0003", "TARWIN-P0004", "TARWIN-P0005",
    "TARWIN-P0006", "TARWIN-P0007",
  ])
  let rows = Dictionary(uniqueKeysWithValues: diagnosticDefinitions.map { ($0.code, $0.response) })
  #expect(rows["TARWIN-K0001"] == "build-error")
  #expect(rows["TARWIN-S0002"] == "terminate-process")
  #expect(rows["TARWIN-S0003"] == "refuse-operation")
  #expect(rows["TARWIN-S0010"] == "jetsam-process")
  #expect(rows["TARWIN-B0003"] == "fall-back-to-other-slot")
  #expect(rows["TARWIN-D0001"] == "refuse-device-grant")
  #expect(rows["TARWIN-D0003"] == "restart-driver")
  #expect(rows["TARWIN-H0001"] == "report-feature-unavailable")
  #expect(rows["TARWIN-P0007"] == "panic-kernel")
  #expect(cases().filter { $0.hasPrefix("diagnostic.") }.count == 23)

  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tvirt\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  #expect(text.contains(
    "coverage\tdiagnostic.TARWIN-K0001\ttarwin-diagnostic-health\tv1\tdiagnostic:required-response\n"))
  #expect(text.contains("diagnostic\tTARWIN-K0001\tbuild-error\n"))
  #expect(text.contains("diagnostic\tTARWIN-P0007\tpanic-kernel\n"))
}

@Test func diagnosticCoverageRequiresExactCodeAndResponse() throws {
  let (root, ref, id) = try coverageFixture()
  defer { try? FileManager.default.removeItem(at: root) }
  let key = "diagnostic.TARWIN-K0001"
  try makeDiagnosticCoverageCapture(root: root, ref: ref, key: key, collection: id)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .passed)

  try makeDiagnosticCoverageCapture(root: root, ref: ref, key: key, collection: id, wrongCode: true)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeDiagnosticCoverageCapture(root: root, ref: ref, key: key, collection: id, extraRow: true)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeDiagnosticCoverageCapture(root: root, ref: ref, key: key, collection: id, terminator: false)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)
  try makeDiagnosticCoverageCapture(
    root: root, ref: ref, key: key, collection: id, collectionField: UUID().uuidString)
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missing)

  // A complete row for the required code but the wrong response is positive
  // evidence of failure, not malformed evidence.
  try makeDiagnosticCoverageCapture(
    root: root, ref: ref, key: key, collection: id, responseOverride: "panic-kernel")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
  try makeDiagnosticCoverageCapture(root: root, ref: ref, key: key, collection: id, result: "fail")
  #expect(suiteVerdict(root: root.path, ref: ref, key: key, collection: id) == .missed)
}
