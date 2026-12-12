import Testing

@testable import TarwinHV

private func op(
  _ code: UInt64, _ cause: UInt64 = 21, _ htval: UInt64 = 0x100,
  _ stval: UInt64 = 0x8400, _ at: UInt64 = 0x8000,
  _ fetch: (UInt64) -> UInt16? = { _ in nil }
) -> RVMMIOAccess? {
  RVMMIOAccess(
    cause: cause, hstatus: 0xc0, stval: stval, htval: htval, htinst: code, pc: at,
    vsatp: 0, readGPR: { _ in 0x400 }, fetch: fetch,
    registered: { $0 >= 0x400 && $0 < 0x408 && $1 <= 0x408 - $0 })
}

@Test func rvMMIOUsesGPAAndHonorsXLENSignAndZeroRegister() throws {
  let signed = try #require(op(0x183, 21, 0x100, 0xa503))  // LB x3
  #expect(signed.address == 0x403 && signed.nextPC == 0x8004)
  var bank = [UInt64](repeating: 0, count: 32)
  signed.completeLoad(0x8180) { bank[Int($0)] = $1 }
  #expect(bank[3] == UInt64.max - 127)
  let unsigned = try #require(op(0x6183))  // LWU x3
  unsigned.completeLoad(.max) { bank[Int($0)] = $1 }
  #expect(bank[3] == 0xffff_ffff)
  let zero = try #require(op(3))
  var visits = 0
  zero.completeLoad(1) { _, _ in visits += 1 }
  let store = try #require(op(0x23, 23))
  #expect(
    store.exit(
      readGPR: { _ in
        visits += 1
        return 99
      }, readFPR: { _ in 0 }
    ).data == 0)
  #expect(visits == 0)
}

@Test func rvMMIOFetchesOnlyRequiredHalvesAndAcceptsTransformedCompressed() throws {
  var fetched = [UInt64]()
  let c = try #require(
    op(0, 21, 0x100, 0x400, 0x8002) {
      fetched.append($0)
      return 0x4482
    })  // C.LWSP x9
  #expect(c.register == 9 && c.nextPC == 0x8004 && fetched == [0x8002])
  let transformed = try #require(op(0x2481))  // expanded C.LW -> LW x9
  #expect(transformed.width == 4 && transformed.nextPC == 0x8002 && transformed.register == 9)
  fetched = []
  let two = try #require(
    op(0, 23, 0x100, 0x400, 0x8ffe) {
      fetched.append($0)
      return $0 == 0x8ffe ? 0xa023 : 0x0090  // SW x9,0(x1)
    })
  #expect(fetched == [0x8ffe, 0x9000] && two.register == 9)
  #expect(two.exit(readGPR: { _ in .max }, readFPR: { _ in 0 }).data == 0xffff_ffff)
}

@Test func rvMMIORejectsImplicitAndUnsupportedAccessWithoutDeviceEffects() {
  // htinst == 0: don't confuse an implicit VS page walk, or the second
  // half of a misaligned access, with an explicit scalar access at stval.
  func fallback(_ vsatp: UInt64, _ base: UInt64) -> RVMMIOAccess? {
    RVMMIOAccess(
      cause: 21, hstatus: 0xc0, stval: 0x400, htval: 0x100, htinst: 0, pc: 0x8000,
      vsatp: vsatp, readGPR: { _ in base }, fetch: { _ in 0x4000 }, registered: { _, _ in true })
  }
  #expect(fallback(1 << 63, 0x400) == nil && fallback(0, 0x3ff) == nil && fallback(0, 0x400) != nil)
  for code: UInt64 in [
    0x0000, 0x3000, 0x302f, 0x7003, 0x1_0000_0003, 0x8000, 0x8003,
    0x0007, 0x4007, 0x7007, 0x0027, 0x4027, 0x7027,
  ] {
    #expect(op(code) == nil)
  }
  #expect(op(0x23) == nil)
  #expect(op(0x3003, 21, 0x100, 0x402) == nil)
  #expect(op(3, 21, 0x102) == nil)
  #expect(op(3, 21, 1 << 48) == nil)
  #expect(op(0, 21, 0x100, 0x400, 0x8000) { $0 == 0x8000 ? 3 : nil } == nil)
  #expect(op(0, 21, 0x100, 0x400, 0x8000) { _ in 0x4002 } == nil)  // C.LWSP x0 reserved
  #expect(op(3, 21, 0x100, 0x400, .max - 1) == nil)
  #expect(
    RVMMIOAccess(
      cause: 21, hstatus: 0x80, stval: 0x400, htval: 0x100, htinst: 3, pc: 0,
      vsatp: 0, readGPR: { _ in 0 }, fetch: { _ in nil }, registered: { _, _ in true }) == nil)
}

