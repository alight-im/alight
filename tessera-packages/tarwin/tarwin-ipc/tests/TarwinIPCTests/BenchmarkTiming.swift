/// The two figures a scale benchmark compares: the cost of its equal-work
/// batches early in the run and late in the run.
///
/// The benchmarks share a busy host. Comparing the very first batch with the
/// very last one fails whenever the scheduler preempts the test during either,
/// which says nothing about the code under test. Each figure is therefore the
/// fastest batch of its half of the run: a preemption only ever adds time, so
/// the fastest batch is the one closest to the operation's real cost, while a
/// cost that grows with accumulated state raises every late batch and still
/// shows.
func steadyEnds(_ batches: [UInt64]) -> (first: UInt64, last: UInt64)? {
  guard let only = batches.first else { return nil }
  guard batches.count > 1 else { return (only, only) }
  let half = batches.count / 2
  return (batches[..<half].min()!, batches[half...].min()!)
}
