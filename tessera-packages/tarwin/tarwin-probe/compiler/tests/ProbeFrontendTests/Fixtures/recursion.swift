// A function that calls itself twice cannot be bounded.
@inline(never)
func spread(_ depth: UInt64, _ map: ProbeArrayMap) -> UInt64 {
  if depth == 0 { return map.load(0) }
  return spread(depth - 1, map) &+ spread(depth / 2, map)
}

func probe(_ context: ProbeContext) -> ProbeVerdict {
  _ = ProbeRing(1).emit(spread(context[0] & 7, ProbeArrayMap(0)), 0)
  return .none
}
