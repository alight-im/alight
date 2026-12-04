import Foundation
import Testing

import ProcessControl

@testable import Acceptance

func acceptanceTool(_ name: String) throws -> String {
  try #require(
    executableInSearchPath(name, path: ProcessInfo.processInfo.environment["PATH"] ?? ""))
}

/// Writes one archive sample in the strict behavior-health wire shape shared
/// by the finite §34.1 functional suites. Tests still choose outcome/result
/// explicitly; this helper only removes duplicated TSV framing.
func writeBehaviorHealthCapture(
  root: URL, ref: Reference, key: String, collection: UUID,
  rowKind: String, health: String, behavior: String,
  outcome: String = "completed-passed", result: String = "pass", extraRow: String? = nil
) throws {
  var lines = [
    health + "\tv1\t26.11.1",
    "collection\t" + collection.uuidString,
    "key\t" + key,
    "arch\t" + ref.arch,
    "build\t" + ref.tarwin,
    rowKind + "\t" + behavior + "\t" + outcome,
  ]
  if let extraRow { lines.append(extraRow) }
  lines.append("end\t" + health)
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
