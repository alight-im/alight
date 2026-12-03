import Testing

@testable import TarwinDebugImage

private func checksum(_ bytes: [UInt8], wide: Bool, cuts: [Int] = []) -> UInt32 {
  let tables = UnsafeMutableRawPointer.allocate(
    byteCount: Int(DumpChecksum.wideBytes), alignment: 4)
  defer { tables.deallocate() }
  var sum = DumpChecksum(wide: wide ? tables : nil)
  return bytes.withUnsafeBytes { buffer in
    guard let base = buffer.baseAddress else { return sum.value }
    var at = 0
    for cut in cuts + [bytes.count] where cut > at && cut <= bytes.count {
      sum.update(base + at, cut - at)
      at = cut
    }
    return sum.value
  }
}

/// Parity with the reference: the CRC-32 check value of the ISO-HDLC
/// parameters (the checksum of zlib, GPT and Ethernet) for "123456789".
@Test func dumpChecksumAgreesWithTheReferenceCheckValue() {
  let check = Array("123456789".utf8)
  #expect(checksum(check, wide: false) == 0xcbf4_3926)
  #expect(checksum(check, wide: true) == 0xcbf4_3926)
  #expect(checksum([], wide: true) == 0)
}

/// The two ways of computing it agree at every length and alignment, and
/// however the stream is cut into updates.
@Test func dumpChecksumIsTheSameEitherWayAndHoweverTheStreamIsCut() {
  var state: UInt64 = 7
  let bytes = (0..<700).map { _ -> UInt8 in
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return UInt8(truncatingIfNeeded: state >> 33)
  }
  for length in 0..<80 {
    for offset in 0..<9 {
      let slice = Array(bytes[offset..<offset + length])
      #expect(checksum(slice, wide: true) == checksum(slice, wide: false))
    }
  }
  let whole = checksum(bytes, wide: false)
  for cuts in [[1], [7, 8, 9], [3, 250, 251, 699], [64, 128, 512]] {
    #expect(checksum(bytes, wide: true, cuts: cuts) == whole)
    #expect(checksum(bytes, wide: false, cuts: cuts) == whole)
  }
}
