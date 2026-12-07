import Foundation
import ProbeAnalysis
import TarwinProbe

@testable import ProbeFrontend

/// A module `kit/compile-probe.sh` printed from a source beside it.
func fixture(_ name: String, filePath: String = #filePath) -> [UInt8] {
  let folder = URL(fileURLWithPath: filePath).deletingLastPathComponent()
  let file = folder.appendingPathComponent("Fixtures").appendingPathComponent(name)
  return Array((try? Data(contentsOf: file)) ?? Data())
}

/// The maps the fixture probes declare: hit counters, an event ring of two
/// words and a table of totals.
let fixtureMaps = [
  ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 8),
  ProbeMapShape(kind: .ring, capacity: 1024, elementSize: 16),
  ProbeMapShape(kind: .hashTable, capacity: 1024, elementSize: ProbeHashMap.entryBytes),
]

/// The attribute group the compiler gives a function built under the probe
/// code model for aarch64.
let codeModelAttributes = #"nounwind "target-features"="+v8a,-fp-armv8,-neon""#

/// A hand-written module around one entry body, for cases the compiler does
/// not print on demand. Every definition without an attribute group of its
/// own gets `attributes`.
func module(
  _ body: String, extra: String = "", triple: String = "aarch64-none-none-elf",
  attributes: String = codeModelAttributes
) -> [UInt8] {
  let text = """
    target triple = "\(triple)"

    define i64 @tarwin_probe_entry(ptr %context) {
    \(body)
    }

    declare i64 @tarwin_probe_map_load(i64, i64, i64, i64)
    declare void @tarwin_probe_map_store(i64, i64, i64, i64, i64)
    declare i64 @tarwin_probe_ring_emit(i64, i64, i64, i64, i64, i64)
    declare void @llvm.trap()
    \(extra)
    """
  var lines: [String] = []
  for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
    let trimmed = line.drop { $0 == " " }
    if trimmed.hasPrefix("define "), trimmed.hasSuffix(") {") {
      lines.append(line.dropLast(2) + " #0 {")
    } else {
      lines.append(String(line))
    }
  }
  if triple.hasPrefix("x86_64-") {
    lines.append("!llvm.module.flags = !{!10, !11}")
    lines.append(#"!10 = !{i32 8, !"cf-protection-branch", i32 1}"#)
    lines.append(#"!11 = !{i32 8, !"cf-protection-return", i32 1}"#)
  } else if triple.hasPrefix("riscv64") {
    lines.append("!llvm.module.flags = !{!10, !11, !12}")
    lines.append(#"!10 = !{i32 8, !"cf-protection-branch", i32 1}"#)
    lines.append(#"!11 = !{i32 8, !"cf-protection-return", i32 1}"#)
    lines.append(#"!12 = !{i32 1, !"cf-branch-label-scheme", !"unlabeled"}"#)
  }
  lines.append("attributes #0 = { \(attributes) }")
  return Array(lines.joined(separator: "\n").utf8)
}

func refusals(_ verification: ProbeVerification) -> [ProbeRefusal] {
  if case .refused(let findings) = verification { return findings.map(\.refusal) }
  return []
}

func cost(_ verification: ProbeVerification) -> UInt64? {
  if case .verified(let cost, _) = verification { return cost }
  return nil
}
