/// Repeated-invocation benchmark driver for scale tests of this target.
///
/// XCTest's `measure` takes an escaping closure under Apple XCTest, and an
/// escaping closure cannot capture the noncopyable lifecycle registry,
/// projection or worker storage these benchmarks exercise. As with an
/// unbaselined `measure`, pass/fail enforcement stays in the behavioural
/// assertions around the repetition; repetition preserves the workload
/// multiplication that makes a complexity regression visible in wall time.
func measureKernelOperations(_ body: () -> Void) {
  for _ in 0..<10 { body() }
}
