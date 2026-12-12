import Testing

@testable import TarwinHV

private func x64Compare(
  _ bytes: [UInt8], qualification: UInt64 = 0x41, length: UInt64? = nil,
  address: UInt64 = 0xfeed_0000, longMode: Bool = true, defaultOperand16: Bool = false,
  flags: UInt64 = 0, registers: [UInt64: UInt64] = [:], admitted: Bool = true,
  registerReads: UnsafeMutablePointer<Int>? = nil
) -> X64MMIOReadOperation? {
  X64MMIOReadOperation(
    qualification: qualification,
    guestPhysicalAddress: address,
    instructionLength: length ?? UInt64(bytes.count),
    longMode: longMode,
    defaultOperand16: defaultOperand16,
    flags: flags,
    readGPR: {
      registerReads?.pointee += 1
      return registers[$0] ?? 0
    },
    fetch: { offset in
      let index = Int(offset)
      return index < bytes.count ? bytes[index] : nil
    },
    registered: { _, _ in admitted })
}

@Test func x64CompareDecodesMemoryMinuendAndComputesExactFlags() throws {
  // cmp [rbx], rax: memory is the left operand.
  let access = try #require(
    x64Compare([0x48, 0x39, 0x03], registers: [0: 1]))
  #expect(access.width == 8 && access.instructionLength == 3)
  let record = access.exit()
  #expect(record.reason == .mmio && !record.write)
  #expect(record.address == 0xfeed_0000 && record.width == 8)
  #expect(record.registerIndex == x64MMIONoTargetRegister && record.data == 0)

  // 0 - 1 in sixty-four bits sets carry, sign, auxiliary carry and even
  // parity of the low byte, while preserving every unrelated flag bit.
  let flags = access.completeLoad(0, flags: 0x202)
  #expect(flags == 0x202 | 1 | 4 | 0x10 | 0x80)
}

@Test func x64CompareHonorsMemoryAsSubtrahendAndRegisterCaptureOrder() throws {
  // cmp rax, [rbx]: the register is the left operand even though memory is
  // the faulting operand.
  let access = try #require(
    x64Compare([0x48, 0x3b, 0x03], registers: [0: 1]))
  #expect(access.width == 8)
  #expect(access.completeLoad(0, flags: 0x202) == 0x202)

  // cmp [rbx], al is a byte access; without a REX byte register digit four
  // is AH rather than SPL.
  let highByte = try #require(
    x64Compare([0x38, 0x23], registers: [0: 0x1200]))
  #expect(highByte.width == 1)
  #expect(highByte.completeLoad(0x12, flags: 2) == 2 | 4 | 0x40)

  // With REX.R the same digit is an extended low-byte register instead.
  let extendedByte = try #require(
    x64Compare([0x44, 0x38, 0x1b], registers: [11: 0x12]))
  #expect(extendedByte.width == 1)
  #expect(extendedByte.completeLoad(0x12, flags: 2) == 2 | 4 | 0x40)
}

@Test func x64CompareDecodesImmediateWidthsAndSignExtension() throws {
  // cmp dword [rbx], imm8 -5 (0x83 /7): the immediate is sign-extended to
  // the four-byte operand width before the comparison.
  let shortImmediate = try #require(x64Compare([0x83, 0x3b, 0xfb]))
  #expect(shortImmediate.width == 4 && shortImmediate.instructionLength == 3)
  #expect(shortImmediate.completeLoad(0, flags: 2) & 1 == 1)
  #expect(shortImmediate.completeLoad(0xffff_fffb, flags: 2) & 0x40 != 0)

  // cmp word [rbx], 0x1234. The operand-size prefix makes both the access
  // and immediate sixteen bits and is part of the exact length.
  let wordImmediate = try #require(x64Compare([0x66, 0x81, 0x3b, 0x34, 0x12]))
  #expect(wordImmediate.width == 2 && wordImmediate.instructionLength == 5)
  #expect(wordImmediate.completeLoad(0x1234, flags: 2) == 2 | 4 | 0x40)

  // In sixty-four-bit operand form 0x81 still has a thirty-two-bit immediate,
  // sign-extended to the access width.
  let wideImmediate = try #require(
    x64Compare([0x48, 0x81, 0x3b, 0xff, 0xff, 0xff, 0xff]))
  #expect(wideImmediate.width == 8 && wideImmediate.instructionLength == 7)
  #expect(wideImmediate.completeLoad(UInt64.max, flags: 2) & 0x40 != 0)
}

@Test func x64CompareConsumesAddressingBytesExactly() throws {
  // A REX byte separated from the opcode by 0x66 is ignored: the operand
  // is sixteen bits, never the REX.W sixty-four-bit form.
  let cancelledRex = try #require(x64Compare([0x48, 0x66, 0x39, 0x03]))
  #expect(cancelledRex.width == 2 && cancelledRex.instructionLength == 4)

  // cmp [rbx + 0x12345678], eax with a four-byte displacement.
  let displaced = try #require(
    x64Compare([0x39, 0x83, 0x78, 0x56, 0x34, 0x12], registers: [0: 0x1234]))
  #expect(displaced.width == 4 && displaced.instructionLength == 6)

  // cmp eax, [rbx + rcx*4 + 0x20] through SIB and one-byte displacement.
  let sib = try #require(
    x64Compare([0x3b, 0x44, 0x8b, 0x20], registers: [0: 1]))
  #expect(sib.width == 4 && sib.instructionLength == 4)

  // In sixteen-bit address form mod zero rm six carries a sixteen-bit
  // displacement rather than a SIB byte.
  let legacy = try #require(
    x64Compare(
      [0x39, 0x06, 0x34, 0x12], longMode: false, defaultOperand16: true,
      registers: [0: 1]))
  #expect(legacy.width == 2 && legacy.instructionLength == 4)
}

@Test func x64CompareRefusesWriteFaultsMalformedDigitsAndRegisterAuthority() throws {
  // CMP never writes memory.
  #expect(x64Compare([0x48, 0x39, 0x03], qualification: 0x42) == nil)
  // mod=3 is a register instruction and cannot be the memory fault.
  #expect(x64Compare([0x48, 0x39, 0xc3]) == nil)
  // 0x83 /0 is ADD memory, immediate: a read-modify-write operation rather
  // than this read-only compare shape.
  #expect(x64Compare([0x83, 0x03, 0x01]) == nil)
  // LOCK is undefined for CMP, and trailing or missing bytes fail exact
  // length validation.
  #expect(x64Compare([0xf0, 0x39, 0x03]) == nil)
  #expect(x64Compare([0x39, 0x03], length: 3) == nil)
  #expect(x64Compare([0x39], length: 1) == nil)
  #expect(x64Compare([0x39, 0x03], admitted: false) == nil)

  let reads = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  reads.initialize(to: 0)
  defer { reads.deallocate() }
  #expect(x64Compare([0xf0, 0x39, 0x03], registers: [0: 1], registerReads: reads) == nil)
  #expect(reads.pointee == 0)
}

@Test func x64MemorySourceAddWritesTheRegisterAndExactFlags() throws {
  // add eax, [rbx]. The thirty-two-bit write zeroes the upper half of RAX.
  let access = try #require(
    x64Compare([0x03, 0x03], registers: [0: 0xffff_ffff_0000_0005]))
  #expect(access.kind == .add && access.width == 4 && access.register == 0)
  #expect(access.exit().registerIndex == 0)

  var written: (UInt64, UInt64)?
  let flags = access.completeLoad(7, flags: 2) { index, word in written = (index, word) }
  #expect(written?.0 == 0 && written?.1 == 12)
  // Twelve has an even number of low-byte one bits; no carry or overflow.
  #expect(flags == 2 | 4)
}

@Test func x64MemorySourceCarryAndBorrowUseTheStoppedCarryInput() throws {
  // adc eax, [rbx] with eax at the width maximum and fault-time incoming
  // carry wraps to zero, even if the completion image later has CF clear.
  let adc = try #require(
    x64Compare([0x13, 0x03], flags: 3, registers: [0: UInt64.max]))
  var adcWord: UInt64?
  let adcFlags = adc.completeLoad(0, flags: 2) { _, word in adcWord = word }
  #expect(adcWord == 0 && adcFlags == 0x57)

  // sbb eax, [rbx] with zero minus zero minus the fault-time incoming borrow
  // produces the width maximum and keeps the outgoing borrow.
  let sbb = try #require(x64Compare([0x1b, 0x03], flags: 3, registers: [0: 0]))
  var sbbWord: UInt64?
  let sbbFlags = sbb.completeLoad(0, flags: 2) { _, word in sbbWord = word }
  #expect(sbbWord == 0xffff_ffff && sbbFlags == 0x97)
}

@Test func x64MemorySourceLogicalOperationsClearOnlyTheirDefinedCarryBits() throws {
  // and eax, [rbx]. CF and OF are architecturally clear; AF is undefined,
  // so this composition preserves the stopped AF bit deterministically.
  let andAccess = try #require(
    x64Compare([0x23, 0x03], flags: 2 | 1 | 0x10 | 0x800, registers: [0: 0xf0]))
  var andWord: UInt64?
  let andFlags = andAccess.completeLoad(0xcc, flags: 2 | 1 | 0x10 | 0x800) { _, word in
    andWord = word
  }
  #expect(andWord == 0xc0 && andFlags == 0x16)

  // xor ah, [rbx]. Without REX digit four owns byte lane one of RAX, and
  // writeback preserves every bit outside that lane.
  let xorAccess = try #require(
    x64Compare([0x32, 0x23], flags: 2 | 1 | 0x10 | 0x800, registers: [0: 0xaa00_0000_0000_1234]))
  var xorWord: UInt64?
  let xorFlags = xorAccess.completeLoad(0xff, flags: 2 | 1 | 0x10 | 0x800) { _, word in
    xorWord = word
  }
  #expect(xorWord == 0xaa00_0000_0000_ed34)
  #expect(xorFlags == 0x96)
}

@Test func x64MemorySourceTestWritesOnlyExactLogicalFlags() throws {
  // test [rbx], eax: TEST is AND's flag operation without its register or
  // memory destination.
  let access = try #require(
    x64Compare([0x85, 0x03], flags: 2 | 1 | 0x10 | 0x800, registers: [0: 0xf0]))
  #expect(access.kind == .test && access.width == 4)
  #expect(access.exit().registerIndex == x64MMIONoTargetRegister)
  let flags = access.completeLoad(0xcc, flags: 2 | 1 | 0x10 | 0x800) { _, _ in
    Issue.record("TEST must not write a register")
  }
  #expect(flags == 0x16)

  // test word [rbx], 0x00f0 (F7 /0): the immediate form is the same single
  // memory read, with the operand-size prefix part of its exact length.
  let immediate = try #require(
    x64Compare([0x66, 0xf7, 0x03, 0xf0, 0x00]))
  #expect(immediate.kind == .test && immediate.width == 2)
  #expect(immediate.instructionLength == 5)
  #expect(immediate.completeLoad(0x0f, flags: 2) == 2 | 0x40 | 4)
}

@Test func x64MemorySourceBitTestUsesTheFaultedBitStringUnit() throws {
  // bt [rbx], rax with REX.W. A bit index outside the qword width selected
  // the faulted qword through the effective address; inside that unit the
  // architectural index is the low six bits, so seventy selects bit six.
  let access = try #require(
    x64Compare([0x48, 0x0f, 0xa3, 0x03], registers: [0: 70]))
  #expect(access.kind == .bt && access.width == 8 && access.instructionLength == 4)
  #expect(access.exit().registerIndex == x64MMIONoTargetRegister)
  // CF is the selected bit. The remaining flags are architecturally
  // undefined and this composition preserves the completion image exactly.
  #expect(access.completeLoad(0x40, flags: 2) == 3)
  #expect(access.completeLoad(0, flags: 3) == 2)

  // bt word [rbx], 3 (0f ba /4): digit four and the imm8 are exact opcode
  // bytes, not a register operand.
  let immediate = try #require(
    x64Compare([0x66, 0x0f, 0xba, 0x23, 0x03]))
  #expect(immediate.kind == .bt && immediate.width == 2)
  #expect(immediate.instructionLength == 5)
  #expect(immediate.completeLoad(8, flags: 2) == 3)
  #expect(immediate.completeLoad(0xfff7, flags: 2) == 2)

  // Digit five is BTS, a memory read-modify-write operation outside this
  // read-only representation; a repeated escape is malformed.
  #expect(x64Compare([0x0f, 0xba, 0x2b, 0x03]) == nil)
  #expect(x64Compare([0x0f, 0x0f, 0xa3, 0x03]) == nil)
}

@Test func x64MemorySourceOperationsRefuseWriteFaultsAndMemoryDestinationForms() throws {
  // These are read-only memory-source operations. The same ALU opcode
  // family's memory-destination encodings are read-modify-write and remain
  // outside this single-read representation.
  #expect(x64Compare([0x03, 0x03], qualification: 0x42) == nil)
  #expect(x64Compare([0x01, 0x03]) == nil)
  #expect(x64Compare([0x83, 0x03, 0x01]) == nil)
}

@Test func x64CompareBoundaryFlagsAreExact() throws {
  let access = try #require(
    x64Compare([0x48, 0x39, 0x03], registers: [0: 1]))
  // 0x8000... - 1 overflows from negative to positive: OF is set, SF and
  // CF are clear.
  let overflow = access.completeLoad(0x8000_0000_0000_0000, flags: 0)
  #expect(overflow & (UInt64(1) << 11) != 0)
  #expect(overflow & 0x80 == 0 && overflow & 1 == 0)

  // Equal operands produce zero. Low-byte zero has even parity, so ZF and
  // PF are both part of the exact result.
  let equal = access.completeLoad(1, flags: 0xffff_ffff_ffff_ffff)
  #expect(equal & 0x40 != 0 && equal & 4 != 0)
  #expect(equal & 1 == 0 && equal & 0x80 == 0 && equal & (UInt64(1) << 11) == 0)
}

@Test func x64MemorySourceMultiplyByteWritesAXAndExactUpperHalfFlags() throws {
  // mul byte [rbx] (f6 /4): AL times memory produces the whole AX lane.
  // 0x12 * 0x34 is 0x03a8; the nonzero high byte sets CF and OF together.
  let unsigned = try #require(
    x64Compare([0xf6, 0x23], registers: [0: 0xffff_ffff_ffff_aa12, 2: UInt64.max]))
  #expect(unsigned.kind == .mul && unsigned.width == 1 && unsigned.instructionLength == 2)
  #expect(unsigned.register == 0 && unsigned.exit().registerIndex == 0)
  var unsignedWrites: [UInt64: UInt64] = [:]
  let unsignedFlags = unsigned.completeLoad(0x34, flags: 0xd6) { index, word in
    unsignedWrites[index] = word
  }
  #expect(unsignedWrites == [0: 0xffff_ffff_ffff_03a8])
  #expect(unsignedFlags == 0x8d7)

  // imul byte [rbx] (f6 /5): -2 * 3 is -6. The high byte 0xff is exactly
  // the sign extension of low byte 0xfa, so CF and OF clear while the
  // undefined status bits preserve the completion image.
  let signed = try #require(
    x64Compare([0xf6, 0x2b], registers: [0: 0xffff_ffff_ffff_aaFE, 2: UInt64.max]))
  #expect(signed.kind == .imulOne && signed.width == 1)
  var signedWrites: [UInt64: UInt64] = [:]
  let signedFlags = signed.completeLoad(3, flags: 0x8d7) { index, word in
    signedWrites[index] = word
  }
  #expect(signedWrites == [0: 0xffff_ffff_ffff_fffa])
  #expect(signedFlags == 0xd6)
}

