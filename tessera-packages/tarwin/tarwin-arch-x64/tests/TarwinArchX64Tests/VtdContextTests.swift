import Testing

@testable import TarwinArchX64

private func tableStorage() -> UnsafeMutableRawBufferPointer {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  return storage
}

@Test func vtdSourceIDKeepsBusDeviceAndFunctionTogether() throws {
  let source = try #require(X64VtdSourceID(bus: 0x92, device: 17, function: 5))
  #expect(source.bus == 0x92)
  #expect(source.device == 17)
  #expect(source.function == 5)
  #expect(source.contextIndex == 17 * 8 + 5)
  #expect(X64VtdSourceID(rawValue: source.rawValue) == source)
  #expect(X64VtdSourceID(bus: 1, device: 32, function: 0) == nil)
  #expect(X64VtdSourceID(bus: 1, device: 0, function: 8) == nil)
}

@Test func vtdRootEntryRoundTripsOnlyExactArchitecturalImages() throws {
  let physical: UInt64 = 0x32000
  let entry = try #require(X64VtdRootEntry.present(
    contextTablePhysical: physical, hostAddressBits: 40))
  let storage = tableStorage()
  defer { storage.deallocate() }

  #expect(x64WriteVtdRootEntry(into: storage, entry: entry, bus: 0x51))
  #expect(x64ReadVtdRootEntry(
    from: UnsafeRawBufferPointer(storage), bus: 0x51, hostAddressBits: 40) == entry)
  #expect(x64ReadVtdRootEntry(
    from: UnsafeRawBufferPointer(storage), bus: 0x52, hostAddressBits: 40) == .absent)

  // A reserved low bit or nonzero upper qword is malformed evidence rather
  // than an implementation-specific extension to be adopted.
  storage.storeBytes(of: entry.low | 2, toByteOffset: Int(0x51) * 16, as: UInt64.self)
  #expect(x64ReadVtdRootEntry(
    from: UnsafeRawBufferPointer(storage), bus: 0x51, hostAddressBits: 40) == nil)
  storage.storeBytes(of: entry.low, toByteOffset: Int(0x51) * 16, as: UInt64.self)
  storage.storeBytes(of: UInt64(1), toByteOffset: Int(0x51) * 16 + 8, as: UInt64.self)
  #expect(x64ReadVtdRootEntry(
    from: UnsafeRawBufferPointer(storage), bus: 0x51, hostAddressBits: 40) == nil)

  #expect(X64VtdRootEntry(low: 0, high: 0, hostAddressBits: 40) == .absent)
  #expect(X64VtdRootEntry(low: physical, high: 0, hostAddressBits: 40) == nil)
}

@Test func vtdTablePagesMustFitHostWidthExactly() {
  #expect(x64VtdTablePageValid(4096, hostAddressBits: 32))
  #expect(x64VtdTablePageValid((UInt64(1) << 32) - 4096, hostAddressBits: 32))
  #expect(!x64VtdTablePageValid(UInt64(1) << 32, hostAddressBits: 32))
  #expect(!x64VtdTablePageValid((UInt64(1) << 32) - 2048, hostAddressBits: 32))
  #expect(!x64VtdTablePageValid(0, hostAddressBits: 40))
  #expect(!x64VtdTablePageValid(2048, hostAddressBits: 40))
  #expect(!x64VtdTablePageValid(4096, hostAddressBits: 31))
  #expect(!x64VtdTablePageValid(4096, hostAddressBits: 53))
}

@Test func vtdContextEntryRoundTripPreservesOwnershipFacts() throws {
  let source = X64VtdSourceID(rawValue: 0x2c3)
  let entry = try #require(X64VtdContextEntry.present(
    translationRootPhysical: 0x1f000,
    translationType: .multiLevel,
    addressWidth: .fortyEightBit,
    domainID: 0x1234,
    maxDomainID: 0x3fff,
    faultProcessingDisabled: true,
    hostAddressBits: 42))
  let storage = tableStorage()
  defer { storage.deallocate() }

  #expect(x64WriteVtdContextEntry(into: storage, entry: entry, source: source))
  let read = x64ReadVtdContextEntry(
    from: UnsafeRawBufferPointer(storage), source: source,
    maxDomainID: 0x3fff, hostAddressBits: 42)
  #expect(read == entry)
  #expect(read?.isPresent == true)

  // The non-present publication image carries every ownership field so the
  // final present-bit store has no accompanying implicit state.
  #expect(entry.inactivePublicationQwords.low == entry.low & ~UInt64(1))
  #expect(entry.inactivePublicationQwords.high == entry.high)
  #expect(X64VtdContextEntry.absent.inactivePublicationQwords.low == 0)

  // The same serialized image is refused when unit domain-width evidence no
  // longer contains the domain it names.
  #expect(x64ReadVtdContextEntry(
    from: UnsafeRawBufferPointer(storage), source: source,
    maxDomainID: 0x1233, hostAddressBits: 42) == nil)
}

