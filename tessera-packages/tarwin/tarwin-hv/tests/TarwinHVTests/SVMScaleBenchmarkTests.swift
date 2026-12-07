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
  var pool = try #require(SVMAsidPool(count: 8, owner: 0))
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
      guard
        let next = pool.assign(
          current: i & 1 == 0 ? asid : 0, currentGeneration: generation, currentOwner: 0)
      else {
        Issue.record("SVM ASID generation exhausted")
        return
      }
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

/// AVIC backing composition is on interrupt wakeups and unaccelerated APIC
/// exits. Importing the architectural IRR bitmap always examines the same
/// eight backing-page words and the same 256 vector positions, so repeated
/// exits and a full bitmap cost no more than the first empty one.
@Test func avicBackingImportCostDoesNotGrowWithExitsOrVectors() throws {
  var memory = [UInt8](repeating: 0, count: 4096)
  for vector in 16..<256 {
    let word = vector / 32
    let bit = vector % 32
    let value = UInt32(1) << UInt32(bit)
    let byte = 0x200 + word * 16
    for lane in 0..<4 {
      memory[byte + lane] |= UInt8(truncatingIfNeeded: value >> UInt32(8 * lane))
    }
  }
  let read: (UInt64, Int) -> UInt64? = { physical, width in
    guard physical >= 4096, physical - 4096 + UInt64(width) <= 4096 else { return nil }
    var value: UInt64 = 0
    for index in 0..<width {
      value |= UInt64(memory[Int(physical - 4096) + index]) << UInt64(8 * index)
    }
    return value
  }
  var apic = try #require(X64LocalApicRegisters(identifier: 1, bootProcessor: true))
  _ = apic.writePage(offset: 0xf0, value: 0x1ff)
  let batch = 20_000
  var times: [UInt64] = []
  var imported: UInt64 = 0
  for _ in 0..<10 {
    let start = now()
    for _ in 0..<batch {
      let vectors = try #require(X64AvicBacking.interruptRequests(page: 4096, read))
      if apic.acceptBackedEdgeInterrupts(vectors),
        vectors.a | vectors.b | vectors.c | vectors.d != 0
      { imported &+= 1 }
    }
    times.append(now() - start)
  }
  print("avic backing import batch times (ns per \(batch)): \(times)")
  #expect(imported == 10 * UInt64(batch) && apic.pending.highest() == 255)
  let early = times[..<5].sorted()[2]
  let late = times[5...].sorted()[2]
  #expect(late <= max(early * 2, 2_000_000))
}
