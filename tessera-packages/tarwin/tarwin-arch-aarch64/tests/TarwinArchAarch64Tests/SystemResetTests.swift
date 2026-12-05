import TarwinArchAarch64
import Testing

@Test func systemReset2KindEncodesOnlyArchitecturalOrVendorTypes() {
  #expect(ArmSystemReset2Kind.warmReset.typeWord == 0)
  #expect(ArmSystemReset2Kind.vendor(type: 0x8000_0000).typeWord == 0x8000_0000)
  #expect(ArmSystemReset2Kind.vendor(type: 0xffff_ffff).typeWord == 0xffff_ffff)
  // A vendor case spelled without bit 31 is a reserved architectural
  // encoding, never a vendor type passed on as written.
  #expect(ArmSystemReset2Kind.vendor(type: 0).typeWord == nil)
  #expect(ArmSystemReset2Kind.vendor(type: 1).typeWord == nil)
  #expect(ArmSystemReset2Kind.vendor(type: 0x7fff_ffff).typeWord == nil)
}

@Test func systemReset2OperandsValidateTypeCookieAndWidth() {
  let warm = armSystemReset2Operands(kind: .warmReset, cookie: 0, is64Bit: true)
  #expect(warm?.type == 0)
  #expect(warm?.cookie == 0)

  // Architectural warm reset defines no cookie: a nonzero one is refused
  // before the call rather than silently dropped or left to firmware.
  #expect(armSystemReset2Operands(kind: .warmReset, cookie: 1, is64Bit: true) == nil)

  let vendor = armSystemReset2Operands(
    kind: .vendor(type: 0xc000_0001), cookie: 0xdead_beef, is64Bit: true)
  #expect(vendor?.type == 0xc000_0001)
  #expect(vendor?.cookie == 0xdead_beef)

  // The SMC32 form carries the cookie in a 32-bit argument; a wider cookie
  // is refused rather than narrowed into a different vendor meaning.
  #expect(
    armSystemReset2Operands(kind: .vendor(type: 0x8000_0001), cookie: 1 << 32, is64Bit: false)
      == nil)
  #expect(
    armSystemReset2Operands(
      kind: .vendor(type: 0x8000_0001), cookie: 0xffff_ffff, is64Bit: false)?.cookie
      == 0xffff_ffff)

  // A reserved nonzero non-vendor type never reaches firmware.
  #expect(armSystemReset2Operands(kind: .vendor(type: 1), cookie: 0, is64Bit: true) == nil)
}

@Test func systemTerminalReturnsDecodeOnlyRefusals() {
  // An accepted terminal transition never returns, so success-shaped words
  // are malformed firmware evidence, not outcomes of the transition.
  #expect(armDecodeSystemTerminalReturn(0, is64Bit: false) == .malformed)
  #expect(armDecodeSystemTerminalReturn(0, is64Bit: true) == .malformed)
  #expect(armDecodeSystemTerminalReturn(1, is64Bit: false) == .malformed)

  let notSupported32 = UInt64(UInt32(bitPattern: Int32(-1)))
  let notSupported64 = UInt64(bitPattern: Int64(-1))
  #expect(armDecodeSystemTerminalReturn(notSupported32, is64Bit: false) == .failure(.notSupported))
  #expect(armDecodeSystemTerminalReturn(notSupported64, is64Bit: true) == .failure(.notSupported))

  let denied32 = UInt64(UInt32(bitPattern: Int32(-3)))
  #expect(armDecodeSystemTerminalReturn(denied32, is64Bit: false) == .failure(.denied))

  // Width-mismatched or out-of-contract negative words stay exact unknown
  // errors for the matching width and malformed otherwise.
  let internalFailure64 = UInt64(bitPattern: Int64(-6))
  #expect(
    armDecodeSystemTerminalReturn(internalFailure64, is64Bit: true) == .failure(.internalFailure))
  #expect(armDecodeSystemTerminalReturn(internalFailure64, is64Bit: false) == .malformed)
  #expect(armDecodeSystemTerminalReturn(notSupported32, is64Bit: true) == .malformed)

  let unknown32 = UInt64(UInt32(bitPattern: Int32(-1000)))
  #expect(
    armDecodeSystemTerminalReturn(unknown32, is64Bit: false) == .failure(.unknown(-1000)))
}
