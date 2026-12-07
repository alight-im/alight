// A minimal observation probe: reads the audit context lanes and emits no
// verdict or mutation. Used by cross-package admission evidence because it is
// valid at the canonical audit hook.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  var sum: UInt64 = 0
  for lane in 0..<5 {
    sum &+= context[lane]
  }
  if sum == 0 { return .none }
  return .none
}