@Test func x64MemorySourceMultiplyMergesWordPairsIntoTheStoppedImages() throws {
  // mul word [rbx]: 0x1234 * 0x5678 is 0x0626_0060. AX receives the low
  // word and DX the high word, each merged into its stopped register image.
  let unsigned = try #require(
    x64Compare(
      [0x66, 0xf7, 0x23],
      registers: [0: 0xaaaa_0000_bbbb_1234, 2: 0x5555_0000_dddd_9999]))
  #expect(unsigned.kind == .mul && unsigned.width == 2 && unsigned.instructionLength == 3)
  var writes: [UInt64: UInt64] = [:]
  let flags = unsigned.completeLoad(0x5678, flags: 0xd6) { index, word in
    writes[index] = word
  }
  #expect(writes == [0: 0xaaaa_0000_bbbb_0060, 2: 0x5555_0000_dddd_0626])
  #expect(flags == 0x8d7)

  // The signed form's -2 * 3 product fits its low word as a signed value:
  // DX is the all-ones sign extension and CF/OF clear.
  let signed = try #require(
    x64Compare(
      [0x66, 0xf7, 0x2b],
      registers: [0: 0xaaaa_0000_bbbb_fffe, 2: 0x5555_0000_dddd_9999]))
  var signedWrites: [UInt64: UInt64] = [:]
  let signedFlags = signed.completeLoad(3, flags: 0x8d7) { index, word in
    signedWrites[index] = word
  }
  #expect(signedWrites == [0: 0xaaaa_0000_bbbb_fffa, 2: 0x5555_0000_dddd_ffff])
  #expect(signedFlags == 0xd6)
}

@Test func x64MemorySourceMultiplyZeroExtendsDoublewordPairs() throws {
  // mul dword [rbx]: EAX * memory writes EDX:EAX. Both thirty-two-bit
  // destination writes zero their upper thirty-two bits regardless of the
  // stopped images.
  let unsigned = try #require(
    x64Compare(
      [0xf7, 0x23],
      registers: [0: 0xffff_ffff_ffff_ffff, 2: UInt64.max]))
  #expect(unsigned.kind == .mul && unsigned.width == 4 && unsigned.instructionLength == 2)
  var writes: [UInt64: UInt64] = [:]
  let flags = unsigned.completeLoad(2, flags: 0xd6) { index, word in
    writes[index] = word
  }
  #expect(writes == [0: 0xffff_fffe, 2: 1])
  #expect(flags == 0x8d7)

  // The signed dword form distinguishes an exact sign extension from a
  // significant upper half: -2 * 3 fits and clears CF/OF, while
  // 0x40000000 * 4 does not fit and sets both.
  let fitting = try #require(
    x64Compare([0xf7, 0x2b], registers: [0: 0xffff_ffff_ffff_fffe]))
  var fittingWrites: [UInt64: UInt64] = [:]
  let fittingFlags = fitting.completeLoad(3, flags: 0x8d7) { index, word in
    fittingWrites[index] = word
  }
  #expect(fittingWrites == [0: 0xffff_fffa, 2: 0xffff_ffff])
  #expect(fittingFlags == 0xd6)

  let overflowing = try #require(
    x64Compare([0xf7, 0x2b], registers: [0: 0x4000_0000]))
  var overflowingWrites: [UInt64: UInt64] = [:]
  let overflowingFlags = overflowing.completeLoad(4, flags: 0xd6) { index, word in
    overflowingWrites[index] = word
  }
  #expect(overflowingWrites == [0: 0, 2: 1])
  #expect(overflowingFlags == 0x8d7)
}

@Test func x64MemorySourceMultiplyWritesFullQuadwordPairs() throws {
  // mul qword [rbx] with REX.W: UINT64_MAX * 2 is the 128-bit product
  // 1:fffffffffffffffe.
  let unsigned = try #require(
    x64Compare([0x48, 0xf7, 0x23], registers: [0: UInt64.max, 2: UInt64.max]))
  #expect(unsigned.kind == .mul && unsigned.width == 8 && unsigned.instructionLength == 3)
  var writes: [UInt64: UInt64] = [:]
  let flags = unsigned.completeLoad(2, flags: 0xd6) { index, word in
    writes[index] = word
  }
  #expect(writes == [0: 0xffff_ffff_ffff_fffe, 2: 1])
  #expect(flags == 0x8d7)

  // Signed -2 * 3 is -6: RDX is exactly the sign extension of RAX's low
  // half, so CF/OF clear. The complete 128-bit shape is still written.
  let signed = try #require(
    x64Compare([0x48, 0xf7, 0x2b], registers: [0: 0xffff_ffff_ffff_fffe]))
  var signedWrites: [UInt64: UInt64] = [:]
  let signedFlags = signed.completeLoad(3, flags: 0x8d7) { index, word in
    signedWrites[index] = word
  }
  #expect(signedWrites == [0: 0xffff_ffff_ffff_fffa, 2: UInt64.max])
  #expect(signedFlags == 0xd6)

  // 2^32 * 2^32 is 2^64, whose low qword is zero and whose upper qword is
  // one rather than a sign extension: CF/OF set.
  let overflowing = try #require(
    x64Compare([0x48, 0xf7, 0x2b], registers: [0: 0x1_0000_0000]))
  var overflowingWrites: [UInt64: UInt64] = [:]
  let overflowingFlags = overflowing.completeLoad(0x1_0000_0000, flags: 0xd6) { index, word in
    overflowingWrites[index] = word
  }
  #expect(overflowingWrites == [0: 0, 2: 1])
  #expect(overflowingFlags == 0x8d7)
}

@Test func x64MemorySourceDivisionByteWritesAXAndFaultsWithoutWrites() throws {
  // div byte [rbx] (f6 /6): AX is the sixteen-bit dividend. 4660 / 52 is
  // quotient 89 and remainder 32, committed together as AH:AL = 20:59 in
  // AX while the unaffected upper accumulator bits stay exactly stopped.
  let byte = try #require(
    x64Compare([0xf6, 0x33], registers: [0: 0xaaaa_0000_bbbb_1234, 2: UInt64.max]))
  #expect(byte.kind == .div && byte.width == 1 && byte.instructionLength == 2)
  #expect(byte.register == 0 && byte.exit().registerIndex == 0)
  var writes: [UInt64: UInt64] = [:]
  let division = byte.completeDivisionLoad(0x34, flags: 0x8d7) { index, word in
    writes[index] = word
  }
  #expect(division == .completed(flags: 0x8d7))
  #expect(writes == [0: 0xaaaa_0000_bbbb_2059])

  // The same dividend divided by 0x12 has quotient 258, outside AL. That is
  // the device-data-dependent #DE outcome: no partial AX or DX write exists.
  var forbiddenWrites: [UInt64: UInt64] = [:]
  let overflowing = byte.completeDivisionLoad(0x12, flags: 0x8d7) { index, word in
    forbiddenWrites[index] = word
  }
  #expect(overflowing == .divideError)
  #expect(forbiddenWrites.isEmpty)

  // Division by zero is the same architectural fault outcome.
  #expect(byte.completeDivisionLoad(0, flags: 0x8d7) { _, _ in } == .divideError)

  // The older flags-only completion shape cannot represent this fault. It is
  // deliberately fail-closed rather than turning the divisor into a result.
  var legacyWrites = 0
  #expect(byte.completeLoad(0x34, flags: 0x8d7) { _, _ in legacyWrites += 1 } == 0x8d7)
  #expect(legacyWrites == 0)
}

@Test func x64MemorySourceDivisionWritesExactDividendPairsAcrossWidths() throws {
  // div word [rbx]: DX:AX = 1:0 is 65536; divided by two the quotient is
  // 0x8000 and remainder zero. Each sixteen-bit destination lane merges
  // independently into its stopped register image.
  let word = try #require(
    x64Compare(
      [0x66, 0xf7, 0x33],
      registers: [0: 0xaaaa_0000_bbbb_0000, 2: 0x5555_0000_dddd_0001]))
  #expect(word.kind == .div && word.width == 2)
  var wordWrites: [UInt64: UInt64] = [:]
  #expect(
    word.completeDivisionLoad(2, flags: 0x202) { index, value in
      wordWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(wordWrites == [0: 0xaaaa_0000_bbbb_8000, 2: 0x5555_0000_dddd_0000])

  // div dword [rbx]: EDX:EAX = 3:0 is 3*2^32. Dividing by seven gives
  // quotient 0x6db6db6d and remainder five, with both thirty-two-bit
  // writes zero-extending into sixty-four-bit register images.
  let dword = try #require(
    x64Compare([0xf7, 0x33], registers: [0: 0, 2: 3]))
  #expect(dword.kind == .div && dword.width == 4)
  var dwordWrites: [UInt64: UInt64] = [:]
  #expect(
    dword.completeDivisionLoad(7, flags: 0x202) { index, value in
      dwordWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(dwordWrites == [0: 0x6db6_db6d, 2: 5])

  // RDX:RAX = 1:0 divided by one has quotient 2^64, outside RAX. Even though
  // the low dividend is zero this is quotient overflow, not a zero result.
  let qwordOverflow = try #require(
    x64Compare([0x48, 0xf7, 0x33], registers: [0: 0, 2: 1]))
  #expect(qwordOverflow.kind == .div && qwordOverflow.width == 8)
  var overflowWrites = 0
  #expect(
    qwordOverflow.completeDivisionLoad(1, flags: 0x202) { _, _ in overflowWrites += 1 }
      == .divideError)
  #expect(overflowWrites == 0)
}

@Test func x64MemorySourceSignedDivisionTruncatesTowardZeroExactly() throws {
  // idiv word [rbx]: DX:AX = ffff:fffa is -6. Dividing by three truncates
  // toward zero to quotient -2 and remainder zero.
  let word = try #require(
    x64Compare(
      [0x66, 0xf7, 0x3b],
      registers: [0: 0xaaaa_0000_bbbb_fffa, 2: 0x5555_0000_dddd_ffff]))
  #expect(word.kind == .idiv && word.width == 2)
  var wordWrites: [UInt64: UInt64] = [:]
  #expect(
    word.completeDivisionLoad(3, flags: 0x202) { index, value in
      wordWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(wordWrites == [0: 0xaaaa_0000_bbbb_fffe, 2: 0x5555_0000_dddd_0000])

  // EDX:EAX = 7 divided by -3 is quotient -2 remainder +1: truncation is
  // toward zero and the remainder carries the dividend's sign.
  let mixedSigns = try #require(
    x64Compare([0xf7, 0x3b], registers: [0: 7, 2: 0]))
  var mixedWrites: [UInt64: UInt64] = [:]
  #expect(
    mixedSigns.completeDivisionLoad(0xffff_fffd, flags: 0x202) { index, value in
      mixedWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(mixedWrites == [0: 0xffff_fffe, 2: 1])

  // RDX:RAX is the sign-extended qword dividend -6. The signed form writes
  // full qword quotient -2 and remainder zero.
  let qword = try #require(
    x64Compare(
      [0x48, 0xf7, 0x3b], registers: [0: 0xffff_ffff_ffff_fffa, 2: UInt64.max]))
  var qwordWrites: [UInt64: UInt64] = [:]
  #expect(
    qword.completeDivisionLoad(3, flags: 0x202) { index, value in
      qwordWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(qwordWrites == [0: 0xffff_ffff_ffff_fffe, 2: 0])

  // INT64_MIN / -1 and positive 2^63 / 1 are both signed quotient-overflow
  // #DE forms. No register write is invented for either one.
  let minimum = try #require(
    x64Compare(
      [0x48, 0xf7, 0x3b], registers: [0: 0x8000_0000_0000_0000, 2: UInt64.max]))
  #expect(minimum.completeDivisionLoad(UInt64.max, flags: 0x202) { _, _ in } == .divideError)
  let positiveOverflow = try #require(
    x64Compare(
      [0x48, 0xf7, 0x3b], registers: [0: 0x8000_0000_0000_0000, 2: 0]))
  #expect(positiveOverflow.completeDivisionLoad(1, flags: 0x202) { _, _ in } == .divideError)
}

@Test func x64MemorySourceDivisionBoundaryAndRemainderSignsAreExact() throws {
  // idiv byte [rbx]: AX = fffb is -5. Dividing by two truncates toward
  // zero, producing quotient -2 in AL and remainder -1 in AH. The rest of
  // the stopped accumulator image is not part of the byte writeback.
  let byte = try #require(
    x64Compare([0xf6, 0x3b], registers: [0: 0xaaaa_0000_bbbb_fffb]))
  var byteWrites: [UInt64: UInt64] = [:]
  #expect(
    byte.completeDivisionLoad(2, flags: 0x202) { index, value in
      byteWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(byteWrites == [0: 0xaaaa_0000_bbbb_fffe])

  // The signed byte dividend INT16_MIN divided by -1 produces +32768,
  // outside AL's signed range. Dividend -128 divided by one is instead
  // exactly the negative quotient boundary INT8_MIN, with zero remainder.
  let minimum = try #require(
    x64Compare([0xf6, 0x3b], registers: [0: 0x8000]))
  #expect(minimum.completeDivisionLoad(0xff, flags: 0x202) { _, _ in } == .divideError)
  let negativeBoundary = try #require(
    x64Compare([0xf6, 0x3b], registers: [0: 0xff80]))
  var minimumWrites: [UInt64: UInt64] = [:]
  #expect(
    negativeBoundary.completeDivisionLoad(1, flags: 0x202) { index, value in
      minimumWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(minimumWrites == [0: 0x0080])

  // Unsigned word division overflows when DX reaches the divisor: 1:0 / 1
  // has quotient 2^16 rather than a representable word quotient.
  let wordOverflow = try #require(
    x64Compare([0x66, 0xf7, 0x33], registers: [0: 0, 2: 1]))
  #expect(wordOverflow.completeDivisionLoad(1, flags: 0x202) { _, _ in } == .divideError)

  // idiv dword [rbx]: EDX:EAX is the sign-extended dividend -7. Dividing
  // by three gives quotient -2 and remainder -1; both dword writes then
  // zero-extend in the architectural register images.
  let negative = try #require(
    x64Compare(
      [0xf7, 0x3b],
      registers: [0: 0xffff_ffff_ffff_fff9, 2: 0xffff_ffff_ffff_ffff]))
  var negativeWrites: [UInt64: UInt64] = [:]
  #expect(
    negative.completeDivisionLoad(3, flags: 0x202) { index, value in
      negativeWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(negativeWrites == [0: 0xffff_fffe, 2: 0xffff_ffff])

  // INT32_MIN / -1 overflows in dword form, while / 1 is exactly
  // representable as the negative quotient boundary.
  let dwordMinimum = try #require(
    x64Compare([0xf7, 0x3b], registers: [0: 0x8000_0000, 2: 0xffff_ffff]))
  #expect(dwordMinimum.completeDivisionLoad(0xffff_ffff, flags: 0x202) { _, _ in } == .divideError)
  var boundaryWrites: [UInt64: UInt64] = [:]
  #expect(
    dwordMinimum.completeDivisionLoad(1, flags: 0x202) { index, value in
      boundaryWrites[index] = value
    } == .completed(flags: 0x202))
  #expect(boundaryWrites == [0: 0x8000_0000, 2: 0])
}

