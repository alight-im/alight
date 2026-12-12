// The endpoint filter the conformance guest's `probes.hook.endpoint` case
// runs natively (Tarwin.md section 27.3): pass or drop, decided by its
// hook's context lanes (endpoint, byte count, transport protocol, flow) and
// the packet.
//
// Dropped: protocol 17 for endpoint 9, a packet over 1500 bytes, a flow whose
// low byte is 0xff, a packet whose first byte is zero, and every packet while
// the network service's lookup table marks the delivery policy blocked. The
// rest pass. The table read is read-only lookup state: section 27.3 limits a
// filter's mutation, not inspection of the map its manifest declares.
//
// Maps, in manifest order: a hash table of eight entries. Key 77 is one when
// delivery is blocked and zero otherwise; the conformance case rewrites it
// outside probe hits.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  let policy = ProbeHashMap(0)
  if policy.lookup(77) == 1 { return .drop }
  if context[2] == 17 && context[0] == 9 { return .drop }
  if context[1] > 1500 { return .drop }
  if context[3] & 0xff == 0xff { return .drop }
  if context.packet(at: 0, width: 1) == 0 { return .drop }
  return .pass
}