@Test func rvMMIOCompletesScalarFloatingPointTransfersExactly() throws {
  // FLH f1, FLW f3, FLD f4, FSH f2, FSW f6 and FSD f8, each at 0(x0).
  let flh = try #require(op(0x1087))
  #expect(flh.width == 2 && flh.register == rvMMIOFloatingRegisterBase + 1)
  var bank = [UInt64](repeating: 0, count: 64)
  flh.completeLoad(0xdead_beef_dead_8123) { bank[Int($0)] = $1 }
  #expect(bank[Int(rvMMIOFloatingRegisterBase + 1)] == 0xffff_ffff_ffff_8123)

  let flw = try #require(op(0x2187))
  #expect(flw.width == 4 && flw.register == rvMMIOFloatingRegisterBase + 3)
  flw.completeLoad(0xdead_beef_8123_4567) { bank[Int($0)] = $1 }
  #expect(bank[Int(rvMMIOFloatingRegisterBase + 3)] == 0xffff_ffff_8123_4567)

  let fld = try #require(op(0x3207))
  #expect(fld.width == 8 && fld.register == rvMMIOFloatingRegisterBase + 4)
  fld.completeLoad(0x0123_4567_89ab_cdef) { bank[Int($0)] = $1 }
  #expect(bank[Int(rvMMIOFloatingRegisterBase + 4)] == 0x0123_4567_89ab_cdef)

  let fsh = try #require(op(0x201027, 23))
  #expect(fsh.width == 2 && fsh.register == rvMMIOFloatingRegisterBase + 2)
  #expect(
    fsh.exit(readGPR: { _ in 0 }, readFPR: { _ in 0xdead_beef_dead_beef }).data == 0xbeef)

  let fsw = try #require(op(0x602027, 23))
  #expect(fsw.width == 4 && fsw.register == rvMMIOFloatingRegisterBase + 6)
  var fpReads: [UInt64] = []
  let wordRecord = fsw.exit(
    readGPR: { _ in 0 },
    readFPR: {
      fpReads.append($0)
      return $0 == 6 ? 0xdead_beef_8123_4567 : 0
    })
  #expect(wordRecord.data == 0x8123_4567 && fpReads == [6])

  let fsd = try #require(op(0x803027, 23))
  #expect(fsd.width == 8 && fsd.register == rvMMIOFloatingRegisterBase + 8)
  let doubleRecord = fsd.exit(readGPR: { _ in 0 }, readFPR: { _ in 0xfeed_face_cafe_beef })
  #expect(doubleRecord.data == 0xfeed_face_cafe_beef)
}

