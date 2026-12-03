// A packet filter: drops one protocol, marks one port, passes the rest.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  let version = context.packet(at: 0, width: 1) >> 4
  if version != 4 { return .pass }
  let proto = context.packet(at: 9, width: 1)
  if proto == 17 { return .drop }
  let port = context.packet(at: 22, width: 2)
  if port == 443 { return .mark(context[1] & 0xffff) }
  return .pass
}
