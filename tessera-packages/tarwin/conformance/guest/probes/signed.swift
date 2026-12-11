// The signed native probe fixture. Its array, ring and hash-table maps make
// admission evidence cover the signed manifest's exact map list as well as
// native execution through the helper vector.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  // Tracepoint lane zero is the record's word count. This fixture's four
  // record words are key, value count and two values.
  let hits = ProbeArrayMap(0)
  let events = ProbeRing(1)
  let totals = ProbeHashMap(2)
  let key = context[1]
  var sum: UInt64 = 0
  var lane = 0
  let lanes = Int(min(context[2], 2))
  while lane < lanes {
    sum &+= context[3 + lane]
    lane += 1
  }
  var slot = 0
  while slot < 200 {
    let element = UInt64(slot) % 64
    hits.store(element, hits.load(element) &+ sum)
    slot += 1
  }
  let element = key % 64
  hits.store(element, hits.load(element) &+ 1)
  if element < 10 { _ = totals.insert(key, totals.lookup(key) &+ sum) }
  if sum > 100 { _ = events.emit(key, sum) }
  return .none
}
