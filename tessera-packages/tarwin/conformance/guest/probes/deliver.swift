// The endpoint filter the conformance guest's `probes.hook.endpoint` case
// runs natively (Tarwin.md section 27.3): pass or drop, decided by its
// hook's context lanes (endpoint, byte count, transport protocol, flow) and
// the packet.
//
// Dropped: protocol 17 for endpoint 9, a packet over 1500 bytes, a flow whose
// low byte is 0xff, and a packet whose first byte is zero. The rest pass.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  if context[2] == 17 && context[0] == 9 { return .drop }
  if context[1] > 1500 { return .drop }
  if context[3] & 0xff == 0xff { return .drop }
  if context.packet(at: 0, width: 1) == 0 { return .drop }
  return .pass
}
