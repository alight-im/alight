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

@Test func x64VectorResetImageCarriesArchitecturalMxcsr() {
  var image = [UInt8](repeating: 0xff, count: X64VectorState.byteCount)
  image.withUnsafeMutableBytes { X64VectorState.reset(into: $0) }
  #expect(image[X64VectorState.mxcsr] == 0x80)
  #expect(image[X64VectorState.mxcsr + 1] == 0x1f)
  #expect(image[X64VectorState.mxcsr + 2] == 0)
  #expect(image[X64VectorState.mxcsr + 3] == 0)
  #expect(image.enumerated().allSatisfy { offset, byte in
    (X64VectorState.mxcsr..<(X64VectorState.mxcsr + 4)).contains(offset) || byte == 0
  })
}

@Test func x64VectorValidationRequiresCpuIdCoherentComponentArea() {
  #expect(X64VectorState.minimumAreaBytes(components: 1) == 576)
  #expect(X64VectorState.minimumAreaBytes(components: 7) == 832)
  #expect(X64VectorState.minimumAreaBytes(components: 0xe7) == 2688)
  #expect(X64VectorState.minimumAreaBytes(components: 0) == nil)
  #expect(X64VectorState.minimumAreaBytes(components: 5) == nil)  // AVX without SSE
  #expect(X64VectorState.minimumAreaBytes(components: 0x107) == nil)  // outside contract

  var image = [UInt8](repeating: 0, count: X64VectorState.byteCount)
  image[X64VectorState.mxcsr] = 0x80
  image[X64VectorState.mxcsr + 1] = 0x1f
  image.withUnsafeBytes {
    #expect(X64VectorState.valid($0, components: 7, areaBytes: 832, mxcsrMask: 0xffbf))
    // XRSTOR consumes the 256-byte upper-YMM component as well as the fixed
    // header; a 576-byte area would silently discard those bytes.
    #expect(!X64VectorState.valid($0, components: 7, areaBytes: 576, mxcsrMask: 0xffbf))
    #expect(!X64VectorState.valid($0, components: 0xe7, areaBytes: 2687, mxcsrMask: 0xffbf))
  }
}

@Test func x64VectorValidationChecksEveryBytePastTheStandardArea() {
  var image = [UInt8](repeating: 0, count: X64VectorState.byteCount)
  image[X64VectorState.mxcsr] = 0x80
  image[X64VectorState.mxcsr + 1] = 0x1f
  func valid(areaBytes: Int) -> Bool {
    image.withUnsafeBytes {
      X64VectorState.valid($0, components: 7, areaBytes: areaBytes, mxcsrMask: 0xffbf)
    }
  }
  #expect(valid(areaBytes: 833))
  // Byte 833 starts before the first eight-byte-aligned tail word. It is
  // outside CPUID's standard area all the same, so no hidden state may ride
  // there merely because the byte is not word aligned.
  image[833] = 1
  #expect(!valid(areaBytes: 833))
}

private func vectorLayoutCPUID(
  leaf0EAX: UInt32 = 0xe7,
  avxOffset: UInt32 = 576,
  avxSize: UInt32 = 256,
  opmaskOffset: UInt32 = 1088,
  zmmOffset: UInt32 = 1152,
  hi16Offset: UInt32 = 1664,
  flags: UInt32 = 2,
  edx: UInt32 = 0
) -> (UInt32, UInt32) -> X64CpuidResult {
  { leaf, subleaf in
    switch (leaf, subleaf) {
    case (0xd, 0):
      return X64CpuidResult(leaf0EAX, 0, 0, 0)
    case (0xd, 2):
      return X64CpuidResult(avxSize, avxOffset, flags, edx)
    case (0xd, 5):
      return X64CpuidResult(64, opmaskOffset, flags, edx)
    case (0xd, 6):
      return X64CpuidResult(512, zmmOffset, flags, edx)
    case (0xd, 7):
      return X64CpuidResult(1024, hi16Offset, flags, edx)
    default:
      return .zero
    }
  }
}

