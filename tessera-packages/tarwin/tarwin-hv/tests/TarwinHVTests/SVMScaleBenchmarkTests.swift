import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func now() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// The per-exit SVM path (classify the exit, keep or renew the ASID, convert
/// a TSC deadline) costs the same on the millionth exit as on the first: no
/// step depends on how many exits, ASID generations or vCPUs came before.
@Test func svmExitPathCostDoesNotGrowWithExitsOrAsidGenerations() throws {
  var pool = try #require(SVMAsidPool(count: 8))
  let scale = try #require(
    X64TscScaling(hostHz: 3_000_000_000, guestHz: 2_500_000_000, encoding: .svm))
  let batch = 20_000
  var times: [UInt64] = []
  var asid: UInt32 = 0
  var generation: UInt64 = 0
  var vmmExits = 0
  var deadlines: UInt64 = 0
  for round in 0..<10 {
    let start = now()
    for i in 0..<batch {
      let code: UInt64 = i & 3 == 0 ? 0x7b : (i & 3 == 1 ? 0x400 : (i & 3 == 2 ? 0x60 : 0x81))
      let state = SVMExitState(
        code: code, info1: code == 0x7b ? 0x03f8_0000 | (1 << 4) | (1 << 9) : 2,
        info2: 0xfee0_0000, rax: UInt64(i))
      if case .exit = svmExit(state, kernelHandles: { _, _ in false }) { vmmExits += 1 }
      // Every other vCPU switch arrives from an old generation.
      let next = pool.assign(current: i & 1 == 0 ? asid : 0, currentGeneration: generation)
      asid = next.asid
      generation = next.generation
      let host = UInt64(round * batch + i) &* 1_000
      deadlines &+= scale.hostDeadline(forGuest: scale.guestTsc(atHost: host) + 500, now: host) ?? 0
    }
    times.append(now() - start)
  }
  print("svm exit path batch times (ns per \(batch)): \(times)")
  #expect(vmmExits == 10 * batch / 2)
  #expect(deadlines != 0 && pool.generation > 1_000)
  let early = times[..<5].sorted()[2]
  let late = times[5...].sorted()[2]
  #expect(late <= max(early * 2, 2_000_000))
}
