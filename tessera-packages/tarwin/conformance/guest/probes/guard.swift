// The packet filter the conformance guest's Probes cases run natively
// (Tarwin.md section 27.2 rule 4): it sees its hook's context lanes, bounded
// packet bytes and read-only lookup maps through the helpers a packet filter
// has, and answers with a verdict. build.sh compiles, verifies and links it
// with `tarwin-probe-build`
// for each architecture.
//
// Egress passes. On ingress an IPv4 datagram whose protocol is the network
// service's filtered protocol is dropped, one for port 443 is marked with
// the low 16 bits of its flow, the rest pass. The filtered protocol is read
// from element 1 of the filter's declared lookup array: section 27.3 limits
// a filter's mutation, not its read-only use of owner-filled lookup state.
//
// Maps, in manifest order: an array of four words. Element 1 is the filtered
// transport protocol; the conformance case initializes it to 17 and rewrites
// it to prove that native hits read the current map bytes.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  if context[1] != 1 { return .pass }
  let version = context.packet(at: 0, width: 1) >> 4
  if version != 4 { return .pass }
  let policy = ProbeArrayMap(0)
  let filteredProtocol = policy.load(1)
  let proto = context.packet(at: 9, width: 1)
  if proto == filteredProtocol { return .drop }
  let port = context.packet(at: 22, width: 2)
  if port == 443 { return .mark(context[4] & 0xffff) }
  return .pass
}
