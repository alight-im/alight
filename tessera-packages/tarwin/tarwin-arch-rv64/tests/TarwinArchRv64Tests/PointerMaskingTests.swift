import TarwinArchRv64
import Testing

@Test func pointerMaskEncodingAdmitsOnlyRatifiedPMMValues() {
  #expect(Rv64PointerMaskLength.disabled.pmmEncoding == 0)
  #expect(Rv64PointerMaskLength.seven.pmmEncoding == 2)
  #expect(Rv64PointerMaskLength.sixteen.pmmEncoding == 3)
  #expect(Rv64PointerMaskLength(pmmEncoding: 0) == .disabled)
  #expect(Rv64PointerMaskLength(pmmEncoding: 2) == .seven)
  #expect(Rv64PointerMaskLength(pmmEncoding: 3) == .sixteen)
  #expect(Rv64PointerMaskLength(pmmEncoding: 1) == nil)
  #expect(Rv64PointerMaskLength(pmmEncoding: 4) == nil)
  #expect(rv64UserPointerMaskIsProfileSelectable(.disabled))
  #expect(rv64UserPointerMaskIsProfileSelectable(.seven))
  #expect(!rv64UserPointerMaskIsProfileSelectable(.sixteen))
}

@Test func environmentFieldReplacementPreservesUnrelatedCSRState() {
  let unrelated = UInt64(1) | (1 << 2) | (1 << 3) | (3 << 4) | (1 << 6) | (1 << 7)
    | (1 << 8) | (1 << 31) | (1 << 34) | (1 << 63)
  let seven = rv64EnvironmentConfiguration(unrelated, userPointerMask: .seven)
  #expect(rv64UserPointerMask(senvcfg: seven) == .seven)
  #expect(seven & ~Rv64PointerMaskingFields.environmentPMMMask == unrelated)

  let disabled = rv64EnvironmentConfiguration(seven, userPointerMask: .disabled)
  #expect(rv64UserPointerMask(senvcfg: disabled) == .disabled)
  #expect(disabled == unrelated)

  let reserved = unrelated | (1 << 32)
  #expect(rv64UserPointerMask(senvcfg: reserved) == nil)
  #expect(rv64GuestSupervisorPointerMask(henvcfg: reserved) == nil)
}

@Test func hypervisorUserPointerMaskUsesTheHUPMMFieldOnly() {
  #expect(rv64HypervisorUserPointerMask(hstatus: 0) == .disabled)
  #expect(rv64HypervisorUserPointerMask(hstatus: 2 << 48) == .seven)
  #expect(rv64HypervisorUserPointerMask(hstatus: 3 << 48) == .sixteen)
  #expect(rv64HypervisorUserPointerMask(hstatus: 1 << 48) == nil)
  // The same encoding in the environment-configuration position is not HUPMM.
  #expect(rv64HypervisorUserPointerMask(hstatus: 2 << 32) == .disabled)
}

@Test func virtualAndPhysicalTransformationsMatchTheArchitecturalWorkedExample() {
  let effective: UInt64 = 0xabff_ffff_1234_5678
  #expect(rv64PointerMaskTransformVirtual(effective, mask: .seven) == 0xffff_ffff_1234_5678)
  #expect(rv64PointerMaskTransformPhysical(effective, mask: .seven) == 0x01ff_ffff_1234_5678)
  #expect(rv64PointerMaskTransformVirtual(effective, mask: .disabled) == effective)
  #expect(rv64PointerMaskTransformPhysical(effective, mask: .disabled) == effective)

  // PMLEN=16 uses bit 47 as the virtual sign source. With that bit clear the
  // upper sixteen bits disappear; with it set they become one.
  let lowSign: UInt64 = 0xbeef_0000_1234_5000
  #expect(rv64PointerMaskTransformVirtual(lowSign, mask: .sixteen) == 0x0000_0000_1234_5000)
  #expect(rv64PointerMaskTransformPhysical(lowSign, mask: .sixteen) == 0x0000_0000_1234_5000)
  let highSign = lowSign | (UInt64(1) << 47)
  #expect(rv64PointerMaskTransformVirtual(highSign, mask: .sixteen) == 0xffff_8000_1234_5000)
  #expect(rv64PointerMaskTransformPhysical(highSign, mask: .sixteen) == 0x0000_8000_1234_5000)
}

