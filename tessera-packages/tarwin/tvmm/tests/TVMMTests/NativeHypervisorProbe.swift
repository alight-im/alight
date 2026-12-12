import Testing
import TarwinABI
import TarwinSyscall

@testable import TVMM

/// A scripted kernel gate for the machine-sized vector-set probe. It follows
/// the §23.3 error ordering that matters to the probe: an unoffered set is
/// unsupported before its count is inspected, while an offered set rejects
/// every inexact count as an invalid argument.
private final class ProbeGate: TvmmCallGate, @unchecked Sendable {
  var exactCount: Int?
  var error: UInt64?
  var asked: [UInt64] = []

  func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    guard number == TarwinCall.virtualCpuGetRegisters else { return CallResult(status: 10) }
    asked.append(registers[3])
    if let error { return CallResult(status: error) }
    guard let exactCount else { return CallResult(status: 10) }
    return registers[3] == UInt64(exactCount) ? CallResult() : CallResult(status: 1)
  }
}

@Test func nativeContextLayoutUsesTheArchitecturesExactVectorSurfaceCounts() {
  let rvCounts = TvmmNativeContextLayout.rvVectorUnitWordCounts()
  #expect(rvCounts.first == 68)
  #expect(rvCounts.last == 32_772)
  #expect(rvCounts.count == 10)

  #expect(
    TvmmNativeContextLayout.armScalableVectorWordCount(
      vectorLengthBytes: 16, streamingVectorLengthBytes: 0) == 81)
  #expect(
    TvmmNativeContextLayout.armScalableVectorWordCount(
      vectorLengthBytes: 256, streamingVectorLengthBytes: 256) == 9_312)
  #expect(TvmmNativeContextLayout.armScalableVectorWordCounts().count == 166)

  // Even the architecture's widest machine-sized record is far inside the
  // migration state stream's one-payload bound.
  let rvFixed = TvmmNativeContextLayout.rv64.fixedSets.reduce(0) { $0 + $1.words }
  let armFixed = TvmmNativeContextLayout.aarch64.fixedSets.reduce(0) { $0 + $1.words }
  #expect(8 + (rvFixed + 32_772) * 8 < MigrationStateWireLimit.payloadBytes)
  #expect(8 + (armFixed + 9_312) * 8 < MigrationStateWireLimit.payloadBytes)
}

@Test func nativeGateFindsOneExactVectorWordCountWithoutGuessing() {
  let gate = ProbeGate()
  gate.exactCount = 81
  let hypervisor = TvmmNativeHypervisor(gate: gate)
  #expect(hypervisor.vectorRegisterSetWordCount(cpu: 7, architecture: .aarch64) == .count(81))
  #expect(gate.asked.last == 81)
  #expect(gate.asked.count < TvmmNativeContextLayout.armScalableVectorWordCounts().count)
  let candidates = TvmmNativeContextLayout.armScalableVectorWordCounts()
  #expect(gate.asked.allSatisfy { candidates.contains(Int($0)) })
}

@Test func nativeGateDistinguishesAbsentUnavailableAndUnknownVectorSurfaces() {
  let absent = ProbeGate()
  let absentHypervisor = TvmmNativeHypervisor(gate: absent)
  #expect(absentHypervisor.vectorRegisterSetWordCount(cpu: 7, architecture: .rv64) == .unsupported)
  #expect(absent.asked.count == 1)

  let busy = ProbeGate()
  busy.error = 22
  let busyHypervisor = TvmmNativeHypervisor(gate: busy)
  #expect(busyHypervisor.vectorRegisterSetWordCount(cpu: 7, architecture: .rv64) == .unavailable)
  #expect(busy.asked.count == 1)

  let unknown = ProbeGate()
  unknown.exactCount = 333_333
  let unknownHypervisor = TvmmNativeHypervisor(gate: unknown)
  #expect(unknownHypervisor.vectorRegisterSetWordCount(cpu: 7, architecture: .rv64) == .unavailable)
  #expect(unknown.asked.count == TvmmNativeContextLayout.rvVectorUnitWordCounts().count)
}
