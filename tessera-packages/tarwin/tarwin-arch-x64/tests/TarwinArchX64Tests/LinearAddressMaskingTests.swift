import Testing
import TarwinArchX64

@Test func linearAddressMaskingModesUseTheirExactCR3Encoding() {
  #expect(X64LinearAddressMaskingMode.disabled.cr3Bits == 0)
  #expect(X64LinearAddressMaskingMode.user57.cr3Bits == UInt64(1) << 61)
  #expect(X64LinearAddressMaskingMode.user48.cr3Bits == UInt64(1) << 62)
  #expect(X64LinearAddressMaskingMode(cr3Value: 0) == .disabled)
  #expect(X64LinearAddressMaskingMode(cr3Value: UInt64(1) << 61) == .user57)
  #expect(X64LinearAddressMaskingMode(cr3Value: UInt64(1) << 62) == .user48)
  #expect(X64LinearAddressMaskingMode(cr3Value: X64LinearAddressMaskingMode.cr3ModeMask) == nil)

  #expect(x64LinearAddressMaskingSupported(cpuid7Subleaf1EAX: UInt64(1) << 26))
  #expect(!x64LinearAddressMaskingSupported(cpuid7Subleaf1EAX: 0))
}

@Test func linearAddressMaskingUntagsOnlyTheArchitecturalMetadataBits() {
  let base = UInt64(1) << 32
  let tag57 = UInt64(0x2a) << 57
  let tag48 = UInt64(0x2a5a) << 48

  #expect(X64LinearAddressMaskingMode.user57.metadataBitCount == 6)
  #expect(X64LinearAddressMaskingMode.user48.metadataBitCount == 15)
  #expect(X64LinearAddressMaskingMode.user57.untagged(base | tag57) == base)
  #expect(X64LinearAddressMaskingMode.user48.untagged(base | tag48) == base)
  #expect(X64LinearAddressMaskingMode.disabled.untagged(base | tag57) == base | tag57)

  // Bit 63 is the canonical-half bit, never metadata, in either mode.
  #expect(X64LinearAddressMaskingMode.user57.untagged((UInt64(1) << 63) | tag57) == UInt64(1) << 63)
  #expect(X64LinearAddressMaskingMode.user48.untagged((UInt64(1) << 63) | tag48) == UInt64(1) << 63)

  #expect(X64LinearAddressMaskingMode.user57.metadata(in: base | tag57) == 0x2a)
  #expect(X64LinearAddressMaskingMode.user48.metadata(in: base | tag48) == 0x2a5a)
  #expect(X64LinearAddressMaskingMode.user57.applyingMetadata(0x3f, to: base) == base | (UInt64(0x3f) << 57))
  #expect(X64LinearAddressMaskingMode.user48.applyingMetadata(0x7fff, to: base) == base | (UInt64(0x7fff) << 48))
  #expect(X64LinearAddressMaskingMode.user57.applyingMetadata(0x40, to: base) == nil)
  #expect(X64LinearAddressMaskingMode.user48.applyingMetadata(0x8000, to: base) == nil)
  #expect(X64LinearAddressMaskingMode.disabled.applyingMetadata(1, to: base) == nil)
  #expect(X64LinearAddressMaskingMode.disabled.applyingMetadata(0, to: base) == base)
}

@Test func linearAddressMaskingCanonicalityUsesTheUntaggedUserAddress() {
  let base = UInt64(1) << 32
  let tagged57 = base | (UInt64(1) << 57)
  let tagged48 = base | (UInt64(1) << 48)

  #expect(x64LamUserAddressCanonical(tagged57, la57: false, mode: .user57))
  #expect(x64LamUserAddressCanonical(tagged48, la57: false, mode: .user48))
  #expect(!x64LamUserAddressCanonical(tagged57, la57: false, mode: .disabled))
  #expect(x64LamUntaggedUserAddress(tagged57, la57: false, mode: .user57) == base)

  // U57 masks only 62...57: bit 48 remains a real address bit. It is a valid
  // five-level user address but outside the four-level user half.
  #expect(!x64LamUserAddressCanonical(tagged48, la57: false, mode: .user57))
  #expect(x64LamUserAddressCanonical(tagged48, la57: true, mode: .user57))

  // Bit 63 survives masking, so a kernel-half or noncanonical input does not
  // become a user address merely because lower metadata bits are removed.
  let upper = (UInt64(1) << 63) | tagged57
  #expect(!x64LamUserAddressCanonical(upper, la57: false, mode: .user57))
  #expect(x64LamUntaggedUserAddress(upper, la57: false, mode: .user57) == nil)
}

