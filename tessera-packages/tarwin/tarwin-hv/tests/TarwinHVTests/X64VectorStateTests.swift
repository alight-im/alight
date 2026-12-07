import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func vectorLaneMonotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func x64VectorLaneByteRangesFollowTheStandardXsaveComponents() throws {
  // Component offsets of a reference AVX-512 XSAVE layout: upper YMM at
  // 576, ZMM_Hi256 at 1152 and Hi16_ZMM at 1664. Every lane range is the
  // architectural eight bytes in the component named by the XSAVE format.
  func lane(_ register: UInt64, _ lane: UInt64) -> Range<Int>? {
    X64VectorState.vectorLaneByteRange(
      register: register, lane: lane, components: 0xe7,
      upperYmmOffset: 576, zmmHi256Offset: 1152, hi16ZmmOffset: 1664)
  }

  #expect(lane(0, 0) == 160..<168)
  #expect(lane(0, 1) == 168..<176)
  #expect(lane(15, 2) == 816..<824)
  #expect(lane(15, 3) == 824..<832)
  #expect(lane(0, 4) == 1152..<1160)
  #expect(lane(15, 7) == 1656..<1664)
  #expect(lane(16, 0) == 1664..<1672)
  #expect(lane(31, 7) == 2680..<2688)

  // The low sixteen registers are deliberately split across the legacy,
  // upper-YMM and upper-ZMM components rather than occupying one contiguous
  // 64-byte slot.
  #expect(lane(2, 1)?.upperBound == lane(2, 0).map { $0.lowerBound + 16 })
  #expect(lane(2, 2)?.lowerBound != lane(2, 1)?.upperBound)
  #expect(lane(2, 4)?.lowerBound != lane(2, 3)?.upperBound)
}

@Test func x64VectorLaneByteRangeRefusesAbsentOrMalformedComponentEvidence() {
  func lane(
    _ register: UInt64, _ lane: UInt64, components: UInt64 = 0xe7,
    upperYmm: Int = 576, zmmHi256: Int = 1152, hi16Zmm: Int = 1664
  ) -> Range<Int>? {
    X64VectorState.vectorLaneByteRange(
      register: register, lane: lane, components: components,
      upperYmmOffset: upperYmm, zmmHi256Offset: zmmHi256, hi16ZmmOffset: hi16Zmm)
  }

  #expect(lane(0, 0, components: 0xe5) == nil)  // no SSE component
  #expect(lane(0, 2, components: 0xe3) == nil)  // no AVX component
  #expect(lane(0, 4, components: 0xa7) == nil)  // no ZMM_Hi256 component
  #expect(lane(16, 0, components: 0x67) == nil)  // no Hi16_ZMM component
  #expect(lane(32, 0) == nil)
  #expect(lane(0, 8) == nil)

  // Dynamic component evidence must be 64-byte aligned and wholly inside
  // the fixed 4,096-byte image.
  #expect(lane(0, 2, upperYmm: 584) == nil)
  #expect(lane(0, 2, upperYmm: 3904) == nil)
  #expect(lane(0, 4, zmmHi256: 3648) == nil)
  #expect(lane(16, 0, hi16Zmm: 3072 + 64) == nil)
  #expect(lane(0, 4, zmmHi256: 1024, hi16Zmm: 1408) == nil)  // overlapping evidence
}

/// Resolving one vector lane is fixed arithmetic, never a scan of the XSAVE
/// image or of prior register operations. The scale check compares medians of
/// batches rather than machine-dependent absolute time.
@Test func x64VectorLaneByteRangeCostDoesNotGrowAtScale() {
  let iterations = 5_000
  let batch = 500
  var batchTimes: [UInt64] = []
  var checksum = 0
  var start = vectorLaneMonotonicNanoseconds()
  for iteration in 0..<iterations {
    let range = X64VectorState.vectorLaneByteRange(
      register: UInt64(iteration & 31), lane: UInt64((iteration >> 5) & 7), components: 0xe7,
      upperYmmOffset: 576, zmmHi256Offset: 1152, hi16ZmmOffset: 1664)
    checksum += range?.count ?? 0
    if (iteration + 1) % batch == 0 {
      let end = vectorLaneMonotonicNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  print("xsave vector lane resolution batch times (ns per \(batch)): \(batchTimes)")
  #expect(checksum == iterations * 8)
  #expect(late <= max(early * 3, 250_000))
}
