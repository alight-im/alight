// The trivial probe of the conformance guest's `probes.overhead` case
// (Tarwin.md section 27.4 rule 3): attached at a tracepoint, it reads no
// context lane, touches no map and returns no verdict. What a hit measures is
// therefore the hook point, context handoff, native entry trampoline and
// verdict path, not work the probe itself does.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  return .none
}
