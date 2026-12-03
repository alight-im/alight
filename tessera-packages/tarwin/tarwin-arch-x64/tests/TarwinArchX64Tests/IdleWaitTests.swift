import Testing

@testable import TarwinArchX64

@Test func aPortAccessStaysInsideThePortSpace() {
  for width: UInt8 in [1, 2, 4] {
    #expect(x64PortAccessValid(0, width: width))
    #expect(x64PortAccessValid(0x1000, width: width))
    // The last access of the width that fits ends on the last port; one
    // port further it would run past it.
    let last = UInt16(0x1_0000 - UInt32(width))
    #expect(x64PortAccessValid(last, width: width))
    if width > 1 { #expect(!x64PortAccessValid(last + 1, width: width)) }
  }
  #expect(x64PortAccessValid(0xffff, width: 1))
  // Only the widths the instructions have.
  for width: UInt8 in [0, 3, 5, 8, 255] {
    #expect(!x64PortAccessValid(0x1000, width: width))
  }
}

@Test func aPortIdleStateNamesAPortTheReadCanStopOn() throws {
  // Port 0 is how firmware says a state has no port.
  #expect(X64PortIdleState(port: 0, settlePort: nil) == nil)
  let plain = try #require(X64PortIdleState(port: 0x414, settlePort: nil))
  #expect(plain.port == 0x414)
  #expect(plain.settlePort == nil)
  // No settle port, said either way, is the same state.
  #expect(X64PortIdleState(port: 0x414, settlePort: 0) == plain)
  #expect(try #require(X64PortIdleState(port: 0xffff, settlePort: nil)).port == 0xffff)
}

@Test func theSettleReadIsAFullRegisterThatIsNotTheStateItself() throws {
  let state = try #require(X64PortIdleState(port: 0x414, settlePort: 0x408))
  #expect(state.settlePort == 0x408)
  #expect(state != X64PortIdleState(port: 0x414, settlePort: nil))
  // The settle read is four ports wide: it must neither touch the state's
  // port (which would enter the state again) nor run past the last port.
  for settle: UInt16 in [0x411, 0x412, 0x413, 0x414] {
    #expect(X64PortIdleState(port: 0x414, settlePort: settle) == nil)
  }
  #expect(X64PortIdleState(port: 0x414, settlePort: 0x410) != nil)
  #expect(X64PortIdleState(port: 0x414, settlePort: 0x415) != nil)
  #expect(X64PortIdleState(port: 0x414, settlePort: 0xfffc) != nil)
  #expect(X64PortIdleState(port: 0x414, settlePort: 0xfffd) == nil)
}