@Test func x64MemorySourceDivisionCapturesExactlyAXAndDXBeforeExit() throws {
  let reads = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  reads.initialize(to: 0)
  defer { reads.deallocate() }
  let word = try #require(
    x64Compare(
      [0x66, 0xf7, 0x33], registers: [0: 0xaaaa_0000_bbbb_0001, 2: 0x5555_0000_dddd_0002],
      registerReads: reads))
  // The dividend pair is read once at decode time: AX and DX exactly.
  #expect(reads.pointee == 2)
  #expect(word.kind == .div && word.width == 2)
  _ = word.completeDivisionLoad(3, flags: 0x202) { _, _ in }
  #expect(reads.pointee == 2)

  let byteReads = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  byteReads.initialize(to: 0)
  defer { byteReads.deallocate() }
  _ = try #require(
    x64Compare([0xf6, 0x33], registers: [0: 0x1234], registerReads: byteReads))
  // A byte division's whole dividend is AX, so DX is neither an input nor
  // an output register and is not even observed.
  #expect(byteReads.pointee == 1)
}

@Test func x64MemorySourceMultiplyAndDivisionRefuseMalformedEvidenceExactly() {
  // NOT and NEG are memory-destination read-modify-write operations owned by
  // the ordered-pair decoder.
  #expect(x64Compare([0xf6, 0x13]) == nil)  // not byte [rbx]
  #expect(x64Compare([0xf7, 0x1b]) == nil)  // neg dword [rbx]
  // MUL, IMUL, DIV and IDIV never write memory, have no register-direct memory form
  // and carry no immediate after ModRM. Exact length evidence is decisive.
  #expect(x64Compare([0xf6, 0x23], qualification: 0x42) == nil)
  #expect(x64Compare([0xf6, 0xe3]) == nil)
  #expect(x64Compare([0xf0, 0xf6, 0x23]) == nil)
  #expect(x64Compare([0xf6, 0x23], length: 3) == nil)
  #expect(x64Compare([0xf6, 0x23], admitted: false) == nil)

  let reads = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  reads.initialize(to: 0)
  defer { reads.deallocate() }
  #expect(x64Compare([0xf0, 0xf6, 0x23], registers: [0: 1], registerReads: reads) == nil)
  #expect(reads.pointee == 0)
}

private func x64MemoryModify(
  _ bytes: [UInt8], qualification: UInt64 = 0x42, length: UInt64? = nil,
  address: UInt64 = 0xfeed_0000, longMode: Bool = true, defaultOperand16: Bool = false,
  flags: UInt64 = 0, registers: [UInt64: UInt64] = [:], admitted: Bool = true,
  registerReads: UnsafeMutablePointer<Int>? = nil
) -> X64MMIOMemoryModifyOperation? {
  X64MMIOMemoryModifyOperation(
    qualification: qualification,
    guestPhysicalAddress: address,
    instructionLength: length ?? UInt64(bytes.count),
    longMode: longMode,
    defaultOperand16: defaultOperand16,
    flags: flags,
    readGPR: {
      registerReads?.pointee += 1
      return registers[$0] ?? 0
    },
    fetch: { offset in
      let index = Int(offset)
      return index < bytes.count ? bytes[index] : nil
    },
    registered: { _, _ in admitted })
}

@Test func x64MemoryDestinationAddExposesOrderedReadThenComputedWrite() throws {
  // add [rbx], eax: memory is both the left operand and the destination.
  var access = try #require(
    x64MemoryModify([0x01, 0x03], registers: [0: 5]))
  #expect(access.kind == .add && access.width == 4 && access.instructionLength == 2)
  let read = access.readExit()
  #expect(read.reason == .mmio && !read.write)
  #expect(read.address == 0xfeed_0000 && read.width == 4)
  #expect(read.registerIndex == x64MMIONoTargetRegister && read.data == 0)
  #expect(access.writeExit() == nil)

  access.completeRead(7, flags: 2)
  let write = try #require(access.writeExit())
  #expect(write.write && write.address == read.address && write.width == 4)
  #expect(write.data == 12 && write.registerIndex == x64MMIONoTargetRegister)
  // Twelve has even low-byte parity; CF, AF, SF, ZF and OF are clear.
  #expect(access.finish() == 2 | 4)
  #expect(access.finish() == nil)
}

@Test func x64MemoryDestinationCapturesRegisterAndCarryAtFaultTime() throws {
  // adc [rbx], eax with incoming carry: 7 + 5 + 1 is thirteen.
  var adc = try #require(
    x64MemoryModify([0x11, 0x03], flags: 3, registers: [0: 5]))
  adc.completeRead(7, flags: 2)
  #expect(adc.writeExit()?.data == 13)
  #expect(adc.finish() == 2)

  // add [rbx], ah reads byte lane one of RAX. A machine-owner register write
  // after the fault cannot become the operand of this pending instruction.
  var highByte = try #require(
    x64MemoryModify([0x00, 0x23], registers: [0: 0x1200]))
  highByte.completeRead(1, flags: 2)
  #expect(highByte.writeExit()?.data == 0x13)
}

@Test func x64MemoryDestinationImmediateFormsDecodeWidthsAndOpcodesExactly() throws {
  // sub dword [rbx], imm8 1: zero minus one produces the width maximum.
  var shortImmediate = try #require(x64MemoryModify([0x83, 0x2b, 0x01]))
  #expect(shortImmediate.kind == .sub && shortImmediate.width == 4)
  #expect(shortImmediate.instructionLength == 3)
  shortImmediate.completeRead(0, flags: 2)
  #expect(shortImmediate.writeExit()?.data == 0xffff_ffff)
  #expect(shortImmediate.finish() == 2 | 1 | 4 | 0x10 | 0x80)

  // xor word [rbx], 0x00ff through the operand-size prefix.
  var wordImmediate = try #require(
    x64MemoryModify([0x66, 0x81, 0x33, 0xff, 0x00]))
  #expect(wordImmediate.kind == .xor && wordImmediate.width == 2)
  #expect(wordImmediate.instructionLength == 5)
  wordImmediate.completeRead(0xff00, flags: 2)
  #expect(wordImmediate.writeExit()?.data == 0xffff)

  // In the sixty-four-bit form the group-one immediate remains thirty-two
  // bits and is sign-extended to the access width.
  var wideImmediate = try #require(
    x64MemoryModify([0x48, 0x81, 0x2b, 0xff, 0xff, 0xff, 0xff]))
  #expect(wideImmediate.kind == .sub && wideImmediate.width == 8)
  #expect(wideImmediate.instructionLength == 7)
  wideImmediate.completeRead(0, flags: 2)
  #expect(wideImmediate.writeExit()?.data == 1)
  #expect(wideImmediate.finish() == 2 | 1 | 0x10)
}

@Test func x64MemoryDestinationUnaryFormsComposeExactFlags() throws {
  // inc dword [rbx]. CF is unusual among arithmetic flags because INC and
  // DEC preserve it; wrapping all bits still produces AF, PF and ZF.
  var inc = try #require(x64MemoryModify([0xff, 0x03], flags: 3))
  #expect(inc.kind == .inc && inc.width == 4 && inc.instructionLength == 2)
  inc.completeRead(0xffff_ffff, flags: 3)
  #expect(inc.writeExit()?.data == 0)
  #expect(inc.finish() == 0x57)

  // The positive-to-negative edge is the INC overflow case. REX.W extends
  // the same unary group to sixty-four bits.
  var incOverflow = try #require(x64MemoryModify([0x48, 0xff, 0x03], flags: 2))
  #expect(incOverflow.kind == .inc && incOverflow.width == 8 && incOverflow.instructionLength == 3)
  incOverflow.completeRead(0x7fff_ffff_ffff_ffff, flags: 2)
  #expect(incOverflow.writeExit()?.data == 0x8000_0000_0000_0000)
  #expect(incOverflow.finish() == 2 | 4 | 0x10 | 0x80 | 0x800)

  // The sixty-four-bit all-ones input wraps without overflowing the host
  // word while still preserving the incoming carry.
  var incWrapWide = try #require(x64MemoryModify([0x48, 0xff, 0x03], flags: 3))
  incWrapWide.completeRead(0xffff_ffff_ffff_ffff, flags: 3)
  #expect(incWrapWide.writeExit()?.data == 0)
  #expect(incWrapWide.finish() == 0x57)

  // dec byte [rbx]. A zero input borrows through the low nibble, preserves a
  // set incoming CF and produces a negative all-ones byte.
  var dec = try #require(x64MemoryModify([0xfe, 0x0b], flags: 3))
  #expect(dec.kind == .dec && dec.width == 1)
  dec.completeRead(0, flags: 3)
  #expect(dec.writeExit()?.data == 0xff)
  #expect(dec.finish() == 2 | 1 | 4 | 0x10 | 0x80)

  // neg dword [rbx] is subtraction from zero, so every nonzero input sets CF
  // while a zero input produces exactly PF+ZF without carry.
  var neg = try #require(x64MemoryModify([0xf7, 0x1b], flags: 2))
  #expect(neg.kind == .neg && neg.width == 4)
  neg.completeRead(1, flags: 2)
  #expect(neg.writeExit()?.data == 0xffff_ffff)
  #expect(neg.finish() == 2 | 1 | 4 | 0x10 | 0x80)

  var negZero = try #require(x64MemoryModify([0xf7, 0x1b], flags: 2))
  negZero.completeRead(0, flags: 2)
  #expect(negZero.writeExit()?.data == 0)
  #expect(negZero.finish() == 2 | 4 | 0x40)

  // not byte [rbx] writes the complement but architecturally leaves every
  // flag bit untouched, including CF and OF.
  var not = try #require(x64MemoryModify([0xf6, 0x13], flags: 2 | 1 | 0x800))
  #expect(not.kind == .not && not.width == 1)
  not.completeRead(0x0f, flags: 2 | 1 | 0x800)
  #expect(not.writeExit()?.data == 0xf0)
  #expect(not.finish() == 2 | 1 | 0x800)
}

@Test func x64MemoryDestinationBitOperationsExposeOrderedReadAndWrite() throws {
  // bts [rbx], rax with REX.W. As for BT, seventy selects bit six inside
  // the faulted qword because the bit-string displacement is already part
  // of the architectural fault address.
  var set = try #require(
    x64MemoryModify([0x48, 0x0f, 0xab, 0x03], registers: [0: 70]))
  #expect(set.kind == .bts && set.width == 8 && set.instructionLength == 4)
  #expect(set.readExit().write == false)
  set.completeRead(0, flags: 2 | 0x80)
  #expect(set.writeExit()?.data == 0x40)
  // The old bit was clear, so CF clears; unrelated undefined flags remain
  // the completion image rather than invented status arithmetic.
  #expect(set.finish() == 2 | 0x80)

  // btr [rbx], rax clears a set bit and carries the old one out.
  var reset = try #require(
    x64MemoryModify([0x48, 0x0f, 0xb3, 0x03], registers: [0: 6]))
  #expect(reset.kind == .btr && reset.width == 8)
  reset.completeRead(0x40, flags: 2)
  #expect(reset.writeExit()?.data == 0)
  #expect(reset.finish() == 3)

  // btc [rbx], rax complements the selected bit. Its read and write remain
  // separately visible device effects even when the result equals the old
  // memory image.
  var complement = try #require(
    x64MemoryModify([0x48, 0x0f, 0xbb, 0x03], registers: [0: 6]))
  #expect(complement.kind == .btc && complement.width == 8)
  complement.completeRead(0x40, flags: 2)
  #expect(complement.writeExit()?.data == 0)
  #expect(complement.finish() == 3)
}

@Test func x64MemoryDestinationBitImmediateFormsDecodeDigitsExactly() throws {
  // bts word [rbx], 3 (0f ba /5 ib). The operand-size prefix governs the
  // width of the bit-string unit even though the bit index is one byte.
  var set = try #require(
    x64MemoryModify([0x66, 0x0f, 0xba, 0x2b, 0x03]))
  #expect(set.kind == .bts && set.width == 2 && set.instructionLength == 5)
  set.completeRead(0, flags: 3)
  #expect(set.writeExit()?.data == 8)
  #expect(set.finish() == 2)

  var reset = try #require(
    x64MemoryModify([0x66, 0x0f, 0xba, 0x33, 0x03]))
  #expect(reset.kind == .btr && reset.width == 2)
  reset.completeRead(8, flags: 2)
  #expect(reset.writeExit()?.data == 0)
  #expect(reset.finish() == 3)

  var complement = try #require(
    x64MemoryModify([0x66, 0x0f, 0xba, 0x3b, 0x03]))
  #expect(complement.kind == .btc && complement.width == 2)
  complement.completeRead(0, flags: 3)
  #expect(complement.writeExit()?.data == 8)
  #expect(complement.finish() == 2)

  // Digit four is read-only BT; digits zero through three are not bit-string
  // operations. LOCK remains refused because independent exits cannot be
  // atomic against another device accessor.
  #expect(x64MemoryModify([0x0f, 0xba, 0x23, 0x03]) == nil)
  #expect(x64MemoryModify([0x0f, 0xba, 0x03, 0x03]) == nil)
  #expect(x64MemoryModify([0xf0, 0x0f, 0xab, 0x03]) == nil)
}

