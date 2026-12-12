import Testing

@testable import TarwinHV

private func x64MMIO(
  _ bytes: [UInt8], qualification: UInt64, length: UInt64? = nil,
  address: UInt64 = 0xfeed_0000, longMode: Bool = true,
  registers: [UInt64: UInt64] = [:], admitted: Bool = true
) -> X64MMIOAccess? {
  X64MMIOAccess(
    qualification: qualification,
    guestPhysicalAddress: address,
    instructionLength: length ?? UInt64(bytes.count),
    longMode: longMode,
    defaultOperand16: false,
    readGPR: { registers[$0] ?? 0 },
    fetch: { offset in
      let index = Int(offset)
      return index < bytes.count ? bytes[index] : nil
    },
    registered: { _, _ in admitted })
}

@Test func x64MMIOStoreUsesDecodedWidthRegisterAndImmediate() throws {
  var access = try #require(
    x64MMIO(
      [0x48, 0x89, 0x03], qualification: 0x42,
      registers: [0: 0x1234_5678_9abc_def0]))
  #expect(access.write && access.width == 8 && access.register == 0)
  var exit = access.exit { $0 == 0 ? 0x1234_5678_9abc_def0 : 0 }
  #expect(exit.reason == .mmio && exit.write && exit.data == 0x1234_5678_9abc_def0)
  #expect(exit.address == 0xfeed_0000 && exit.registerIndex == 0)

  access = try #require(x64MMIO([0xc7, 0x03, 0x78, 0x56, 0x34, 0x12], qualification: 0x42))
  #expect(access.width == 4 && access.register == x64MMIONoTargetRegister)
  exit = access.exit { _ in 0 }
  #expect(exit.write && exit.data == 0x1234_5678)

  access = try #require(
    x64MMIO([0x48, 0xc7, 0x03, 0xff, 0xff, 0xff, 0xff], qualification: 0x42))
  #expect(access.width == 8)
  #expect(access.exit { _ in 0 }.data == 0xffff_ffff_ffff_ffff)
}

@Test func x64MMIOByteLanesAndLoadCompletionAreArchitectural() throws {
  let highStore = try #require(
    x64MMIO(
      [0x88, 0x23], qualification: 0x42, registers: [0: 0x0000_0000_1234_a5ff]))
  #expect(highStore.write && highStore.width == 1 && highStore.register == 0)
  #expect(highStore.exit { $0 == 0 ? 0x0000_0000_1234_a5ff : 0 }.data == 0xa5)

  let lowLoad = try #require(x64MMIO([0x8a, 0x03], qualification: 0x41,
    registers: [0: 0x1122_3344_5566_77aa]))
  var written: UInt64 = 0
  lowLoad.completeLoad(0x5c) { register, value in
    #expect(register == 0)
    written = value
  }
  #expect(written == 0x1122_3344_5566_775c)

  let highLoad = try #require(x64MMIO([0x8a, 0x23], qualification: 0x41,
    registers: [0: 0x1122_3344_5566_77aa]))
  written = 0
  highLoad.completeLoad(0x5c) { _, value in written = value }
  #expect(written == 0x1122_3344_5566_5caa)
}

@Test func x64MMIOIgnoresRexSeparatedFromTheOpcodeByALegacyPrefix() throws {
  let access = try #require(x64MMIO([0x48, 0x66, 0x8b, 0x03], qualification: 0x41))
  #expect(!access.write && access.width == 2 && access.instructionLength == 4)
}

@Test func x64MMIOExtendingLoadsWriteOnlyTheirArchitecturalOutputWidth() throws {
  let movzx = try #require(x64MMIO([0x0f, 0xb6, 0x03], qualification: 0x41,
    registers: [0: 0xffff_ffff_ffff_ffff]))
  #expect(movzx.width == 1 && movzx.register == 0)
  // The MOVZX destination is an operand-sized register even though the memory
  // access is one byte: code 4 is ESP here, never the legacy high-byte AH lane.
  let operandSizedTarget = try #require(
    x64MMIO([0x0f, 0xb6, 0x23], qualification: 0x41))
  #expect(operandSizedTarget.register == 4 && operandSizedTarget.width == 1)
  var written: UInt64 = 0
  movzx.completeLoad(0x0000_0000_0000_0080) { _, value in written = value }
  #expect(written == 0x80)

  let movsx = try #require(x64MMIO([0x48, 0x0f, 0xbf, 0x03], qualification: 0x41))
  #expect(movsx.width == 2)
  written = 0
  movsx.completeLoad(0x8001) { _, value in written = value }
  #expect(written == 0xffff_ffff_ffff_8001)

  let movsxd = try #require(x64MMIO([0x48, 0x63, 0x03], qualification: 0x41))
  written = 0
  movsxd.completeLoad(0x8000_0001) { _, value in written = value }
  #expect(written == 0xffff_ffff_8000_0001)
}

@Test func x64MMIOConsumptionIncludesSibDisplacementPrefixesAndMoffs() throws {
  let ripRelative = try #require(
    x64MMIO([0x48, 0x8b, 0x05, 0x10, 0x00, 0x00, 0x00], qualification: 0x41))
  #expect(!ripRelative.write && ripRelative.width == 8 && ripRelative.instructionLength == 7)

  let sib = try #require(
    x64MMIO([0x8b, 0x44, 0x83, 0x20], qualification: 0x41))
  #expect(sib.width == 4 && sib.instructionLength == 4)

  let displacement = try #require(
    x64MMIO([0x89, 0x83, 0x78, 0x56, 0x34, 0x12], qualification: 0x42,
      registers: [0: 0x1122_3344]))
  #expect(displacement.write && displacement.width == 4)
  #expect(displacement.exit { $0 == 0 ? 0x1122_3344 : 0 }.data == 0x1122_3344)

  let moffs = try #require(
    x64MMIO([0x67, 0x48, 0xa1, 0x78, 0x56, 0x34, 0x12], qualification: 0x41))
  #expect(!moffs.write && moffs.width == 8 && moffs.register == 0)
  #expect(moffs.instructionLength == 7)
}

@Test func x64MMIOXlatIsAByteLoadIntoALWithoutAddressBytes() throws {
  let xlat = try #require(x64MMIO([0xd7], qualification: 0x41,
    registers: [0: 0x1122_3344_5566_77aa]))
  #expect(!xlat.write && xlat.width == 1 && xlat.register == 0)
  #expect(xlat.instructionLength == 1)
  var written: UInt64 = 0
  xlat.completeLoad(0x5c) { register, value in
    #expect(register == 0)
    written = value
  }
  #expect(written == 0x1122_3344_5566_775c)

  // REX.W does not widen XLAT; it remains an inert prefix byte of the exact
  // instruction length, and a write qualification is never this read.
  let wide = try #require(x64MMIO([0x48, 0xd7], qualification: 0x41))
  #expect(wide.width == 1 && wide.instructionLength == 2)
  #expect(x64MMIO([0xd7], qualification: 0x42) == nil)
}

@Test func x64MMIORejectsIncoherentOrNonScalarMemoryAccesses() {
  // Register-direct MODRM, a simultaneous read/write qualification, instruction
  // fetch, a hardware/software length mismatch, LOCK, read-modify-write XCHG,
  // direction mismatch, and aperture refusal are never represented as MMIO.
  #expect(x64MMIO([0x8b, 0xc3], qualification: 0x41) == nil)
  #expect(x64MMIO([0x8b, 0x03], qualification: 0x43) == nil)
  #expect(x64MMIO([0x8b, 0x03], qualification: 0x45) == nil)
  #expect(x64MMIO([0x8b, 0x03], qualification: 0x41, length: 3) == nil)
  #expect(x64MMIO([0xf0, 0x89, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x87, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x8b, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x8b, 0x03], qualification: 0x41, admitted: false) == nil)

  // x64 scalar accesses may be unaligned; the aperture predicate owns whether
  // that unaligned span is a device it can service exactly.
  #expect(
    x64MMIO([0x8b, 0x03], qualification: 0x41, address: 0xfeed_0003) != nil)
}

@Test func x64MMIODecodeIsBoundedAtMaximumInstructionLength() {
  // What bounds the decode is how much of guest memory it reads: each byte
  // of the instruction once, and nothing at or past the architectural
  // fifteen however many prefixes the guest stacks up.
  func decode(_ bytes: [UInt8], length: UInt64?) -> (access: X64MMIOAccess?, fetched: [UInt64]) {
    var fetched: [UInt64] = []
    let access = X64MMIOAccess(
      qualification: 0x41, guestPhysicalAddress: 0xfeed_0000, instructionLength: length,
      longMode: true, defaultOperand16: false, readGPR: { _ in 0 },
      fetch: { offset in
        fetched.append(offset)
        return offset < UInt64(bytes.count) ? bytes[Int(offset)] : nil
      },
      registered: { _, _ in true })
    return (access, fetched)
  }
  let longest: [UInt8] = [
    0x66, 0x67, 0x64, 0x48, 0x8b, 0x84, 0x8c, 0x78, 0x56, 0x34, 0x12,
  ]
  let whole = decode(longest, length: 11)
  #expect(whole.access?.instructionLength == 11)
  #expect(whole.fetched == whole.fetched.sorted() && Set(whole.fetched).count == whole.fetched.count)
  #expect(whole.fetched.allSatisfy { $0 < 11 })

  // Segment prefixes without end, with the hardware's length and without.
  let endless = [UInt8](repeating: 0x64, count: 64)
  for length in [nil, UInt64(15)] {
    let refused = decode(endless, length: length)
    #expect(refused.access == nil)
    #expect(refused.fetched.allSatisfy { $0 < 15 })
    #expect(refused.fetched.count <= 15)
  }
}

@Test func x64MMIOMovbeReversesScalarMemoryBytesInBothDirections() throws {
  // MOVBE rax, [rbx]: the device supplies little-endian memory bytes and the
  // architectural register receives them most-significant byte first.
  let load64 = try #require(
    x64MMIO([0x48, 0x0f, 0x38, 0xf0, 0x03], qualification: 0x41))
  #expect(!load64.write && load64.width == 8 && load64.register == 0)
  var written: UInt64 = 0
  load64.completeLoad(0x8877_6655_4433_2211) { register, value in
    #expect(register == 0)
    written = value
  }
  #expect(written == 0x1122_3344_5566_7788)

  // MOVBE [rbx], rax publishes the same byte reversal as its one scalar
  // store datum; the unaffected high input register bits never participate
  // in a narrower form.
  let store32 = try #require(
    x64MMIO([0x0f, 0x38, 0xf1, 0x03], qualification: 0x42,
      registers: [0: 0xdead_beef_5566_7788]))
  #expect(store32.write && store32.width == 4)
  #expect(store32.exit { $0 == 0 ? 0xdead_beef_5566_7788 : 0 }.data == 0x8877_6655)

  let store16 = try #require(
    x64MMIO([0x66, 0x0f, 0x38, 0xf1, 0x03], qualification: 0x42,
      registers: [0: 0xffff_ffff_ffff_abcd]))
  #expect(store16.width == 2 && store16.exit { $0 == 0 ? 0xffff_ffff_ffff_abcd : 0 }.data == 0xcdab)
}

@Test func x64MMIOMovbeLoadWritebackKeepsOnlyItsOutputLane() throws {
  // A sixteen-bit destination keeps the architectural upper bits of its
  // original register; a thirty-two-bit destination zero-extends.
  let load16 = try #require(
    x64MMIO([0x66, 0x0f, 0x38, 0xf0, 0x03], qualification: 0x41,
      registers: [0: 0x1122_3344_5566_77aa]))
  var written: UInt64 = 0
  load16.completeLoad(0xcdab) { _, value in written = value }
  #expect(written == 0x1122_3344_5566_abcd)

  let load32 = try #require(x64MMIO([0x0f, 0x38, 0xf0, 0x03], qualification: 0x41,
    registers: [0: 0xffff_ffff_ffff_ffff]))
  written = 0
  load32.completeLoad(0xdead_beef) { _, value in written = value }
  #expect(written == 0x0000_0000_efbe_adde)
}