@Test func userByteSpanValidationAppliesTheSelectedLamModeBeforeRangeArithmetic() {
  let range = UInt64(1 << 32)..<UInt64(1 << 40)
  let tagged = range.lowerBound | (UInt64(0x2a) << 57)

  #expect(x64UserByteSpanValid(address: tagged, count: 8, in: range, lam: .user57))
  #expect(!x64UserByteSpanValid(address: tagged, count: 8, in: range))
  #expect(!x64UserByteSpanValid(address: tagged, count: 8, in: range, lam: .disabled))
  #expect(x64UserByteSpanValid(address: tagged, count: 0, in: range, lam: .disabled))

  let nearEnd = (range.upperBound - 8) | (UInt64(0x3f) << 57)
  #expect(x64UserByteSpanValid(address: nearEnd, count: 8, in: range, lam: .user57))
  #expect(!x64UserByteSpanValid(address: nearEnd, count: 9, in: range, lam: .user57))

  // U48 removes bit 48 as metadata; U57 leaves it as an address bit outside
  // this low range. This keeps mode selection observable in validation.
  let bit48Tagged = range.lowerBound | (UInt64(1) << 48)
  #expect(x64UserByteSpanValid(address: bit48Tagged, count: 1, in: range, lam: .user48))
  #expect(!x64UserByteSpanValid(address: bit48Tagged, count: 1, in: range, lam: .user57))
}

@Test func cr3EncodingCarriesOneAddressSpacesLamMode() {
  let root: UInt64 = 0x100000
  #expect(
    x64CR3Value(
      rootPhysical: root, paBits: 52, pcid: 5, pcidEnabled: true, noFlush: true,
      lam: .user57)
      == (UInt64(1) << 63) | (UInt64(1) << 61) | root | 5)
  #expect(
    x64CR3Value(
      rootPhysical: root, paBits: 52, pcid: 0, pcidEnabled: false, noFlush: false,
      lam: .user48)
      == (UInt64(1) << 62) | root)
  #expect(
    X64LinearAddressMaskingMode(
      cr3Value: x64CR3Value(
        rootPhysical: root, paBits: 52, pcid: 0, pcidEnabled: false, noFlush: false,
        lam: .user48)!) == .user48)
}

@Test func optionalMachineEvidenceIncludesAndIntersectsLinearAddressMasking() {
  let row = UInt64(1) << 26
  let evidence = X64OptionalMachineFeatureEvidence(
    cpuid7EBX: 0, cpuid7EDX: 0, cpuid7Subleaf1EAX: row, cpuid7Subleaf1EDX: 0,
    xsaveSubleaf0EAX: x64XSaveOrdinaryComponentMask, xsaveSubleaf1EAX: 0,
    avx10Subleaf0EBX: 0)
  #expect(evidence.linearAddressMasking)

  let without = X64OptionalMachineFeatureEvidence(
    cpuid7EBX: 0, cpuid7EDX: 0, cpuid7Subleaf1EAX: 0, cpuid7Subleaf1EDX: 0,
    xsaveSubleaf0EAX: x64XSaveOrdinaryComponentMask, xsaveSubleaf1EAX: 0,
    avx10Subleaf0EBX: 0)
  #expect(!without.linearAddressMasking)
  #expect(!evidence.intersected(with: without).linearAddressMasking)
  #expect(evidence.intersected(with: evidence).linearAddressMasking)
}

@Test func userWordCopiesAccessTheUntaggedAddressInTheSelectedLamMode() {
  let base: UInt64 = 1 << 32
  let range = base..<(base + 4096)
  let tagged = base | (UInt64(0x2a) << 57)
  var output = [UInt64](repeating: 0, count: 2)
  var readAddresses: [UInt64] = []
  let copied = output.withUnsafeMutableBufferPointer { words in
    copyX64UserWords(from: tagged, range: range, into: words, lam: .user57) { address, out in
      readAddresses.append(address)
      out.pointee = address
      return true
    }
  }
  #expect(copied)
  #expect(readAddresses == [base, base + 8])
  #expect(output == [base, base + 8])

  var writeAddresses: [UInt64] = []
  let input: [UInt64] = [1, 2]
  let written = input.withUnsafeBufferPointer { words in
    writeX64UserWords(to: tagged, range: range, from: words, lam: .user57) { address, _ in
      writeAddresses.append(address)
      return true
    }
  }
  #expect(written)
  #expect(writeAddresses == [base, base + 8])

  output.withUnsafeMutableBufferPointer { words in
    #expect(!copyX64UserWords(from: tagged, range: range, into: words) { _, _ in true })
  }
}