@Test func x64MemoryDestinationConsumesModRMAddressingBytesExactly() throws {
  // add [rbx + 0x12345678], eax with a four-byte displacement.
  let displaced = try #require(
    x64MemoryModify([0x01, 0x83, 0x78, 0x56, 0x34, 0x12], registers: [0: 1]))
  #expect(displaced.width == 4 && displaced.instructionLength == 6)

  // add eax, [rbx + rcx*4 + 0x20] has the same SIB/displacement shape in
  // memory-destination form.
  let sib = try #require(
    x64MemoryModify([0x01, 0x44, 0x8b, 0x20], registers: [0: 1]))
  #expect(sib.width == 4 && sib.instructionLength == 4)

  // In sixteen-bit address form mod zero rm six carries a sixteen-bit
  // displacement rather than a SIB byte.
  let legacy = try #require(
    x64MemoryModify(
      [0x01, 0x06, 0x34, 0x12], longMode: false, defaultOperand16: true,
      registers: [0: 1]))
  #expect(legacy.width == 2 && legacy.instructionLength == 4)
}

@Test func x64MemoryDestinationRefusesNonRepresentableShapesAndLateAuthority() throws {
  // A write bit is required for an unconditional memory-destination write,
  // instruction fetch and missing linear-address evidence are not data
  // accesses, and mod=3 is not memory.
  #expect(x64MemoryModify([0x01, 0x03], qualification: 0x41) == nil)
  #expect(x64MemoryModify([0x01, 0x03], qualification: 0x42 | 4) == nil)
  #expect(x64MemoryModify([0x01, 0x03], qualification: 2) == nil)
  #expect(x64MemoryModify([0x01, 0xc3]) == nil)
  // LOCK is atomic, and two independent exits cannot implement that stronger
  // contract; CMP and memory-source ALU forms are not memory writes.
  #expect(x64MemoryModify([0xf0, 0x01, 0x03]) == nil)
  #expect(x64MemoryModify([0x83, 0x3b, 0x01]) == nil)
  #expect(x64MemoryModify([0x03, 0x03]) == nil)
  // Unary group digits with control-transfer, TEST or multiplication effects
  // are not arithmetic on the faulting cell alone.
  #expect(x64MemoryModify([0xff, 0x13]) == nil)
  #expect(x64MemoryModify([0xf7, 0x03]) == nil)
  #expect(x64MemoryModify([0xf7, 0x23]) == nil)
  #expect(x64MemoryModify([0x01, 0x03], length: 3) == nil)
  #expect(x64MemoryModify([0x01], length: 1) == nil)
  #expect(x64MemoryModify([0x01, 0x03], admitted: false) == nil)

  let reads = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  reads.initialize(to: 0)
  defer { reads.deallocate() }
  #expect(x64MemoryModify([0xf0, 0x01, 0x03], registers: [0: 1], registerReads: reads) == nil)
  #expect(reads.pointee == 0)
}

@Test func x64MemoryDestinationAcceptsCombinedReadWriteFaultEvidence() throws {
  // Intel can report both access bits for the one architectural operand.
  // The write bit remains required, but the additional read bit is not a
  // contradiction of the instruction's two ordered effects.
  let access = try #require(
    x64MemoryModify([0x01, 0x03], qualification: 0x43, registers: [0: 1]))
  #expect(access.width == 4 && access.readExit().write == false)
}

@Test func x64MemorySourceImulWritesTruncatedProductAndExactOverflowFlags() throws {
  // imul eax, [rbx] (0f af /r). The register operand is both source and
  // destination, captured once at fault time.
  let access = try #require(
    x64Compare([0x0f, 0xaf, 0x03], registers: [0: 0xffff_ffff_0000_0004]))
  #expect(access.kind == .imul && access.width == 4 && access.register == 0)
  #expect(access.instructionLength == 3)
  // 4 * -3 is -12, exactly representable: CF and OF clear, and the
  // thirty-two-bit writeback zeroes the upper half of RAX.
  var written: UInt64 = 0xffff
  let flags = access.completeLoad(0xffff_fffd, flags: 2 | 1 | 0x800) { index, word in
    #expect(index == 0)
    written = word
  }
  #expect(written == 0xffff_fff4)
  // Undefined status flags preserve the completion image; CF and OF clear.
  #expect(flags == 2)

  // The same multiply one wider than the signed range sets CF and OF
  // together: 0x10000 * 0x10000 is 2^32, outside signed thirty-two bits.
  let overflow = try #require(
    x64Compare([0x0f, 0xaf, 0x03], registers: [0: 0x1_0000]))
  #expect(overflow.completeLoad(0x1_0000, flags: 2) == 2 | 1 | 0x800)
}

@Test func x64MemorySourceImulDecodesImmediateFormsExactly() throws {
  // imul eax, [rbx], imm8 (6b /r ib). The immediate sign-extends: -1 times
  // memory five is negative five.
  let shortImmediate = try #require(
    x64Compare([0x6b, 0x03, 0xff], registers: [0: 0xffff]))
  #expect(shortImmediate.kind == .imul && shortImmediate.width == 4)
  #expect(shortImmediate.instructionLength == 3)
  var written: UInt64 = 0
  _ = shortImmediate.completeLoad(5, flags: 2) { _, word in written = word }
  #expect(written == 0xffff_fffb)

  // imul eax, [rbx], imm32 (69 /r id).
  let wideImmediate = try #require(x64Compare([0x69, 0x03, 0xe8, 0x03, 0, 0]))
  #expect(wideImmediate.kind == .imul && wideImmediate.width == 4)
  #expect(wideImmediate.instructionLength == 6)
  // 1000 * 1000 does fit signed thirty-two bits.
  #expect(wideImmediate.completeLoad(1000, flags: 2) == 2)

  // The sixty-four-bit two-operand form multiplies full width; a product
  // outside signed sixty-four bits sets CF/OF while the truncated low half
  // is still the architectural result.
  let wide = try #require(
    x64Compare([0x48, 0x0f, 0xaf, 0x03], registers: [0: 0x1_0000_0000]))
  #expect(wide.width == 8)
  var wideWritten: UInt64 = 1
  let wideFlags = wide.completeLoad(0x1_0000_0000, flags: 2) { _, word in wideWritten = word }
  #expect(wideWritten == 0)
  #expect(wideFlags == 2 | 1 | 0x800)

  // IMUL never writes memory, so write-fault evidence cannot decode.
  #expect(x64Compare([0x0f, 0xaf, 0x03], qualification: 0x42) == nil)
  #expect(x64Compare([0x6b, 0x03, 0x01], qualification: 0x42) == nil)
}

@Test func x64MemorySourcePopcntCountsExactlyAndPublishesOnlyZeroEvidence() throws {
  // POPCNT is operand-sized: sixteen with 0x66, thirty-two by default and
  // sixty-four with REX.W. F3 is mandatory opcode evidence.
  let word = try #require(x64Compare([0x66, 0xf3, 0x0f, 0xb8, 0x03],
    registers: [0: 0x1122_3344_5566_7788]))
  #expect(word.kind == .popcnt && word.width == 2 && word.instructionLength == 5)
  let dword = try #require(x64Compare([0xf3, 0x0f, 0xb8, 0x03],
    registers: [0: UInt64.max]))
  #expect(dword.width == 4 && dword.instructionLength == 4)
  let qword = try #require(x64Compare([0xf3, 0x48, 0x0f, 0xb8, 0x03]))
  #expect(qword.width == 8 && qword.instructionLength == 5)
  // Operand-size and repeat-class bytes belong to independent prefix groups;
  // their relative order is not instruction evidence.
  let reversedWord = try #require(x64Compare([0xf3, 0x66, 0x0f, 0xb8, 0x03]))
  #expect(reversedWord.width == 2 && reversedWord.instructionLength == 5)

  // The count includes only the architectural memory width. Every status bit
  // clears except ZF, which reports whether that source was zero.
  var written: UInt64?
  let nonzero = word.completeLoad(0xffff_00af, flags: 2 | 0x8d5 | 0x202) { _, value in
    written = value
  }
  #expect(written == 0x1122_3344_5566_0006 && nonzero == 2 | 0x202)

  let zeroFlags = dword.completeLoad(0, flags: 2 | 0x8d5 | 0x202) { _, value in
    written = value
  }
  #expect(written == 0 && zeroFlags == 2 | 0x40 | 0x202)
}

@Test func x64MemorySourcePopcntRefusesMissingPrefixAndWrongShape() {
  // Without F3 the 0f b8 bytes are not POPCNT. The operation never writes
  // memory, never has a register-direct memory exit and requires exact fetch
  // and aperture evidence like every other represented operation.
  #expect(x64Compare([0x0f, 0xb8, 0x03]) == nil)
  #expect(x64Compare([0xf2, 0x0f, 0xb8, 0x03]) == nil)
  #expect(x64Compare([0xf3, 0x0f, 0xb8, 0x03], qualification: 0x42) == nil)
  #expect(x64Compare([0xf3, 0x0f, 0xb8, 0xc3]) == nil)
  #expect(x64Compare([0xf3, 0x0f, 0xb8, 0x03], length: 3) == nil)
  #expect(x64Compare([0xf3, 0x0f, 0xb8, 0x03], admitted: false) == nil)
}

@Test func x64MemorySourceAdxDecodesWidthsAndPublishesOnlyItsOwnCarryFlag() throws {
  // ADCX and ADOX share opcode f6 in the 0f38 map; the mandatory prefix
  // byte is opcode evidence. It is not a sixteen-bit operand-size override.
  let adcx = try #require(x64Compare([0x66, 0x0f, 0x38, 0xf6, 0x03],
    longMode: false, defaultOperand16: true, flags: 1,
    registers: [0: 0xffff_ffff_ffff_ffff]))
  #expect(adcx.kind == .adcx && adcx.width == 4 && adcx.instructionLength == 5)
  let adox = try #require(x64Compare([0xf3, 0x0f, 0x38, 0xf6, 0x03]))
  #expect(adox.kind == .adox && adox.width == 4)
  let wide = try #require(x64Compare([0x66, 0x48, 0x0f, 0x38, 0xf6, 0x03]))
  #expect(wide.kind == .adcx && wide.width == 8 && wide.instructionLength == 6)

  // ADCX consumes CF as it was when the instruction faulted. Its zero result
  // does not republish ZF or any other arithmetic flag; only CF is replaced.
  var written: UInt64?
  let flags = adcx.completeLoad(0, flags: 2 | 0x40 | 0x800) { index, value in
    #expect(index == 0)
    written = value
  }
  #expect(written == 0 && flags == 2 | 0x40 | 0x800 | 1)
}

@Test func x64MemorySourceAdxWideAndAdoxCarryEvidenceIsExact() throws {
  // A sixty-four-bit ADCX wraps with carry-out; the register result is the
  // low sixty-four bits and unrelated flags remain exactly the completion image.
  let wide = try #require(x64Compare([0x66, 0x48, 0x0f, 0x38, 0xf6, 0x03],
    flags: 1, registers: [0: UInt64.max]))
  var written: UInt64?
  let wideFlags = wide.completeLoad(0, flags: 2 | 0x40) { _, value in written = value }
  #expect(written == 0 && wideFlags == 2 | 0x40 | 1)

  // ADOX consumes fault-time OF and publishes the unsigned carry back only in
  // OF. CF and ZF survive unchanged even though this addition produces zero.
  let adox = try #require(x64Compare([0xf3, 0x0f, 0x38, 0xf6, 0x03],
    flags: 0x800, registers: [0: 0xffff_ffff]))
  written = nil
  let flags = adox.completeLoad(0, flags: 2 | 1 | 0x40) { _, value in written = value }
  #expect(written == 0 && flags == 2 | 1 | 0x40 | 0x800)

  // Without carry-out the one affected flag clears while every unrelated bit,
  // including the ordinary arithmetic status bits, remains untouched.
  let noCarry = try #require(x64Compare([0x66, 0x0f, 0x38, 0xf6, 0x03],
    flags: 0, registers: [0: 1]))
  let cleared = noCarry.completeLoad(1, flags: 2 | 1 | 0x40 | 0x800)
  #expect(cleared == 2 | 0x40 | 0x800)
}

@Test func x64MemorySourceAdxRefusesMissingOrWrongMandatoryPrefixAndShape() {
  // Bare f6, CRC32's F2 class, a write fault, register-direct ModRM and exact
  // length/aperture mismatch are never ADX memory-source arithmetic. ADCX and
  // ADOX do not write the memory operand.
  #expect(x64Compare([0x0f, 0x38, 0xf6, 0x03]) == nil)
  #expect(x64Compare([0xf2, 0x0f, 0x38, 0xf6, 0x03]) == nil)
  #expect(x64Compare([0x66, 0x0f, 0x38, 0xf6, 0x03], qualification: 0x42) == nil)
  #expect(x64Compare([0x66, 0x0f, 0x38, 0xf6, 0xc3]) == nil)
  #expect(x64Compare([0x66, 0x0f, 0x38, 0xf6, 0x03], length: 4) == nil)
  #expect(x64Compare([0x66, 0x0f, 0x38, 0xf6, 0x03], admitted: false) == nil)
  #expect(x64Compare([0x66, 0xf2, 0x0f, 0x38, 0xf6, 0x03]) == nil)
  #expect(x64Compare([0x66, 0xf3, 0x0f, 0x38, 0xf6, 0x03]) == nil)
  #expect(x64Compare([0xf3, 0x66, 0x0f, 0x38, 0xf6, 0x03]) == nil)
}

@Test func x64MemorySourceCrc32DecodesWidthsAndKeepsFlags() throws {
  // The F2 0f38 forms are one byte by opcode f0, and operand-sized by f1:
  // sixteen bits with 0x66, thirty-two otherwise and sixty-four with REX.W.
  let byte = try #require(x64Compare([0xf2, 0x0f, 0x38, 0xf0, 0x03]))
  #expect(byte.kind == .crc32 && byte.width == 1 && byte.instructionLength == 5)
  let word = try #require(x64Compare([0x66, 0xf2, 0x0f, 0x38, 0xf1, 0x03]))
  #expect(word.width == 2 && word.instructionLength == 6)
  let reversedWord = try #require(x64Compare([0xf2, 0x66, 0x0f, 0x38, 0xf1, 0x03]))
  #expect(reversedWord.width == 2 && reversedWord.instructionLength == 6)
  let dword = try #require(x64Compare([0xf2, 0x0f, 0x38, 0xf1, 0x03]))
  #expect(dword.width == 4 && dword.instructionLength == 5)
  let qword = try #require(x64Compare([0xf2, 0x48, 0x0f, 0x38, 0xf1, 0x03]))
  #expect(qword.width == 8 && qword.instructionLength == 6)

  // CRC32 affects no flag, including flags already changed by the machine
  // owner while the device-read completion was outstanding.
  var written: UInt64?
  let flags = byte.completeLoad(1, flags: 0x8d5) { index, word in
    #expect(index == 0)
    written = word
  }
  #expect(written == 0xf26b_8303 && flags == 0x8d5)
}