@Test func x64MMIOMovbeDecodeIsExactAndNeverConfusedWithCrc32() throws {
  // REX.R extends the destination of the load, and the ModRM displacement
  // bytes are part of the exact instruction length.
  let high = try #require(x64MMIO([0x44, 0x0f, 0x38, 0xf0, 0x03], qualification: 0x41))
  #expect(high.register == 8 && high.width == 4 && high.instructionLength == 5)
  let displaced = try #require(
    x64MMIO([0x0f, 0x38, 0xf0, 0x43, 0x20], qualification: 0x41))
  #expect(displaced.instructionLength == 5)

  // Direction, hardware length, register-direct ModRM, the CRC32 forms that
  // share the F0/F1 bytes under F2 and unknown 0f38 operations remain on the
  // architectural escape path.
  #expect(x64MMIO([0x0f, 0x38, 0xf0, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x0f, 0x38, 0xf1, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x0f, 0x38, 0xf0, 0x03], qualification: 0x41, length: 3) == nil)
  #expect(x64MMIO([0x0f, 0x38, 0xf0, 0xc3], qualification: 0x41) == nil)
  #expect(x64MMIO([0xf2, 0x0f, 0x38, 0xf0, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xf2, 0x0f, 0x38, 0xf1, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xf2, 0x66, 0x0f, 0x38, 0xf0, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xf3, 0x66, 0x0f, 0x38, 0xf0, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x0f, 0x38, 0xf6, 0x03], qualification: 0x41) == nil)
}

private func littleEndianLane(_ bytes: [UInt8]) -> UInt64 {
  var value: UInt64 = 0
  for (index, byte) in bytes.enumerated() {
    value |= UInt64(byte) << UInt64(index * 8)
  }
  return value
}

private func vectorLanes(
  _ access: X64MMIOAccess, _ input: [UInt64], merge: [UInt64] = []
) -> [(UInt64, UInt64)] {
  var writes: [(UInt64, UInt64)] = []
  access.completeVectorLoad(
    mergeLane: { index in index < UInt64(merge.count) ? merge[Int(index)] : 0 },
    lane: { index in index < UInt64(input.count) ? input[Int(index)] : 0 },
    writeLane: { writes.append(($0, $1)) })
  return writes
}

private func vectorStoreMemoryLanes(
  _ access: X64MMIOAccess, _ input: [UInt64]
) -> [(UInt64, UInt64)] {
  var writes: [(UInt64, UInt64)] = []
  access.vectorStoreMemoryLanes(
    lane: { index in index < UInt64(input.count) ? input[Int(index)] : 0 },
    writeLane: { writes.append(($0, $1)) })
  return writes
}

@Test func x64MMIOVectorWholeImageMovesDecodeWidthAndTarget() throws {
  // MOVUPS xmm0, [rbx] and the store back: sixteen bytes, vector target zero.
  let load = try #require(x64MMIO([0x0f, 0x10, 0x03], qualification: 0x41))
  #expect(load.vector && !load.write && load.width == 16 && load.register == 16)
  let exit = load.exit { _ in 0xff }
  #expect(exit.vector && exit.data == 0 && exit.registerIndex == 16 && exit.width == 16)

  let store = try #require(x64MMIO([0x0f, 0x11, 0x03], qualification: 0x42))
  #expect(store.vector && store.write && store.width == 16)
  // Even a store never carries vector bytes in the scalar data word.
  #expect(store.exit { _ in 0xffff_ffff }.data == 0)

  // MOVUPD with its mandatory 0x66, MOVDQA/MOVDQU both directions.
  #expect(try #require(x64MMIO([0x66, 0x0f, 0x10, 0x03], qualification: 0x41)).width == 16)
  #expect(try #require(x64MMIO([0x66, 0x0f, 0x6f, 0x03], qualification: 0x41)).vector)
  #expect(try #require(x64MMIO([0xf3, 0x0f, 0x6f, 0x03], qualification: 0x41)).width == 16)
  let dquStore = try #require(x64MMIO([0xf3, 0x0f, 0x7f, 0x0b], qualification: 0x42))
  #expect(dquStore.write && dquStore.register == 16 + 1)

  // REX.R extends the vector register number: MOVUPS xmm8, [rbx].
  let high = try #require(x64MMIO([0x44, 0x0f, 0x10, 0x03], qualification: 0x41))
  #expect(high.register == 16 + 8)
}

@Test func x64MMIOVectorScalarFormsZeroTheRestOfTheXMMImage() throws {
  // MOVSS xmm2, [rbx]: a four-byte access whose load still rewrites both XMM
  // lanes, zero past the loaded bytes.
  let movss = try #require(x64MMIO([0xf3, 0x0f, 0x10, 0x13], qualification: 0x41))
  #expect(movss.vector && movss.width == 4 && movss.register == 16 + 2)
  var lanes = vectorLanes(movss, [0x0000_0000_1234_5678])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0x1234_5678))
  #expect(lanes[1] == (1, 0))

  // MOVSD xmm1, [rbx]: eight bytes in lane zero, lane one zeroed.
  let movsd = try #require(x64MMIO([0xf2, 0x0f, 0x10, 0x0b], qualification: 0x41))
  #expect(movsd.width == 8)
  lanes = vectorLanes(movsd, [0xaabb_ccdd_eeff_0011])
  #expect(lanes.count == 2 && lanes[0] == (0, 0xaabb_ccdd_eeff_0011) && lanes[1] == (1, 0))

  // MOVD and MOVQ loads: the width follows REX.W, the image is zeroed the same.
  let movd = try #require(x64MMIO([0x66, 0x0f, 0x6e, 0x03], qualification: 0x41))
  #expect(movd.width == 4)
  let movq = try #require(x64MMIO([0x66, 0x48, 0x0f, 0x6e, 0x03], qualification: 0x41))
  #expect(movq.width == 8)
  let movqLoad = try #require(x64MMIO([0xf3, 0x0f, 0x7e, 0x03], qualification: 0x41))
  #expect(movqLoad.vector && !movqLoad.write && movqLoad.width == 8)
}

@Test func x64MMIOEvexScalarFormsUseTheirExactWidthsAndZeroTheVectorImage() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // vmovss/vmovsd/vmovsh (%rbx), %xmm16 and the stores back. The EVEX
  // memory forms reserve vvvv exactly as the legacy and VEX zeroed-image
  // forms do; their high vector register number comes from EVEX.R'.
  let movss = try #require(
    x64MMIO([0x62, 0xe1, 0x7e, 0x08, 0x10, 0x03], qualification: 0x41))
  #expect(movss.vector && !movss.write && movss.width == 4)
  #expect(movss.register == x64MMIOVectorRegisterBase + 16)
  #expect(movss.instructionLength == 6)
  var lanes = vectorLanes(movss, [0xffff_ffff_1234_5678])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x1234_5678))
  #expect(lanes[1] == (1, 0) && lanes[7] == (7, 0))

  let movsd = try #require(
    x64MMIO([0x62, 0xe1, 0xff, 0x08, 0x10, 0x03], qualification: 0x41))
  #expect(movsd.width == 8 && movsd.register == x64MMIOVectorRegisterBase + 16)
  lanes = vectorLanes(movsd, [0xaabb_ccdd_eeff_0011])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0xaabb_ccdd_eeff_0011))
  #expect(lanes[1] == (1, 0) && lanes[7] == (7, 0))

  // AVX512-FP16 VMOVSH is EVEX map five's F3/W0 interpretation of the same
  // opcode. Its one device access is exactly two bytes and the rest of the
  // architectural vector image is still a zero write.
  let movsh = try #require(
    x64MMIO([0x62, 0xe5, 0x7e, 0x08, 0x10, 0x03], qualification: 0x41))
  #expect(movsh.vector && movsh.width == 2)
  #expect(movsh.register == x64MMIOVectorRegisterBase + 16)
  lanes = vectorLanes(movsh, [0xffff_ffff_ffff_abcd])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0xabcd))
  #expect(lanes[1] == (1, 0) && lanes[7] == (7, 0))

  let ssStore = try #require(
    x64MMIO([0x62, 0xe1, 0x7e, 0x08, 0x11, 0x03], qualification: 0x42))
  #expect(ssStore.write && ssStore.width == 4)
  #expect(ssStore.exit { _ in 0xffff_ffff }.data == 0)
  let sdStore = try #require(
    x64MMIO([0x62, 0xe1, 0xff, 0x08, 0x11, 0x03], qualification: 0x42))
  #expect(sdStore.write && sdStore.width == 8)
  let shStore = try #require(
    x64MMIO([0x62, 0xe5, 0x7e, 0x08, 0x11, 0x03], qualification: 0x42))
  #expect(shStore.write && shStore.width == 2)

  // W is opcode evidence in the EVEX scalar forms, the length field is
  // reserved at zero, a mask makes memory effects sparse, direction must
  // match the fault and a map-five whole-image interpretation does not
  // exist. Encodings with those mutations are architectural escape input,
  // never a contiguous MMIO exit.
  #expect(x64MMIO([0x62, 0xe1, 0xfe, 0x08, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0x7f, 0x08, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe5, 0xfe, 0x08, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0x7e, 0x28, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe5, 0x7e, 0x09, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe5, 0x7e, 0x08, 0x10, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xe5, 0x7c, 0x08, 0x10, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOEvexMovdAndMovqUseWidthEvidenceAtTheFixedXmmLength() throws {
  // Encodings generated by the x86_64 LLVM assembler: vmovd (%rbx), %xmm16;
  // vmovd %xmm16, (%rbx); the dedicated vmovq load and store through
  // opcodes 0x7e and 0xd6. The alternate 0x6e/0x66-class quadword load and
  // 0x7e quadword store are the EVEX.W1 interpretations named by the MOVQ
  // encoding table; every form is one contiguous lane image at XMM length.
  let movdLoad = try #require(
    x64MMIO([0x62, 0xe1, 0x7d, 0x08, 0x6e, 0x03], qualification: 0x41))
  #expect(movdLoad.vector && !movdLoad.write && movdLoad.width == 4)
  #expect(movdLoad.register == x64MMIOVectorRegisterBase + 16)
  var lanes = vectorLanes(movdLoad, [0xffff_ffff_89ab_cdef])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x89ab_cdef))
  #expect(lanes[1] == (1, 0) && lanes[7] == (7, 0))

  let wideLoad = try #require(
    x64MMIO([0x62, 0xe1, 0xfd, 0x08, 0x6e, 0x03], qualification: 0x41))
  #expect(wideLoad.width == 8 && wideLoad.register == x64MMIOVectorRegisterBase + 16)
  let dedicatedLoad = try #require(
    x64MMIO([0x62, 0xe1, 0xfe, 0x08, 0x7e, 0x03], qualification: 0x41))
  #expect(dedicatedLoad.vector && dedicatedLoad.width == 8)
  lanes = vectorLanes(dedicatedLoad, [0x0123_4567_89ab_cdef])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x0123_4567_89ab_cdef))
  #expect(lanes[1] == (1, 0) && lanes[7] == (7, 0))

  let movdStore = try #require(
    x64MMIO([0x62, 0xe1, 0x7d, 0x08, 0x7e, 0x03], qualification: 0x42))
  #expect(movdStore.write && movdStore.width == 4)
  let wideStore = try #require(
    x64MMIO([0x62, 0xe1, 0xfd, 0x08, 0x7e, 0x03], qualification: 0x42))
  #expect(wideStore.write && wideStore.width == 8)
  let dedicatedStore = try #require(
    x64MMIO([0x62, 0xe1, 0xfd, 0x08, 0xd6, 0x03], qualification: 0x42))
  #expect(dedicatedStore.write && dedicatedStore.width == 8)
  #expect(dedicatedStore.register == x64MMIOVectorRegisterBase + 16)

  // EVEX.L'L is reserved because these are fixed XMM-width forms. W1 is
  // required for the two dedicated quadword forms; direction evidence is
  // still the fault qualification, never the opcode number alone.
  #expect(x64MMIO([0x62, 0xe1, 0x7d, 0x28, 0x6e, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0x7e, 0x08, 0x7e, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0x7d, 0x08, 0xd6, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0x7d, 0x08, 0x6e, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0x7d, 0x08, 0x7e, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOEvexMovwMovesExactlyOneWordIntoTheVectorImage() throws {
  // Encodings generated by the x86_64 LLVM assembler: vmovw (%rbx), %xmm16
  // and vmovw %xmm16, (%rbx). VMOVW is EVEX.128.66.MAP5.WIG at opcodes
  // 0x6e/0x7e: its memory effect is two bytes, while W is ignored rather
  // than a width selector.
  let load = try #require(
    x64MMIO([0x62, 0xe5, 0x7d, 0x08, 0x6e, 0x03], qualification: 0x41))
  #expect(load.vector && !load.write && load.width == 2)
  #expect(load.register == x64MMIOVectorRegisterBase + 16)
  let lanes = vectorLanes(load, [0xffff_ffff_ffff_beef])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0xbeef))
  #expect(lanes[1] == (1, 0) && lanes[7] == (7, 0))

  // WIG is exact architecture too: the W1 byte mutation remains VMOVW and
  // remains a two-byte access, unlike the W-selecting MOVD/MOVQ forms.
  let ignoredW = try #require(
    x64MMIO([0x62, 0xe5, 0xfd, 0x08, 0x6e, 0x03], qualification: 0x41))
  #expect(ignoredW.width == 2)

  let store = try #require(
    x64MMIO([0x62, 0xe5, 0x7d, 0x08, 0x7e, 0x03], qualification: 0x42))
  #expect(store.write && store.vector && store.width == 2)
  #expect(store.register == x64MMIOVectorRegisterBase + 16)
  #expect(store.exit { _ in 0xffff_ffff }.data == 0)

  // The fixed XMM length, mandatory 0x66 class and fault direction remain
  // exact encoding evidence.
  #expect(x64MMIO([0x62, 0xe5, 0x7d, 0x28, 0x6e, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe5, 0x7e, 0x08, 0x6e, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe5, 0x7d, 0x08, 0x6e, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xe5, 0x7d, 0x08, 0x7e, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOVectorStoreFormsDecodeDirectionFromOpcodeAndClass() throws {
  // 66 0f 7e is the store m32/m64, xmm; f3 0f 7e the load. The qualification
  // must agree or there is no access to service.
  let store = try #require(x64MMIO([0x66, 0x0f, 0x7e, 0x03], qualification: 0x42))
  #expect(store.write && store.width == 4 && store.vector)
  #expect(x64MMIO([0x66, 0x0f, 0x7e, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xf3, 0x0f, 0x7e, 0x03], qualification: 0x42) == nil)

  let wideStore = try #require(x64MMIO([0x66, 0x48, 0x0f, 0x7e, 0x03], qualification: 0x42))
  #expect(wideStore.width == 8)

  let movqStore = try #require(x64MMIO([0x66, 0x0f, 0xd6, 0x03], qualification: 0x42))
  #expect(movqStore.write && movqStore.width == 8 && movqStore.vector)
}

