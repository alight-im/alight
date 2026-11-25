import TarwinProbe
import Testing

@testable import ProbeAnalysis

func cost(_ terms: [ProbeTerm], _ hook: ProbeHook) -> UInt64 {
  switch worstCase(terms, hook) {
  case .success(let n): return n
  case .failure: return ProbeLimit.invalid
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
      [.context(ByteRead(offset: 24, width: 8)), .helper(.drop), .sequence(Edges(a: 0, b: 1))],
      .endpoint) == 2)
  #expect(cost([.context(ByteRead(offset: 32, width: 8))], .endpoint) == ProbeLimit.invalid)
  #expect(cost([.context(ByteRead(offset: 32, width: 8))], .packet) == 1)
  #expect(cost([.context(ByteRead(offset: 8, width: 4))], .packet) == ProbeLimit.invalid)
  #expect(cost([.context(ByteRead(offset: 4, width: 8))], .packet) == ProbeLimit.invalid)
  #expect(cost([.helper(.redirect)], .endpoint) == ProbeLimit.invalid)
  #expect(cost([.helper(.ringWrite)], .audit) == ProbeLimit.invalid)
}

func failureName(_ terms: [ProbeTerm], _ hook: ProbeHook, _ maps: [ProbeMapShape]) -> String {
  switch worstCase(terms, hook, maps: maps) {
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
  #expect(failureName([.mapLoad(good)], .packet, [array]) == "success")
  #expect(failureName([.mapStore(good)], .packet, [array]) == "hookEffect")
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
    .recursiveCall, .assembly, .targetIntrinsic, .rawPointerConversion, .unmanagedInstruction,
    .heapAllocation, .indirectCall,
  ] {
    #expect(failureName([forbidden], .tracepoint, []) == "forbidden")
  }
}

@Test
func verifierTypesHashAndRingHelpersToTheirExactMapObjects() {
  let hash = ProbeMapShape(kind: .hashTable, capacity: 8, elementSize: ProbeHashMap.entryBytes)
  let ring = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 32)
  let wrongHash = ProbeMapShape(kind: .hashTable, capacity: 8, elementSize: 8)

  for operation: ProbeMapHelperOperation in [.hashLookup, .hashInsert, .hashErase] {
    #expect(
      failureName([.mapHelper(MapHelperAccess(map: 0, operation: operation))], .audit, [hash])
        == "success")
    #expect(
      failureName([.mapHelper(MapHelperAccess(map: 0, operation: operation))], .audit, [ring])
        == "mapAccess")
  }
  #expect(
    failureName(
      [.mapHelper(MapHelperAccess(map: 0, operation: .ringEmit))], .tracepoint, [ring])
      == "success")
  #expect(
    failureName(
      [.mapHelper(MapHelperAccess(map: 0, operation: .ringEmit))], .tracepoint, [hash])
      == "mapAccess")
  #expect(
    failureName(
      [.mapHelper(MapHelperAccess(map: 0, operation: .hashLookup))], .audit, [wrongHash])
      == "mapAccess")
  #expect(
    failureName(
      [.mapHelper(MapHelperAccess(map: 1, operation: .hashLookup))], .audit, [hash])
      == "mapAccess")
  #expect(
    failureName(
      [.mapHelper(MapHelperAccess(map: 0, operation: .hashLookup))], .packet, [hash])
      == "success")
  #expect(
    failureName(
      [.mapHelper(MapHelperAccess(map: 0, operation: .hashInsert))], .packet, [hash])
      == "mapAccess")
  #expect(failureName([.helper(.mapAccess)], .audit, [hash]) == "mapAccess")
  #expect(failureName([.helper(.ringWrite)], .audit, [ring]) == "mapAccess")
}

@Test
func verifierAdmitsPacketBytesOnlyThroughTheBoundedPacketAccessor() {
  for hook: ProbeHook in [.packet, .endpoint] {
    #expect(failureName([.packet(PacketAccess(width: 1))], hook, []) == "success")
    #expect(failureName([.packet(PacketAccess(width: 2))], hook, []) == "success")
    #expect(failureName([.packet(PacketAccess(width: 4))], hook, []) == "success")
    #expect(failureName([.packet(PacketAccess(width: 8))], hook, []) == "success")
  }
  #expect(failureName([.packet(PacketAccess(width: 4))], .tracepoint, []) == "hookEffect")
  #expect(failureName([.packet(PacketAccess(width: 0))], .packet, []) == "bounds")
  #expect(failureName([.packet(PacketAccess(width: 3))], .packet, []) == "bounds")
  #expect(failureName([.packet(PacketAccess(width: 16))], .endpoint, []) == "bounds")
}