@Test func vtdContextEntryRejectsMalformedAndReservedState() throws {
  let valid = try #require(X64VtdContextEntry.present(
    translationRootPhysical: 0x45000,
    translationType: .multiLevel,
    addressWidth: .fortyEightBit,
    domainID: 7,
    maxDomainID: 7,
    hostAddressBits: 48))

  #expect(X64VtdContextEntry(low: 0, high: 0, maxDomainID: 7, hostAddressBits: 48) == .absent)
  #expect(X64VtdContextEntry(low: valid.low, high: valid.high, maxDomainID: 7, hostAddressBits: 48) == valid)
  // Low bits four through eleven are reserved outside the type field.
  #expect(X64VtdContextEntry(low: valid.low | 0x10, high: valid.high, maxDomainID: 7, hostAddressBits: 48) == nil)
  // Address-width encoding five is reserved, as are software-available bits
  // in Tarwin's exact machine image.
  #expect(X64VtdContextEntry(low: valid.low, high: 5 | (UInt64(7) << 8), maxDomainID: 7, hostAddressBits: 48) == nil)
  #expect(X64VtdContextEntry(low: valid.low, high: valid.high | 8, maxDomainID: 7, hostAddressBits: 48) == nil)
  #expect(X64VtdContextEntry(low: valid.low, high: valid.high | (UInt64(1) << 24), maxDomainID: 7, hostAddressBits: 48) == nil)
  #expect(X64VtdContextEntry(low: valid.low & ~UInt64(1), high: valid.high, maxDomainID: 7, hostAddressBits: 48) == nil)
  #expect(X64VtdContextEntry(low: valid.low, high: 0, maxDomainID: 7, hostAddressBits: 48) == nil)
}

@Test func vtdFourLevelContextConvenienceUsesTheBuiltRoot() throws {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 16384, alignment: 4096)
  defer { backing.deallocate() }
  let physical: UInt64 = 0x60000
  guard var translation = VtdTranslation(
    backing: backing, physical: physical, apertureLimit: UInt64(1) << 39)
  else {
    Issue.record("translation root")
    return
  }
  let inserted = translation.insert(iova: 0x100000, physical: 0x800000, permissions: 3)
  #expect(inserted)
  guard let root = translation.finish() else {
    Issue.record("finish")
    return
  }
  guard let entry = X64VtdContextEntry.fourLevelTranslation(
    root, domainID: 19, maxDomainID: 31, hostAddressBits: 40)
  else {
    Issue.record("context entry")
    return
  }
  guard case .present(let rootPhysical, let type, let width, let domain, let faults) = entry else {
    Issue.record("not present")
    return
  }
  #expect(rootPhysical == physical)
  #expect(type == .multiLevel)
  #expect(width == .fortyEightBit)
  #expect(domain == 19)
  #expect(!faults)
  let excessiveDomain = X64VtdContextEntry.fourLevelTranslation(
    root, domainID: 32, maxDomainID: 31, hostAddressBits: 40)
  #expect(excessiveDomain == nil)
}

@Test func vtdContextTableSerializationLeavesOtherEntriesUnchanged() throws {
  let firstSource = try #require(X64VtdSourceID(bus: 3, device: 2, function: 1))
  let secondSource = try #require(X64VtdSourceID(bus: 3, device: 2, function: 2))
  let first = try #require(X64VtdContextEntry.present(
    translationRootPhysical: 0x21000, translationType: .multiLevel,
    addressWidth: .fortyEightBit, domainID: 3, maxDomainID: 9, hostAddressBits: 40))
  let second = try #require(X64VtdContextEntry.present(
    translationRootPhysical: 0x22000, translationType: .passThrough,
    addressWidth: .thirtyNineBit, domainID: 4, maxDomainID: 9, hostAddressBits: 40))
  let storage = tableStorage()
  defer { storage.deallocate() }

  #expect(x64WriteVtdContextEntry(into: storage, entry: first, source: firstSource))
  #expect(x64WriteVtdContextEntry(into: storage, entry: second, source: secondSource))
  #expect(x64ReadVtdContextEntry(
    from: UnsafeRawBufferPointer(storage), source: firstSource,
    maxDomainID: 9, hostAddressBits: 40) == first)
  #expect(x64ReadVtdContextEntry(
    from: UnsafeRawBufferPointer(storage), source: secondSource,
    maxDomainID: 9, hostAddressBits: 40) == second)

  let short = UnsafeMutableRawBufferPointer(start: storage.baseAddress, count: 4095)
  #expect(!x64WriteVtdContextEntry(into: short, entry: first, source: firstSource))
}