@Test func x64MMIOVectorHalfMovesWriteOnlyTheirOneLane() throws {
  // MOVLPS loads the low lane, MOVHPS the high; every other lane keeps the
  // register's bytes, so exactly one lane write is published.
  let low = try #require(x64MMIO([0x0f, 0x12, 0x03], qualification: 0x41))
  #expect(low.vector && low.width == 8)
  var lanes = vectorLanes(low, [0x1111_2222_3333_4444])
  #expect(lanes.count == 1 && lanes[0] == (0, 0x1111_2222_3333_4444))

  let high = try #require(x64MMIO([0x66, 0x0f, 0x16, 0x03], qualification: 0x41))
  lanes = vectorLanes(high, [0x5555_6666_7777_8888])
  #expect(lanes.count == 1 && lanes[0] == (1, 0x5555_6666_7777_8888))

  let lowStore = try #require(x64MMIO([0x0f, 0x13, 0x03], qualification: 0x42))
  #expect(lowStore.write && lowStore.width == 8)
  let highStore = try #require(x64MMIO([0x0f, 0x17, 0x03], qualification: 0x42))
  #expect(highStore.write && highStore.vector)

  // Encodings generated by the x86_64 LLVM assembler: EVEX vmovlps %xmm16,
  // (%rbx) and vmovhpd %xmm19, (%rbx). The fixed-width stores have no merge
  // source, so the unmasked EVEX forms are the same plain memory effect and
  // reach the high vector-register namespace. A nonzero EVEX length field is
  // reserved because these forms exist only at the XMM width.
  let evexLowStore = try #require(
    x64MMIO([0x62, 0xe1, 0x7c, 0x08, 0x13, 0x03], qualification: 0x42))
  #expect(evexLowStore.write && evexLowStore.width == 8)
  #expect(evexLowStore.register == x64MMIOVectorRegisterBase + 16)
  let evexHighStore = try #require(
    x64MMIO([0x62, 0xe1, 0xfd, 0x08, 0x17, 0x1b], qualification: 0x42))
  #expect(evexHighStore.write && evexHighStore.width == 8)
  #expect(evexHighStore.register == x64MMIOVectorRegisterBase + 19)
  #expect(x64MMIO([0x62, 0xe1, 0x7c, 0x28, 0x13, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0x7c, 0x08, 0x13, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOVectorHalfLoadsMergeTheirDecodedVvvvSourceExactly() throws {
  // VEX vmovlps (%rbx), %xmm2, %xmm1. The memory lane enters lane zero;
  // lane one is copied from merge-source XMM2 and lanes above XMM are zero.
  let low = try #require(
    x64MMIO([0xc5, 0xe8, 0x12, 0x0b], qualification: 0x41))
  #expect(low.vector && low.width == 8)
  #expect(low.register == x64MMIOVectorRegisterBase + 1)
  #expect(low.vectorMergeRegister == x64MMIOVectorRegisterBase + 2)
  var lanes = vectorLanes(
    low, [0x1111_2222_3333_4444],
    merge: [0xaaaa_0000_5555_0000, 0xbbbb_1111_6666_1111])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x1111_2222_3333_4444))
  #expect(lanes[1] == (1, 0xbbbb_1111_6666_1111))
  #expect(lanes[2] == (2, 0) && lanes[7] == (7, 0))

  // VEX vmovhps (%rbx), %xmm2, %xmm1 merges in the opposite lane order.
  let high = try #require(
    x64MMIO([0xc5, 0xe8, 0x16, 0x0b], qualification: 0x41))
  lanes = vectorLanes(
    high, [0x2222_3333_4444_5555],
    merge: [0xaaaa_0000_5555_0000, 0xbbbb_1111_6666_1111])
  #expect(lanes[0] == (0, 0xaaaa_0000_5555_0000))
  #expect(lanes[1] == (1, 0x2222_3333_4444_5555))
  #expect(lanes[2] == (2, 0) && lanes[7] == (7, 0))

  // EVEX vmovlps (%rbx), %xmm2, %xmm16 reaches the high target namespace
  // while still using the same four-bit low half of the vvvv register number.
  let evexTarget = try #require(
    x64MMIO([0x62, 0xe1, 0x6c, 0x08, 0x12, 0x03], qualification: 0x41))
  #expect(evexTarget.register == x64MMIOVectorRegisterBase + 16)
  #expect(evexTarget.vectorMergeRegister == x64MMIOVectorRegisterBase + 2)

  // EVEX vmovlps (%rbx), %xmm16, %xmm1 uses v'=0 as the fifth source bit:
  // the exact merge source is XMM16, not a spurious low-register alias.
  let evexSource = try #require(
    x64MMIO([0x62, 0xf1, 0x7c, 0x00, 0x12, 0x0b], qualification: 0x41))
  #expect(evexSource.register == x64MMIOVectorRegisterBase + 1)
  #expect(evexSource.vectorMergeRegister == x64MMIOVectorRegisterBase + 16)

  // EVEX W selects the packed evidence just as in the half stores: LP/HP
  // single precision is W0 and the double forms W1. Nonzero L'L, a wrong
  // class and a write qualification are never the merge load.
  let double = try #require(
    x64MMIO([0x62, 0xe1, 0xed, 0x08, 0x16, 0x03], qualification: 0x41))
  #expect(double.width == 8 && double.vectorMergeRegister != x64MMIONoTargetRegister)
  #expect(x64MMIO([0x62, 0xe1, 0x6c, 0x28, 0x12, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0xec, 0x08, 0x12, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xe1, 0x6d, 0x08, 0x12, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc5, 0xe8, 0x12, 0x0b], qualification: 0x42) == nil)

  // vvvv remains reserved ones for whole-vector moves, even in EVEX where
  // v'=0 would otherwise look like merely another high-register bit.
  #expect(x64MMIO([0xc5, 0xe8, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0x40, 0x10, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOVectorDuplicatingLoadsDecodeWidthsAndLaneWrites() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // movsldup/movshdup/movddup (%rbx), xmm registers; vmovsldup (%rbx), %ymm4;
  // vmovddup (%rbx), %ymm6; vmovshdup (%rbx), %xmm16 and %zmm2;
  // vmovddup (%rbx), %zmm8.
  let sldup = try #require(x64MMIO([0xf3, 0x0f, 0x12, 0x0b], qualification: 0x41))
  #expect(sldup.vector && !sldup.write && sldup.width == 16)
  #expect(sldup.register == x64MMIOVectorRegisterBase + 1)
  var lanes = vectorLanes(sldup, [0x1111_2222_3333_4444, 0x5555_6666_7777_8888])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0x3333_4444_3333_4444))
  #expect(lanes[1] == (1, 0x7777_8888_7777_8888))

  let shdup = try #require(x64MMIO([0xf3, 0x0f, 0x16, 0x03], qualification: 0x41))
  #expect(shdup.width == 16 && shdup.register == x64MMIOVectorRegisterBase)
  lanes = vectorLanes(shdup, [0x1111_2222_3333_4444, 0x5555_6666_7777_8888])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0x1111_2222_1111_2222))
  #expect(lanes[1] == (1, 0x5555_6666_5555_6666))

  // MOVDDUP's input is half the destination image: eight bytes still write
  // both XMM lanes, and a YMM form reads sixteen bytes into four lanes.
  let ddup = try #require(x64MMIO([0xf2, 0x0f, 0x12, 0x13], qualification: 0x41))
  #expect(ddup.width == 8 && ddup.register == x64MMIOVectorRegisterBase + 2)
  lanes = vectorLanes(ddup, [0xaabb_ccdd_eeff_0011])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0xaabb_ccdd_eeff_0011))
  #expect(lanes[1] == (1, 0xaabb_ccdd_eeff_0011))

  let vexYmm = try #require(x64MMIO([0xc5, 0xfe, 0x12, 0x23], qualification: 0x41))
  #expect(vexYmm.width == 32 && vexYmm.register == x64MMIOVectorRegisterBase + 4)
  lanes = vectorLanes(vexYmm, [
    0x0000_0001_0000_0002, 0x0000_0003_0000_0004,
    0x0000_0005_0000_0006, 0x0000_0007_0000_0008,
  ])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x0000_0002_0000_0002))
  #expect(lanes[3] == (3, 0x0000_0008_0000_0008))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  let vexDdup = try #require(x64MMIO([0xc5, 0xff, 0x12, 0x33], qualification: 0x41))
  #expect(vexDdup.width == 16 && vexDdup.register == x64MMIOVectorRegisterBase + 6)
  lanes = vectorLanes(vexDdup, [0x11, 0x22])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x11) && lanes[1] == (1, 0x11))
  #expect(lanes[2] == (2, 0x22) && lanes[3] == (3, 0x22))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  let evexHigh = try #require(
    x64MMIO([0x62, 0xe1, 0x7e, 0x08, 0x16, 0x03], qualification: 0x41))
  #expect(evexHigh.width == 16 && evexHigh.register == x64MMIOVectorRegisterBase + 16)
  let evexZmm = try #require(
    x64MMIO([0x62, 0x71, 0xff, 0x48, 0x12, 0x03], qualification: 0x41))
  #expect(evexZmm.width == 32 && evexZmm.register == x64MMIOVectorRegisterBase + 8)
  lanes = vectorLanes(evexZmm, [1, 2, 3, 4])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 1) && lanes[1] == (1, 1))
  #expect(lanes[2] == (2, 2) && lanes[3] == (3, 2))
  #expect(lanes[6] == (6, 4) && lanes[7] == (7, 4))

  // Stores, a wrong direction qualification, the undefined F2 form of opcode
  // 0x16 and register-direct bytes are never this contiguous load.
  #expect(x64MMIO([0xf3, 0x0f, 0x12, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0xf2, 0x0f, 0x16, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xf3, 0x0f, 0x12, 0xc3], qualification: 0x41) == nil)
  // EVEX single-precision duplication is W0 and double-precision duplication
  // W1; the opposite W bit is not an alias of the same memory effect.
  #expect(x64MMIO([0x62, 0xe1, 0xfe, 0x08, 0x16, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0x71, 0x7f, 0x48, 0x12, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOVexEncodingsCarryWidthAndZeroToTheVectorLength() throws {
  // Two-byte VEX, payload R~=1 vvvv=1111 L=0 pp=0: VMOVUPS xmm0, [rbx].
  let vex128 = try #require(x64MMIO([0xc5, 0xf8, 0x10, 0x03], qualification: 0x41))
  #expect(vex128.vector && vex128.width == 16 && vex128.register == 16)

  // L=1 widens the image to thirty-two bytes; completion writes every lane
  // to the vector length, zero past the access bytes.
  let vex256 = try #require(x64MMIO([0xc5, 0xfc, 0x10, 0x03], qualification: 0x41))
  #expect(vex256.width == 32)
  let lanes = vectorLanes(vex256, [1, 2, 3, 4])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 1) && lanes[3] == (3, 4))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  // A VEX.128 load covers two lanes and zeroes the remaining six.
  let lanes128 = vectorLanes(vex128, [0xaa, 0xbb])
  #expect(lanes128.count == 8 && lanes128[0] == (0, 0xaa) && lanes128[1] == (1, 0xbb))
  #expect(lanes128[2].1 == 0 && lanes128[7].1 == 0)

  // VEX.R clear extends the register number; three-byte VEX in the 0x0f map
  // decodes the same move.
  let high = try #require(x64MMIO([0xc5, 0x78, 0x10, 0x03], qualification: 0x41))
  #expect(high.register == 16 + 8)
  let threeByte = try #require(
    x64MMIO([0xc4, 0xe1, 0x78, 0x10, 0x03], qualification: 0x41))
  #expect(threeByte.vector && threeByte.width == 16)

  // A VEX half store is a plain memory effect and is accepted.
  let halfStore = try #require(x64MMIO([0xc5, 0xf8, 0x13, 0x03], qualification: 0x42))
  #expect(halfStore.write && halfStore.width == 8)
}