@Test func x64MemorySourceCrc32AccumulatesEachSourceWidthExactly() throws {
  // These remainders are the reflected CRC32C division of the exact source
  // width with an initial zero accumulator. Narrow sources contain no implicit
  // zero extension, while a sixty-four-bit source contributes all eight bytes.
  let word = try #require(x64Compare([0x66, 0xf2, 0x0f, 0x38, 0xf1, 0x03]))
  var written: UInt64?
  _ = word.completeLoad(0x5678, flags: 2) { _, value in written = value }
  #expect(written == 0x55c9_2a04)

  let dword = try #require(x64Compare([0xf2, 0x0f, 0x38, 0xf1, 0x03]))
  written = nil
  _ = dword.completeLoad(0x1234_5678, flags: 2) { _, value in written = value }
  #expect(written == 0xfa74_5634)

  let qword = try #require(x64Compare([0xf2, 0x48, 0x0f, 0x38, 0xf1, 0x03]))
  written = nil
  _ = qword.completeLoad(0x1234_5678, flags: 2) { _, value in written = value }
  #expect(written == 0x4a4a_6d17)
}

@Test func x64MemorySourceCrc32CapturesTheLowAccumulatorAndZeroesTheResultUpperHalf() throws {
  // REX.W makes the destination r64, but both the accumulator input and the
  // result are its low doubleword; bits sixty-three through thirty-two are
  // architectural zero after the instruction, never preserved.
  let access = try #require(
    x64Compare([0xf2, 0x48, 0x0f, 0x38, 0xf0, 0x03], registers: [0: UInt64.max]))
  var written: UInt64?
  _ = access.completeLoad(1, flags: 2) { _, value in written = value }
  #expect(written == 0x0000_0000_5fe9_2fad)

  // Without REX.W the destination is r32 and likewise zero-extends. Its ModRM
  // digit is an operand-sized register even though the memory source is a
  // byte: digit four is ESP, never the legacy high-byte AH lane.
  let espDestination = try #require(x64Compare([0xf2, 0x0f, 0x38, 0xf0, 0x23],
    registers: [4: 0xffff_ffff_0000_0000]))
  #expect(espDestination.register == 4)
  written = nil
  _ = espDestination.completeLoad(1, flags: 2) { index, value in
    #expect(index == 4)
    written = value
  }
  #expect(written == 0xf26b_8303)

  // REX.R extends that operand-sized destination index.
  let high = try #require(x64Compare([0xf2, 0x44, 0x0f, 0x38, 0xf0, 0x03]))
  #expect(high.register == 8 && high.width == 1)
}

@Test func x64MemorySourceCrc32RefusesWrongPrefixDirectionAndShape() {
  // Without F2 these opcode bytes are MOVBE's scalar moves, represented by
  // the MOV decoder; F3 is incoherent, writes never occur, register-direct
  // ModRM is not a memory fault, and exact length/aperture evidence remains
  // mandatory. Unknown 0f38 operations stay on the architectural escape path.
  #expect(x64Compare([0x0f, 0x38, 0xf0, 0x03]) == nil)
  #expect(x64Compare([0x0f, 0x38, 0xf1, 0x03]) == nil)
  #expect(x64Compare([0xf3, 0x0f, 0x38, 0xf0, 0x03]) == nil)
  #expect(x64Compare([0xf2, 0x0f, 0x38, 0xf0, 0x03], qualification: 0x42) == nil)
  #expect(x64Compare([0xf2, 0x0f, 0x38, 0xf0, 0xc3]) == nil)
  #expect(x64Compare([0xf2, 0x0f, 0x38, 0xf0, 0x03], length: 4) == nil)
  #expect(x64Compare([0xf2, 0x0f, 0x38, 0xf0, 0x03], admitted: false) == nil)
  #expect(x64Compare([0xf2, 0x0f, 0x38, 0xf6, 0x03]) == nil)
}

@Test func x64MemoryDestinationShiftsComposeOrderedEffectsAndExactFlags() throws {
  // shl dword [rbx], 1 (d1 /4). 0x40000000 << 1 sets SF and even low-byte
  // parity; CF is the shifted-out zero and count-one OF is MSB XOR CF.
  var shift = try #require(x64MemoryModify([0xd1, 0x23]))
  #expect(shift.kind == .shl && shift.width == 4 && shift.instructionLength == 2)
  #expect(!shift.readExit().write)
  shift.completeRead(0x4000_0000, flags: 2)
  #expect(shift.writeExit()?.data == 0x8000_0000)
  #expect(shift.finish() == 0x886)

  // shr dword [rbx], 1. Count-one OF is the original MSB.
  var right = try #require(x64MemoryModify([0xd1, 0x2b]))
  #expect(right.kind == .shr && right.width == 4)
  right.completeRead(0x8000_0000, flags: 2)
  #expect(right.writeExit()?.data == 0x4000_0000)
  #expect(right.finish() == 2 | 0x800 | 4)

  // sar dword [rbx], 1 replicates the sign bit and clears count-one OF.
  var arithmetic = try #require(x64MemoryModify([0xd1, 0x3b]))
  #expect(arithmetic.kind == .sar && arithmetic.width == 4)
  arithmetic.completeRead(0x8000_0001, flags: 2)
  #expect(arithmetic.writeExit()?.data == 0xc000_0000)
  // CF received the shifted-out one; SF set, low byte zero parity even.
  #expect(arithmetic.finish() == 2 | 1 | 4 | 0x80)
}

@Test func x64MemoryDestinationShiftCountsCaptureImmediateConstantAndCL() throws {
  // shl byte [rbx], imm8 (c0 /4 ib). The count is unsigned immediate data.
  var immediate = try #require(x64MemoryModify([0xc0, 0x23, 0x04]))
  #expect(immediate.kind == .shl && immediate.width == 1 && immediate.instructionLength == 3)
  immediate.completeRead(0x11, flags: 2)
  #expect(immediate.writeExit()?.data == 0x10)
  // 0x11 shifted left four times pushes the high nibble out one bit at a
  // time; the last bit out is one, and the result has odd low parity.
  #expect(immediate.finish() == 2 | 1)

  // shr dword [rbx], cl (d3 /5) captures CL once at fault time: RCX is
  // architectural register one.
  var counted = try #require(x64MemoryModify([0xd3, 0x2b], registers: [1: 4]))
  #expect(counted.kind == .shr && counted.width == 4)
  counted.completeRead(0x8f, flags: 2)
  #expect(counted.writeExit()?.data == 8)
  // Every iteration shifts a one out of the low end, so CF is set; eight
  // has odd low-byte parity and clears PF.
  #expect(counted.finish() == 2 | 1)

  // A masked count of zero performs no rotation and touches no flag, but
  // the memory effects of the instruction still complete in order.
  var zero = try #require(x64MemoryModify([0xc1, 0x23, 0x00], registers: [1: 0]))
  #expect(zero.kind == .shl && zero.width == 4)
  zero.completeRead(5, flags: 2 | 1 | 0x800)
  #expect(zero.writeExit()?.data == 5)
  #expect(zero.finish() == 2 | 1 | 0x800)
}

@Test func x64MemoryDestinationRotatesComposeExactCarryAndOverflow() throws {
  // rol byte [rbx], 1. The top bit rotates to the bottom and into CF.
  var rotateLeft = try #require(x64MemoryModify([0xc0, 0x03, 0x01]))
  #expect(rotateLeft.kind == .rol && rotateLeft.width == 1)
  rotateLeft.completeRead(0x81, flags: 2)
  #expect(rotateLeft.writeExit()?.data == 3)
  // CF is the result's low bit; count-one OF is MSB XOR CF, here zero XOR
  // one. Rotates never publish SF, ZF or PF.
  #expect(rotateLeft.finish() == 2 | 1 | 0x800)

  // rcr dword [rbx], 1 with incoming carry: the carry enters the top bit.
  // Count-one OF is architectural over the ORIGINAL destination and carry,
  // fixed before the rotation runs.
  var rotateCarryRight = try #require(x64MemoryModify([0xd1, 0x1b], flags: 3))
  #expect(rotateCarryRight.kind == .rcr && rotateCarryRight.width == 4)
  rotateCarryRight.completeRead(0, flags: 3)
  #expect(rotateCarryRight.writeExit()?.data == 0x8000_0000)
  // CF consumed the original zero low bit; OF is original-MSB zero XOR
  // original-carry one.
  #expect(rotateCarryRight.finish() == 2 | 0x800)

  // rcl dword [rbx], 1 rotates the original MSB into CF while the incoming
  // zero carry enters at the bottom; count-one OF uses the FINAL carry.
  var rotateCarryLeft = try #require(x64MemoryModify([0xd1, 0x13], flags: 2))
  #expect(rotateCarryLeft.kind == .rcl && rotateCarryLeft.width == 4)
  rotateCarryLeft.completeRead(0x8000_0000, flags: 2)
  #expect(rotateCarryLeft.writeExit()?.data == 0)
  #expect(rotateCarryLeft.finish() == 2 | 1 | 0x800)

  // ror byte [rbx], 1: the low bit rotates to the top and into CF.
  var rotateRight = try #require(x64MemoryModify([0xc0, 0x0b, 0x01]))
  #expect(rotateRight.kind == .ror && rotateRight.width == 1)
  rotateRight.completeRead(3, flags: 2)
  #expect(rotateRight.writeExit()?.data == 0x81)
  // CF is the result's top bit; count-one OF XORs the two top result bits.
  #expect(rotateRight.finish() == 2 | 1 | 0x800)
}

@Test func x64MemoryDestinationShiftRefusalsAndWidthsAreExact() throws {
  // Digit six has no architectural definition in group two.
  #expect(x64MemoryModify([0xd1, 0x33]) == nil)
  // LOCK makes the shift architecturally undefined, and two exits cannot be
  // atomic regardless.
  #expect(x64MemoryModify([0xf0, 0xd1, 0x23]) == nil)
  // Read-only evidence contradicts a memory-destination access.
  #expect(x64MemoryModify([0xd1, 0x23], qualification: 0x41) == nil)
  // A register-destination instruction cannot be the memory fault.
  #expect(x64MemoryModify([0xd1, 0xe3]) == nil)

  // The operand-size prefix selects the sixteen-bit form exactly.
  let word = try #require(x64MemoryModify([0x66, 0xd1, 0x23]))
  #expect(word.kind == .shl && word.width == 2 && word.instructionLength == 3)

  // REX.W selects the sixty-four-bit form, whose count mask is six bits.
  var wide = try #require(x64MemoryModify([0x48, 0xd1, 0x23]))
  #expect(wide.width == 8)
  wide.completeRead(0x4000_0000_0000_0000, flags: 2)
  #expect(wide.writeExit()?.data == 0x8000_0000_0000_0000)
  #expect(wide.finish() == 0x886)
}

@Test func x64MemoryDestinationXaddExchangesMemoryIntoTheRegister() throws {
  // xadd [rbx], eax (0f c1 /r). Memory gains the sum; the register receives
  // the original memory bytes.
  var exchange = try #require(
    x64MemoryModify([0x0f, 0xc1, 0x03], registers: [0: 5]))
  #expect(exchange.kind == .xadd && exchange.width == 4)
  #expect(exchange.instructionLength == 3)
  #expect(!exchange.readExit().write)
  exchange.completeRead(7, flags: 2)
  // Seven plus five is twelve, committed by the ordered write half.
  #expect(exchange.writeExit()?.data == 12)
  var written: UInt64 = 0
  let flags = exchange.finish { index, word in
    #expect(index == 0)
    written = word
  }
  #expect(written == 7)
  // Twelve has even low-byte parity; CF, AF, SF, ZF and OF are clear.
  #expect(flags == 2 | 4)
  #expect(exchange.finish() == nil)

  // The sixty-four-bit form with REX.W exchanges full width, and its
  // addition overflow publishes OF exactly.
  var wide = try #require(
    x64MemoryModify([0x48, 0x0f, 0xc1, 0x03], registers: [0: 1]))
  #expect(wide.kind == .xadd && wide.width == 8)
  wide.completeRead(0x7fff_ffff_ffff_ffff, flags: 2)
  #expect(wide.writeExit()?.data == 0x8000_0000_0000_0000)
  var wideWritten: UInt64 = 0
  let wideFlags = wide.finish { _, word in wideWritten = word }
  #expect(wideWritten == 0x7fff_ffff_ffff_ffff)
  #expect(wideFlags == 2 | 4 | 0x10 | 0x80 | 0x800)
}

@Test func x64MemoryDestinationXaddDecodesByteLanesExactly() throws {
  // xadd [rbx], al (0f c0 /r) is the byte form.
  var byte = try #require(
    x64MemoryModify([0x0f, 0xc0, 0x03], registers: [0: 0xff00]))
  #expect(byte.kind == .xadd && byte.width == 1)
  byte.completeRead(1, flags: 2)
  #expect(byte.writeExit()?.data == 1)
  // The original memory byte merges into the low lane of RAX while the
  // register's other bytes are preserved.
  var written: UInt64 = 0
  _ = byte.finish { _, word in written = word }
  #expect(written == 0xff01)

  // Without a REX byte register digit four is AH: the byte lane one of RAX.
  var highByte = try #require(
    x64MemoryModify([0x0f, 0xc0, 0x23], registers: [0: 0x1200]))
  #expect(highByte.kind == .xadd && highByte.width == 1)
  highByte.completeRead(0x30, flags: 2)
  // The addend was lane one's 0x12: 0x30 + 0x12 is 0x42.
  #expect(highByte.writeExit()?.data == 0x42)
  var highWritten: UInt64 = 0
  _ = highByte.finish { _, word in highWritten = word }
  #expect(highWritten == 0x3000)

  // Memory XCHG is implicitly atomic even without LOCK, so it stays on the
  // architectural escape path rather than becoming two independent device
  // transactions.
  #expect(x64MemoryModify([0x87, 0x03], registers: [0: 1]) == nil)
  #expect(x64MemoryModify([0x86, 0x03], registers: [0: 1]) == nil)
}

@Test func x64MemoryDestinationCompareExchangeEqualExposesReplacementWrite() throws {
  // cmpxchg [rbx], ecx (0f b1 /r with ModRM reg=1): RAX's low dword is the
  // comparison operand and ECX is the replacement datum captured at fault.
  var access = try #require(
    x64MemoryModify([0x0f, 0xb1, 0x0b], registers: [0: 7, 1: 5]))
  #expect(access.kind == .cmpxchg && access.width == 4 && access.instructionLength == 3)
  #expect(access.writeExit() == nil)
  access.completeRead(7, flags: 2)
  let write = try #require(access.writeExit())
  #expect(write.write && write.data == 5 && write.width == 4)
  var written = false
  let flags = access.finish { _, _ in written = true }
  // Equality leaves the accumulator untouched. The comparison result is
  // exactly zero: ZF and PF set, CF, AF, SF and OF clear over bit one.
  #expect(!written && flags == 2 | 4 | 0x40)
  #expect(access.finish() == nil)

  // Zero replacement data is still an owed write: the optional state is
  // presence of the second effect, never a nonzero sentinel.
  var zero = try #require(
    x64MemoryModify([0x0f, 0xb1, 0x0b], registers: [0: 7, 1: 0]))
  zero.completeRead(7, flags: 2)
  let zeroWrite = try #require(zero.writeExit())
  #expect(zeroWrite.write && zeroWrite.data == 0)
}

