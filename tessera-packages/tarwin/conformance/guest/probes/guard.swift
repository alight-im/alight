// The packet filter the conformance guest's Probes cases run natively
// (Tarwin.md section 27.2 rule 4): it sees its hook's context lanes and the
// packet through the one helper a packet filter has, and answers with a
// verdict. build.sh compiles, verifies and links it with `tarwin-probe-build`
// for each architecture.
//
// Egress passes. On ingress an IPv4 datagram of protocol 17 is dropped, one
// for port 443 is marked with the low 16 bits of its flow, the rest pass.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  if context[1] != 1 { return .pass }
  let version = context.packet(at: 0, width: 1) >> 4
  if version != 4 { return .pass }
  let proto = context.packet(at: 9, width: 1)
  if proto == 17 { return .drop }
  let port = context.packet(at: 22, width: 2)
  if port == 443 { return .mark(context[4] & 0xffff) }
  return .pass
}
