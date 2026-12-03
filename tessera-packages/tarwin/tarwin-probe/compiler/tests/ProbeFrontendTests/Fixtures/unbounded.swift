// The loop runs as many times as the context says: no bound to prove.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  let hits = ProbeArrayMap(0)
  var round: UInt64 = 0
  while round < context[1] {
    hits.store(round % 64, round)
    round += 1
  }
  return .none
}