@Test func x64GuestVectorLayoutComposesExactCpuidComponentEvidence() throws {
  let layout = try #require(
    X64GuestVectorLayout(components: 0xe7, host: vectorLayoutCPUID()))
  #expect(layout.components == 0xe7)
  #expect(layout.areaBytes == 2688)
  #expect(layout.upperYMMOffset == 576)
  #expect(layout.opmaskOffset == 1088)
  #expect(layout.zmmHi256Offset == 1152)
  #expect(layout.hi16ZMMOffset == 1664)
  #expect(layout.laneByteRange(register: 0, lane: 2) == 576..<584)
  #expect(layout.laneByteRange(register: 0, lane: 4) == 1152..<1160)
  #expect(layout.laneByteRange(register: 16, lane: 0) == 1664..<1672)

  var image = [UInt8](repeating: 0, count: X64VectorState.byteCount)
  image[X64VectorState.mxcsr] = 0x80
  image[X64VectorState.mxcsr + 1] = 0x1f
  image.withUnsafeBytes {
    #expect(layout.valid($0, mxcsrMask: 0xffbf))
  }
}

@Test func x64GuestVectorLayoutRefusesMalformedOrOverlappingCpuidRows() {
  #expect(X64GuestVectorLayout(components: 7, host: vectorLayoutCPUID(leaf0EAX: 3)) == nil)
  #expect(X64GuestVectorLayout(components: 7, host: vectorLayoutCPUID(avxOffset: 640)) == nil)
  #expect(X64GuestVectorLayout(components: 7, host: vectorLayoutCPUID(avxSize: 255)) == nil)
  #expect(X64GuestVectorLayout(components: 7, host: vectorLayoutCPUID(flags: 1)) == nil)
  #expect(X64GuestVectorLayout(components: 7, host: vectorLayoutCPUID(flags: 4)) == nil)
  #expect(X64GuestVectorLayout(components: 7, host: vectorLayoutCPUID(edx: 1)) == nil)
  #expect(X64GuestVectorLayout(components: 7, host: vectorLayoutCPUID(avxOffset: 584)) == nil)
  #expect(
    X64GuestVectorLayout(
      components: 0xe7, host: vectorLayoutCPUID(opmaskOffset: 1152, zmmOffset: 1152)) == nil)
  #expect(
    X64GuestVectorLayout(components: 0xe7, host: vectorLayoutCPUID(opmaskOffset: 768)) == nil)
  #expect(
    X64GuestVectorLayout(components: 0xe7, host: vectorLayoutCPUID(hi16Offset: 3968)) == nil)
}

@Test func x64GuestCpuidVectorLayoutUsesAdmittedComponentsOnly() throws {
  let cpuid = X64GuestCpuid(
    cpuCount: 1, apicIdentifier: 0, physicalBits: 40, cr4Allowed: 1 << 18,
    rdtscp: false, invpcid: false, features: .all)
  let full = try #require(cpuid.vectorLayout(host: vectorLayoutCPUID()))
  #expect(full.components == 0xe7)

  let scalarOnly = X64GuestCpuid(
    cpuCount: 1, apicIdentifier: 0, physicalBits: 40, cr4Allowed: 1 << 18,
    rdtscp: false, invpcid: false, features: [])
  let narrow = try #require(scalarOnly.vectorLayout(host: vectorLayoutCPUID()))
  #expect(narrow.components == 3)
  #expect(narrow.areaBytes == 576)

  // Malformed rows are not consulted for state the feature policy does not
  // admit, but they are fatal once AVX-512 state is part of the contract.
  let malformedAVX512 = vectorLayoutCPUID(zmmOffset: 1088)
  #expect(scalarOnly.vectorLayout(host: malformedAVX512) != nil)
  #expect(cpuid.vectorLayout(host: malformedAVX512) == nil)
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
