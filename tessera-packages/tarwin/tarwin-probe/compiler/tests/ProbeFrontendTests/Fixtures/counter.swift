// A tracing probe: counts hits per slot, keeps a per-key total and reports
// large totals to the session.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  let hits = ProbeArrayMap(0)
  let events = ProbeRing(1)
  let totals = ProbeHashMap(2)
  let key = context[0]
  var sum: UInt64 = 0
  var lane = 0
  let lanes = Int(min(context[1], 3))
  while lane < lanes {
    sum &+= context[2 + lane]
    lane += 1
  }
  for slot in 0..<200 {
    let element = UInt64(slot) % 64
    hits.store(element, hits.load(element) &+ sum)
  }
  let slot = key % 64
  hits.store(slot, hits.load(slot) &+ 1)
  if slot < 10 { _ = totals.insert(key, totals.lookup(key) &+ sum) }
  if sum > 100 { _ = events.emit(key, sum) }
  return .none
}
