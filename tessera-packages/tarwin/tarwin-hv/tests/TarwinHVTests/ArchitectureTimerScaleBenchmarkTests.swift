import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func monotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func checkTimerScale(_ batchTimes: [UInt64], batch: Int) {
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  print("architectural timer batch times (ns per \(batch)): \(batchTimes)")
  // The claim is about growth, not about this machine's speed: the later
  // half may not cost more than the earlier one beyond scheduling noise.
  #expect(late <= max(early * 3, 250_000))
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

/// Routing one timer transition to one PPI is a fixed bit operation. It must
/// not scan prior timer writes, other virtual CPUs or interrupt history even
/// when the same vCPU has already generated a long sequence of transitions.
@Test func armVirtualTimerVgicRoutingCostDoesNotGrowAtScale() {
  var gic = VGicv3(cpuCount: 2) { cpu in cpu == 0 ? 0x0001_01 : 0x0002_01 }!
  _ = gic.setRedistributorEnabled(1, true)
  _ = gic.setGroupEnables(1, group0: true, group1: true)
  guard let binding = ArmVirtualTimerVgicBinding(cpu: 1, vgic: &gic) else {
    Issue.record("virtual-timer binding admission failed")
    return
  }
  let lineEnabled = gic.setPrivateEnabled(1, ArmVirtualTimer.interruptID, true)
  #expect(lineEnabled)

  var timer = ArmVirtualTimer()
  let iterations = 5_000
  let batch = 500
  var batchTimes: [UInt64] = []
  var failures = 0
  var checksum: UInt64 = 0
  var start = monotonicNanoseconds()

  for iteration in 0..<iterations {
    let time = UInt64(iteration) &* 16
    let even = iteration & 1 == 0
    if !binding.writeCompare(
      &timer, even ? time &+ 32 : time &- 32, at: time, vgic: &gic)
    {
      failures += 1
    }
    if !binding.writeControl(&timer, even ? 1 : 3, at: time, vgic: &gic) {
      failures += 1
    }
    if !binding.update(&timer, at: time, vgic: &gic) { failures += 1 }
    checksum = checksum &+ timer.readControl(at: time)
    if (iteration + 1) % batch == 0 {
      let end = monotonicNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(failures == 0 && checksum != 0)
  // Each iteration performs three routed writes/updates plus one control read.
  checkTimerScale(batchTimes, batch: batch * 4)
}