@Test func rvMMIOFetchesStandardFloatingPointMemoryFormsExactly() throws {
  // FLW f3,8(x1) and FSD f8,8(x1). These use guest-instruction fetch rather
  // than transformed evidence, so the sign/scale immediate equation and both
  // instruction halves are architectural evidence.
  func standard(
    _ instruction: UInt32, cause: UInt64, fetchSecondHalf: Bool = true
  ) -> RVMMIOAccess? {
    RVMMIOAccess(
      cause: cause, hstatus: 0xc0, stval: 0x408, htval: 0x102, htinst: 0, pc: 0x8000,
      vsatp: 0,
      readGPR: { $0 == 1 ? 0x400 : 0 },
      fetch: { pc in
        if pc == 0x8000 { return UInt16(truncatingIfNeeded: instruction) }
        if pc == 0x8002 && fetchSecondHalf { return UInt16(truncatingIfNeeded: instruction >> 16) }
        return nil
      },
      registered: { $0 >= 0x400 && $0 < 0x410 && $1 <= 0x410 - $0 })
  }

  let load = try #require(standard(0x0080_a187, cause: 21))
  #expect(load.width == 4 && load.address == 0x408 && load.nextPC == 0x8004)
  #expect(load.register == rvMMIOFloatingRegisterBase + 3)
  let store = try #require(standard(0x0080_b427, cause: 23))
  #expect(store.width == 8 && store.address == 0x408 && store.nextPC == 0x8004)
  #expect(store.register == rvMMIOFloatingRegisterBase + 8)
  #expect(standard(0x0080_a187, cause: 21, fetchSecondHalf: false) == nil)
}

@Test func rvMMIOAcceptsCompressedDoubleFloatingPointTransfers() throws {
  func compressed(
    _ code: UInt16, cause: UInt64 = 21, htval: UInt64 = 0x100, stval: UInt64 = 0x400
  ) -> RVMMIOAccess? {
    op(0, cause, htval, stval, 0x8002) { _ in code }
  }

  // C.FLD f8,0(x8) and C.FSD f9,0(x9). The first transformed evidence is
  // hardware's expanded compressed form: FLD f8,0(x0) with bit one clear.
  let transformed = try #require(op(0x3405))
  #expect(transformed.width == 8 && transformed.nextPC == 0x8002)
  #expect(transformed.register == rvMMIOFloatingRegisterBase + 8)
  let load = try #require(compressed(0x2000))
  #expect(load.width == 8 && load.register == rvMMIOFloatingRegisterBase + 8)
  #expect(load.nextPC == 0x8004)
  var bank = [UInt64](repeating: 0, count: 64)
  load.completeLoad(0x1122_3344_5566_7788) { bank[Int($0)] = $1 }
  #expect(bank[Int(rvMMIOFloatingRegisterBase + 8)] == 0x1122_3344_5566_7788)

  let store = try #require(compressed(0xa084, cause: 23))
  #expect(store.width == 8 && store.register == rvMMIOFloatingRegisterBase + 9 && store.address == 0x400)
  #expect(
    store.exit(readGPR: { _ in 0 }, readFPR: { _ in 0xa5a5_5a5a_c3c3_3c3c }).data
      == 0xa5a5_5a5a_c3c3_3c3c)

  // F0 is a valid compressed floating-point destination even though x0 is
  // reserved in the integer C.LWSP/C.LDSP encodings.
  let stackLoad = try #require(compressed(0x2002))
  #expect(stackLoad.register == rvMMIOFloatingRegisterBase)
  // C.FLD f8,8(x8), C.FSD f9,8(x9) and C.FSDSP f11,8(x2) exercise
  // the scale-eight compressed immediate forms. Their eight-byte target ends
  // at 0x410, beyond the smaller aperture used by the malformed-evidence tests.
  func wideCompressed(_ code: UInt16, cause: UInt64) -> RVMMIOAccess? {
    RVMMIOAccess(
      cause: cause, hstatus: 0xc0, stval: 0x408, htval: 0x102, htinst: 0, pc: 0x8002,
      vsatp: 0, readGPR: { _ in 0x400 }, fetch: { _ in code },
      registered: { $0 >= 0x400 && $0 < 0x410 && $1 <= 0x410 - $0 })
  }
  let displacedLoad = try #require(wideCompressed(0x2400, cause: 21))
  #expect(displacedLoad.address == 0x408)
  let displacedStore = try #require(wideCompressed(0xa484, cause: 23))
  #expect(displacedStore.address == 0x408)
  let stackStore = try #require(wideCompressed(0xa42e, cause: 23))
  #expect(stackStore.register == rvMMIOFloatingRegisterBase + 11 && stackStore.address == 0x408)
}

