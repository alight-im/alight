import Testing

@testable import TarwinTrace

@Test func performanceSampleBoundsAndSerializesFramePointerAndShadowCallChains() {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let next: [UInt64: (next: UInt64, pc: UInt64)] = [
    100: (200, 0xaa), 200: (300, 0xbb), 300: (0, 0xcc),
  ]
  let written = writePerformanceSample(
    99, 7, backend: .intelPEBS, firstFrame: 100,
    frameStep: { next[$0] },
    shadowPC: { $0 == 0 ? 0xdd : $0 == 1 ? 0xee : nil },
    capacity: UInt64(bytes.count),
    write: { at, byte in
      bytes[Int(at)] = byte
      return true
    })
  #expect(written == PerformanceSampleLayout.headerBytes + 5 * 8)
  #expect(bytes[0] == 1 && bytes[1] == PerformanceSampleBackend.intelPEBS.rawValue)
  #expect(bytes[4] == 3 && bytes[5] == 0 && bytes[6] == 2 && bytes[7] == 0)
  #expect(bytes[8] == 99 && bytes[16] == 7)
  #expect(bytes[24] == 0xaa && bytes[32] == 0xbb && bytes[40] == 0xcc)
  #expect(bytes[48] == 0xdd && bytes[56] == 0xee)
}

@Test func performanceSampleIteratorsAreCappedAndSmallBuffersWriteNothing() {
  var calls: UInt64 = 0
  var writes: UInt64 = 0
  let tooSmall = writePerformanceSample(
    1, 2, backend: .armSPE, firstFrame: 8,
    frameStep: { (next: $0 + 8, pc: $0) },
    shadowPC: { _ in nil },
    capacity: PerformanceSampleLayout.recordBytes - 1,
    write: { _, _ in
      writes += 1
      return true
    })
  #expect(tooSmall == 0 && writes == 0)

  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let written = writePerformanceSample(
    1, 2, backend: .framePointer, firstFrame: 8,
    frameStep: {
      calls += 1
      return (next: $0 + 8, pc: $0)
    },
    shadowPC: { _ in nil },
    capacity: UInt64(bytes.count),
    write: { at, byte in
      bytes[Int(at)] = byte
      return true
    })
  #expect(written == PerformanceSampleLayout.headerBytes + PerformanceSampleLayout.callersPerChain * 8)
  #expect(calls == PerformanceSampleLayout.callersPerChain)
  #expect(bytes[4] == UInt8(PerformanceSampleLayout.callersPerChain) && bytes[6] == 0)
}

@Test func shadowStackOnlySampleDoesNotNeedAFramePointer() {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let written = writePerformanceSample(
    4, 5, backend: .shadowStack, firstFrame: 0,
    frameStep: { _ in nil },
    shadowPC: { $0 == 0 ? 0x1234 : nil },
    capacity: UInt64(bytes.count),
    write: { at, byte in
      bytes[Int(at)] = byte
      return true
    })
  #expect(written == PerformanceSampleLayout.headerBytes + 8)
  #expect(bytes[4] == 0 && bytes[6] == 1 && bytes[24] == 0x34 && bytes[25] == 0x12)
}

@Test func statisticalProfilingExtensionIsPreferredWherePresent() {
  #expect(
    preferredPerformanceSampleBackend(
      PerformanceSamplingCapabilities(framePointer: true, shadowStack: true)) == .framePointer)
  #expect(
    preferredPerformanceSampleBackend(PerformanceSamplingCapabilities(shadowStack: true))
      == .shadowStack)
  #expect(
    preferredPerformanceSampleBackend(
      PerformanceSamplingCapabilities(framePointer: true, shadowStack: true, armSPE: true))
      == .armSPE)
  #expect(
    preferredPerformanceSampleBackend(
      PerformanceSamplingCapabilities(framePointer: true, intelPEBS: true)) == .intelPEBS)
  #expect(
    preferredPerformanceSampleBackend(
      PerformanceSamplingCapabilities(framePointer: true, amdIBS: true)) == .amdIBS)
  #expect(
    preferredPerformanceSampleBackend(
      PerformanceSamplingCapabilities(armSPE: true, intelPEBS: true)) == nil)
  #expect(preferredPerformanceSampleBackend(PerformanceSamplingCapabilities()) == nil)
}

