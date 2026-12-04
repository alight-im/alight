import TarwinHV
import TarwinObject
import TarwinSyscall
import Testing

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

/// §23.3 typed-call dispatch uses a direct handle cell and fixed-size scalar
/// or exit-buffer validation. Its cost must not grow with the number of calls
/// already made on the machine. The fixture's object operation is deliberately
/// constant so this measures the provider boundary rather than host noise from
/// a variable-size VM implementation.
@Test func typedMachineCallCostDoesNotGrowWithCallHistory() {
  withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
    let iterations = 4_000
    let batch = 500
    var batchTimes: [UInt64] = []
    var accepted = 0
    var start = monotonicNanoseconds()
    for iteration in 0..<iterations {
      let result = invokeMachineCall(
        &provider, number: TarwinCall.virtualCpuRequestExit, [name])
      if result.status == 0 { accepted += 1 }
      if (iteration + 1) % batch == 0 {
        let end = monotonicNanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    #expect(accepted == iterations)
    let halves = batchTimes.count / 2
    let early = batchTimes[..<halves].sorted()[halves / 2]
    let late = batchTimes[halves...].sorted()[halves / 2]
    print("typed hypervisor call batch times (ns per \(batch)): \(batchTimes)")
    // Growth, not this machine's speed, is the claim.
    #expect(late <= max(early * 3, 250_000))
  }
}
