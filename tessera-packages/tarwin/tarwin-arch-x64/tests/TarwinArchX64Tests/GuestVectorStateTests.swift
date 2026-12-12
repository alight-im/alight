import Testing

@testable import TarwinArchX64

private func image() -> UnsafeMutableRawBufferPointer {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64GuestVectorStateLayout.byteCount,
    alignment: X64GuestVectorStateLayout.alignment)
  storage.initializeMemory(as: UInt8.self, repeating: 0xa5)
  return storage
}

private func savedArea(byteCount: Int = 1024, fill: UInt8 = 0) -> UnsafeMutableRawBufferPointer {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: byteCount, alignment: X64GuestVectorStateLayout.alignment)
  storage.initializeMemory(as: UInt8.self, repeating: fill)
  return storage
}

@Test func capabilityEvidenceRequiresTheArchitecturalClosure() {
  #expect(X64GuestVectorCapabilities(components: 1, areaBytes: 576, mxcsrMask: 0xffff) != nil)
  #expect(X64GuestVectorCapabilities(components: 3, areaBytes: 576, mxcsrMask: 0xffff) != nil)
  #expect(X64GuestVectorCapabilities(components: 7, areaBytes: 832, mxcsrMask: 0xffff) != nil)
  #expect(X64GuestVectorCapabilities(components: 0xe7, areaBytes: 2688, mxcsrMask: 0xffff) != nil)

  // No x87, unknown MPX/PKRU/AMX/APX or supervisor components, AVX without
  // SSE, and a partial AVX-512 triple are not one guest contract.
  #expect(X64GuestVectorCapabilities(components: 6, areaBytes: 832, mxcsrMask: 0xffff) == nil)
  #expect(X64GuestVectorCapabilities(components: 0x10007, areaBytes: 2688, mxcsrMask: 0xffff) == nil)
  #expect(X64GuestVectorCapabilities(components: 5, areaBytes: 832, mxcsrMask: 0xffff) == nil)
  #expect(X64GuestVectorCapabilities(components: 0x67, areaBytes: 1664, mxcsrMask: 0xffff) == nil)
  #expect(X64GuestVectorCapabilities(components: 0xe5, areaBytes: 2688, mxcsrMask: 0xffff) == nil)

  // The CPUID area must cover the architectural components and remain inside
  // the fixed transfer image. Component offsets are machine evidence rather
  // than fixed constants, so the floor is the densest 64-byte-aligned
  // packing the standard format permits: 576 bytes without AVX, 832 with it
  // and 2432 for the complete AVX-512 closure.
  #expect(X64GuestVectorCapabilities(components: 7, areaBytes: 831, mxcsrMask: 0xffff) == nil)
  #expect(X64GuestVectorCapabilities(components: 0xe7, areaBytes: 2431, mxcsrMask: 0xffff) == nil)
  #expect(X64GuestVectorCapabilities(components: 0xe7, areaBytes: 2432, mxcsrMask: 0xffff) != nil)
  #expect(X64GuestVectorCapabilities(components: 0xe7, areaBytes: 2687, mxcsrMask: 0xffff) != nil)
  #expect(X64GuestVectorCapabilities(components: 0xe7, areaBytes: 4097, mxcsrMask: 0xffff) == nil)
}

@Test func controlValuesStayInsideTheOfferedClosure() throws {
  let capabilities = try #require(
    X64GuestVectorCapabilities(components: 0xe7, areaBytes: 2688, mxcsrMask: 0xffff))
  #expect(x64GuestVectorControlValid(1, capabilities: capabilities))
  #expect(x64GuestVectorControlValid(3, capabilities: capabilities))
  #expect(x64GuestVectorControlValid(7, capabilities: capabilities))
  #expect(x64GuestVectorControlValid(0xe7, capabilities: capabilities))
  #expect(!x64GuestVectorControlValid(0, capabilities: capabilities))
  #expect(!x64GuestVectorControlValid(5, capabilities: capabilities))
  #expect(!x64GuestVectorControlValid(0x67, capabilities: capabilities))
  #expect(!x64GuestVectorControlValid(0x1_0000_00e7, capabilities: capabilities))

  let narrow = try #require(
    X64GuestVectorCapabilities(components: 7, areaBytes: 832, mxcsrMask: 0xffff))
  #expect(!x64GuestVectorControlValid(0xe7, capabilities: narrow))
}