@Test func performanceSampleValidationRoundTripsOnlyCanonicalRecords() {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let written = writePerformanceSample(
    99, 7, backend: .intelPEBS, firstFrame: 100,
    frameStep: { $0 == 100 ? (0, 0xaa) : nil },
    shadowPC: { $0 == 0 ? 0xdd : nil },
    capacity: UInt64(bytes.count),
    write: { at, byte in
      bytes[Int(at)] = byte
      return true
    })
  #expect(written == 40)
  guard let parsed = parsePerformanceSample(written, { bytes[Int($0)] }) else {
    Issue.record("canonical sample rejected")
    return
  }
  #expect(parsed.monotonicNanos == 99)
  #expect(parsed.target == 7)
  #expect(parsed.backend == .intelPEBS)
  #expect(parsed.frameCount == 1 && parsed.shadowCount == 1)
  #expect(parsed.frameOffset == 24 && parsed.shadowOffset == 32 && parsed.recordBytes == 40)
  #expect(parsePerformanceSample(written + 1, { bytes[Int($0)] }) == nil)
  #expect(parsePerformanceSample(written - 1, { bytes[Int($0)] }) == nil)

  var tampered = bytes
  tampered[1] = 99
  #expect(parsePerformanceSample(written, { tampered[Int($0)] }) == nil)
  tampered = bytes
  tampered[2] = 1
  #expect(parsePerformanceSample(written, { tampered[Int($0)] }) == nil)
  tampered = bytes
  tampered[16] = 0
  tampered[17] = 0
  #expect(parsePerformanceSample(written, { tampered[Int($0)] }) == nil)
  tampered = bytes
  tampered[24] = 0
  tampered[25] = 0
  #expect(parsePerformanceSample(written, { tampered[Int($0)] }) == nil)
  tampered = bytes
  tampered[4] = 129
  #expect(parsePerformanceSample(written, { tampered[Int($0)] }) == nil)
}

@Test func theSampledInstructionLeadsTheChainAndCountsTowardsItsBound() throws {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  func write(frames: UInt64) -> UInt64 {
    var left = frames
    return writePerformanceSample(
      9, 4, backend: .armSPE, sampledPC: 0xffff_8000_0000_1234, firstFrame: 0x100,
      frameStep: {
        guard left > 0 else { return nil }
        left -= 1
        return (next: $0 + 16, pc: 0x5000 + $0)
      },
      shadowPC: { _ in nil },
      capacity: UInt64(bytes.count),
      write: { at, byte in
        bytes[Int(at)] = byte
        return true
      })
  }
  func pc(_ header: PerformanceSampleHeader, _ index: UInt64) -> UInt64 {
    (0..<8).reduce(0) { $0 | UInt64(bytes[Int(header.frameOffset + index * 8) + $1]) << (8 * UInt64($1)) }
  }
  let written = write(frames: 2)
  let parsed = try #require(parsePerformanceSample(written, { bytes[Int($0)] }))
  #expect(parsed.backend == .armSPE && parsed.frameCount == 3 && parsed.shadowCount == 0)
  #expect(pc(parsed, 0) == 0xffff_8000_0000_1234)
  #expect(pc(parsed, 1) == 0x5100 && pc(parsed, 2) == 0x5110)
  // A sample with no caller at all is still a sample of that instruction.
  let alone = write(frames: 0)
  let single = try #require(parsePerformanceSample(alone, { bytes[Int($0)] }))
  #expect(single.frameCount == 1 && pc(single, 0) == 0xffff_8000_0000_1234)
  // The chain keeps its bound with the sampled instruction in it.
  let full = write(frames: 1_000)
  let longest = try #require(parsePerformanceSample(full, { bytes[Int($0)] }))
  #expect(longest.frameCount == PerformanceSampleLayout.callersPerChain)
  #expect(pc(longest, 0) == 0xffff_8000_0000_1234)
}
