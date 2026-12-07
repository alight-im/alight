import XCTest
@testable import TarwinHVNested

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nestedControlClockNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

final class NestedControlScaleBenchmarks: XCTestCase {
  /// Control entry and writeback are fixed-page operations. Their cost must
  /// not grow with the number of nested entries already performed, and the
  /// writeback path must not repeat one stage-two page walk for every slot.
  func testControlEntryAndWritebackCostDoesNotGrowWithHistory() throws {
    let (memory, stage2) = makeIdentityMachine()
    _ = memory.store64(0x1000, controlWord(architecture: .x64VMX))
    _ = memory.store64(0x1000 + 16, 0x4000)
    _ = memory.store64(0x1000 + 56, 1 << 32)
    let page = try XCTUnwrap(NestedRegisterPage(baseIntermediateAddress: 0x1000, pageBytes: 4096))
    var control: NestedControlState
    switch NestedControlState.load(
      page: page, expectedArchitecture: .x64VMX, stage2: stage2, memory: memory)
    {
    case .failure(let fault):
      XCTFail("initial control load failed: \(fault)")
      return
    case .success(let loaded):
      control = loaded
    }

    let iterations = 4_000
    let batch = 500
    var batchTimes: [UInt64] = []
    var failures = 0
    var checksum: UInt64 = 0
    var start = nestedControlClockNanoseconds()
    for iteration in 0..<iterations {
      control.exitCause = UInt64(iteration & 3)
      control.exitQualification = UInt64(iteration)
      if control.store(page: page, stage2: stage2, memory: memory) != nil { failures += 1 }
      switch NestedControlState.load(
        page: page, expectedArchitecture: .x64VMX, stage2: stage2, memory: memory)
      {
      case .failure:
        failures += 1
      case .success(let reloaded):
        checksum &+= reloaded.exitQualification &+ reloaded.state.pc
      }
      if (iteration + 1) % batch == 0 {
        let end = nestedControlClockNanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }

    XCTAssertEqual(failures, 0)
    XCTAssertNotEqual(checksum, 0)
    let halves = batchTimes.count / 2
    let early = batchTimes[..<halves].sorted()[halves / 2]
    let late = batchTimes[halves...].sorted()[halves / 2]
    print("nested control batch times (ns per \(batch) round trips): \(batchTimes)")
    XCTAssertLessThanOrEqual(late, max(early * 3, 1_000_000))
  }

  /// AArch64 bank selection adds exactly one canonical-half decision before
  /// the same fixed-depth radix walk. Prove that cost stays flat as the
  /// number of completed translations grows and that low, high and hole
  /// inputs all remain live in the measured loop.
  func testArmHighHalfTranslationCostDoesNotGrowWithHistory() throws {
    let (memory, stage2) = makeIdentityMachine()
    func table(_ next: UInt64) -> UInt64 { next | 3 }
    func leaf(_ physical: UInt64) -> UInt64 {
      physical | 3 | UInt64(1) << 6 | UInt64(1) << 10
    }
    let lowRoot: UInt64 = 0x10000
    let highRoot: UInt64 = 0x20000
    _ = memory.store64(lowRoot, table(0x14000))
    _ = memory.store64(0x14000, table(0x18000))
    _ = memory.store64(0x18000, leaf(0x40000))
    _ = memory.store64(highRoot, table(0x24000))
    _ = memory.store64(0x24000, table(0x28000))
    _ = memory.store64(0x28000, leaf(0x50000))

    let lowConfiguration = ArmStageOneConfiguration(virtualBits: 37, granuleShift: 14)
    let highConfiguration = ArmStageOneConfiguration(virtualBits: 38, granuleShift: 14)
    let low = try XCTUnwrap(NestedStageOneDescription(
      mode: 1,
      packedConfiguration: NestedStageOneDescription.arm(
        configuration: lowConfiguration, rootIntermediateAddress: lowRoot).packedConfiguration,
      rootIntermediateAddress: lowRoot))
    let high = try XCTUnwrap(NestedStageOneDescription(
      mode: 1,
      packedConfiguration: NestedStageOneDescription.arm(
        configuration: highConfiguration, rootIntermediateAddress: highRoot).packedConfiguration,
      rootIntermediateAddress: highRoot))
    let bank = try XCTUnwrap(ArmStageOneBank(low: low, high: high))

    let lowVA: UInt64 = 0x2000
    let highVA = (UInt64.max << 38) | lowVA
    let hole = (UInt64(1) << 37) | lowVA
    let iterations = 4_000
    let batch = 500
    var batchTimes: [UInt64] = []
    var checksum: UInt64 = 0
    var start = nestedControlClockNanoseconds()
    for iteration in 0..<iterations {
      let address = [lowVA, highVA, hole][iteration % 3]
      switch bank.translate(
        virtualAddress: address, operation: .read, privilege: .user,
        stage2: stage2, memory: memory)
      {
      case .translated(let host, _, _): checksum &+= host
      case .fault(.nonCanonical(let faultAddress)): checksum &+= faultAddress & 1
      case .fault(let fault):
        XCTFail("fixed tables produced an unexpected fault: \(fault)")
        return
      }
      if (iteration + 1) % batch == 0 {
        let end = nestedControlClockNanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }

    XCTAssertNotEqual(checksum, 0)
    let halves = batchTimes.count / 2
    let early = batchTimes[..<halves].sorted()[halves / 2]
    let late = batchTimes[halves...].sorted()[halves / 2]
    print("aarch64 high-half translation batch times (ns per \(batch) operations): \(batchTimes)")
    XCTAssertLessThanOrEqual(late, max(early * 3, 1_000_000))
  }

}
