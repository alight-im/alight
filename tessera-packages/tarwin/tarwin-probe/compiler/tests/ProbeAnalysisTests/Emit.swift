import TarwinProbe
import Testing

@testable import ProbeAnalysis

private let x64ProbeHardening = ProbeHardeningPolicy.minimumWord(for: .x64)

private let emissionTrain = ProbeTrainVersion(year: 26, month: 11, week: 1)

private func emissionName(_ result: ProbeManifestEmission) -> String {
  switch result {
  case .emitted: return "emitted"
  case .analysisFailed(.empty): return "empty"
  case .analysisFailed(.invalidGraph): return "invalidGraph"
  case .analysisFailed(.bounds): return "bounds"
  case .analysisFailed(.hookEffect): return "hookEffect"
  case .analysisFailed(.forbidden): return "forbidden"
  case .analysisFailed(.budget): return "budget"
  case .analysisFailed(.mapAccess): return "mapAccess"
  case .manifestInvalid: return "manifestInvalid"
  }
}

@Test func compilePipelineManifestCarriesTheVerifiedCostAndMaps() {
  let array = ProbeMapShape(kind: .arrayMap, capacity: 8, elementSize: 16)
  let access = MapAccess(map: 0, elementBound: 8, elementOffset: 4, width: 8)
  var output = [UInt8](repeating: 0, count: 64)
  let result = emitVerifiedProbeManifest(
    terms: [.mapLoad(access)], hook: .tracepoint, hookIdentifier: 5, maps: [array],
    architecture: .x64, train: emissionTrain, hardening: x64ProbeHardening,
    write: { at, byte in
      output[Int(at)] = byte
      return true
    })
  guard case .emitted(let cost) = result else {
    Issue.record("not emitted")
    return
  }
  #expect(cost == 1)
  guard let parsed = parseProbeManifest(
    64, { output[Int($0)] }, architecture: .x64, hardening: x64ProbeHardening, train: emissionTrain)
  else {
    Issue.record("parse")
    return
  }
  #expect(parsed.hook == .tracepoint && parsed.hookIdentifier == 5)
  #expect(parsed.worstCaseCost == cost && parsed.mapCount == 1)
  #expect(parsed.map(0, read: { output[Int($0)] }) == array)
}

@Test func compilePipelineDoesNotEmitManifestsForRejectedProbesOrMaps() {
  var writes = 0
  let rejected = emitVerifiedProbeManifest(
    terms: [.helper(.redirect)], hook: .endpoint, hookIdentifier: 5, maps: [],
    architecture: .x64, train: emissionTrain, hardening: x64ProbeHardening,
    write: { _, _ in
      writes += 1
      return true
    })
  #expect(emissionName(rejected) == "hookEffect" && writes == 0)

  let invalidMap = ProbeMapShape(kind: .ring, capacity: 3, elementSize: 8)
  let invalid = emitVerifiedProbeManifest(
    terms: [.definedScalar], hook: .tracepoint, hookIdentifier: 5, maps: [invalidMap],
    architecture: .x64, train: emissionTrain, hardening: x64ProbeHardening,
    write: { _, _ in true })
  #expect(emissionName(invalid) == "manifestInvalid")
}
