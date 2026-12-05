/// Repeated-invocation benchmark driver for the scale tests of this target.
///
/// XCTest's `measure` takes an escaping closure under Apple XCTest, and an
/// escaping closure can never capture the noncopyable kernel views
/// (`HandleTable`, `JobTree`, the operation and observer sets) these
/// benchmarks exercise, so the tests cannot use it. Like an unbaselined
/// `measure` this driver changes no pass/fail outcome by itself: enforcement
/// stays in the behavioural assertions around the repetition, while the
/// repeated invocation preserves the workload multiplication that makes a
/// complexity regression visible in wall time.
func measureKernelOperations(_ body: () -> Void) {
  for _ in 0..<10 { body() }
}
