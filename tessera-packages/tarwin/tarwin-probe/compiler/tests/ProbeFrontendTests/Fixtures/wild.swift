// The element index comes straight from the context: no range to prove.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  ProbeArrayMap(0).store(context[0], 1)
  return .none
}
