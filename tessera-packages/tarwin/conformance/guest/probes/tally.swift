// The tracing probe the conformance guest's Probes cases run natively
// (Tarwin.md section 27.2 rule 3): a scheduler-event probe that keeps all of
// its state in one map of each kind. build.sh compiles, verifies and links it
// with `tarwin-probe-build` for each architecture; `ProbesNative.swift`
// restates it as the model the maps are compared with.
//
// Maps, in manifest order: an array of 64 words, a per-CPU array of 8 words,
// a hash table of 64 entries and a ring of 64 three-word records.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  let threads = ProbeArrayMap(0)
  let events = ProbeArrayMap(1)
  let runs = ProbeHashMap(2)
  let migrations = ProbeRing(3)
  let event = context[0]
  let thread = context[1]
  // Hits per thread slot.
  let slot = thread % 64
  threads.store(slot, threads.load(slot) &+ 1)
  // Events of each kind on this CPU.
  let kind = event % 4
  events.store(kind, events.load(kind) &+ 1)
  // Hits per thread; a full table is counted, on this CPU.
  if !runs.insert(thread, runs.lookup(thread) &+ 1) { events.store(4, events.load(4) &+ 1) }
  // Every migration to the session; a full ring is counted, on this CPU.
  if event == 3 {
    if !migrations.emit(thread, context[3], context[4]) { events.store(5, events.load(5) &+ 1) }
  }
  return .none
}
