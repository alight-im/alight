import ProbeAnalysis
import TarwinProbe
import Testing

@testable import ProbeFrontend

// Modules the Swift compiler printed for the probe sources in `Fixtures`
// (see `LiveCompiler.swift` for how they are produced).

@Test func aTracingProbeCompiledForEachArchitectureVerifies() {
  let builds: [(String, ProbeArchitecture)] = [
    ("counter.aarch64.ll", .aarch64), ("counter.x64.ll", .x64), ("counter.rv64.ll", .rv64),
  ]
  for (name, architecture) in builds {
    let result = verifyProbeModule(
      fixture(name), hook: .tracepoint, maps: fixtureMaps, architecture: architecture)
    guard case .verified(let bound, let lowering) = result else {
      Issue.record("\(name) did not verify: \(result)")
      continue
    }
    #expect(bound > 0 && bound <= ProbeLimit.instructions)
    #expect(lowering.stackBytes <= ProbeFrontendLimit.stackBytes)
  }
}

@Test func aModuleIsOnlyAcceptedForTheArchitectureItWasCompiledFor() {
  let result = verifyProbeModule(
    fixture("counter.x64.ll"), hook: .tracepoint, maps: fixtureMaps, architecture: .aarch64)
  guard case .unreadable(.architecture) = result else {
    Issue.record("an x64 module verified as aarch64: \(result)")
    return
  }
}

@Test func aPacketFilterVerifiesOnlyWhereItsVerdictsAreAllowed() {
  for (name, architecture) in [("filter.aarch64.ll", ProbeArchitecture.aarch64), ("filter.x64.ll", .x64)] {
    let text = fixture(name)
    #expect(cost(verifyProbeModule(text, hook: .packet, architecture: architecture)) != nil)
    // An endpoint filter may not mark; a tracing hook may not filter at all.
    for hook in [ProbeHook.endpoint, .tracepoint, .scheduler] {
      guard case .rejected(.hookEffect) = verifyProbeModule(text, hook: hook, architecture: architecture)
      else {
        Issue.record("\(name) accepted on \(hook)")
        continue
      }
    }
  }
}

@Test func aTracingProbeIsRefusedOnAFilterHook() {
  let result = verifyProbeModule(
    fixture("counter.aarch64.ll"), hook: .packet, maps: fixtureMaps, architecture: .aarch64)
  guard case .rejected = result else {
    Issue.record("map writes accepted on a packet filter: \(result)")
    return
  }
}

@Test func aMapSmallerThanTheProvenIndexRangeIsRefused() {
  var maps = fixtureMaps
  maps[0] = ProbeMapShape(kind: .arrayMap, capacity: 32, elementSize: 8)
  let result = verifyProbeModule(
    fixture("counter.aarch64.ll"), hook: .tracepoint, maps: maps, architecture: .aarch64)
  guard case .rejected(.mapAccess) = result else {
    Issue.record("an index up to 63 accepted in a map of 32: \(result)")
    return
  }
}

@Test func aRingWhoseRecordIsNotTheEmittedWordsIsRefused() {
  var maps = fixtureMaps
  maps[1] = ProbeMapShape(kind: .ring, capacity: 1024, elementSize: 32)
  let result = verifyProbeModule(
    fixture("counter.aarch64.ll"), hook: .tracepoint, maps: maps, architecture: .aarch64)
  #expect(refusals(result).contains(.helperArgument))
}

@Test func compiledProbesOutsideTheProfileAreRefusedForTheirReason() {
  let cases: [(String, ProbeRefusal)] = [
    ("unbounded.aarch64.ll", .unprovenLoop), ("rawpointer.aarch64.ll", .rawPointerConversion),
    ("recursion.aarch64.ll", .recursion), ("wild.aarch64.ll", .helperArgument),
  ]
  for (name, reason) in cases {
    let lowered = lowerProbeModule(
      fixture(name), hook: .tracepoint, maps: fixtureMaps, architecture: .aarch64)
    guard case .success(let lowering) = lowered else {
      Issue.record("\(name) unreadable")
      continue
    }
    #expect(lowering.findings.contains { $0.refusal == reason && $0.line > 0 })
    // The graph alone refuses the probe too, whatever reads it.
    guard case .failure = worstCase(lowering.terms, .tracepoint, maps: fixtureMaps) else {
      Issue.record("\(name): the lowered graph verifies")
      continue
    }
  }
}

@Test func aContextLaneTheHookDoesNotHaveIsRefused() {
  let result = verifyProbeModule(
    fixture("beyond.aarch64.ll"), hook: .tracepoint, maps: fixtureMaps, architecture: .aarch64)
  guard case .rejected(.bounds) = result else {
    Issue.record("a lane beyond the context was accepted: \(result)")
    return
  }
}

@Test func theLoweredGraphSurvivesTheVerificationArtifact() {
  let result = verifyProbeModule(
    fixture("counter.aarch64.ll"), hook: .tracepoint, maps: fixtureMaps, architecture: .aarch64)
  guard case .verified(let bound, let lowering) = result,
    let count = ProbeVerificationArtifactLayout.bytes(terms: UInt64(lowering.terms.count))
  else {
    Issue.record("fixture did not verify")
    return
  }
  var bytes = [UInt8](repeating: 0, count: Int(count))
  let written = writeProbeVerificationArtifact(lowering.terms) { index, byte in
    guard index < UInt64(bytes.count) else { return false }
    bytes[Int(index)] = byte
    return true
  }
  guard written,
    let decoded = parseProbeVerificationArtifact(length: count, byte: { bytes[Int($0)] }),
    case .success(let again) = worstCase(decoded, .tracepoint, maps: fixtureMaps)
  else {
    Issue.record("artifact round trip")
    return
  }
  #expect(again == bound)
}