@Test func x64MMIOVectorRefusesNonMoveOrIncoherentEncodings() {
  // MMX forms, a merging VEX source operand, other VEX maps, scalar opcodes
  // under a VEX prefix, a reserved vvvv field and VEX.L on a scalar width are
  // never one lane image of one memory effect.
  #expect(x64MMIO([0x0f, 0x6f, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc5, 0xe8, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc4, 0xe2, 0x78, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc5, 0xf8, 0x8b, 0x03], qualification: 0x41) == nil)
  // VMOVSS decodes at its scalar width; VEX.L on a scalar form is reserved,
  // and a vector access may not be register-direct.
  #expect(x64MMIO([0xc5, 0xfa, 0x10, 0x03], qualification: 0x41)?.width == 4)
  #expect(x64MMIO([0xc5, 0xfe, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x0f, 0x10, 0xc3], qualification: 0x41) == nil)
  // The scalar MOVSS width is four whatever the decode; a mismatched length
  // or a refused aperture is no exit.
  #expect(x64MMIO([0xf3, 0x0f, 0x10, 0x03], qualification: 0x41, length: 3) == nil)
  #expect(x64MMIO([0x0f, 0x10, 0x03], qualification: 0x41, admitted: false) == nil)
}


@Test func x64MMIOEvexWholeImageMovesDecodeWidthsAndHighRegisters() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // vmovups (%rbx), %zmm0; vmovups (%rbx), %zmm8/16/31;
  // vmovups %zmm0, (%rbx); vmovdqa32 (%rbx), %zmm2;
  // vmovdqu8 (%rbx), %ymm3; vmovdqu64 (%rbx), %xmm4.
  let zmmLoad = try #require(x64MMIO([0x62, 0xf1, 0x7c, 0x48, 0x10, 0x03], qualification: 0x41))
  #expect(zmmLoad.vector && !zmmLoad.write && zmmLoad.width == 64)
  #expect(zmmLoad.register == x64MMIOVectorRegisterBase)
  #expect(zmmLoad.instructionLength == 6)

  let zmmStore = try #require(x64MMIO([0x62, 0xf1, 0x7c, 0x48, 0x11, 0x03], qualification: 0x42))
  #expect(zmmStore.vector && zmmStore.write && zmmStore.width == 64)
  #expect(zmmStore.exit { _ in 0xffff_ffff }.data == 0)

  let zmm8 = try #require(x64MMIO([0x62, 0x71, 0x7c, 0x48, 0x10, 0x03], qualification: 0x41))
  let zmm16 = try #require(x64MMIO([0x62, 0xe1, 0x7c, 0x48, 0x10, 0x03], qualification: 0x41))
  let zmm31 = try #require(x64MMIO([0x62, 0x61, 0x7c, 0x48, 0x10, 0x3b], qualification: 0x41))
  #expect(zmm8.register == x64MMIOVectorRegisterBase + 8)
  #expect(zmm16.register == x64MMIOVectorRegisterBase + 16)
  #expect(zmm31.register == x64MMIOVectorRegisterBase + 31)

  let dqa = try #require(x64MMIO([0x62, 0xf1, 0x7d, 0x48, 0x6f, 0x13], qualification: 0x41))
  #expect(dqa.vector && dqa.width == 64 && dqa.register == x64MMIOVectorRegisterBase + 2)
  let dqu8 = try #require(x64MMIO([0x62, 0xf1, 0x7f, 0x28, 0x6f, 0x1b], qualification: 0x41))
  #expect(dqu8.width == 32 && dqu8.register == x64MMIOVectorRegisterBase + 3)
  let dqu64 = try #require(x64MMIO([0x62, 0xf1, 0xfe, 0x08, 0x6f, 0x23], qualification: 0x41))
  #expect(dqu64.width == 16 && dqu64.register == x64MMIOVectorRegisterBase + 4)
}

@Test func x64MMIOEvexLoadCompletionCoversTheWholeZmmImage() throws {
  let zmmLoad = try #require(x64MMIO([0x62, 0xf1, 0x7c, 0x48, 0x10, 0x03], qualification: 0x41))
  let lanes = vectorLanes(zmmLoad, [1, 2, 3, 4, 5, 6, 7, 8])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 1) && lanes[7] == (7, 8))

  // An EVEX xmm or ymm whole-image load still zeroes the destination ZMM
  // lanes above its vector length. The register-set image carries those
  // lanes, so the completion contract writes them explicitly as zero.
  let xmmLoad = try #require(x64MMIO([0x62, 0xf1, 0xfe, 0x08, 0x6f, 0x23], qualification: 0x41))
  let xmmLanes = vectorLanes(xmmLoad, [0xaa, 0xbb])
  #expect(xmmLanes.count == 8)
  #expect(xmmLanes[0] == (0, 0xaa) && xmmLanes[1] == (1, 0xbb))
  #expect(xmmLanes[2].1 == 0 && xmmLanes[7].1 == 0)
}

@Test func x64MMIOEvexRefusesMaskingBroadcastAndNonMoveForms() {
  // A masked or zeroing-masked move has sparse architectural memory effects;
  // one contiguous exit record cannot represent them without accessing
  // inactive device bytes. Broadcast, merging, reserved length, wrong map,
  // scalar merge forms and register-direct encodings likewise stay refused.
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0xc9, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0x4f, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0x58, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x6c, 0x48, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0x68, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf2, 0x7c, 0x48, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7e, 0x48, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0x48, 0x10, 0xc3], qualification: 0x41) == nil)
}

@Test func x64MMIOVectorOpcodeDirectionMustMatchTheFaultQualification() {
  // MOVUPS load/store and MOVDQA load/store share width and prefix shape;
  // only the architectural opcode says whether the fault may be a read or a
  // write. A contradictory qualification is never a serviceable exit.
  #expect(x64MMIO([0x0f, 0x10, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x0f, 0x11, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x66, 0x0f, 0x6f, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x66, 0x0f, 0x7f, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0x48, 0x10, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0x48, 0x11, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOEvexPackedMovesRequireTheirArchitecturalWEvidence() {
  // In EVEX encodings W is part of the packed single/double-precision opcode
  // evidence: unprefixed single-precision forms are W0 and their 0x66-class
  // double-precision forms are W1. Mutating it is not another spelling of
  // the same contiguous move.
  #expect(x64MMIO([0x62, 0xf1, 0xfc, 0x48, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7d, 0x48, 0x10, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0xfc, 0x48, 0x28, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7d, 0x48, 0x28, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0xfc, 0x48, 0x2b, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7d, 0x48, 0x2b, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0xfc, 0x08, 0x13, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7d, 0x08, 0x13, 0x03], qualification: 0x42) == nil)
}

@Test func x64MMIOVectorCompletionRefusesStoresAndScalarAccesses() throws {
  let store = try #require(x64MMIO([0x0f, 0x11, 0x03], qualification: 0x42))
  #expect(vectorLanes(store, [1]).isEmpty)
  let scalar = try #require(x64MMIO([0x8b, 0x03], qualification: 0x41))
  #expect(vectorLanes(scalar, [1]).isEmpty)
  // A scalar load never touches the vector completion path either way.
  var wrote = false
  scalar.completeVectorLoad(lane: { _ in 0 }, writeLane: { _, _ in wrote = true })
  #expect(!wrote)
}

@Test func x64MMIOVectorExitCompletionIsOnlyTheStepPastTheInstruction() throws {
  // The kernel owes no register write for a vector-memory move: the VMM
  // merges the lanes into the vector-state image itself, so the pending
  // completion is the bare step rather than a load awaiting a value.
  let load = try #require(x64MMIO([0x0f, 0x10, 0x03], qualification: 0x41))
  var completion = ExitCompletion()
  completion.exited(load.exit { _ in 0 }, instructionLength: UInt8(load.instructionLength))
  guard case .advance(let length) = completion.resume() else {
    Issue.record("a vector load must pend only the step past the instruction")
    return
  }
  #expect(length == 3)

  // The scalar form is unchanged: it still waits for the device value.
  let scalar = try #require(x64MMIO([0x8b, 0x03], qualification: 0x41))
  var scalarCompletion = ExitCompletion()
  scalarCompletion.exited(scalar.exit { _ in 0 }, instructionLength: UInt8(scalar.instructionLength))
  #expect(scalarCompletion.resume() == .incomplete)
}

