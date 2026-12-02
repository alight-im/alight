import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func monotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func checkTimerScale(_ batchTimes: [UInt64], batch: Int) {
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  print("architectural timer batch times (ns per \(batch)): \(batchTimes)")
  #expect(late <= max(early * 2, 250_000))
  #expect(Double(late) / Double(batch) < 2_000)
}

/// §1.3/workspace scale rule for the §23.4 timer operations: copying a fixed
/// timer value, reevaluating one comparator and emitting one level is constant
/// in the number of register writes and timer ticks already performed. The
/// alternating compare and control writes exercise both signal directions.
@Test func architecturalTimerOperationCostDoesNotGrowAtScale() {
  var arm = ArmVirtualTimer()
  var rv = RVVirtualTimer()
  let iterations = 5_000
  let batch = 500
  var batchTimes: [UInt64] = []
  var failures = 0
  var events = 0
  var checksum: UInt64 = 0
  var start = monotonicNanoseconds()

  for iteration in 0..<iterations {
    let time = UInt64(iteration) &* 16
    let even = iteration & 1 == 0
    func signal(_ level: Bool) -> Bool {
      events += 1
      checksum = checksum &+ (level ? 1 : 2)
      return true
    }
    if !arm.writeCompare(even ? time &+ 32 : time &- 32, at: time, signal: signal) {
      failures += 1
    }
    if !arm.writeControl(even ? 1 : 3, at: time, signal: signal) { failures += 1 }
    if !rv.writeCompare(even ? time &+ 32 : time &- 32, at: time, signal: signal) {
      failures += 1
    }
    if !rv.writeTimeDelta(even ? 8 : UInt64.max - 7, at: time, signal: signal) {
      failures += 1
    }
    checksum = checksum &+ arm.readControl(at: time) &+ UInt64(rv.virtualTime(at: time) & 1)
    if (iteration + 1) % batch == 0 {
      let end = monotonicNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(failures == 0)
  #expect(events != 0 && checksum != 0)
  checkTimerScale(batchTimes, batch: batch)
}
