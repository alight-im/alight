import TarwinProbe
import Testing

@testable import ProbeAnalysis

func cost(_ terms: [ProbeTerm], _ hook: ProbeHook) -> UInt64 {
  switch worstCase(terms, 64, hook) {
  case .success(let n): return n
  case .failure(let e): return ProbeLimit.invalid
  }
}

@Test
func costIncludesControlFlowAndChecksEvenColdArms() {
  #expect(
    cost([.definedScalar, .counted(Bound(body: 0, bound: 499999)), .directCall(1)], .tracepoint)
      == 1_000_000)
  #expect(
    cost([.definedScalar, .counted(Bound(body: 0, bound: 500000))], .tracepoint)
      == ProbeLimit.invalid)
  #expect(
    cost([.definedScalar, .counted(Bound(body: 0, bound: 0xffff_ffff_ffff_ffff))], .tracepoint)
      == ProbeLimit.invalid)
  #expect(
    cost([.definedScalar, .unsupported, .choice(Edges(a: 0, b: 1))], .tracepoint)
      == ProbeLimit.invalid)
  #expect(cost([.directCall(0)], .tracepoint) == ProbeLimit.invalid)
  #expect(cost([.definedScalar, .unprovenLoop], .tracepoint) == ProbeLimit.invalid)
  #expect(
    cost(
      [.context(ByteRead(offset: 60, width: 4)), .helper(.drop), .sequence(Edges(a: 0, b: 1))],
      .endpoint) == 2)
  #expect(cost([.context(ByteRead(offset: 60, width: 5))], .packet) == ProbeLimit.invalid)
  #expect(cost([.helper(.redirect)], .endpoint) == ProbeLimit.invalid)
  #expect(cost([.helper(.ringWrite)], .audit) == 1)
}

func failureName(_ terms: [ProbeTerm], _ hook: ProbeHook, _ maps: [ProbeMapShape]) -> String {
  switch worstCase(terms, 64, hook, maps: maps) {
  case .success: return "success"
  case .failure(.empty): return "empty"
  case .failure(.invalidGraph): return "invalidGraph"
  case .failure(.bounds): return "bounds"
  case .failure(.hookEffect): return "hookEffect"
  case .failure(.forbidden): return "forbidden"
  case .failure(.budget): return "budget"
  case .failure(.mapAccess): return "mapAccess"
  }
}

@Test
func verifierRejectsProfileEscapesAndUnprovenMapAccess() {
  let array = ProbeMapShape(kind: .arrayMap, capacity: 8, elementSize: 16)
  let perCpu = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)
  let hash = ProbeMapShape(kind: .hashTable, capacity: 8, elementSize: 8)
  let good = MapAccess(map: 0, elementBound: 8, elementOffset: 4, width: 8)
  #expect(cost([.mapLoad(good)], .tracepoint) == ProbeLimit.invalid)
  #expect(failureName([.mapLoad(good)], .tracepoint, [array]) == "success")
  #expect(failureName([.mapStore(good)], .audit, [array]) == "success")
  #expect(failureName([.mapLoad(good)], .packet, [array]) == "hookEffect")
  #expect(failureName([.mapLoad(good)], .tracepoint, [hash]) == "mapAccess")
  #expect(
    failureName(
      [.mapLoad(MapAccess(map: 0, elementBound: 9, elementOffset: 4, width: 8))],
      .tracepoint, [array]) == "mapAccess")
  #expect(
    failureName(
      [.mapLoad(MapAccess(map: 0, elementBound: 8, elementOffset: 9, width: 8))],
      .tracepoint, [array]) == "mapAccess")
  #expect(
    failureName(
      [.mapLoad(MapAccess(map: 1, elementBound: 8, elementOffset: 4, width: 8))],
      .tracepoint, [array]) == "mapAccess")
  #expect(
    failureName(
      [.mapLoad(MapAccess(map: 0, elementBound: 4, elementOffset: 0, width: 8))],
      .tracepoint, [perCpu]) == "success")
  for forbidden: ProbeTerm in [
    .assembly, .targetIntrinsic, .rawPointerConversion, .unmanagedInstruction,
    .heapAllocation, .indirectCall,
  ] {
    #expect(failureName([forbidden], .tracepoint, []) == "forbidden")
  }
}