@Test func x64MMIOVectorAlignedWholeMovesDecodeWidthsAndDirections() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // movaps (%rbx), %xmm0; movapd %xmm1, (%rbx); vmovaps (%rbx), %ymm2;
  // vmovapd %zmm3, (%rbx); vmovaps (%rbx), %zmm4.
  let load = try #require(x64MMIO([0x0f, 0x28, 0x03], qualification: 0x41))
  #expect(load.vector && !load.write && load.width == 16)
  #expect(load.register == x64MMIOVectorRegisterBase)

  let store = try #require(x64MMIO([0x66, 0x0f, 0x29, 0x0b], qualification: 0x42))
  #expect(store.vector && store.write && store.width == 16)
  #expect(store.register == x64MMIOVectorRegisterBase + 1)

  let vex = try #require(x64MMIO([0xc5, 0xfc, 0x28, 0x13], qualification: 0x41))
  #expect(vex.width == 32 && vex.register == x64MMIOVectorRegisterBase + 2)

  let evexStore = try #require(
    x64MMIO([0x62, 0xf1, 0xfd, 0x48, 0x29, 0x1b], qualification: 0x42))
  #expect(evexStore.width == 64 && evexStore.register == x64MMIOVectorRegisterBase + 3)

  let evexLoad = try #require(
    x64MMIO([0x62, 0xf1, 0x7c, 0x48, 0x28, 0x23], qualification: 0x41))
  #expect(evexLoad.width == 64 && evexLoad.register == x64MMIOVectorRegisterBase + 4)

  // There is no scalar MOVSS/MOVSD shape at this opcode pair, and a class F2
  // or F3 byte is no aligned whole-image move.
  #expect(x64MMIO([0xf2, 0x0f, 0x28, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xf3, 0x0f, 0x28, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x0f, 0x28, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x0f, 0x29, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOVectorLddquIsOneContiguousIntegerLoad() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // lddqu (%rbx), %xmm5; vlddqu (%rbx), %ymm6.
  let legacy = try #require(x64MMIO([0xf2, 0x0f, 0xf0, 0x2b], qualification: 0x41))
  #expect(legacy.vector && !legacy.write && legacy.width == 16)
  #expect(legacy.register == x64MMIOVectorRegisterBase + 5)

  let vex = try #require(x64MMIO([0xc5, 0xff, 0xf0, 0x33], qualification: 0x41))
  #expect(vex.vector && !vex.write && vex.width == 32)
  #expect(vex.register == x64MMIOVectorRegisterBase + 6)
  let lanes = vectorLanes(vex, [1, 2, 3, 4])
  #expect(lanes.count == 8 && lanes[0] == (0, 1) && lanes[3] == (3, 4))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  // LDDQU only reads, has the F2 class and has no EVEX or register-direct
  // memory form.
  #expect(x64MMIO([0xf2, 0x0f, 0xf0, 0x2b], qualification: 0x42) == nil)
  #expect(x64MMIO([0x0f, 0xf0, 0x2b], qualification: 0x41) == nil)
  #expect(x64MMIO([0x66, 0x0f, 0xf0, 0x2b], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7e, 0x48, 0xf0, 0x33], qualification: 0x41) == nil)
  #expect(x64MMIO([0xf2, 0x0f, 0xf0, 0xeb], qualification: 0x41) == nil)
}

@Test func x64MMIOVectorNonTemporalStoresDecodeWidthsAndTargets() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // movntps %xmm0, (%rbx); movntpd %xmm0, (%rbx); movntdq %xmm0, (%rbx);
  // vmovntps %ymm1, (%rbx); vmovntpd %zmm2, (%rbx); vmovntdq %zmm2, (%rbx).
  let ps = try #require(x64MMIO([0x0f, 0x2b, 0x03], qualification: 0x42))
  #expect(ps.write && ps.vector && ps.width == 16 && ps.register == x64MMIOVectorRegisterBase)
  #expect(ps.exit { _ in 0xffff_ffff }.data == 0)

  let pd = try #require(x64MMIO([0x66, 0x0f, 0x2b, 0x03], qualification: 0x42))
  #expect(pd.write && pd.vector && pd.width == 16)

  let dq = try #require(x64MMIO([0x66, 0x0f, 0xe7, 0x03], qualification: 0x42))
  #expect(dq.write && dq.vector && dq.width == 16 && dq.instructionLength == 4)

  let vex = try #require(x64MMIO([0xc5, 0xfc, 0x2b, 0x0b], qualification: 0x42))
  #expect(vex.width == 32 && vex.register == x64MMIOVectorRegisterBase + 1)

  let evexPD = try #require(
    x64MMIO([0x62, 0xf1, 0xfd, 0x48, 0x2b, 0x13], qualification: 0x42))
  #expect(evexPD.width == 64 && evexPD.register == x64MMIOVectorRegisterBase + 2)
  #expect(evexPD.instructionLength == 6)

  let evexDQ = try #require(
    x64MMIO([0x62, 0xf1, 0x7d, 0x48, 0xe7, 0x13], qualification: 0x42))
  #expect(evexDQ.width == 64 && evexDQ.register == x64MMIOVectorRegisterBase + 2)
}

@Test func x64MMIOVectorNonTemporalLoadsMergeExactlyLikeWholeImageMoves() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // movntdqa (%rbx), %xmm0; vmovntdqa (%rbx), %ymm1;
  // vmovntdqa (%rbx), %zmm2. The non-temporal cache evidence changes no
  // contiguous byte or lane-write semantics.
  let legacy = try #require(x64MMIO([0x66, 0x0f, 0x38, 0x2a, 0x03], qualification: 0x41))
  #expect(legacy.vector && !legacy.write && legacy.width == 16)
  #expect(legacy.register == x64MMIOVectorRegisterBase)
  var lanes = vectorLanes(legacy, [0x1111_2222_3333_4444, 0x5555_6666_7777_8888])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0x1111_2222_3333_4444) && lanes[1] == (1, 0x5555_6666_7777_8888))

  let vex = try #require(x64MMIO([0xc4, 0xe2, 0x7d, 0x2a, 0x0b], qualification: 0x41))
  #expect(vex.width == 32 && vex.register == x64MMIOVectorRegisterBase + 1)
  lanes = vectorLanes(vex, [1, 2, 3, 4])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 1) && lanes[3] == (3, 4))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  let evex = try #require(
    x64MMIO([0x62, 0xf2, 0x7d, 0x48, 0x2a, 0x13], qualification: 0x41))
  #expect(evex.width == 64 && evex.register == x64MMIOVectorRegisterBase + 2)
  lanes = vectorLanes(evex, [1, 2, 3, 4, 5, 6, 7, 8])
  #expect(lanes.count == 8 && lanes[0] == (0, 1) && lanes[7] == (7, 8))
}

@Test func x64MMIOPackedWideningLoadsExtendEveryElementInArchitecturalOrder() throws {
  // Legacy PMOVZXBW/PMOVSXBW xmm, [rbx]. The low input byte is output word
  // zero; byte order, element order and sign extension are independent
  // architectural evidence rather than a byte copy of the widened image.
  let input = littleEndianLane([0x80, 0x7f, 0x01, 0x02, 0xff, 0x00, 0xaa, 0x55])
  let zeroBytes = try #require(x64MMIO([0x66, 0x0f, 0x38, 0x30, 0x03], qualification: 0x41))
  #expect(zeroBytes.vector && !zeroBytes.write && zeroBytes.width == 8)
  #expect(zeroBytes.register == x64MMIOVectorRegisterBase)
  var lanes = vectorLanes(zeroBytes, [input])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0x0002_0001_007f_0080))
  #expect(lanes[1] == (1, 0x0055_00aa_0000_00ff))

  let signBytes = try #require(x64MMIO([0x66, 0x0f, 0x38, 0x20, 0x03], qualification: 0x41))
  #expect(signBytes.width == 8)
  lanes = vectorLanes(signBytes, [input])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0x0002_0001_007f_ff80))
  #expect(lanes[1] == (1, 0x0055_ffaa_0000_ffff))

  // Word input widens in the same little-endian element order. Opcode 0x33
  // zero-extends words to doublewords and opcode 0x23 sign-extends them.
  let words = littleEndianLane([0x01, 0x80, 0x02, 0x00, 0x03, 0x00, 0x04, 0x80])
  let zeroWords = try #require(x64MMIO([0x66, 0x0f, 0x38, 0x33, 0x13], qualification: 0x41))
  #expect(zeroWords.width == 8 && zeroWords.register == x64MMIOVectorRegisterBase + 2)
  lanes = vectorLanes(zeroWords, [words])
  #expect(lanes[0] == (0, 0x0000_0002_0000_8001))
  #expect(lanes[1] == (1, 0x0000_8004_0000_0003))
  let signWords = try #require(x64MMIO([0x66, 0x0f, 0x38, 0x23, 0x13], qualification: 0x41))
  lanes = vectorLanes(signWords, [words])
  #expect(lanes[0] == (0, 0x0000_0002_ffff_8001))
  #expect(lanes[1] == (1, 0xffff_8004_0000_0003))

  // Byte-to-quadword is the narrowest input: exactly two device bytes write
  // the two XMM lanes, one extended element in each.
  let narrowInput = littleEndianLane([0x80, 0x01])
  let signQuad = try #require(x64MMIO([0x66, 0x0f, 0x38, 0x22, 0x03], qualification: 0x41))
  #expect(signQuad.width == 2)
  lanes = vectorLanes(signQuad, [narrowInput])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0xffff_ffff_ffff_ff80))
  #expect(lanes[1] == (1, 1))
}

