import Foundation
import ProbeLink
import TarwinProbe
import Testing

private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// An object of `functions` sections, each calling the next and a helper,
/// with as many unreached sections beside them.
private func object(functions: Int) -> [UInt8] {
  var builder = ObjectBuilder()
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  for index in 0..<functions {
    let last = index == functions - 1
    // call helper; jmp next (or ret)
    builder.parts.append(
      .init(
        name: index == 0 ? ".text.entry" : ".text.f\(index)",
        bytes: ObjectBuilder.endbr + [0xe8, 0, 0, 0, 0] + (last ? [0xc3] : ObjectBuilder.jump.dropFirst(4)),
        relocations: [(5, 4, functions, -4)] + (last ? [] : [(10, 4, index + 1, -4)])))
    if index > 0 { builder.names.append(.init(name: "f\(index)", part: index)) }
  }
  builder.names.append(.init(name: "tarwin_probe_packet_read", part: nil))
  for index in 0..<functions {
    builder.parts.append(
      .init(name: ".text.dead\(index)", bytes: [UInt8](repeating: 0x90, count: 16)))
  }
  return builder.build()
}

private func cost(functions: Int) -> Double? {
  let bytes = object(functions: functions)
  var best = Double.infinity
  for _ in 0..<5 {
    let start = nanoseconds()
    guard case .linked(let code, _) = linkProbeObject(bytes, architecture: .x64),
      code.count >= functions * 10
    else { return nil }
    best = min(best, Double(nanoseconds() - start) / Double(functions))
  }
  return best
}

/// Linking costs the same per function whether the object has a few hundred
/// or twenty thousand of them: nothing in the link rereads the object per
/// section, symbol or relocation.
@Test func linkingCostPerFunctionStaysFlat() throws {
  let small = try #require(cost(functions: 500))
  let large = try #require(cost(functions: 20_000))
  print("probe link: \(Int(small)) ns/function at 500, \(Int(large)) ns/function at 20,000")
  #expect(large < small * 4)
}
