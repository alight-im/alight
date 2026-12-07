import Foundation
import Testing
import QemuExecutionEvidence

@testable import Acceptance

@Test func failedAdapterCannotBecomeASuccessfulArchivedCollection() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tyes\tno\tvmx"))
  let id = try #require(archiveID(root.path, [ref], create: true))
  #expect(!collect(try acceptanceTool("true"), root.path, ref, id))
  for sample in samples(ref) {
    let url = root.appendingPathComponent(ref.serial).appendingPathComponent(sample.stem)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    for ext in ["log", "tsv"] {
      try Data("placeholder: not a passing measurement".utf8).write(
        to: url.appendingPathExtension(ext))
    }
  }
  #expect(!collect(try acceptanceTool("false"), root.path, ref, id))
  #expect(!completedCollection(root.path, ref, id))
  try writeReferenceEvidence(root: root, ref: ref, collection: id)
  try #require(collect(try acceptanceTool("true"), root.path, ref, id))
  #expect(completedCollection(root.path, ref, id))
  #expect(!completedCollection(root.path, ref, UUID()))
  let sample = root.appendingPathComponent("board/hv.guest-linux/tarwin-1")
  for ext in ["tsv", "log"] {
    let url = sample.appendingPathExtension(ext)
    let original = try Data(contentsOf: url)
    try Data(repeating: 120, count: original.count).write(to: url)
    #expect(!completedCollection(root.path, ref, id))
    try original.write(to: url)
  }
  let changed = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tno\tno"))
  #expect(!completedCollection(root.path, changed, id))
  let url = root.appendingPathComponent("board.complete.tsv")
  let alt = root.appendingPathComponent("copy")
  try FileManager.default.moveItem(at: url, to: alt)
  try FileManager.default.createSymbolicLink(at: url, withDestinationURL: alt)
  #expect(!completedCollection(root.path, ref, id))
}

@Test func adapterOutputIsCapturedInsteadOfWrittenToTheControllerReport() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let adapter = root.appendingPathComponent("adapter")
  try Data("#!/bin/sh\necho adapter-stdout\necho adapter-stderr >&2\nexit 1\n".utf8)
    .write(to: adapter)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adapter.path)

  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tyes\tno\tvmx"))
  let id = try #require(archiveID(root.path, [ref], create: true))
  #expect(!collect(adapter.path, root.path, ref, id))
  let logURL = root.appendingPathComponent("board.adapter.log")
  let failedLog = try String(contentsOf: logURL, encoding: .utf8)
  #expect(failedLog.contains("adapter-stdout"))
  #expect(failedLog.contains("adapter-stderr"))

  for sample in samples(ref) {
    let url = root.appendingPathComponent(ref.serial).appendingPathComponent(sample.stem)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    for ext in ["log", "tsv"] {
      try Data("fixture capture".utf8).write(to: url.appendingPathExtension(ext))
    }
  }
  try Data("#!/bin/sh\necho second-run\nexit 0\n".utf8).write(to: adapter)
  try writeReferenceEvidence(root: root, ref: ref, collection: id)
  #expect(collect(adapter.path, root.path, ref, id))
  let successfulLog = try String(contentsOf: logURL, encoding: .utf8)
  #expect(successfulLog.contains("second-run"))
  #expect(!successfulLog.contains("adapter-stdout"))
}

@Test func captureHashingIsControllerOwnedAndPreservesTheCanonicalReceiptRows() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(qemuReference("qemu\taarch64\tboard\tt1"))
  let plan = samples(ref)
  let streamedInput = Data(repeating: 97, count: 2 * 1024 * 1024 + 1)
  for (index, sample) in plan.enumerated() {
    let stem = root.appendingPathComponent(ref.serial).appendingPathComponent(sample.stem)
    try FileManager.default.createDirectory(
      at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("abc".utf8).write(to: stem.appendingPathExtension("tsv"))
    try (index == 0 ? streamedInput : Data("abc".utf8)).write(
      to: stem.appendingPathExtension("log"))
  }

  let data = try #require(captureHashes(root.path, ref, plan, collection: UUID()))
  let text = try #require(String(data: data, encoding: .utf8))
  let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
  #expect(lines.count == plan.count * 2 + 1)
  #expect(lines.last == "")
  // SHA-256 of the three-byte reference input `abc`; using the published
  // digest vector here is parity evidence rather than a self-consistency check.
  let abcDigest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  let streamedDigest = QemuExecutionEvidenceFormat.sha256Hex(streamedInput)
  for (index, sample) in plan.enumerated() {
    for (offset, ext) in ["tsv", "log"].enumerated() {
      let path = sample.stem + "." + ext
      let digest = index == 0 && ext == "log" ? streamedDigest : abcDigest
      #expect(String(lines[index * 2 + offset]) == digest + " *" + path)
    }
  }

  let source = try String(
    contentsOf: URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Sources/Acceptance/Archive.swift"), encoding: .utf8)
  #expect(!source.contains("shasum"))
  #expect(!source.contains("sha256sum"))
  #expect(!source.contains("Process()"))
}

@Test func inventoryIsBoundAcrossAllDevicesIndependentOfRowOrder() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let refs = try ["aarch64", "rv64", "x64", "x64"].enumerated().map { n, arch in
    try #require(reference("physical\t\(arch)\tboard\(n)\tt1\tl1\tno\tno\tno"))
  }
  let id = try #require(archiveID(root.path, refs, create: true))
  #expect(archiveID(root.path, refs.reversed(), create: false) == id)
  #expect(archiveID(root.path, Array(refs.dropLast()), create: false) == nil)
  #expect(archiveID(root.path, refs, create: true) == nil)
}

@Test func allTenTrialsAndFasterFilesystemAreRequired() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tno\tno\tvmx"))
  let b = try #require(budgets(false).first { $0.name == "metadata.lookup" })
  let dir = root.appendingPathComponent("board/metadata.lookup")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let collection = UUID()
  try writeReferenceEvidence(root: root, ref: ref, collection: collection)
  func write(_ system: String, _ i: Int, _ n: Int) throws {
    try writePerformanceCapture(
      root: root, ref: ref, budget: b, system: system, trial: i, value: n,
      collection: collection)
  }
  for i in 1...10 {
    try write("linux-ext4", i, 100)
    try write("tarwin", i, 95)
    if i < 10 { try write("linux-btrfs", i, 101) }
  }
  #expect(budgetVerdict(root.path, ref, b, collection: collection) == .missing)
  try write("linux-btrfs", 10, 101)
  #expect(budgetVerdict(root.path, ref, b, collection: collection) == .missed)
  for i in 1...10 { try write("tarwin", i, 96) }
  #expect(budgetVerdict(root.path, ref, b, collection: collection) == .passed)

  let first = dir.appendingPathComponent("tarwin-1.tsv")
  let correct = try Data(contentsOf: first)
  let withoutUnit = correct.dropLast(b.unit.utf8.count + 1)
  try withoutUnit.write(to: first)
  #expect(budgetVerdict(root.path, ref, b, collection: collection) == .missing)
  try Data(String(data: correct, encoding: .utf8)!.replacingOccurrences(
    of: b.unit, with: "seconds-per-operation").utf8).write(to: first)
  #expect(budgetVerdict(root.path, ref, b, collection: collection) == .missing)
  try correct.write(to: first)
  #expect(budgetVerdict(root.path, ref, b, collection: collection) == .passed)
}
