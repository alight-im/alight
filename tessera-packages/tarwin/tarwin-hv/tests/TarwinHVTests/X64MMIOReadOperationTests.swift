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
  // A write bit is required, instruction fetch and missing linear-address
  // evidence are not data accesses, and mod=3 is not memory.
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