@Test func x64MMIOPackedWideningLoadsScaleWithVexAndEvexVectorWidths() throws {
  // Encodings generated by the x86_64 LLVM assembler: vpmovzxbw (%rbx),
  // %ymm4 and vpmovsxbd (%rbx), %zmm2. Wider destination images read a
  // proportionally wider contiguous input row, while lanes beyond the
  // architectural image are still explicit zero writes to the vector length.
  let first = littleEndianLane([0x80, 0x7f, 0x01, 0x02, 0xff, 0x00, 0xaa, 0x55])
  let second = littleEndianLane([0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80])
  let vex = try #require(x64MMIO([0xc4, 0xe2, 0x7d, 0x30, 0x23], qualification: 0x41))
  #expect(vex.vector && vex.width == 16)
  #expect(vex.register == x64MMIOVectorRegisterBase + 4)
  var lanes = vectorLanes(vex, [first, second])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x0002_0001_007f_0080))
  #expect(lanes[1] == (1, 0x0055_00aa_0000_00ff))
  #expect(lanes[2] == (2, 0x0040_0030_0020_0010))
  #expect(lanes[3] == (3, 0x0080_0070_0060_0050))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  let doublewordInput = littleEndianLane([0x01, 0x80, 0x02, 0xff, 0, 0, 0, 0])
  let evex = try #require(x64MMIO([0x62, 0xf2, 0x7d, 0x48, 0x21, 0x13], qualification: 0x41))
  #expect(evex.vector && evex.width == 16)
  #expect(evex.register == x64MMIOVectorRegisterBase + 2)
  lanes = vectorLanes(evex, [doublewordInput])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0xffff_ff80_0000_0001))
  #expect(lanes[1] == (1, 0xffff_ffff_0000_0002))
  #expect(lanes[2] == (2, 0) && lanes[7] == (7, 0))

  // These opcodes are WIG in both VEX and EVEX: setting W does not change
  // the already exact element widths. Masked forms remain sparse and are
  // refused, as are the wrong prefix class, write direction and a
  // register-direct encoding.
  let wig = try #require(x64MMIO([0x62, 0xf2, 0xfd, 0x08, 0x30, 0x03], qualification: 0x41))
  #expect(wig.width == 8)
  #expect(x64MMIO([0x62, 0xf2, 0x7d, 0x49, 0x21, 0x13], qualification: 0x41) == nil)
  #expect(x64MMIO([0x0f, 0x38, 0x30, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x66, 0x0f, 0x38, 0x30, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x66, 0x0f, 0x38, 0x30, 0xc3], qualification: 0x41) == nil)
  #expect(x64MMIO([0x66, 0x0f, 0x20, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOVectorNarrowingStoresTruncateElementsIntoContiguousMemory() throws {
  // Encodings generated by the x86_64 LLVM assembler. vpmovdb %zmm0,
  // (%rbx) narrows sixteen doublewords to sixteen bytes in element order;
  // only each source element's low byte is memory evidence.
  let access = try #require(
    x64MMIO([0x62, 0xf2, 0x7e, 0x48, 0x31, 0x03], qualification: 0x42))
  #expect(access.vector && access.write && access.width == 16)
  #expect(access.register == x64MMIOVectorRegisterBase)
  let lanes = vectorStoreMemoryLanes(
    access,
    [
      0x0000_0002_0000_0001, 0x0000_0004_0000_0003,
      0x0000_0006_0000_0005, 0x0000_0008_0000_0007,
      0x0000_000a_0000_0009, 0x0000_000c_0000_000b,
      0x0000_000e_0000_000d, 0x0000_0010_0000_000f,
    ])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0x0807_0605_0403_0201))
  #expect(lanes[1] == (1, 0x100f_0e0d_0c0b_0a09))

  // The same opcode family scales exactly with EVEX.L'L and keeps ModRM's
  // architectural source-register target. These are vpmovqb %xmm1/%ymm2,
  // vpmovwb %xmm3 and vpmovqd %ymm4 memory forms.
  let byteQuadXMM = try #require(
    x64MMIO([0x62, 0xf2, 0x7e, 0x08, 0x32, 0x0b], qualification: 0x42))
  #expect(byteQuadXMM.width == 2 && byteQuadXMM.register == x64MMIOVectorRegisterBase + 1)
  let byteQuadYMM = try #require(
    x64MMIO([0x62, 0xf2, 0x7e, 0x28, 0x32, 0x13], qualification: 0x42))
  #expect(byteQuadYMM.width == 4 && byteQuadYMM.register == x64MMIOVectorRegisterBase + 2)
  let byteWordXMM = try #require(
    x64MMIO([0x62, 0xf2, 0x7e, 0x08, 0x30, 0x1b], qualification: 0x42))
  #expect(byteWordXMM.width == 8 && byteWordXMM.register == x64MMIOVectorRegisterBase + 3)
  let doubleQuadYMM = try #require(
    x64MMIO([0x62, 0xf2, 0x7e, 0x28, 0x35, 0x23], qualification: 0x42))
  #expect(doubleQuadYMM.width == 16 && doubleQuadYMM.register == x64MMIOVectorRegisterBase + 4)
  let high = try #require(
    x64MMIO([0x62, 0x62, 0x7e, 0x48, 0x31, 0x3b], qualification: 0x42))
  #expect(high.width == 16 && high.register == x64MMIOVectorRegisterBase + 31)

  // Quadword-to-doubleword narrowing proves the packed little-endian byte
  // order of a multi-byte output element rather than only byte packing.
  let doubleQuadZMM = try #require(
    x64MMIO([0x62, 0xf2, 0x7e, 0x48, 0x35, 0x03], qualification: 0x42))
  #expect(doubleQuadZMM.width == 32)
  let doubleQuadLanes = vectorStoreMemoryLanes(
    doubleQuadZMM, [0x1122_3344_5566_7788, 0xffff_ffff_0000_0001])
  #expect(doubleQuadLanes.count == 4)
  #expect(doubleQuadLanes[0] == (0, 0x0000_0001_5566_7788))
  #expect(doubleQuadLanes[1] == (1, 0) && doubleQuadLanes[3] == (3, 0))
}

@Test func x64MMIOVectorNarrowingStoresSaturateExactly() throws {
  // Every opcode of the unsigned-saturating row decodes through the exact
  // map-two dispatch, including 0x10 through 0x13 whose numeric bytes overlap
  // the plain-map move/half-move opcodes. At zmm width the six architectural
  // memory widths are the source image divided by 2, 4, 8, 2, 4 and 2.
  let opcodes: [UInt8] = [0x10, 0x11, 0x12, 0x13, 0x14, 0x15]
  let widths: [UInt64] = [32, 16, 8, 32, 16, 32]
  for index in 0..<opcodes.count {
    let access = try #require(
      x64MMIO([0x62, 0xf2, 0x7e, 0x48, opcodes[index], 0x03], qualification: 0x42))
    #expect(access.write && access.vector && access.width == widths[index])
  }

  // vpmovsdb signed saturation: positive inputs cap at 127, negative inputs
  // at -128, and in-range negative values keep their two's-complement byte.
  let signed = try #require(
    x64MMIO([0x62, 0xf2, 0x7e, 0x48, 0x21, 0x03], qualification: 0x42))
  #expect(signed.write && signed.width == 16)
  var lanes = vectorStoreMemoryLanes(
    signed,
    [
      0x0000_0080_0000_007f, 0xffff_ff7f_ffff_ff80,
      0xffff_ffff_0000_0000, 0xffff_ff00_0000_00ff,
    ])
  #expect(lanes.count == 2)
  #expect(lanes[0] == (0, 0x807f_ff00_8080_7f7f))
  #expect(lanes[1] == (1, 0))

  // vpmovusdb treats the source elements as unsigned: high 32-bit values
  // saturate to 255 rather than becoming negative signed input.
  let unsigned = try #require(
    x64MMIO([0x62, 0xf2, 0x7e, 0x48, 0x11, 0x03], qualification: 0x42))
  #expect(unsigned.write && unsigned.width == 16)
  lanes = vectorStoreMemoryLanes(
    unsigned,
    [0x0000_0100_0000_00ff, 0xffff_ffff_0000_0000, 0x0000_0001_8000_0000])
  #expect(lanes[0] == (0, 0x0000_01ff_ff00_ffff))
  #expect(lanes[1] == (1, 0))
}

@Test func x64MMIOVectorNarrowingStoresRefuseContradictoryEvidenceExactly() {
  // They are writes, unmasked EVEX-only map-two forms, architecturally W0
  // and in the F3 class. A masked form is sparse, a VEX spelling does not
  // exist, and a register-direct encoding has no memory effect.
  #expect(x64MMIO([0x62, 0xf2, 0x7e, 0x48, 0x31, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf2, 0xfe, 0x48, 0x31, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xf2, 0x7e, 0x49, 0x31, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xf2, 0x7d, 0x48, 0x31, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0xc4, 0xe2, 0x7e, 0x31, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xf2, 0x7e, 0x48, 0x31, 0xc3], qualification: 0x42) == nil)
  #expect(
    x64MMIO([0x62, 0xf2, 0x7e, 0x48, 0x31, 0x03], qualification: 0x42, admitted: false)
      == nil)
}

@Test func x64MMIOVectorNonTemporalMovesRefuseContradictoryEvidenceExactly() {
  // The fault direction must be the store or load direction of the opcode.
  #expect(x64MMIO([0x0f, 0x2b, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x66, 0x0f, 0x38, 0x2a, 0x03], qualification: 0x42) == nil)

  // MOVNTDQA and MOVNTDQ exist only in their mandatory 0x66 classes;
  // MOVNTPS/PD have no repeat-class forms. None has a register-direct form.
  #expect(x64MMIO([0x0f, 0x38, 0x2a, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x0f, 0xe7, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0xf3, 0x0f, 0x2b, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0xf2, 0x0f, 0x2b, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0x0f, 0x2b, 0xc3], qualification: 0x42) == nil)

  // MOVNTDQA lives only in the 0x0f 38 opcode map. The same opcode byte in
  // the plain VEX/EVEX map is no instruction this decoder may infer, EVEX
  // MOVNTDQA is architecturally W0, and masked EVEX forms are sparse rather
  // than one contiguous store.
  #expect(x64MMIO([0xc4, 0xe1, 0x7d, 0x2a, 0x0b], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7d, 0x48, 0x2a, 0x13], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf2, 0xfd, 0x48, 0x2a, 0x13], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf1, 0x7c, 0x49, 0x2b, 0x03], qualification: 0x42) == nil)

  // Exact instruction length and aperture evidence apply unchanged.
  #expect(x64MMIO([0x0f, 0x2b, 0x03], qualification: 0x42, length: 4) == nil)
  #expect(x64MMIO([0x0f, 0x2b, 0x03], qualification: 0x42, admitted: false) == nil)
}

@Test func x64MMIONonTemporalStoreUsesDecodedWidthAndRegisterData() throws {
  // movnti [rbx], rax: a plain eight-byte write of the register image, with
  // its write-combining memory ordering irrelevant to the device effect.
  let wide = try #require(
    x64MMIO(
      [0x48, 0x0f, 0xc3, 0x03], qualification: 0x42,
      registers: [0: 0x1234_5678_9abc_def0]))
  #expect(wide.write && wide.width == 8 && wide.register == 0)
  #expect(wide.instructionLength == 4)
  let record = wide.exit { $0 == 0 ? 0x1234_5678_9abc_def0 : 0 }
  #expect(record.write && record.data == 0x1234_5678_9abc_def0 && !record.vector)

  // Without REX.W the store is thirty-two bits of the same register.
  let narrow = try #require(
    x64MMIO([0x0f, 0xc3, 0x03], qualification: 0x42, registers: [0: 0xaabb_ccdd_1122_3344]))
  #expect(narrow.width == 4)
  #expect(narrow.exit { $0 == 0 ? 0xaabb_ccdd_1122_3344 : 0 }.data == 0x1122_3344)

  // REX.R extends the store source into the high register file.
  let extended = try #require(
    x64MMIO([0x4c, 0x0f, 0xc3, 0x0b], qualification: 0x42, registers: [9: 0x77]))
  #expect(extended.register == 9)
  #expect(extended.exit { $0 == 9 ? 0x77 : 0 }.data == 0x77)
}

@Test func x64MMIONonTemporalStoreRefusesContradictoryEvidenceExactly() {
  // MOVNTI never reads memory and has no register-register form.
  #expect(x64MMIO([0x48, 0x0f, 0xc3, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x48, 0x0f, 0xc3, 0xc3], qualification: 0x42) == nil)
  // Bytes outside a registered device never become an emulated store.
  #expect(x64MMIO([0x48, 0x0f, 0xc3, 0x03], qualification: 0x42, admitted: false) == nil)
  // Exact length validation applies.
  #expect(x64MMIO([0x48, 0x0f, 0xc3, 0x03], qualification: 0x42, length: 5) == nil)
}

