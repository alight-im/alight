import Foundation
import Testing

@testable import Acceptance

@Test func physicalRows() {
  let row = "physical\tx64\tboard\tbuild\t6.18\tyes\tno\tyes"
  #expect(reference(row) != nil)
  for (key, value) in [
    ("physical", "qemu"), ("board", "../bad"), ("x64", "armv7"), ("no", "unknown"),
  ] {
    #expect(reference(row.replacingOccurrences(of: key, with: value)) == nil)
  }
}

@Test func means() throws {
  #expect(geometricMean([1, 2]) == nil)
  for invalid in [0.0, -.infinity, .infinity, .nan] {
    #expect(geometricMean([invalid] + Array(repeating: 1, count: 9)) == nil)
  }
  #expect(abs((geometricMean([1, 4, 1, 4, 1, 4, 1, 4, 1, 4]) ?? 0) - 2) < 1e-10)
  let large = try #require(
    geometricMean(
      Array(repeating: Double.greatestFiniteMagnitude, count: 9)
        + [Double.greatestFiniteMagnitude / 2]))
  #expect(large.isFinite && large >= .greatestFiniteMagnitude / 2)
  #expect(large <= .greatestFiniteMagnitude)
  let tiny = try #require(
    geometricMean(
      Array(repeating: Double.leastNonzeroMagnitude, count: 9)
        + [Double.leastNonzeroMagnitude * 2]))
  #expect(tiny >= .leastNonzeroMagnitude && tiny <= .leastNonzeroMagnitude * 2)
  #expect(positive("1foo") == nil)
}

@Test func catalog() {
  let keys = cases() + budgets(true).map(\.name)
  #expect(Set(keys).count == keys.count)
  #expect(budgets(true).count == budgets(false).count + 2)
}

@Test func bindsEvidenceToBuildAndRejectsSymlinks() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(reference("physical\tx64\tboard\tbuild\tlinux\tno\tno\tno"))
  let dir = root.appendingPathComponent("board/test")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let log = dir.appendingPathComponent("tarwin-1.log")
  try Data([1]).write(to: log)
  let result = dir.appendingPathComponent("tarwin-1.tsv")
  let row = "26.11.1\tphysical\tx64\tboard\ttest\ttarwin\tbuild\t1\tpass"
  try row.write(to: result, atomically: true, encoding: .utf8)
  #expect(evidence(root.path, ref, "test", "tarwin", 1) == "pass")
  try (row + "\n").write(to: result, atomically: true, encoding: .utf8)
  #expect(evidence(root.path, ref, "test", "tarwin", 1) == "pass")
  for malformed in ["\n" + row, row + "\n\n", row + "\r\n"] {
    try malformed.write(to: result, atomically: true, encoding: .utf8)
    #expect(evidence(root.path, ref, "test", "tarwin", 1) == nil)
  }
  try row.replacingOccurrences(of: "build", with: "other").write(
    to: result, atomically: true, encoding: .utf8)
  #expect(evidence(root.path, ref, "test", "tarwin", 1) == nil)
  try FileManager.default.removeItem(at: log)
  try FileManager.default.createSymbolicLink(at: log, withDestinationURL: result)
  try row.write(to: result, atomically: true, encoding: .utf8)
  #expect(evidence(root.path, ref, "test", "tarwin", 1) == nil)
}

@Test func bareMetalHypervisorBaselineIsBoundToTheLinuxBuild() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(reference("physical\taarch64\tboard\ttarwin-build\tlinux-build\tno\tno\tno"))
  let budget = try #require(budgets(false).first { $0.name == "hv.cpu-bound" })
  let dir = root.appendingPathComponent("board/hv.cpu-bound")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let log = dir.appendingPathComponent("bare-metal-1.log")
  try Data("fixture only".utf8).write(to: log)
  let result = dir.appendingPathComponent("bare-metal-1.tsv")
  func write(build: String) throws {
    let row = [
      "26.11.1", "physical", "aarch64", "board", budget.name, "bare-metal", build, "1",
      "100", budget.unit,
    ].joined(separator: "\t")
    try row.write(to: result, atomically: true, encoding: .utf8)
  }
  try write(build: "tarwin-build")
  #expect(measurementEvidence(root.path, ref, budget.name, "bare-metal", 1, unit: budget.unit) == nil)
  try write(build: "linux-build")
  #expect(measurementEvidence(root.path, ref, budget.name, "bare-metal", 1, unit: budget.unit) == "100")
  #expect(evidenceBuild(ref, system: "tarwin") == "tarwin-build")
  for linuxComparator in ["linux", "linux-io_uring", "linux-ext4", "linux-btrfs", "kvm", "bare-metal"] {
    #expect(evidenceBuild(ref, system: linuxComparator) == "linux-build")
  }
}