@Test func x64MemoryDestinationCompareExchangeFailureWritesBackMemory() throws {
  // CMPXCHG has the same write-class evidence requirement as every other
  // represented memory-destination operation: even a failed comparison
  // performs the architectural destination write, with the original bytes
  // as its data.
  #expect(x64MemoryModify([0x0f, 0xb1, 0x0b], qualification: 0x41, registers: [0: 7, 1: 5]) == nil)
  var access = try #require(
    x64MemoryModify([0x0f, 0xb1, 0x0b], registers: [0: 7, 1: 5]))
  access.completeRead(9, flags: 2)
  let write = try #require(access.writeExit())
  #expect(write.write && write.data == 9 && write.width == 4)
  var accumulator: UInt64 = 0
  var writtenIndex: UInt64 = x64MMIONoTargetRegister
  let flags = access.finish { index, word in
    writtenIndex = index
    accumulator = word
  }
  // Seven minus nine sets CF, AF and SF. The failing comparison writes the
  // device bytes into EAX, which zero-extends into RAX.
  #expect(writtenIndex == 0 && accumulator == 9)
  #expect(flags == 2 | 1 | 0x10 | 0x80)
}

@Test func x64MemoryDestinationCompareExchangeByteAndWideFormsAreExact() throws {
  // cmpxchg [rbx], ch: without REX register digit five is the byte lane
  // one of RCX. Its replacement datum is 0x12, while the comparison
  // accumulator remains AL rather than a high-byte accumulator.
  var byte = try #require(
    x64MemoryModify([0x0f, 0xb0, 0x2b], registers: [0: 0xff07, 1: 0x1200]))
  #expect(byte.kind == .cmpxchg && byte.width == 1)
  byte.completeRead(9, flags: 2)
  #expect(byte.writeExit()?.data == 9)
  var byteAccumulator: UInt64 = 0
  _ = byte.finish { _, word in byteAccumulator = word }
  // The failed comparison replaces only AL in the stopped RAX image.
  #expect(byteAccumulator == 0xff09)

  var equalByte = try #require(
    x64MemoryModify([0x0f, 0xb0, 0x2b], registers: [0: 0xff07, 1: 0x1200]))
  equalByte.completeRead(7, flags: 2)
  #expect(equalByte.writeExit()?.data == 0x12)

  // REX.W selects the qword form and extends the replacement register with
  // REX.R exactly as the other scalar integer forms do.
  var wide = try #require(
    x64MemoryModify([0x4c, 0x0f, 0xb1, 0x0b], registers: [0: 7, 9: 5]))
  #expect(wide.kind == .cmpxchg && wide.width == 8 && wide.instructionLength == 4)
  wide.completeRead(7, flags: 2)
  #expect(wide.writeExit()?.data == 5)
}

@Test func x64MemoryDestinationCompareExchangeBytePairUsesImplicitRegisterPairs() throws {
  // cmpxchg8b [rbx] (0f c7 /1). EDX:EAX is the accumulator and ECX:EBX the
  // replacement, each high dword first architecturally but little-endian in
  // the m64 memory datum.
  let accumulator: UInt64 = 0x1111_1111_2222_2222
  let replacement: UInt64 = 0x3333_3333_4444_4444
  let registers: [UInt64: UInt64] = [
    0: 0xffff_0000_2222_2222,
    1: 0xffff_0000_3333_3333,
    2: 0xffff_0000_1111_1111,
    3: 0xffff_0000_4444_4444,
  ]
  var equal = try #require(
    x64MemoryModify([0x0f, 0xc7, 0x0b], registers: registers))
  #expect(equal.kind == .cmpxchg8b && equal.width == 8 && equal.instructionLength == 3)
  equal.completeRead(accumulator, flags: 2 | 1 | 0x10 | 0x80)
  #expect(equal.writeExit()?.data == replacement)
  var equalRegisterWrite = false
  let equalFlags = equal.finish { _, _ in equalRegisterWrite = true }
  // Equality has no accumulator writeback. CF, AF and SF are unaffected;
  // only ZF is set.
  #expect(!equalRegisterWrite && equalFlags == 2 | 1 | 0x10 | 0x40 | 0x80)

  let memory: UInt64 = 0x5555_5555_6666_6666
  var failure = try #require(
    x64MemoryModify([0x0f, 0xc7, 0x0b], registers: registers))
  failure.completeRead(memory, flags: 2 | 1 | 0x40)
  // The destination write exists even though the comparison failed; its
  // datum is the original memory value.
  #expect(failure.writeExit()?.data == memory)
  var ax: UInt64 = 0
  var dx: UInt64 = 0
  let failureFlags = failure.finish { index, word in
    if index == 0 { ax = word }
    if index == 2 { dx = word }
  }
  #expect(ax == 0x6666_6666 && dx == 0x5555_5555)
  // CF is unaffected while ZF is cleared; no other status bit is computed.
  #expect(failureFlags == 2 | 1)

  // REX.W makes this encoding CMPXCHG16B, whose sixteen-byte datum cannot
  // travel in this scalar protocol; other group digits are not the form.
  #expect(x64MemoryModify([0x48, 0x0f, 0xc7, 0x0b], registers: registers) == nil)
  #expect(x64MemoryModify([0x0f, 0xc7, 0x33], registers: registers) == nil)
  // Operand-size bytes do not narrow the fixed m64 access, only the exact
  // instruction length.
  let fixedWidth = try #require(
    x64MemoryModify([0x66, 0x0f, 0xc7, 0x0b], registers: registers))
  #expect(fixedWidth.width == 8 && fixedWidth.instructionLength == 4)
}

private func x64String(
  _ bytes: [UInt8], qualification: UInt64 = 0x42, length: UInt64? = nil,
  address: UInt64 = 0xfeed_0000, longMode: Bool = true, defaultOperand16: Bool = false,
  flags: UInt64 = 2, registers: [UInt64: UInt64] = [:], admitted: Bool = true
) -> X64MMIOStringOperation? {
  X64MMIOStringOperation(
    qualification: qualification,
    guestPhysicalAddress: address,
    instructionLength: length ?? UInt64(bytes.count),
    longMode: longMode,
    defaultOperand16: defaultOperand16,
    flags: flags,
    readGPR: { registers[$0] ?? 0 },
    fetch: { offset in
      let index = Int(offset)
      return index < bytes.count ? bytes[index] : nil
    },
    registered: { _, _ in admitted })
}

@Test func x64StringStosDecodesStoreIterationAndRepeatsExactly() throws {
  // stos dword [rdi], eax without a repeat: one store exit carrying the
  // accumulator's low four bytes.
  let plain = try #require(x64String([0xab], registers: [0: 0xdead_beef, 7: 0x1000]))
  #expect(plain.kind == .stos && plain.width == 4 && plain.write)
  #expect(plain.instructionLength == 1)
  let record = plain.writeExit()
  #expect(record.write && record.data == 0xdead_beef)
  #expect(record.registerIndex == x64MMIONoTargetRegister)
  // Completing the store advances RDI by four and steps off the one-byte
  // instruction. RCX is untouched without a repeat prefix.
  var writes: [UInt64: UInt64] = [:]
  let step = plain.completeWrite { index, word in writes[index] = word }
  #expect(step == 1)
  #expect(writes[7] == 0x1004 && writes[1] == nil)

  // rep stos byte [rdi], al descending: DF is bit ten. The count decrements
  // and the index walks backward; a nonzero remaining count keeps the
  // program counter on the instruction.
  let repeated = try #require(
    x64String([0xf3, 0xaa], flags: 2 | 1 << 10, registers: [0: 0x41, 1: 3, 7: 0x2000]))
  #expect(repeated.kind == .stos && repeated.width == 1)
  #expect(repeated.instructionLength == 2)
  var repeatWrites: [UInt64: UInt64] = [:]
  let continueStep = repeated.completeWrite { index, word in repeatWrites[index] = word }
  #expect(continueStep == 0)
  #expect(repeatWrites[7] == 0x1fff && repeatWrites[1] == 2)

  // The final iteration's count reaches zero and the repetition ends.
  let final = try #require(
    x64String([0xf3, 0xaa], registers: [0: 0x41, 1: 1, 7: 0x2000]))
  #expect(final.completeWrite { _, _ in } == 2)
}

@Test func x64StringLodsComposesLoadWritebackAndIndexAdvance() throws {
  // lods eax, [rsi] reads four bytes into EAX, zeroing the upper half of
  // RAX, and advances RSI.
  let load = try #require(
    x64String([0xad], qualification: 0x41, registers: [0: 0xffff_ffff_0000_0000, 6: 0x3000]))
  #expect(load.kind == .lods && load.width == 4 && !load.write)
  #expect(!load.readExit().write)
  var writes: [UInt64: UInt64] = [:]
  let step = load.completeLoad(0x1234_5678, writeGPR: { index, word in writes[index] = word })
  #expect(step == 1)
  #expect(writes[0] == 0x1234_5678 && writes[6] == 0x3004)

  // The byte form merges only the low lane; the word form the low sixteen
  // bits through the operand-size prefix.
  let byte = try #require(
    x64String([0xac], qualification: 0x41, registers: [0: 0xff00, 6: 0x3000]))
  #expect(byte.width == 1)
  var byteWrites: [UInt64: UInt64] = [:]
  _ = byte.completeLoad(0x42, writeGPR: { index, word in byteWrites[index] = word })
  #expect(byteWrites[0] == 0xff42)

  let word = try #require(
    x64String([0x66, 0xad], qualification: 0x41, registers: [0: 0xffff_0000, 6: 0x3000]))
  #expect(word.width == 2 && word.instructionLength == 2)
  var wordWrites: [UInt64: UInt64] = [:]
  _ = word.completeLoad(0x1234, writeGPR: { index, word in wordWrites[index] = word })
  #expect(wordWrites[0] == 0xffff_1234)
}

@Test func x64StringScasPublishesComparisonFlagsAndRepeatTermination() throws {
  // repe scas byte [rdi], al: memory equal to the accumulator sets ZF, so
  // the equality repeat continues while the count remains.
  let equal = try #require(
    x64String([0xf3, 0xae], qualification: 0x41, registers: [0: 0x42, 1: 4, 7: 0x4000]))
  #expect(equal.kind == .scas && equal.width == 1)
  var writes: [UInt64: UInt64] = [:]
  let completion = equal.completeCompare(0x42, flags: 2) { index, word in writes[index] = word }
  // The zero flag is set and the repetition continues: the step is zero.
  #expect(completion.flags & 0x40 != 0)
  #expect(completion.step == 0)
  #expect(writes[7] == 0x4001 && writes[1] == 3)

  // repne scas with an equal comparison ends the repetition immediately.
  let repne = try #require(
    x64String([0xf2, 0xae], qualification: 0x41, registers: [0: 0x42, 1: 4, 7: 0x4000]))
  let ended = repne.completeCompare(0x42, flags: 2) { _, _ in }
  #expect(ended.step == 2)

  // repne scas with an unequal comparison continues while the count lasts.
  let unequal = repne.completeCompare(0x43, flags: 2) { _, _ in }
  #expect(unequal.step == 0)
}

@Test func x64StringDecodingRefusesContradictoryEvidenceExactly() throws {
  // LOCK with the plain string forms is architecturally undefined.
  #expect(x64String([0xf0, 0xab]) == nil)
  // REPNE has no meaning for STOS or LODS.
  #expect(x64String([0xf2, 0xab]) == nil)
  #expect(x64String([0xf2, 0xad], qualification: 0x41) == nil)
  // Direction evidence is exact: STOS is a write, LODS and SCAS reads.
  #expect(x64String([0xab], qualification: 0x41) == nil)
  #expect(x64String([0xac], qualification: 0x42) == nil)
  // MOV and CMPS are not string forms this representation covers.
  #expect(x64String([0xa5]) == nil)
  #expect(x64String([0xa7], qualification: 0x41) == nil)
  // A zero repeat count contradicts the fault: no access would happen.
  #expect(x64String([0xf3, 0xab], registers: [1: 0, 7: 0x1000]) == nil)
  #expect(x64String([0xab], admitted: false) == nil)
  // Exact length validation: trailing or missing bytes cannot decode.
  #expect(x64String([0xab], length: 2) == nil)
  #expect(x64String([0xf3], length: 1) == nil)
}

@Test func x64ConditionalMoveDecodesWidthsAndRegisterTargetsExactly() throws {
  // cmovne rax, [rbx]: REX.W selects the eight-byte form, opcode 0x45 the
  // not-equal predicate. Memory is the read-only source.
  let wide = try #require(x64Compare([0x48, 0x0f, 0x45, 0x03]))
  #expect(wide.kind == .cmov && wide.width == 8 && wide.instructionLength == 4)
  #expect(wide.register == 0)
  let record = wide.exit()
  #expect(record.reason == .mmio && !record.write && record.width == 8)
  #expect(record.registerIndex == 0 && record.data == 0)

  // cmove ecx, [rbx] without REX.W is the four-byte form.
  let word32 = try #require(x64Compare([0x0f, 0x44, 0x03]))
  #expect(word32.kind == .cmov && word32.width == 4)

  // The operand-size prefix selects the sixteen-bit form.
  let word16 = try #require(x64Compare([0x66, 0x0f, 0x44, 0x03]))
  #expect(word16.width == 2 && word16.instructionLength == 4)

  // REX.R extends the destination into the high register file: cmovs r9, [rbx].
  let extended = try #require(x64Compare([0x4c, 0x0f, 0x48, 0x0b]))
  #expect(extended.kind == .cmov && extended.width == 8 && extended.register == 9)
}

@Test func x64ConditionalMoveWritesOnlyWhenThePredicateHolds() throws {
  // cmovne rax, [rbx] decoded with ZF clear: the write happens.
  let notEqual = try #require(
    x64Compare([0x48, 0x0f, 0x45, 0x03], flags: 0x202, registers: [0: 0xdead]))
  var writes: [UInt64: UInt64] = [:]
  let completionFlags = notEqual.completeLoad(0x1234_5678, flags: 0x202) { index, word in
    writes[index] = word
  }
  #expect(writes[0] == 0x1234_5678)
  // No status flag ever changes: the completion image is exactly the
  // stopped image the machine owner supplied.
  #expect(completionFlags == 0x202)

  // The same instruction decoded with ZF set writes nothing at all.
  let equal = try #require(
    x64Compare([0x48, 0x0f, 0x45, 0x03], flags: 0x202 | 0x40, registers: [0: 0xdead]))
  var forbiddenWrites = 0
  let unchanged = equal.completeLoad(0x1234, flags: 0x202 | 0x40) { _, _ in
    forbiddenWrites += 1
  }
  #expect(forbiddenWrites == 0)
  #expect(unchanged == 0x202 | 0x40)
}