@Test func x64MMIOVectorBroadcastLoadsRepeatTheirExactInputTile() throws {
  // Encodings generated by the x86_64 LLVM assembler. A sub-lane scalar
  // broadcast is a one-, two- or four-byte device read whose element repeats
  // through every active destination lane; lanes above the destination width
  // still receive the VEX/EVEX architectural zero writes.
  let byte = try #require(
    x64MMIO([0xc4, 0xe2, 0x79, 0x78, 0x03], qualification: 0x41))
  #expect(byte.vector && byte.width == 1 && byte.register == x64MMIOVectorRegisterBase)
  var lanes = vectorLanes(byte, [0xa5])
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0xa5a5_a5a5_a5a5_a5a5))
  #expect(lanes[1] == (1, 0xa5a5_a5a5_a5a5_a5a5))
  #expect(lanes[7] == (7, 0))

  let word = try #require(
    x64MMIO([0xc4, 0xe2, 0x7d, 0x79, 0x1b], qualification: 0x41))
  #expect(word.width == 2 && word.register == x64MMIOVectorRegisterBase + 3)
  lanes = vectorLanes(word, [0xbeaf])
  #expect(lanes[0] == (0, 0xbeaf_beaf_beaf_beaf))
  #expect(lanes[3] == (3, 0xbeaf_beaf_beaf_beaf))
  #expect(lanes[4] == (4, 0))

  let dword = try #require(
    x64MMIO([0xc4, 0xe2, 0x7d, 0x58, 0x2b], qualification: 0x41))
  #expect(dword.width == 4 && dword.register == x64MMIOVectorRegisterBase + 5)
  lanes = vectorLanes(dword, [0x1234_5678])
  #expect(lanes[0] == (0, 0x1234_5678_1234_5678))
  #expect(lanes[3] == (3, 0x1234_5678_1234_5678))

  // VPBROADCASTQ xmm6 is the same whole-lane replication but leaves the
  // second XMM lane active rather than a wider YMM image.
  let qword = try #require(
    x64MMIO([0xc4, 0xe2, 0x79, 0x59, 0x33], qualification: 0x41))
  #expect(qword.width == 8 && qword.register == x64MMIOVectorRegisterBase + 6)
  lanes = vectorLanes(qword, [0x1122_3344_5566_7788])
  #expect(lanes[0] == (0, 0x1122_3344_5566_7788))
  #expect(lanes[1] == (1, 0x1122_3344_5566_7788))
  #expect(lanes[2] == (2, 0))

  // VBROADCASTSS is bit-for-bit the dword replication even though its
  // architectural element type differs.
  let scalarSingle = try #require(
    x64MMIO([0xc4, 0x62, 0x7d, 0x18, 0x0b], qualification: 0x41))
  #expect(scalarSingle.width == 4 && scalarSingle.register == x64MMIOVectorRegisterBase + 9)
  lanes = vectorLanes(scalarSingle, [0xcafe_f00d])
  #expect(lanes[0] == (0, 0xcafe_f00d_cafe_f00d))
  #expect(lanes[3] == (3, 0xcafe_f00d_cafe_f00d))

  // VBROADCASTSD ymm10 repeats one whole memory lane through all four YMM
  // lanes. This is also the bit-level shape of EVEX VBROADCASTF32X2.
  let scalarDouble = try #require(
    x64MMIO([0xc4, 0x62, 0x7d, 0x19, 0x13], qualification: 0x41))
  #expect(scalarDouble.width == 8 && scalarDouble.register == x64MMIOVectorRegisterBase + 10)
  lanes = vectorLanes(scalarDouble, [0x0102_0304_0506_0708])
  #expect(lanes[0] == (0, 0x0102_0304_0506_0708))
  #expect(lanes[3] == (3, 0x0102_0304_0506_0708))
  #expect(lanes[4] == (4, 0))

  // EVEX integer broadcasts reach both the high vector-register namespace
  // and ZMM length while retaining their fixed small memory width.
  let evexByte = try #require(
    x64MMIO([0x62, 0xe2, 0x7d, 0x08, 0x78, 0x13], qualification: 0x41))
  #expect(evexByte.width == 1 && evexByte.register == x64MMIOVectorRegisterBase + 18)
  let evexQword = try #require(
    x64MMIO([0x62, 0x72, 0xfd, 0x48, 0x59, 0x33], qualification: 0x41))
  #expect(evexQword.width == 8 && evexQword.register == x64MMIOVectorRegisterBase + 14)
  lanes = vectorLanes(evexQword, [0x8877_6655_4433_2211])
  #expect(lanes[0] == (0, 0x8877_6655_4433_2211))
  #expect(lanes[7] == (7, 0x8877_6655_4433_2211))

  // A sixteen-byte floating-point tile repeats lane modulo two through a
  // YMM or ZMM image; element typing changes no transferred bit.
  let tile128 = try #require(
    x64MMIO([0x62, 0xf2, 0x7d, 0x48, 0x1a, 0x23], qualification: 0x41))
  #expect(tile128.width == 16 && tile128.register == x64MMIOVectorRegisterBase + 4)
  lanes = vectorLanes(tile128, [0x1111, 0x2222])
  #expect(lanes[0] == (0, 0x1111) && lanes[1] == (1, 0x2222))
  #expect(lanes[2] == (2, 0x1111) && lanes[3] == (3, 0x2222))
  #expect(lanes[6] == (6, 0x1111) && lanes[7] == (7, 0x2222))

  // VEX VBROADCASTF128 is the same sixteen-byte tiled memory effect at the
  // fixed YMM width. EVEX VBROADCASTF32X2 is likewise bit-for-bit the
  // eight-byte scalar-double lane replication even though its W bit differs.
  let vexTile128 = try #require(
    x64MMIO([0xc4, 0xe2, 0x7d, 0x1a, 0x3b], qualification: 0x41))
  #expect(vexTile128.width == 16 && vexTile128.register == x64MMIOVectorRegisterBase + 7)
  lanes = vectorLanes(vexTile128, [0xaa, 0xbb])
  #expect(lanes[0] == (0, 0xaa) && lanes[1] == (1, 0xbb))
  #expect(lanes[2] == (2, 0xaa) && lanes[3] == (3, 0xbb))
  #expect(lanes[4] == (4, 0))
  let pair64 = try #require(
    x64MMIO([0x62, 0xf2, 0x7d, 0x28, 0x19, 0x0b], qualification: 0x41))
  #expect(pair64.width == 8 && pair64.register == x64MMIOVectorRegisterBase + 1)
  lanes = vectorLanes(pair64, [0xcc])
  #expect(lanes[0] == (0, 0xcc) && lanes[3] == (3, 0xcc))
  #expect(lanes[4] == (4, 0))

  // EVEX VBROADCASTI32X2 is the W0 interpretation of opcode 0x59. It is
  // bit-for-bit the same contiguous eight-byte lane replication as its W1
  // qword sibling, even in an XMM destination. Encodings generated by the
  // x86_64 LLVM assembler.
  let integerPair = try #require(
    x64MMIO([0x62, 0xf2, 0x7d, 0x08, 0x59, 0x1b], qualification: 0x41))
  #expect(integerPair.width == 8 && integerPair.register == x64MMIOVectorRegisterBase + 3)
  lanes = vectorLanes(integerPair, [0xdd])
  #expect(lanes[0] == (0, 0xdd) && lanes[1] == (1, 0xdd))
  #expect(lanes[2] == (2, 0))

  // Integer tiled broadcasts share the floating-point tiled bit effect:
  // VEX VBROADCASTI128 repeats sixteen bytes at YMM width, and EVEX
  // VBROADCASTI32X8 repeats the widest thirty-two-byte tile at ZMM width.
  let integerTile128 = try #require(
    x64MMIO([0xc4, 0x62, 0x7d, 0x5a, 0x1b], qualification: 0x41))
  #expect(integerTile128.width == 16 && integerTile128.register == x64MMIOVectorRegisterBase + 11)
  lanes = vectorLanes(integerTile128, [0x33, 0x44])
  #expect(lanes[0] == (0, 0x33) && lanes[1] == (1, 0x44))
  #expect(lanes[2] == (2, 0x33) && lanes[3] == (3, 0x44))
  #expect(lanes[4] == (4, 0))
  let integerTile256 = try #require(
    x64MMIO([0x62, 0x72, 0x7d, 0x48, 0x5b, 0x0b], qualification: 0x41))
  #expect(integerTile256.width == 32 && integerTile256.register == x64MMIOVectorRegisterBase + 9)
  lanes = vectorLanes(integerTile256, [5, 6, 7, 8])
  #expect(lanes[0] == (0, 5) && lanes[3] == (3, 8))
  #expect(lanes[4] == (4, 5) && lanes[7] == (7, 8))

  // The widest EVEX tile is thirty-two bytes and exists only for a ZMM
  // destination, repeating its four memory lanes once in the upper half.
  let tile256 = try #require(
    x64MMIO([0x62, 0x72, 0xfd, 0x48, 0x1b, 0x03], qualification: 0x41))
  #expect(tile256.width == 32 && tile256.register == x64MMIOVectorRegisterBase + 8)
  lanes = vectorLanes(tile256, [1, 2, 3, 4])
  #expect(lanes[0] == (0, 1) && lanes[3] == (3, 4))
  #expect(lanes[4] == (4, 1) && lanes[7] == (7, 4))

  // Broadcasts never write memory. W1 is not a VEX integer-broadcast
  // encoding; a scalar double or floating-point tile cannot fit in an XMM
  // destination; and the widest tiled forms do not exist in VEX or at less
  // than ZMM width.
  #expect(x64MMIO([0xc4, 0xe2, 0x79, 0x78, 0x03], qualification: 0x42) == nil)
  #expect(x64MMIO([0xc4, 0xe2, 0xf9, 0x78, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc4, 0x62, 0x79, 0x19, 0x13], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf2, 0x7d, 0x28, 0x1b, 0x23], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc4, 0xe2, 0x7d, 0x1b, 0x03], qualification: 0x41) == nil)
  // VEX qword broadcasts encode W0; W1 is not a VEX broadcast form.
  #expect(x64MMIO([0xc4, 0xe2, 0xf9, 0x59, 0x03], qualification: 0x41) == nil)
}

@Test func x64MMIOVectorLaneInsertionsMergeMemoryIntoTheSelectedHalf() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // vinsertf128 $1, (%rax), %ymm1, %ymm2 and
  // vinserti128 $0, (%rax), %ymm1, %ymm2. The destination is ModRM.reg,
  // vvvv is the first-source merge register, and the one device read is
  // exactly the contiguous sixteen memory bytes.
  let high = try #require(
    x64MMIO([0xc4, 0xe3, 0x75, 0x18, 0x10, 0x01], qualification: 0x41))
  #expect(high.vector && !high.write && high.width == 16)
  #expect(high.register == x64MMIOVectorRegisterBase + 2)
  #expect(high.vectorMergeRegister == x64MMIOVectorRegisterBase + 1)
  #expect(high.instructionLength == 6)
  let memory: [UInt64] = [0x1111_2222_3333_4444, 0x5555_6666_7777_8888]
  let merge: [UInt64] = [
    0x0101, 0x0202, 0x0303, 0x0404, 0x0505, 0x0606, 0x0707, 0x0808,
  ]
  var lanes = vectorLanes(high, memory, merge: merge)
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x0101) && lanes[1] == (1, 0x0202))
  #expect(lanes[2] == (2, memory[0]) && lanes[3] == (3, memory[1]))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  let low = try #require(
    x64MMIO([0xc4, 0xe3, 0x75, 0x38, 0x10, 0x00], qualification: 0x41))
  #expect(low.vector && low.width == 16)
  #expect(low.register == x64MMIOVectorRegisterBase + 2)
  #expect(low.vectorMergeRegister == x64MMIOVectorRegisterBase + 1)
  lanes = vectorLanes(low, memory, merge: merge)
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, memory[0]) && lanes[1] == (1, memory[1]))
  #expect(lanes[2] == (2, 0x0303) && lanes[3] == (3, 0x0404))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  // Only immediate bit zero is lane evidence. All-one still selects the
  // high half exactly like immediate one; all-one-plus-low-zero selects low.
  let highIgnored = try #require(
    x64MMIO([0xc4, 0xe3, 0x75, 0x18, 0x10, 0xff], qualification: 0x41))
  lanes = vectorLanes(highIgnored, memory, merge: merge)
  #expect(lanes[0] == (0, 0x0101) && lanes[2] == (2, memory[0]))
  let lowIgnored = try #require(
    x64MMIO([0xc4, 0xe3, 0x75, 0x38, 0x10, 0xfe], qualification: 0x41))
  lanes = vectorLanes(lowIgnored, memory, merge: merge)
  #expect(lanes[0] == (0, memory[0]) && lanes[2] == (2, 0x0303))
}

