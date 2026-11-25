import TarwinProbe

// Compiler-side view of a verified Embedded Swift probe, not a guest wire
// format. The structured control-flow pass supplies a postorder DAG. Bounds
// come from range analysis, not from untrusted module annotations. A leaf is
// one decoded instruction.
public struct ByteRead {
  public let offset: UInt64
  public let width: UInt64

  public init(offset: UInt64, width: UInt64) {
    self.offset = offset
    self.width = width
  }
}
public struct Edges {
  public let a: Int
  public let b: Int

  public init(a: Int, b: Int) {
    self.a = a
    self.b = b
  }
}
public struct Bound {
  public let body: Int
  public let bound: UInt64

  public init(body: Int, bound: UInt64) {
    self.body = body
    self.bound = bound
  }
}
// elementBound is the exclusive upper bound the range proof establishes for
// the dynamic element index. Direct loads and stores are valid only in array
// and per-CPU-array maps; hash tables and rings are manipulated through their
// helpers so probes cannot corrupt their internal ordering or cursors.
public struct MapAccess {
  public let map: Int
  public let elementBound: UInt64
  public let elementOffset: UInt64
  public let width: UInt64

  public init(map: Int, elementBound: UInt64, elementOffset: UInt64, width: UInt64) {
    self.map = map
    self.elementBound = elementBound
    self.elementOffset = elementOffset
    self.width = width
  }
}

public enum ProbeMapHelperOperation: Sendable {
  case hashLookup
  case hashInsert
  case hashErase
  case ringEmit
}

/// A state helper call tied to one manifest map. Verification must know this
/// target: hash-table and ring helpers have different object shapes, effects
/// and bounded implementations, so a target-independent "map helper" is not a
/// defined kernel-probe operation.
public struct MapHelperAccess {
  public let map: Int
  public let operation: ProbeMapHelperOperation

  public init(map: Int, operation: ProbeMapHelperOperation) {
    self.map = map
    self.operation = operation
  }
}

/// A dynamically indexed packet-payload read through the bounded hook accessor.
/// The index is a probe scalar, so it is not part of this static term; the
/// accessor itself performs the length proof at run time before reading.
public struct PacketAccess {
  public let width: UInt64

  public init(width: UInt64) {
    self.width = width
  }
}

public enum ProbeTerm {
  case definedScalar
  case context(ByteRead)
  case packet(PacketAccess)
  case helper(ProbeEffect)
  case mapHelper(MapHelperAccess)
  case mapLoad(MapAccess)
  case mapStore(MapAccess)
  case sequence(Edges)
  case choice(Edges)
  case counted(Bound)
  case directCall(Int)
  case recursiveCall
  case assembly, targetIntrinsic, rawPointerConversion, unmanagedInstruction
  case heapAllocation, indirectCall
  case unprovenLoop, unsupported
}
public enum AnalysisFailure: Error, Sendable {
  case empty, invalidGraph, bounds, hookEffect, forbidden, budget, mapAccess
}

func directMapAccessValid(_ access: MapAccess, _ maps: [ProbeMapShape]) -> Bool {
  guard access.map >= 0, access.map < maps.count, access.width != 0,
    access.elementBound != 0
  else { return false }
  let shape = maps[access.map]
  guard shape.kind == .arrayMap || shape.kind == .perCpu,
    access.elementBound <= shape.capacity,
    access.elementOffset <= shape.elementSize,
    access.width <= shape.elementSize - access.elementOffset
  else { return false }
  return true
}

func packetAccessValid(_ access: PacketAccess, _ hook: ProbeHook) -> Bool {
  (hook == .packet || hook == .endpoint)
    && (access.width == 1 || access.width == 2 || access.width == 4 || access.width == 8)
}

func mapHelperAccessValid(_ access: MapHelperAccess, _ hook: ProbeHook, _ maps: [ProbeMapShape]) -> Bool {
  guard access.map >= 0, access.map < maps.count else { return false }
  let shape = maps[access.map]
  guard validProbeMapShape(shape) else { return false }
  switch access.operation {
  case .hashLookup:
    return shape.kind == .hashTable && effectAllowed(hook, .mapRead)
  case .hashInsert, .hashErase:
    return shape.kind == .hashTable && effectAllowed(hook, .mapAccess)
  case .ringEmit:
    return shape.kind == .ring && effectAllowed(hook, .ringWrite)
  }
}

public func worstCase(
  _ terms: [ProbeTerm], _ hook: ProbeHook, maps: [ProbeMapShape] = []
) -> Result<UInt64, AnalysisFailure> {
  if terms.count == 0 { return .failure(.empty) }
  if terms.count > 1_000_000 { return .failure(.budget) }
  var costs: [UInt64] = []
  for i in 0..<terms.count {
    let n: UInt64
    switch terms[i] {
    case .definedScalar: n = 1
    case .context(let read):
      if !ProbeContextLayout.contains(hook, offset: read.offset, width: read.width) {
        return .failure(.bounds)
      }
      n = UInt64(1)

    case .packet(let access):
      if !(hook == .packet || hook == .endpoint) { return .failure(.hookEffect) }
      if !packetAccessValid(access, hook) { return .failure(.bounds) }
      n = UInt64(1)

    case .helper(let action):
      if action == .mapRead || action == .mapAccess || action == .ringWrite {
        return .failure(.mapAccess)
      }
      if action == .readContext || !effectAllowed(hook, action) {
        return .failure(.hookEffect)
      }
      n = UInt64(1)

    case .mapHelper(let access):
      if !mapHelperAccessValid(access, hook, maps) { return .failure(.mapAccess) }
      n = UInt64(1)

    case .mapLoad(let access):
      if !effectAllowed(hook, .mapRead) { return .failure(.hookEffect) }
      if !directMapAccessValid(access, maps) { return .failure(.mapAccess) }
      n = UInt64(1)

    case .mapStore(let access):
      if !effectAllowed(hook, .mapAccess) { return .failure(.hookEffect) }
      if !directMapAccessValid(access, maps) { return .failure(.mapAccess) }
      n = UInt64(1)

    case .sequence(let edges):
      let a = edges.a
      let b = edges.b
      if a < 0 || b < 0 || a >= i || b >= i { return .failure(.invalidGraph) }
      n = sequentialCost(costs[a], costs[b])

    case .choice(let edges):
      let a = edges.a
      let b = edges.b
      if a < 0 || b < 0 || a >= i || b >= i { return .failure(.invalidGraph) }
      n = branchCost(costs[a], costs[b])

    case .directCall(let callee):
      if callee < 0 || callee >= i { return .failure(.invalidGraph) }
      n = sequentialCost(1, costs[callee])

    case .counted(let loopInfo):
      let body = loopInfo.body
      let bound = loopInfo.bound
      if body < 0 || body >= i { return .failure(.invalidGraph) }
      n = loopCost(costs[body], bound)

    case .unprovenLoop: return .failure(.bounds)
    case .recursiveCall, .assembly, .targetIntrinsic, .rawPointerConversion,
      .unmanagedInstruction, .heapAllocation, .indirectCall, .unsupported:
      return .failure(.forbidden)
    }
    if n > ProbeLimit.instructions { return .failure(.budget) }
    costs.append(n)
  }
  return .success(costs[costs.count - 1])
}