@Test func x64ConditionalMoveEvaluatesTheFaultTimeFlagImage() throws {
  // The predicate is fixed when the instruction faults: cmovne decoded
  // against a zero-set image never writes, even when the machine owner's
  // completion image clears ZF while the exit is outstanding.
  let frozen = try #require(
    x64Compare([0x48, 0x0f, 0x45, 0x03], flags: 2 | 0x40, registers: [0: 0xdead]))
  var forbiddenWrites = 0
  _ = frozen.completeLoad(0x1234, flags: 2) { _, _ in forbiddenWrites += 1 }
  #expect(forbiddenWrites == 0)

  // And the true case writes even when the completion image contradicts it.
  let frozenTrue = try #require(
    x64Compare([0x48, 0x0f, 0x45, 0x03], flags: 2, registers: [0: 0xdead]))
  var writes: [UInt64: UInt64] = [:]
  _ = frozenTrue.completeLoad(0x99, flags: 2 | 0x40) { index, word in writes[index] = word }
  #expect(writes[0] == 0x99)
}

@Test func x64ConditionalMoveWritebackWidthsAreExact() throws {
  // A true thirty-two-bit predicate write zero-extends into the full
  // register, exactly like every thirty-two-bit destination write.
  let zeroExtended = try #require(
    x64Compare([0x0f, 0x45, 0x03], flags: 2, registers: [0: 0xffff_ffff_0000_0000]))
  var writes32: [UInt64: UInt64] = [:]
  _ = zeroExtended.completeLoad(0x8000_0001, flags: 2) { index, word in writes32[index] = word }
  #expect(writes32[0] == 0x8000_0001)

  // The sixteen-bit form preserves the unaffected upper bits of the
  // destination image.
  let partial = try #require(
    x64Compare([0x66, 0x0f, 0x45, 0x03], flags: 2, registers: [0: 0xffff_ffff_0000]))
  var writes16: [UInt64: UInt64] = [:]
  _ = partial.completeLoad(0x1234, flags: 2) { index, word in writes16[index] = word }
  #expect(writes16[0] == 0xffff_ffff_1234)
}

@Test func x64ConditionalMoveEvaluatesEveryPredicateClass() throws {
  // cmovl r64, [rbx] (SF != OF): sign set and overflow clear is less-than.
  let less = try #require(x64Compare([0x48, 0x0f, 0x4c, 0x03], flags: 2 | 0x80))
  var lessWrites: [UInt64: UInt64] = [:]
  _ = less.completeLoad(0x55, flags: 2) { index, word in lessWrites[index] = word }
  #expect(lessWrites[0] == 0x55)

  // cmovge with the same sign-set/overflow-clear image writes nothing.
  let notLess = try #require(x64Compare([0x48, 0x0f, 0x4d, 0x03], flags: 2 | 0x80))
  var forbiddenWrites = 0
  _ = notLess.completeLoad(0x55, flags: 2) { _, _ in forbiddenWrites += 1 }
  #expect(forbiddenWrites == 0)

  // cmovbe (CF or ZF): either bit alone satisfies the unsigned predicate.
  let belowEqual = try #require(x64Compare([0x48, 0x0f, 0x46, 0x03], flags: 2 | 1))
  var beWrites: [UInt64: UInt64] = [:]
  _ = belowEqual.completeLoad(0x77, flags: 2) { index, word in beWrites[index] = word }
  #expect(beWrites[0] == 0x77)

  // cmova with carry set writes nothing even when zero is clear.
  let above = try #require(x64Compare([0x48, 0x0f, 0x47, 0x03], flags: 2 | 1))
  var forbiddenAbove = 0
  _ = above.completeLoad(0x77, flags: 2) { _, _ in forbiddenAbove += 1 }
  #expect(forbiddenAbove == 0)

  // cmovpe on even parity of the low byte predicate image.
  let parity = try #require(x64Compare([0x48, 0x0f, 0x4a, 0x03], flags: 2 | 4))
  var parityWrites: [UInt64: UInt64] = [:]
  _ = parity.completeLoad(0x88, flags: 2) { index, word in parityWrites[index] = word }
  #expect(parityWrites[0] == 0x88)
}

@Test func x64ConditionalMoveRefusesMalformedEvidenceExactly() {
  // A register-only encoding cannot be the memory fault.
  #expect(x64Compare([0x48, 0x0f, 0x45, 0xc3]) == nil)
  // CMOVcc never writes memory, so a write fault contradicts the decode.
  #expect(x64Compare([0x48, 0x0f, 0x45, 0x03], qualification: 0x42) == nil)
  // LOCK is undefined over every memory-source register form.
  #expect(x64Compare([0xf0, 0x48, 0x0f, 0x45, 0x03]) == nil)
  // Bytes outside a registered device never become an emulated effect.
  #expect(x64Compare([0x48, 0x0f, 0x45, 0x03], admitted: false) == nil)
  // Exact length validation: trailing or truncated encodings cannot decode.
  #expect(x64Compare([0x48, 0x0f, 0x45, 0x03], length: 5) == nil)
  #expect(x64Compare([0x48, 0x0f, 0x45], length: 3) == nil)
}

@Test func x64BitScanDecodesFormsAndCountsExactly() throws {
  // bsf rax, [rbx]: the unprefixed forward scan finds the least significant
  // set bit and clears ZF for a nonzero source.
  let forward = try #require(x64Compare([0x48, 0x0f, 0xbc, 0x03]))
  #expect(forward.kind == .bsf && forward.width == 8 && forward.instructionLength == 4)
  var forwardWrites: [UInt64: UInt64] = [:]
  let forwardFlags = forward.completeLoad(0x1000, flags: 2) { index, word in
    forwardWrites[index] = word
  }
  #expect(forwardWrites[0] == 12)
  #expect(forwardFlags & 0x40 == 0)

  // bsr rax, [rbx] finds the most significant set bit instead.
  let reverse = try #require(x64Compare([0x48, 0x0f, 0xbd, 0x03]))
  var reverseWrites: [UInt64: UInt64] = [:]
  _ = reverse.completeLoad(0x1000, flags: 2) { index, word in reverseWrites[index] = word }
  #expect(reverseWrites[0] == 12)
  var reverseWrites2: [UInt64: UInt64] = [:]
  _ = reverse.completeLoad(0x1_0000_0000, flags: 2) { index, word in reverseWrites2[index] = word }
  #expect(reverseWrites2[0] == 32)
}

@Test func x64BitScanZeroSourceSuppressesWritebackAndSetsZero() throws {
  // A zero source makes BSF write nothing at all while setting ZF; every
  // other status bit preserves the completion image exactly.
  let scan = try #require(
    x64Compare([0x48, 0x0f, 0xbc, 0x03], registers: [0: 0xdead_beef]))
  var forbiddenWrites = 0
  let flags = scan.completeLoad(0, flags: 2 | 0x800) { _, _ in forbiddenWrites += 1 }
  #expect(forbiddenWrites == 0)
  #expect(flags & 0x40 != 0)
  #expect(flags & 0x800 != 0)

  // A nonzero source writes exactly even when the value's only bit is the
  // top one, and preserves undefined flag evidence rather than inventing it.
  var writes: [UInt64: UInt64] = [:]
  let nonzero = scan.completeLoad(0x8000_0000_0000_0000, flags: 2 | 0x800) { index, word in
    writes[index] = word
  }
  #expect(writes[0] == 63)
  #expect(nonzero & 0x40 == 0 && nonzero & 0x800 != 0)
}

@Test func x64BitScanCountedFormsAreExactForEveryInput() throws {
  // tzcnt rax, [rbx]: the mandatory F3 byte names the counted form. A zero
  // source counts the whole width and sets CF with ZF clear.
  let trailing = try #require(x64Compare([0xf3, 0x48, 0x0f, 0xbc, 0x03]))
  #expect(trailing.kind == .tzcnt && trailing.width == 8 && trailing.instructionLength == 5)
  var zeroWrites: [UInt64: UInt64] = [:]
  let zeroFlags = trailing.completeLoad(0, flags: 2) { index, word in zeroWrites[index] = word }
  #expect(zeroWrites[0] == 64)
  #expect(zeroFlags & 1 != 0 && zeroFlags & 0x40 == 0)

  // A source with bit zero set counts zero, clearing CF and setting ZF.
  var lowWrites: [UInt64: UInt64] = [:]
  let lowFlags = trailing.completeLoad(0x1, flags: 2) { index, word in lowWrites[index] = word }
  #expect(lowWrites[0] == 0)
  #expect(lowFlags & 1 == 0 && lowFlags & 0x40 != 0)

  // lzcnt ecx, [rbx] without REX.W counts in thirty-two bits and the
  // writeback zero-extends into the full register.
  let leading = try #require(
    x64Compare([0xf3, 0x0f, 0xbd, 0x03], registers: [0: 0xffff_ffff_0000_0000]))
  #expect(leading.kind == .lzcnt && leading.width == 4)
  var leadWrites: [UInt64: UInt64] = [:]
  _ = leading.completeLoad(0x8000_0000, flags: 2) { index, word in leadWrites[index] = word }
  #expect(leadWrites[0] == 0)
  var zeroLead: [UInt64: UInt64] = [:]
  let zeroLeadFlags = leading.completeLoad(0, flags: 2) { index, word in zeroLead[index] = word }
  #expect(zeroLead[0] == 32)
  #expect(zeroLeadFlags & 1 != 0)
}

@Test func x64BitScanRefusesMalformedEvidenceExactly() {
  // Register-only encodings and write faults contradict the read shape.
  #expect(x64Compare([0x48, 0x0f, 0xbc, 0xc3]) == nil)
  #expect(x64Compare([0x48, 0x0f, 0xbc, 0x03], qualification: 0x42) == nil)
  // Bytes outside a registered device never become an emulated scan.
  #expect(x64Compare([0x48, 0x0f, 0xbc, 0x03], admitted: false) == nil)
  // Exact length validation applies to the prefixed forms too.
  #expect(x64Compare([0xf3, 0x48, 0x0f, 0xbc, 0x03], length: 6) == nil)
}

@Test func x64BmiAndNotDecodesOperandsAndPublishesExactFlags() throws {
  // Encodings generated by the x86_64 LLVM assembler: andn eax, ecx, [rbx].
  // Memory is the second source, while the VEX.vvvv register is inverted
  // before the conjunction. The destination is independent of both inputs.
  let access = try #require(
    x64Compare([0xc4, 0xe2, 0x70, 0xf2, 0x03], registers: [1: 0x3333]))
  #expect(access.kind == .andn && access.width == 4)
  #expect(access.register == 0 && access.instructionLength == 5)
  #expect(access.exit().registerIndex == 0)

  var writes: [UInt64: UInt64] = [:]
  let flags = access.completeLoad(0x0f0f, flags: 0x202 | 1 | 4 | 0x10 | 0x800) { index, word in
    writes[index] = word
  }
  #expect(writes[0] == 0x0c0c)
  // CF and OF clear, ZF and SF publish the nonzero positive result, and
  // the architecturally undefined PF/AF bits deterministically retain the
  // completion image beside the unrelated interrupt bit.
  #expect(flags == 0x202 | 4 | 0x10)

  // andn r9, r10, [rbx]: VEX.R extends the ModRM destination and W1 makes
  // the memory access sixty-four bits.
  let wide = try #require(
    x64Compare([0xc4, 0x62, 0xa8, 0xf2, 0x0b], registers: [10: 0]))
  #expect(wide.width == 8 && wide.register == 9)
  var wideWrites: [UInt64: UInt64] = [:]
  let wideFlags = wide.completeLoad(0x8000_0000_0000_0001, flags: 2) { index, word in
    wideWrites[index] = word
  }
  #expect(wideWrites[9] == 0x8000_0000_0000_0001)
  #expect(wideFlags & 0x80 != 0 && wideFlags & 0x40 == 0)
}

@Test func x64BmiAndNotRefusesMalformedEvidenceExactly() {
  // A write fault, register-direct ModRM, VEX.L=1, a wrong prefix class
  // and an unregistered aperture are all contradictory or escape-path
  // evidence rather than an emulated ANDN.
  #expect(x64Compare([0xc4, 0xe2, 0x70, 0xf2, 0x03], qualification: 0x42) == nil)
  #expect(x64Compare([0xc4, 0xe2, 0x70, 0xf2, 0xc3]) == nil)
  #expect(x64Compare([0xc4, 0xe2, 0x74, 0xf2, 0x03]) == nil)
  #expect(x64Compare([0xc4, 0xe2, 0x71, 0xf2, 0x03]) == nil)
  #expect(x64Compare([0xc4, 0xe2, 0x70, 0xf2, 0x03], admitted: false) == nil)
  // VEX replaces the operand-size, repeat and REX prefix spaces. Those bytes
  // cannot precede it in an instruction that reached memory, even if another
  // legacy byte later cancels REX's width effect. Segment and address-size
  // selection are the only legacy prefix classes that remain valid evidence.
  #expect(x64Compare([0x66, 0xc4, 0xe2, 0x70, 0xf2, 0x03]) == nil)
  #expect(x64Compare([0xf3, 0xc4, 0xe2, 0x70, 0xf2, 0x03]) == nil)
  #expect(x64Compare([0x40, 0x64, 0xc4, 0xe2, 0x70, 0xf2, 0x03]) == nil)
  #expect(x64Compare([0x64, 0xc4, 0xe2, 0x70, 0xf2, 0x03]) != nil)
  #expect(x64Compare([0x67, 0xc4, 0xe2, 0x70, 0xf2, 0x03]) != nil)
  // MULX is the F2 prefix class of opcode f6; the same opcode in another
  // prefix class is contradictory evidence. Exact instruction lengths are
  // still required of every accepted encoding.
  #expect(x64Compare([0xc4, 0xe2, 0x7a, 0xf6, 0x13]) == nil)
  #expect(x64Compare([0xc4, 0xe2, 0x70, 0xf2, 0x03], length: 6) == nil)
}