@Test func x64MMIOEvexVectorLaneInsertionsSelectAnyArchitecturalLanePair() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // vinsertf32x4 $2, (%rax), %zmm1, %zmm2 and
  // vinserti64x2 $1, (%rax), %ymm1, %ymm2. Unmasked EVEX uses the same one
  // contiguous m128 device read as the VEX form; its two lane bits address
  // any ZMM lane pair, while W distinguishes element typing but not one bit
  // of the memory or lane-image transfer.
  let memory: [UInt64] = [0x1111_2222_3333_4444, 0x5555_6666_7777_8888]
  let merge: [UInt64] = [
    0x0101, 0x0202, 0x0303, 0x0404, 0x0505, 0x0606, 0x0707, 0x0808,
  ]
  let zmm = try #require(
    x64MMIO([0x62, 0xf3, 0x75, 0x48, 0x18, 0x10, 0x02], qualification: 0x41))
  #expect(zmm.vector && !zmm.write && zmm.width == 16)
  #expect(zmm.register == x64MMIOVectorRegisterBase + 2)
  #expect(zmm.vectorMergeRegister == x64MMIOVectorRegisterBase + 1)
  #expect(zmm.instructionLength == 7)
  var lanes = vectorLanes(zmm, memory, merge: merge)
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x0101) && lanes[3] == (3, 0x0404))
  #expect(lanes[4] == (4, memory[0]) && lanes[5] == (5, memory[1]))
  #expect(lanes[6] == (6, 0x0707) && lanes[7] == (7, 0x0808))

  let ymmW1 = try #require(
    x64MMIO([0x62, 0xf3, 0xf5, 0x28, 0x38, 0x10, 0x01], qualification: 0x41))
  #expect(ymmW1.vector && ymmW1.width == 16)
  lanes = vectorLanes(ymmW1, memory, merge: merge)
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x0101) && lanes[1] == (1, 0x0202))
  #expect(lanes[2] == (2, memory[0]) && lanes[3] == (3, memory[1]))
  #expect(lanes[4] == (4, 0) && lanes[7] == (7, 0))

  // Encodings generated by the x86_64 LLVM assembler. EVEX.v' is the active-
  // low fifth merge-source bit, while EVEX.R' extends the destination target:
  // vinsertf32x4 $2, (%rax), %zmm17, %zmm2 and the same insertion into %zmm18.
  let highMerge = try #require(
    x64MMIO([0x62, 0xf3, 0x75, 0x40, 0x18, 0x10, 0x02], qualification: 0x41))
  #expect(highMerge.vectorMergeRegister == x64MMIOVectorRegisterBase + 17)
  let highTarget = try #require(
    x64MMIO([0x62, 0xe3, 0x75, 0x48, 0x18, 0x10, 0x02], qualification: 0x41))
  #expect(highTarget.register == x64MMIOVectorRegisterBase + 18)

  // Encoding generated by the x86_64 LLVM assembler:
  // vinsertf32x8 $1, (%rax), %zmm1, %zmm2. A 256-bit lane insertion is one
  // contiguous thirty-two-byte device read into the selected ZMM half.
  let wideMemory: [UInt64] = [0x1111, 0x2222, 0x3333, 0x4444]
  let wide = try #require(
    x64MMIO([0x62, 0xf3, 0x75, 0x48, 0x1a, 0x10, 0x01], qualification: 0x41))
  #expect(wide.vector && !wide.write && wide.width == 32)
  #expect(wide.register == x64MMIOVectorRegisterBase + 2)
  #expect(wide.vectorMergeRegister == x64MMIOVectorRegisterBase + 1)
  lanes = vectorLanes(wide, wideMemory, merge: merge)
  #expect(lanes.count == 8)
  #expect(lanes[0] == (0, 0x0101) && lanes[1] == (1, 0x0202))
  #expect(lanes[2] == (2, 0x0303) && lanes[3] == (3, 0x0404))
  #expect(lanes[4] == (4, 0x1111) && lanes[5] == (5, 0x2222))
  #expect(lanes[6] == (6, 0x3333) && lanes[7] == (7, 0x4444))
}

@Test func x64MMIOVectorLaneExtractionsPublishTheSelectedHalf() throws {
  // Encodings generated by the x86_64 LLVM assembler:
  // vextractf128 $1, %ymm2, (%rax) and
  // vextracti128 $0, %ymm2, (%rax). Their vvvv field is reserved rather
  // than a merge source; the scalar exit data word remains empty because
  // the source evidence is the target vector register's lanes.
  let high = try #require(
    x64MMIO([0xc4, 0xe3, 0x7d, 0x19, 0x10, 0x01], qualification: 0x42))
  #expect(high.vector && high.write && high.width == 16)
  #expect(high.register == x64MMIOVectorRegisterBase + 2)
  #expect(high.vectorMergeRegister == x64MMIONoTargetRegister)
  #expect(high.exit { _ in 0xffff_ffff }.data == 0)
  let source: [UInt64] = [0xaaaa, 0xbbbb, 0xcccc, 0xdddd]
  var lanes = vectorStoreMemoryLanes(high, source)
  #expect(lanes.count == 2 && lanes[0] == (0, 0xcccc) && lanes[1] == (1, 0xdddd))

  let low = try #require(
    x64MMIO([0xc4, 0xe3, 0x7d, 0x39, 0x10, 0x00], qualification: 0x42))
  #expect(low.vector && low.write && low.width == 16)
  lanes = vectorStoreMemoryLanes(low, source)
  #expect(lanes.count == 2 && lanes[0] == (0, 0xaaaa) && lanes[1] == (1, 0xbbbb))

  // EVEX lane bits can reach every ZMM lane pair. Encoding generated by the
  // x86_64 LLVM assembler: vextractf32x4 $3, %zmm2, (%rax).
  let zmmHigh = try #require(
    x64MMIO([0x62, 0xf3, 0x7d, 0x48, 0x19, 0x10, 0x03], qualification: 0x42))
  #expect(zmmHigh.vector && zmmHigh.write && zmmHigh.width == 16)
  lanes = vectorStoreMemoryLanes(zmmHigh, [0, 1, 2, 3, 4, 5, 6, 7])
  #expect(lanes.count == 2 && lanes[0] == (0, 6) && lanes[1] == (1, 7))

  // Encoding generated by the x86_64 LLVM assembler:
  // vextractf32x8 $1, %zmm2, (%rax). Its one device write is the selected
  // contiguous thirty-two-byte ZMM half.
  let wideHigh = try #require(
    x64MMIO([0x62, 0xf3, 0x7d, 0x48, 0x1b, 0x10, 0x01], qualification: 0x42))
  #expect(wideHigh.vector && wideHigh.write && wideHigh.width == 32)
  lanes = vectorStoreMemoryLanes(wideHigh, [0, 1, 2, 3, 4, 5, 6, 7])
  #expect(lanes.count == 4)
  #expect(lanes[0] == (0, 4) && lanes[1] == (1, 5))
  #expect(lanes[2] == (2, 6) && lanes[3] == (3, 7))
}

@Test func x64MMIOVectorLaneMovesRefuseContradictoryEvidenceExactly() {
  // Direction is architectural: insertion never stores and extraction never
  // loads. Extraction's vvvv field is reserved, while insertion's is its
  // merge-source register. The immediate must exist, though only its low bit
  // is architectural lane evidence.
  #expect(x64MMIO([0xc4, 0xe3, 0x75, 0x18, 0x10, 0x01], qualification: 0x42) == nil)
  #expect(x64MMIO([0xc4, 0xe3, 0x7d, 0x19, 0x10, 0x01], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc4, 0xe3, 0x75, 0x19, 0x10, 0x01], qualification: 0x42) == nil)
  #expect(x64MMIO([0xc4, 0xe3, 0x75, 0x18, 0x10], qualification: 0x41) == nil)

  // The forms are VEX.256 0x66-class W0 encodings: the XMM length, W1 and
  // other prefix classes are not alternative spellings. Register-direct
  // ModRM has no memory effect, and exact length and device evidence still
  // bound admission.
  #expect(x64MMIO([0xc4, 0xe3, 0x71, 0x18, 0x10, 0x00], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc4, 0xe3, 0xf5, 0x18, 0x10, 0x00], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc4, 0xe3, 0x74, 0x18, 0x10, 0x00], qualification: 0x41) == nil)
  #expect(x64MMIO([0xc4, 0xe3, 0x75, 0x18, 0xd0, 0x00], qualification: 0x41) == nil)

  // EVEX has no 128-bit destination lane-insertion form, masked lane forms
  // are sparse rather than one contiguous memory effect, and extraction still
  // reserves both halves of its vvvv source field.
  #expect(x64MMIO([0x62, 0xf3, 0x75, 0x08, 0x18, 0x10, 0x00], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf3, 0x75, 0x49, 0x18, 0x10, 0x00], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf3, 0x75, 0x48, 0x19, 0x10, 0x00], qualification: 0x42) == nil)

  // The 256-bit lane forms exist only as unmasked EVEX.512 memory forms and
  // observe the same architectural direction split.
  #expect(x64MMIO([0x62, 0xf3, 0x75, 0x28, 0x1a, 0x10, 0x01], qualification: 0x41) == nil)
  #expect(x64MMIO([0x62, 0xf3, 0x75, 0x48, 0x1a, 0x10, 0x01], qualification: 0x42) == nil)
  #expect(x64MMIO([0x62, 0xf3, 0x7d, 0x48, 0x1b, 0x10, 0x01], qualification: 0x41) == nil)
  #expect(
    x64MMIO([0xc4, 0xe3, 0x75, 0x18, 0x10, 0x00], qualification: 0x41, length: 7)
      == nil)
  #expect(
    x64MMIO([0xc4, 0xe3, 0x75, 0x18, 0x10, 0x00], qualification: 0x41, admitted: false)
      == nil)
}

@Test func x64MMIOMovdiriUsesItsFixedDirectStoreWidthAndRegisterData() throws {
  // Encodings generated by the x86_64 LLVM assembler: movdiri %eax, (%rbx)
  // and movdiri %rax, (%rbx). Direct-store ordering is the reason the
  // instruction is used on a device, but the exit is still exactly one
  // contiguous scalar write of the fault-time register image.
  let narrow = try #require(
    x64MMIO([0x0f, 0x38, 0xf9, 0x03], qualification: 0x42,
      registers: [0: 0xaabb_ccdd_1122_3344]))
  #expect(narrow.write && narrow.width == 4 && narrow.register == 0)
  #expect(!narrow.vector && narrow.instructionLength == 4)
  #expect(narrow.exit { $0 == 0 ? 0xaabb_ccdd_1122_3344 : 0 }.data == 0x1122_3344)

  let wide = try #require(
    x64MMIO([0x48, 0x0f, 0x38, 0xf9, 0x03], qualification: 0x42,
      registers: [0: 0x1234_5678_9abc_def0]))
  #expect(wide.width == 8 && wide.instructionLength == 5)
  #expect(wide.exit { $0 == 0 ? 0x1234_5678_9abc_def0 : 0 }.data == 0x1234_5678_9abc_def0)

  // REX.R extends the source register. Operand-size 0x66 is architecturally
  // invalid for this fixed-width instruction; a repeat-class byte carries no
  // operation evidence and remains only an exact instruction-length byte.
  let extended = try #require(
    x64MMIO([0x4c, 0x0f, 0x38, 0xf9, 0x0b], qualification: 0x42,
      registers: [9: 0xfeed_beef]))
  #expect(extended.register == 9)
  #expect(extended.exit { $0 == 9 ? 0xfeed_beef : 0 }.data == 0xfeed_beef)
  #expect(x64MMIO([0x66, 0x0f, 0x38, 0xf9, 0x03], qualification: 0x42) == nil)
  let inertF3 = try #require(
    x64MMIO([0xf3, 0x0f, 0x38, 0xf9, 0x03], qualification: 0x42))
  #expect(inertF3.width == 4 && inertF3.instructionLength == 5)

  // MOVDIRI never reads memory, has no register-direct form, must occupy a
  // registered aperture and keeps exact hardware length evidence.
  #expect(x64MMIO([0x0f, 0x38, 0xf9, 0x03], qualification: 0x41) == nil)
  #expect(x64MMIO([0x0f, 0x38, 0xf9, 0xc3], qualification: 0x42) == nil)
  #expect(x64MMIO([0x0f, 0x38, 0xf9, 0x03], qualification: 0x42, admitted: false) == nil)
  #expect(x64MMIO([0x0f, 0x38, 0xf9, 0x03], qualification: 0x42, length: 5) == nil)
}