@Test func resetProducesAValidArchitecturalInitialImage() throws {
  let capabilities = try #require(
    X64GuestVectorCapabilities(components: 0xe7, areaBytes: 2688, mxcsrMask: 0xffff))
  let storage = image()
  defer { storage.deallocate() }
  #expect(unsafe resetX64GuestVectorState(into: storage))
  #expect(x64GuestVectorImageValid(UnsafeRawBufferPointer(storage), capabilities: capabilities))
  #expect(storage.loadUnaligned(fromByteOffset: 512, as: UInt64.self) == 0)
  #expect(storage.loadUnaligned(fromByteOffset: 24, as: UInt32.self) == 0x1f80)
  #expect(storage.allSatisfy { $0 == 0 } == false)
}

@Test func validationRejectsMalformedHeadersControlsAndHiddenTailBytes() throws {
  let capabilities = try #require(
    X64GuestVectorCapabilities(components: 7, areaBytes: 832, mxcsrMask: 0xffff))
  let storage = image()
  defer { storage.deallocate() }
  #expect(unsafe resetX64GuestVectorState(into: storage))
  let raw = UnsafeRawBufferPointer(storage)
  #expect(x64GuestVectorImageValid(raw, capabilities: capabilities))

  storage.storeBytes(of: UInt64(0x80), toByteOffset: 512, as: UInt64.self)
  #expect(!x64GuestVectorImageValid(raw, capabilities: capabilities))
  storage.storeBytes(of: UInt64(7), toByteOffset: 512, as: UInt64.self)
  #expect(x64GuestVectorImageValid(raw, capabilities: capabilities))

  storage.storeBytes(of: UInt64(1), toByteOffset: 520, as: UInt64.self)
  #expect(!x64GuestVectorImageValid(raw, capabilities: capabilities))
  storage.storeBytes(of: UInt64(0), toByteOffset: 520, as: UInt64.self)

  for offset in [528, 535, 575] {
    storage[offset] = 1
    #expect(!x64GuestVectorImageValid(raw, capabilities: capabilities))
    storage[offset] = 0
  }

  storage.storeBytes(of: UInt32(0x1f80), toByteOffset: 24, as: UInt32.self)
  #expect(x64GuestVectorImageValid(raw, capabilities: capabilities))
  storage.storeBytes(of: UInt32(0x1f80 | 0x1_0000), toByteOffset: 24, as: UInt32.self)
  #expect(!x64GuestVectorImageValid(raw, capabilities: capabilities))
  storage.storeBytes(of: UInt32(0x1f80), toByteOffset: 24, as: UInt32.self)

  // Bytes inside the CPUID area are component or padding bytes and travel
  // exactly; bytes beyond it are outside the machine's image and must be zero.
  storage[831] = 0xa5
  #expect(x64GuestVectorImageValid(raw, capabilities: capabilities))
  for offset in [832, 1000, 4095] {
    storage[offset] = 1
    #expect(!x64GuestVectorImageValid(raw, capabilities: capabilities))
    storage[offset] = 0
  }
}

@Test func storageAndDisjointnessEvidenceIsExact() {
  let first = image()
  let second = image()
  defer {
    first.deallocate()
    second.deallocate()
  }
  #expect(x64GuestVectorImagesDisjoint(UnsafeRawBufferPointer(first), UnsafeRawBufferPointer(second)))
  #expect(!x64GuestVectorImagesDisjoint(UnsafeRawBufferPointer(first), UnsafeRawBufferPointer(first)))

  let overlapping = UnsafeRawBufferPointer(
    start: second.baseAddress.map { UnsafeRawPointer($0) }, count: 128)
  #expect(!x64GuestVectorImagesDisjoint(overlapping, UnsafeRawBufferPointer(second)))

  #expect(X64GuestVectorStateLayout.validStorage(
    address: UInt64(UInt(bitPattern: first.baseAddress!)), count: 4096))
  #expect(!X64GuestVectorStateLayout.validStorage(
    address: UInt64(UInt(bitPattern: first.baseAddress!)), count: 4095))
  #expect(!X64GuestVectorStateLayout.validStorage(address: 0, count: 4096))
}

