// The observing probe the conformance guest's per-hook Probes cases run
// natively (Tarwin.md section 27.3): it copies every lane of its hook's
// context into an array, counts the hit and sends the first four lanes to
// the session. build.sh compiles, verifies and links it once for each
// observing hook, with that hook's lane count in place of the 4 below.
//
// Maps, in manifest order: an array of 16 words and a ring of 64 four-word
// records.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  let seen = ProbeArrayMap(0)
  let session = ProbeRing(1)
  let lanes = 4  // The hook's lane count: build.sh rewrites this line's number.
  var lane = 0
  while lane < lanes {
    seen.store(UInt64(lane), context[lane])
    lane += 1
  }
  seen.store(15, seen.load(15) &+ 1)
  _ = session.emit(context[0], context[1], context[2], context[3])
  return .none
}
