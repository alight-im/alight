// The packet filter the conformance guest's `probes.hook.packet` case runs
// natively (Tarwin.md section 27.3): each of the four verdicts a packet
// filter has, decided by its hook's context lanes (interface, direction,
// byte count, transport protocol, flow).
//
// Egress passes. On ingress protocol 17 is dropped, a packet over 1500 bytes
// is redirected to the endpoint numbered as its interface, a packet of an odd
// flow is marked with bits 1-16 of the flow, the rest pass.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  if context[1] != 1 { return .pass }
  if context[3] == 17 { return .drop }
  if context[2] > 1500 { return .redirect(context[0] & 0xffff) }
  if context[4] & 1 == 1 { return .mark((context[4] >> 1) & 0xffff) }
  return .pass
}
