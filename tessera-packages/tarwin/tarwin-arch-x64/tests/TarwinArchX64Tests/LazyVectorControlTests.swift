import TarwinArchX64
import Testing

@Test func xfdUserAccessPublicationArmsAndClearsOnlyTheAMXDataBit() {
  let unrelated = (UInt64(1) << 3) | (UInt64(1) << 40)
  let initial = x64XFDInitialUserValue(current: unrelated)

  #expect(initial & x64XFDAMXDataComponentMask == x64XFDAMXDataComponentMask)
  #expect(initial & ~x64XFDAMXDataComponentMask == unrelated)
  #expect(x64XFDUserAccessMask(initial) == .ordinaryUserThread)

  let enabled = x64XFDValue(current: initial, userAccess: [.amx])
  #expect(enabled == unrelated)
  #expect(x64XFDUserAccessMask(enabled) == [.amx])

  let ordinaryAgain = x64XFDValue(current: enabled, userAccess: [])
  #expect(ordinaryAgain == initial)
}

@Test func xfdFirstUseTrapIsIdempotentAtTheControlEncoding() {
  var current = x64XFDInitialUserValue(current: UInt64(1) << 9)
  #expect(x64XFDUserAccessMask(current) == [])

  current = x64XFDAfterFirstUseTrap(current: current, trap: .amx)
  #expect(x64XFDUserAccessMask(current) == [.amx])
  #expect(current & x64XFDAMXDataComponentMask == 0)
  #expect(current & (UInt64(1) << 9) != 0)

  let repeated = x64XFDAfterFirstUseTrap(current: current, trap: .amx)
  #expect(repeated == current)
}

@Test func xcr0AMXMachineValueRequiresTheCompleteBaselineAndPair() throws {
  let current = UInt64(7) | (UInt64(1) << 5)
  let enabled = try #require(x64XCR0AMXMachineValue(current: current))

  #expect(x64XCR0AMXEnabled(enabled))
  #expect(enabled & x64XSaveAMXComponentMask == x64XSaveAMXComponentMask)
  #expect(enabled & (UInt64(1) << 5) != 0)
  #expect(enabled & 7 == 7)
  #expect(x64XCR0AMXMachineValue(current: enabled) == enabled)

  #expect(x64XCR0AMXMachineValue(current: 6) == nil)
  #expect(x64XCR0AMXMachineValue(current: current | (UInt64(1) << 63)) == nil)
  #expect(x64XCR0AMXMachineValue(current: current | (UInt64(1) << 17)) == nil)
  #expect(x64XCR0AMXMachineValue(current: current | (UInt64(1) << 18)) == nil)
}