@Test func rvMMIOAcceptsCompressedZcbByteAndHalfTransfers() throws {
  // Zcb quadrant-zero forms use prime registers and small positive
  // displacements. These encodings are C.LBU x9,3(x10), C.LHU x11,2(x12),
  // C.LH x13,2(x14), C.SB x15,3(x9) and C.SH x10,2(x11).
  func compressed(
    _ code: UInt16, cause: UInt64, stval: UInt64 = 0x400,
    readGPR: @escaping (UInt64) -> UInt64
  ) -> RVMMIOAccess? {
    RVMMIOAccess(
      cause: cause, hstatus: 0xc0, stval: stval, htval: stval >> 2, htinst: 0,
      pc: 0x8002, vsatp: 0, readGPR: readGPR, fetch: { _ in code },
      registered: { $0 >= 0x400 && $0 < 0x410 && $1 <= 0x410 - $0 })
  }

  let byteLoad = try #require(
    compressed(0x8164, cause: 21) { $0 == 10 ? 0x3fd : 0 })
  #expect(byteLoad.width == 1 && byteLoad.register == 9 && byteLoad.nextPC == 0x8004)
  var bank = [UInt64](repeating: 0, count: 32)
  byteLoad.completeLoad(0xffff_ff80) { bank[Int($0)] = $1 }
  #expect(bank[9] == 0x80)

  let unsignedHalf = try #require(
    compressed(0x862c, cause: 21) { $0 == 12 ? 0x3fe : 0 })
  #expect(unsignedHalf.width == 2 && unsignedHalf.register == 11)
  unsignedHalf.completeLoad(0xffff_8001) { bank[Int($0)] = $1 }
  #expect(bank[11] == 0x8001)

  let signedHalf = try #require(
    compressed(0x8774, cause: 21) { $0 == 14 ? 0x3fe : 0 })
  #expect(signedHalf.width == 2 && signedHalf.register == 13)
  signedHalf.completeLoad(0x8001) { bank[Int($0)] = $1 }
  #expect(bank[13] == 0xffff_ffff_ffff_8001)

  let byteStore = try #require(
    compressed(0x88fc, cause: 23) {
      if $0 == 9 { return 0x3fd }
      return $0 == 15 ? 0xdead_beef_ffff_ffa5 : 0
    })
  #expect(byteStore.width == 1 && byteStore.register == 15 && byteStore.write)
  #expect(byteStore.exit(readGPR: { $0 == 15 ? 0xdead_beef_ffff_ffa5 : 0 }, readFPR: { _ in 0 }).data == 0xa5)

  let halfStore = try #require(
    compressed(0x8da8, cause: 23) {
      if $0 == 11 { return 0x3fe }
      return $0 == 10 ? 0xdead_beef_8123_4567 : 0
    })
  #expect(halfStore.width == 2 && halfStore.register == 10 && halfStore.write)
  #expect(halfStore.exit(readGPR: { $0 == 10 ? 0xdead_beef_8123_4567 : 0 }, readFPR: { _ in 0 }).data == 0x4567)

  // A transformed compressed Zcb memory instruction is hardware's expanded
  // standard form with htinst bit one clear. This is LHU x9,0(x0) in that
  // evidence encoding; it retires after the original sixteen-bit step.
  let transformed = try #require(op(0x5481))
  #expect(transformed.width == 2 && transformed.register == 9 && transformed.nextPC == 0x8002)

  // Direction, reserved operation rows, C.SH's fixed bit-six evidence and
  // natural half alignment remain exact: contradictory evidence never
  // becomes a device effect.
  #expect(compressed(0x88fc, cause: 21, readGPR: { _ in 0x3fd }) == nil)
  #expect(compressed(0x8164, cause: 23, readGPR: { _ in 0x3fd }) == nil)
  #expect(compressed(0x9000, cause: 21, readGPR: { _ in 0x400 }) == nil)
  #expect(compressed(0x8c40, cause: 23, readGPR: { _ in 0x400 }) == nil)
  #expect(
    compressed(0x862c, cause: 21, stval: 0x401) { $0 == 12 ? 0x3ff : 0 } == nil)
}
