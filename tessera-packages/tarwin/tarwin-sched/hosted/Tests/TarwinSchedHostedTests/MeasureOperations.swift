/// Repeated-invocation benchmark driver for scale tests in this target. As
/// in the other scheduler test targets, repetition keeps complexity
/// regressions visible without making wall-clock timing itself a pass/fail
/// constant.
func measureOperations(_ body: () -> Void) {
  for _ in 0..<10 { body() }
}
