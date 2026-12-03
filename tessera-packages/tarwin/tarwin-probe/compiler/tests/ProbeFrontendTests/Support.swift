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

/// A hand-written module around one entry body, for cases the compiler does
/// not print on demand.
func module(_ body: String, extra: String = "", triple: String = "aarch64-none-none-elf") -> [UInt8] {
  Array(
    """
    target triple = "\(triple)"

    define i64 @tarwin_probe_entry(ptr %context) {
    \(body)
    }

    declare i64 @tarwin_probe_map_load(i64, i64, i64, i64)
    declare void @tarwin_probe_map_store(i64, i64, i64, i64, i64)
    declare i64 @tarwin_probe_ring_emit(i64, i64, i64, i64, i64, i64)
    declare void @llvm.trap()
    \(extra)
    """.utf8)
}

func refusals(_ verification: ProbeVerification) -> [ProbeRefusal] {
  if case .refused(let findings) = verification { return findings.map(\.refusal) }
  return []
}

func cost(_ verification: ProbeVerification) -> UInt64? {
  if case .verified(let cost, _) = verification { return cost }
  return nil
}
