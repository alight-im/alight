import TarwinArchAarch64
import Testing

@Test func cpacrUserAccessPairsAreExactAndPreserveUnrelatedControl() throws {
  let unrelated = UInt64(0x5aa5_0000_00f0_0000) & ~UInt64(0b11 << 16 | 0b11 << 20 | 0b11 << 24)
  let initial = armCPACRInitialUserValue(current: unrelated)

  #expect(initial & (0b11 << 20) == 0b11 << 20)
  #expect(initial & (0b11 << 16) == 0)
  #expect(initial & (0b11 << 24) == 0)
  #expect(armCPACRUserAccessMask(initial) == .ordinaryUserThread)

  // Bits outside the three named access pairs survive publication exactly.
  let unrelatedMask = ~(UInt64(0b11) << 16 | UInt64(0b11) << 20 | UInt64(0b11) << 24)
  #expect(initial & unrelatedMask == unrelated & unrelatedMask)
}

@Test func cpacrFirstUseTrapAddsOnlyThatLazyUnit() throws {
  var current = armCPACRInitialUserValue(current: 0xffff_ffff_ffff_ffff)
  #expect(armCPACRUserAccessMask(current) == .ordinaryUserThread)

  current = try #require(armCPACRAfterFirstUseTrap(current: current, trap: .sve))
  #expect(armCPACRUserAccessMask(current) == [.ordinaryFloatingPoint, .sve])

  current = try #require(armCPACRAfterFirstUseTrap(current: current, trap: .sme))
  #expect(armCPACRUserAccessMask(current) == [.ordinaryFloatingPoint, .sve, .sme])

  // Re-enabling after a repeated trap is the same exact encoding rather than
  // a second ownership or state allocation event.
  let repeated = try #require(armCPACRAfterFirstUseTrap(current: current, trap: .sve))
  #expect(repeated == current)
}

@Test func cpacrPartialArchitecturalPairsFailClosed() {
  for shift in [16, 20, 24] {
    for bits in [UInt64(1), UInt64(2)] {
      let partial = bits << shift
      #expect(armCPACRUserAccessMask(partial) == nil)
      #expect(armCPACRAfterFirstUseTrap(current: partial, trap: .sve) == nil)
    }
  }
}

@Test func cpacrPublicationCanRemoveUnitsForIncomingThread() {
  let full = armCPACRValue(
    current: 0,
    userAccess: [.ordinaryFloatingPoint, .sve, .sme])
  let ordinaryOnly = armCPACRValue(current: full, userAccess: .ordinaryUserThread)

  #expect(armCPACRUserAccessMask(full) == [.ordinaryFloatingPoint, .sve, .sme])
  #expect(armCPACRUserAccessMask(ordinaryOnly) == .ordinaryUserThread)
  #expect(ordinaryOnly & (0b11 << 16) == 0)
  #expect(ordinaryOnly & (0b11 << 24) == 0)
  #expect(ordinaryOnly & (0b11 << 20) == 0b11 << 20)
}