@Test func exportCanonicalizesAStoppedStandardArea() throws {
  let capabilities = try #require(
    X64GuestVectorCapabilities(components: 7, areaBytes: 832, mxcsrMask: 0xffff))
  let area = savedArea()
  let transfer = image()
  defer {
    area.deallocate()
    transfer.deallocate()
  }
  for offset in 0..<832 { area[offset] = UInt8(truncatingIfNeeded: offset * 5) }
  for offset in 528..<576 { area[offset] = 0 }
  area.storeBytes(of: UInt64(7), toByteOffset: 512, as: UInt64.self)
  area.storeBytes(of: UInt64(0), toByteOffset: 520, as: UInt64.self)
  area.storeBytes(of: UInt32(0x1f80), toByteOffset: 24, as: UInt32.self)
  area[832] = 0x7e

  #expect(unsafe exportX64GuestVectorState(
    from: UnsafeRawBufferPointer(area), into: transfer, capabilities: capabilities))
  #expect(x64GuestVectorImageValid(UnsafeRawBufferPointer(transfer), capabilities: capabilities))
  #expect(transfer[0] == area[0])
  #expect(transfer[831] == area[831])
  #expect(transfer[832] == 0)
  #expect(transfer[4095] == 0)
  #expect(area[832] == 0x7e)
}

@Test func installReplacesOnlyTheOfferedAreaAfterWholeImageValidation() throws {
  let capabilities = try #require(
    X64GuestVectorCapabilities(components: 7, areaBytes: 832, mxcsrMask: 0xffff))
  let area = savedArea(fill: 0xcc)
  let transfer = image()
  defer {
    area.deallocate()
    transfer.deallocate()
  }
  #expect(unsafe resetX64GuestVectorState(into: transfer))
  for offset in 0..<832 { transfer[offset] = UInt8(truncatingIfNeeded: 255 - offset) }
  transfer.storeBytes(of: UInt32(0x1f80), toByteOffset: 24, as: UInt32.self)
  transfer.storeBytes(of: UInt64(7), toByteOffset: 512, as: UInt64.self)
  transfer.storeBytes(of: UInt64(0), toByteOffset: 520, as: UInt64.self)
  for offset in 528..<576 { transfer[offset] = 0 }
  area[832] = 0x5a
  area[1023] = 0x6b

  #expect(unsafe installX64GuestVectorState(
    UnsafeRawBufferPointer(transfer), into: area, capabilities: capabilities))
  #expect(area[0] == 255)
  #expect(area[831] == UInt8(truncatingIfNeeded: 255 - 831))
  #expect(area[832] == 0x5a)
  #expect(area[1023] == 0x6b)

  let sentinel = area.loadUnaligned(fromByteOffset: 0, as: UInt64.self)
  transfer[1000] = 1
  let installRefused = unsafe installX64GuestVectorState(
    UnsafeRawBufferPointer(transfer), into: area, capabilities: capabilities)
  #expect(!installRefused)
  #expect(area.loadUnaligned(fromByteOffset: 0, as: UInt64.self) == sentinel)
}

@Test func exportRejectsMalformedStoppedAreaBeforeWriting() throws {
  let capabilities = try #require(
    X64GuestVectorCapabilities(components: 7, areaBytes: 832, mxcsrMask: 0xffff))
  let area = savedArea()
  let transfer = image()
  defer {
    area.deallocate()
    transfer.deallocate()
  }
  area.storeBytes(of: UInt64(8), toByteOffset: 512, as: UInt64.self)
  let exportRefused = unsafe exportX64GuestVectorState(
    from: UnsafeRawBufferPointer(area), into: transfer, capabilities: capabilities)
  #expect(!exportRefused)
  #expect(transfer[0] == 0xa5)
}
