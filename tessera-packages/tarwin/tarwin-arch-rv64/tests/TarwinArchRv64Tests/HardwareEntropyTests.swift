import Testing
import TarwinArchRv64

@Test func hardwareEntropyCSRDecodesEveryArchitecturalStatusExactly() {
  #expect(rvHardwareEntropyRead(0) == .builtInSelfTest)
  #expect(rvHardwareEntropyRead(1 << 30) == .waiting)
  #expect(rvHardwareEntropyRead((2 << 30) | 0xa5a5) == .entropy(0xa5a5))
  #expect(rvHardwareEntropyRead(3 << 30) == .dead)

  // Reserved and custom bits do not alter the baseline architectural read.
  #expect(rvHardwareEntropyRead((1 << 30) | 0x3fff_0000) == .waiting)

  // Entropy exists only in ES16. Nonzero low bits in every failure state are
  // invalid machine evidence, as are nonzero upper XLEN bits.
  #expect(rvHardwareEntropyRead((3 << 30) | 1) == .malformed((3 << 30) | 1))
  #expect(rvHardwareEntropyRead(1) == .malformed(1))
  #expect(rvHardwareEntropyRead(UInt64(1) << 32) == .malformed(UInt64(1) << 32))
}
