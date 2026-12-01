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