@Test func x64BmiLowestSetBitOperationsUseVvvvDestinationsAndExactFlags() throws {
  // blsi r11, [rbx]. This VM form's destination is the VEX.vvvv field;
  // ModRM digit three is opcode evidence, not a register.
  let isolate = try #require(x64Compare([0xc4, 0xe2, 0xa0, 0xf3, 0x1b]))
  #expect(isolate.kind == .blsi && isolate.width == 8 && isolate.register == 11)
  var isolateWrites: [UInt64: UInt64] = [:]
  let isolateFlags = isolate.completeLoad(0x1000, flags: 2 | 0x800) { index, word in
    isolateWrites[index] = word
  }
  #expect(isolateWrites[11] == 0x1000)
  #expect(isolateFlags & 1 != 0 && isolateFlags & 0x40 == 0 && isolateFlags & 0x800 == 0)

  // A zero source isolates nothing: BLSI clears CF and sets ZF.
  var zeroWrites: [UInt64: UInt64] = [:]
  let zeroFlags = isolate.completeLoad(0, flags: 2) { index, word in zeroWrites[index] = word }
  #expect(zeroWrites[11] == 0)
  #expect(zeroFlags & 1 == 0 && zeroFlags & 0x40 != 0)

  // blsmsk eax, [rbx], digit two. A zero source produces the all-ones mask,
  // sets CF and publishes SF from the thirty-two-bit result; the register
  // write itself zero-extends into RAX.
  let mask = try #require(
    x64Compare([0xc4, 0xe2, 0x78, 0xf3, 0x13], registers: [0: 0xffff_ffff_0000_0000]))
  #expect(mask.kind == .blsmsk && mask.width == 4 && mask.register == 0)
  var maskWrites: [UInt64: UInt64] = [:]
  let maskFlags = mask.completeLoad(0, flags: 2) { index, word in maskWrites[index] = word }
  #expect(maskWrites[0] == 0xffff_ffff)
  #expect(maskFlags & 1 != 0 && maskFlags & 0x80 != 0 && maskFlags & 0x40 == 0)
  var nonzeroMask: [UInt64: UInt64] = [:]
  _ = mask.completeLoad(0x10, flags: 2) { index, word in nonzeroMask[index] = word }
  #expect(nonzeroMask[0] == 0x1f)

  // blsr eax, [rbx], digit one: resetting the lowest set bit of 0x18 leaves
  // 0x10, while CF reports that the source was nonzero.
  let reset = try #require(x64Compare([0xc4, 0xe2, 0x78, 0xf3, 0x0b]))
  #expect(reset.kind == .blsr && reset.register == 0)
  var resetWrites: [UInt64: UInt64] = [:]
  let resetFlags = reset.completeLoad(0x18, flags: 2) { index, word in resetWrites[index] = word }
  #expect(resetWrites[0] == 0x10)
  #expect(resetFlags & 1 == 0 && resetFlags & 0x40 == 0)

  // Digit zero is not a BLS opcode extension.
  #expect(x64Compare([0xc4, 0xe2, 0x78, 0xf3, 0x03]) == nil)
}

@Test func x64BmiBitFieldOperationsCaptureControlAndPublishExactFlags() throws {
  // bextr eax, [rbx], ecx. The control register supplies start in bits
  // seven through zero and length in bits fifteen through eight.
  let extract = try #require(
    x64Compare([0xc4, 0xe2, 0x70, 0xf7, 0x03], registers: [1: 0x0804]))
  #expect(extract.kind == .bextr && extract.width == 4 && extract.register == 0)
  var writes: [UInt64: UInt64] = [:]
  let flags = extract.completeLoad(0x1234_5678, flags: 2 | 1 | 4 | 0x80 | 0x800) { index, word in
    writes[index] = word
  }
  #expect(writes[0] == 0x67)
  // CF, OF and ZF are defined; SF, AF and PF are architecturally undefined
  // and deterministically preserved by this composition.
  #expect(flags == 2 | 4 | 0x80)

  // A start at the operand width extracts nothing and sets ZF.
  let outOfRange = try #require(
    x64Compare([0xc4, 0xe2, 0x70, 0xf7, 0x03], registers: [1: 0x0420]))
  var zeroWrites: [UInt64: UInt64] = [:]
  let zeroFlags = outOfRange.completeLoad(0xffff_ffff, flags: 2) { index, word in
    zeroWrites[index] = word
  }
  #expect(zeroWrites[0] == 0)
  #expect(zeroFlags & 0x40 != 0)

  // bzhi r8, [rbx], r9: an index inside the width clears the high bits;
  // an index of exactly the width leaves memory unchanged and sets CF.
  let zeroHigh = try #require(
    x64Compare([0xc4, 0x62, 0xb0, 0xf5, 0x03], registers: [9: 8]))
  #expect(zeroHigh.kind == .bzhi && zeroHigh.width == 8 && zeroHigh.register == 8)
  var lowWrites: [UInt64: UInt64] = [:]
  _ = zeroHigh.completeLoad(0x1234, flags: 2) { index, word in lowWrites[index] = word }
  #expect(lowWrites[8] == 0x34)

  let saturated = try #require(
    x64Compare([0xc4, 0x62, 0xb0, 0xf5, 0x03], registers: [9: 64]))
  var unchanged: [UInt64: UInt64] = [:]
  let saturatedFlags = saturated.completeLoad(0x1234, flags: 2) { index, word in
    unchanged[index] = word
  }
  #expect(unchanged[8] == 0x1234)
  #expect(saturatedFlags & 1 != 0)
}

@Test func x64BmiParallelBitOperationsUseMemoryAsMaskAndPreserveFlags() throws {
  // pdep eax, ecx, [rbx]. The low bits of RCX deposit into the set-bit
  // positions of the memory mask in ascending order.
  let deposit = try #require(
    x64Compare([0xc4, 0xe2, 0x73, 0xf5, 0x03], registers: [1: 0x5]))
  #expect(deposit.kind == .pdep && deposit.width == 4 && deposit.register == 0)
  var depositWrites: [UInt64: UInt64] = [:]
  let depositFlags = deposit.completeLoad(0x91, flags: 0x202 | 1 | 0x40) { index, word in
    depositWrites[index] = word
  }
  #expect(depositWrites[0] == 0x81)
  #expect(depositFlags == 0x202 | 1 | 0x40)

  // pext eax, ecx, [rbx] uses the same mask in the opposite direction:
  // memory bits zero and seven select set source bits, compacting them to
  // output bits zero and two.
  let extract = try #require(
    x64Compare([0xc4, 0xe2, 0x72, 0xf5, 0x03], registers: [1: 0x85]))
  #expect(extract.kind == .pext)
  var extractWrites: [UInt64: UInt64] = [:]
  let extractFlags = extract.completeLoad(0x91, flags: 0x202 | 0x800) { index, word in
    extractWrites[index] = word
  }
  #expect(extractWrites[0] == 5)
  #expect(extractFlags == 0x202 | 0x800)

  // pdep r10, r11, [rbx] proves the high-register namespaces in both the
  // destination and VEX.vvvv source positions, with W1 selecting m64.
  let wide = try #require(
    x64Compare([0xc4, 0x62, 0xa3, 0xf5, 0x13], registers: [11: 3]))
  #expect(wide.width == 8 && wide.register == 10)
  var wideWrites: [UInt64: UInt64] = [:]
  _ = wide.completeLoad(0x8000_0000_0000_0001, flags: 2) { index, word in wideWrites[index] = word }
  #expect(wideWrites[10] == 0x8000_0000_0000_0001)
}

@Test func x64BmiFlaglessRotatesAndShiftsAreExact() throws {
  // rorx eax, [rbx], 7. The immediate is captured as the operation input
  // and the architectural count is masked to five bits for the dword form.
  let rotate = try #require(x64Compare([0xc4, 0xe3, 0x7b, 0xf0, 0x03, 0x07]))
  #expect(rotate.kind == .rorx && rotate.width == 4 && rotate.instructionLength == 6)
  var rotateWrites: [UInt64: UInt64] = [:]
  let rotateFlags = rotate.completeLoad(0x8000_0001, flags: 0x202 | 1 | 0x40) { index, word in
    rotateWrites[index] = word
  }
  #expect(rotateWrites[0] == 0x0300_0000)
  #expect(rotateFlags == 0x202 | 1 | 0x40)

  // sarxq r15, [rbx], r8: arithmetic right propagation preserves the sign
  // bit while shifting in exactly the count-masked number of positions.
  let arithmetic = try #require(
    x64Compare([0xc4, 0x62, 0xba, 0xf7, 0x3b], registers: [8: 1]))
  #expect(arithmetic.kind == .sarx && arithmetic.width == 8 && arithmetic.register == 15)
  var arithmeticWrites: [UInt64: UInt64] = [:]
  _ = arithmetic.completeLoad(0x8000_0000_0000_0002, flags: 2) { index, word in
    arithmeticWrites[index] = word
  }
  #expect(arithmeticWrites[15] == 0xc000_0000_0000_0001)

  // shlxq r9, [rbx], r10. Sixty-five is the architectural count one after
  // the six-bit qword count mask, not a saturating shift out of range.
  let left = try #require(
    x64Compare([0xc4, 0x62, 0xa9, 0xf7, 0x0b], registers: [10: 65]))
  #expect(left.kind == .shlx && left.register == 9)
  var leftWrites: [UInt64: UInt64] = [:]
  _ = left.completeLoad(1, flags: 2) { index, word in leftWrites[index] = word }
  #expect(leftWrites[9] == 2)

  // shrxq r11, [rbx], r12 performs the logical form and, like all three
  // variable shifts, leaves every flag bit untouched even for a zero result.
  let right = try #require(
    x64Compare([0xc4, 0x62, 0x9b, 0xf7, 0x1b], registers: [12: 4]))
  #expect(right.kind == .shrx && right.register == 11)
  var rightWrites: [UInt64: UInt64] = [:]
  let rightFlags = right.completeLoad(0x1230, flags: 0x202 | 1 | 0x40) { index, word in
    rightWrites[index] = word
  }
  #expect(rightWrites[11] == 0x123)
  #expect(rightFlags == 0x202 | 1 | 0x40)

  // RORX's VEX.vvvv field is reserved as encoded all-ones; decoding it as a
  // register operand would be invented behavior.
  #expect(x64Compare([0xc4, 0xe3, 0x73, 0xf0, 0x03, 0x07]) == nil)
}

@Test func x64BmiMulxWritesIndependentHalvesInArchitecturalOrder() throws {
  // mulx eax, ecx, [rbx]. EDX is the implicit multiplicand, memory is the
  // multiplier, ECX receives the low half and EAX the high half. Neither
  // destination is an input and no flag bit participates in either direction.
  let multiply = try #require(
    x64Compare([0xc4, 0xe2, 0x73, 0xf6, 0x03], registers: [2: 0x1234_5678]))
  #expect(multiply.kind == .mulx && multiply.width == 4 && multiply.register == 0)
  var writes: [UInt64: UInt64] = [:]
  let inputFlags = UInt64(0x202) | 1 | 4 | 0x10 | 0x40 | 0x80 | 0x800
  let flags = multiply.completeLoad(0x9abc_def0, flags: inputFlags) { index, word in
    writes[index] = word
  }
  #expect(writes[1] == 0x242d_2080)
  #expect(writes[0] == 0x0b00_ea4e)
  #expect(flags == inputFlags)

  // mulx r9, r10, [rbx]: the low-half VEX destination can itself be a high
  // register, while VEX.R extends the independent high-half destination.
  let wide = try #require(
    x64Compare([0xc4, 0x62, 0xab, 0xf6, 0x0b], registers: [2: UInt64.max]))
  #expect(wide.width == 8 && wide.register == 9)
  var wideWrites: [UInt64: UInt64] = [:]
  _ = wide.completeLoad(2, flags: 2) { index, word in wideWrites[index] = word }
  #expect(wideWrites[10] == 0xffff_ffff_ffff_fffe)
  #expect(wideWrites[9] == 1)

  // mulx eax, eax, [rbx] has both destinations in one register. The low-half
  // write is architecturally overwritten by the high-half write; three times
  // four therefore retires zero, not twelve.
  let aliased = try #require(
    x64Compare([0xc4, 0xe2, 0x7b, 0xf6, 0x03], registers: [2: 3]))
  var aliasedWrites: [UInt64: UInt64] = [:]
  _ = aliased.completeLoad(4, flags: 2) { index, word in aliasedWrites[index] = word }
  #expect(aliasedWrites[0] == 0)

  // The protected/compatibility form has the same thirty-two-bit width even
  // when VEX.W is set; outside sixty-four-bit mode W carries no width meaning.
  let protected = try #require(
    x64Compare([0xc4, 0xe2, 0xf3, 0xf6, 0x03], longMode: false, registers: [2: 3]))
  #expect(protected.kind == .mulx && protected.width == 4)
}

@Test func x64BmiProtectedModeUsesThirtyTwoBitsAndIgnoresNon64Extensions() throws {
  // The same canonical three-byte VEX encodings are valid outside
  // sixty-four-bit mode when the first payload byte's ModRM mode bits are
  // three. BMI has no sixteen-bit operand form: neither the default operand
  // size nor VEX.W changes the architectural thirty-two-bit access there.
  let protected = try #require(
    x64Compare([0xc4, 0xe2, 0xf0, 0xf2, 0x03], longMode: false, registers: [0: 0]))
  #expect(protected.kind == .andn && protected.width == 4 && protected.register == 0)
  let legacy16 = try #require(
    x64Compare(
      [0xc4, 0xe2, 0x70, 0xf2, 0x03], longMode: false, defaultOperand16: true,
      registers: [1: 0x3333]))
  #expect(legacy16.width == 4)

  // In non-64-bit modes the high bit of a register-bearing VEX.vvvv field is
  // not an eighth register bit. This byte differs from the canonical ECX
  // encoding only in that ignored bit, so its arithmetic input is still ECX.
  let highVvvv = try #require(
    x64Compare([0xc4, 0xe2, 0x30, 0xf2, 0x03], longMode: false, registers: [1: 0x3333]))
  var writes: [UInt64: UInt64] = [:]
  _ = highVvvv.completeLoad(0x0f0f, flags: 2) { index, word in writes[index] = word }
  #expect(writes[0] == 0x0c0c)

  // The B bit of the first payload byte likewise has no register meaning in
  // the mode, but does not change the ModRM mode bits that distinguish VEX
  // from LES. BLSI's ignored high vvvv bit still leaves EAX as destination.
  let ignoredB = try #require(
    x64Compare([0xc4, 0xc2, 0x70, 0xf2, 0x03], longMode: false, registers: [1: 0x3333]))
  #expect(ignoredB.kind == .andn && ignoredB.width == 4)
  let highDestination = try #require(
    x64Compare([0xc4, 0xe2, 0x38, 0xf3, 0x1b], longMode: false))
  #expect(highDestination.kind == .blsi && highDestination.register == 0)

  // If the first payload byte's mode bits are not three, the leading C4 is
  // the legacy LES opcode rather than VEX. LES has independent register and
  // segment destinations and remains outside this fixed-one-register exit
  // protocol. RORX's reserved vvvv field is exact even in this mode: its
  // upper bit is not an ignored register-number bit.
  #expect(x64Compare([0xc4, 0x62, 0x70, 0xf2, 0x03], longMode: false) == nil)
  #expect(x64Compare([0xc4, 0xe3, 0x3b, 0xf0, 0x03, 0x07], longMode: false) == nil)
}
