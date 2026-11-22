// Reads a lane no hook context has.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  _ = ProbeRing(1).emit(context[40], 0)
  return .none
}
