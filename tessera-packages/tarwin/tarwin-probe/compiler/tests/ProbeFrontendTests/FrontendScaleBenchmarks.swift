import TarwinProbe
import Testing

@testable import ProbeFrontend

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// A probe of `segments` stretches, each a guarded map write and a small
/// counted loop nested under the guards before it, so the dominator tree is
/// as deep as the module is long.
private func longModule(_ segments: Int) -> [UInt8] {
  var body = "entry:\n  %word = load i64, ptr %context\n  br label %s0\n"
  for segment in 0..<segments {
    body += """
      s\(segment):
        %index\(segment) = and i64 %word, \(segment % 64)
        %inside\(segment) = icmp ult i64 %index\(segment), 32
        br i1 %inside\(segment), label %w\(segment), label %l\(segment)
      w\(segment):
        call void @tarwin_probe_map_store(i64 0, i64 %index\(segment), i64 0, i64 8, i64 1)
        br label %l\(segment)
      l\(segment):
        %i\(segment) = phi i64 [ 0, %s\(segment) ], [ 0, %w\(segment) ], [ %n\(segment), %l\(segment) ]
        %n\(segment) = add i64 %i\(segment), 1
        %m\(segment) = icmp ult i64 %n\(segment), 2
        br i1 %m\(segment), label %l\(segment), label %s\(segment + 1)

      """
  }
  body += "s\(segments):\n  ret i64 0"
  return module(body)
}

private func bestTime(_ text: [UInt8], rounds: Int) -> UInt64 {
  var best = UInt64.max
  let maps = [ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 8)]
  for _ in 0..<rounds {
    let start = nanoseconds()
    let result = lowerProbeModule(text, hook: .tracepoint, maps: maps, architecture: .aarch64)
    let elapsed = nanoseconds() - start
    guard case .success(let lowering) = result, lowering.findings.isEmpty else {
      Issue.record("the benchmark module did not lower cleanly")
      return best
    }
    best = min(best, elapsed)
  }
  return best
}

/// Scale benchmark for the §27.2 front end. Reading, flow analysis, range
/// proofs and lowering each visit an instruction a bounded number of times,
/// so the time per instruction must not grow with the module: a quadratic
/// dominator walk, loop search or name lookup would show here.
@Test func frontEndCostPerInstructionDoesNotGrowWithModuleSize() {
  let smallCount = 1_000
  let largeCount = 8_000
  let small = longModule(smallCount)
  let large = longModule(largeCount)
  let smallTime = bestTime(small, rounds: 3)
  let largeTime = bestTime(large, rounds: 3)
  let smallPer = Double(smallTime) / Double(smallCount)
  let largePer = Double(largeTime) / Double(largeCount)
  print(
    "probe front end: \(smallPer) ns/segment at \(smallCount), "
      + "\(largePer) ns/segment at \(largeCount), \(large.count) bytes in \(largeTime) ns")
  #expect(largePer < smallPer * 3)
}
