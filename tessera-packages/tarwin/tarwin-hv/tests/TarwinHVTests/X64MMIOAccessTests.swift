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