@Test func transformedUserByteSpansAcceptTagsAndRejectUpperHalfAliases() {
  let base = UInt64(1) << 32
  let range = base..<(base + 4096)
  let tagged = base + (UInt64(0x55) << 57) + 24
  #expect(rvUserByteSpanValid(address: tagged, count: 32, in: range, pointerMask: .seven))
  #expect(!rvUserByteSpanValid(address: tagged, count: 32, in: range))

  // The end proof is still exact after transformation, not merely a nonzero
  // start in the user range: the untagged start is 24 bytes into the range,
  // so exactly 4072 bytes fit and one more does not.
  #expect(rvUserByteSpanValid(address: tagged, count: 4072, in: range, pointerMask: .seven))
  #expect(!rvUserByteSpanValid(address: tagged, count: 4073, in: range, pointerMask: .seven))

  // Bit 56 is the PMLEN=7 sign source. Setting it makes the transformed
  // address upper-half canonical state, which must not become a user alias.
  let upperSource = base + (UInt64(1) << 56)
  #expect(!rvUserByteSpanValid(address: upperSource, count: 8, in: range, pointerMask: .seven))

  // No access means no validation and no transformation requirement, even for
  // an input that would otherwise be malformed.
  #expect(rvUserByteSpanValid(address: UInt64.max, count: 0, in: range, pointerMask: .seven))
}

@Test func userWordCopiesUseTheTransformedAddressForEveryAccess() throws {
  let base = UInt64(1) << 32
  let range = base..<(base + 4096)
  let tagged = base + (UInt64(0x2a) << 57)
  var output = [UInt64](repeating: 0, count: 2)
  var seen: [UInt64] = []
  let copied = output.withUnsafeMutableBufferPointer { words in
    copyRvUserWords(from: tagged, range: range, pointerMask: .seven, into: words) { address, out in
      seen.append(address)
      out.pointee = address
      return true
    }
  }
  #expect(copied)
  #expect(seen == [base, base + 8])
  #expect(output == [base, base + 8])

  var stored: [UInt64] = []
  let input: [UInt64] = [11, 22]
  let written = input.withUnsafeBufferPointer { words in
    writeRvUserWords(to: tagged, range: range, pointerMask: .seven, from: words) { address, value in
      stored.append(address ^ UInt64(value))
      return true
    }
  }
  #expect(written)
  #expect(stored == [base ^ 11, (base + 8) ^ 22])

  // An unmasked caller sees the tag bits as part of the architectural address
  // and rejects the span rather than copying through a kernel-selected alias.
  output.withUnsafeMutableBufferPointer { words in
    #expect(!copyRvUserWords(from: tagged, range: range, into: words) { _, _ in true })
  }
}

@Test func transformationsAreExactAcrossTheSevenBitTagPopulation() {
  // Independently recompute the sign replication for a dense population of
  // tag and sign combinations rather than comparing the implementation with
  // one fixed constant. The operation remains constant-cost: one shift/mask
  // sequence for every input.
  for tag in stride(from: UInt64(0), through: 127, by: 17) {
    for signBit in [UInt64(0), 1] {
      let low: UInt64 = 0x0123_4567_89ab & ((UInt64(1) << 56) - 1)
      let input = (tag << 57) | (signBit << 56) | low
      var expected = input & ((UInt64(1) << 57) - 1)
      if signBit != 0 { expected |= UInt64.max << 57 }
      #expect(rv64PointerMaskTransformVirtual(input, mask: .seven) == expected)
      #expect(rv64PointerMaskTransformPhysical(input, mask: .seven) == input & ((UInt64(1) << 57) - 1))
    }
  }
}
