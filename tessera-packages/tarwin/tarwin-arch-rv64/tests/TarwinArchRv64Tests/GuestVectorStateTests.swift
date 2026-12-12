import TarwinArchRv64
import Testing

private func guestVectorCapabilities(
  vlenb: UInt64 = 16, maximumElementBits: UInt8 = 64
) -> Rv64GuestVectorCapabilities {
  guard let capabilities = Rv64GuestVectorCapabilities(
    vectorLengthBytes: vlenb, maximumElementBits: maximumElementBits)
  else { preconditionFailure("test vector capability shape must be valid") }
  return capabilities
}

private func guestVType(
  sew: UInt64, lmul: UInt64, tailAgnostic: Bool = false, maskAgnostic: Bool = false
) -> UInt64 {
  sew << 3 | lmul | (tailAgnostic ? 1 << 6 : 0) | (maskAgnostic ? 1 << 7 : 0)
}

private func storeGuestVectorWord(
  _ image: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt64
) {
  guard let base = image.baseAddress else { preconditionFailure("allocated image has no base") }
  base.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
}

@Test func guestVectorCapabilitiesRequireExactMachineVectorEvidence() {
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 0) == nil)
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 24) == nil)
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 16_384) == nil)
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 16, maximumElementBits: 0) == nil)
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 16, maximumElementBits: 24) == nil)
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 16, maximumElementBits: 65) == nil)
  // VLEN is never narrower than ELEN on an implementable vector hart.
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 4, maximumElementBits: 64) == nil)
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 16, maximumElementBits: 8) != nil)
  #expect(Rv64GuestVectorCapabilities(vectorLengthBytes: 8192, maximumElementBits: 64) != nil)
}

@Test func guestVectorTypeValidationAppliesExactSEWLMULEncodings() {
  // Defined LMUL encodings across integral and fractional forms, including
  // the architecturally required SEW <= LMUL * ELEN relation.
  #expect(rv64VectorTypeValid(guestVType(sew: 0, lmul: 0)))
  #expect(rv64VectorTypeValid(guestVType(sew: 3, lmul: 0)))
  #expect(!rv64VectorTypeValid(guestVType(sew: 0, lmul: 4)))
  #expect(rv64VectorTypeValid(guestVType(sew: 0, lmul: 5)))
  #expect(!rv64VectorTypeValid(guestVType(sew: 3, lmul: 5)))
  #expect(!rv64VectorTypeValid(guestVType(sew: 2, lmul: 6)))
  #expect(!rv64VectorTypeValid(guestVType(sew: 3, lmul: 6)))
  #expect(rv64VectorTypeValid(guestVType(sew: 3, lmul: 3)))

  // Reserved SEW/LMUL encodings and reserved high bits are malformed, while
  // the illegal-setting state is exactly vill with every other bit zero.
  #expect(!rv64VectorTypeValid(guestVType(sew: 4, lmul: 0)))
  #expect(rv64VectorTypeValid(guestVType(sew: 0, lmul: 7)))
  #expect(!rv64VectorTypeValid(guestVType(sew: 0, lmul: 0) | 1 << 8))
  #expect(rv64VectorTypeValid(1 << 63))
  #expect(!rv64VectorTypeValid((1 << 63) | 1))

  // ELEN is evidence. e32m1 is executable with ELEN 32 but not with ELEN 16.
  #expect(rv64VectorTypeValid(guestVType(sew: 2, lmul: 0), maximumElementBits: 32))
  #expect(!rv64VectorTypeValid(guestVType(sew: 2, lmul: 0), maximumElementBits: 16))
}

@Test func guestVectorVLMAXMatchesArchitecturalPowerOfTwoArithmetic() {
  // VLEN=128 bits. These values are the vector specification's
  // LMUL*VLEN/SEW relation, not constants of this implementation.
  #expect(rv64VectorVLMAX(vtype: guestVType(sew: 0, lmul: 0), vlenb: 16) == 16)
  #expect(rv64VectorVLMAX(vtype: guestVType(sew: 0, lmul: 3), vlenb: 16) == 128)
  #expect(rv64VectorVLMAX(vtype: guestVType(sew: 0, lmul: 5), vlenb: 16) == 2)
  #expect(rv64VectorVLMAX(vtype: guestVType(sew: 1, lmul: 1), vlenb: 16) == 16)
  #expect(rv64VectorVLMAX(vtype: guestVType(sew: 2, lmul: 7), vlenb: 16) == 2)
  #expect(rv64VectorVLMAX(vtype: guestVType(sew: 3, lmul: 0), vlenb: 16) == 2)
  #expect(rv64VectorVLMAX(vtype: guestVType(sew: 3, lmul: 5), vlenb: 16) == nil)
  #expect(rv64VectorVLMAX(vtype: 1 << 63, vlenb: 16) == nil)
  #expect(rv64VectorVLMAX(vtype: guestVType(sew: 0, lmul: 0), vlenb: 24) == nil)
}

@Test func guestVectorControlValidationHoldsCSRAndLengthInvariants() {
  let capabilities = guestVectorCapabilities(vlenb: 16)
  let e8m1 = guestVType(sew: 0, lmul: 0)
  #expect(rv64GuestVectorControlValid(
    fcsr: 0x9f, vtype: e8m1, vl: 16, vstart: 15, vcsr: 7,
    capabilities: capabilities))
  #expect(rv64GuestVectorControlValid(
    fcsr: 0, vtype: e8m1, vl: 0, vstart: 0, vcsr: 0,
    capabilities: capabilities))

  // Reserved frm encodings, high fcsr/vcsr bits, vl beyond VLMAX and a
  // vstart at or beyond the last architectural element are not loadable.
  #expect(!rv64GuestVectorControlValid(
    fcsr: 5 << 5, vtype: e8m1, vl: 0, vstart: 0, vcsr: 0,
    capabilities: capabilities))
  #expect(!rv64GuestVectorControlValid(
    fcsr: 1 << 8, vtype: e8m1, vl: 0, vstart: 0, vcsr: 0,
    capabilities: capabilities))
  #expect(!rv64GuestVectorControlValid(
    fcsr: 0, vtype: e8m1, vl: 0, vstart: 0, vcsr: 8,
    capabilities: capabilities))
  #expect(!rv64GuestVectorControlValid(
    fcsr: 0, vtype: e8m1, vl: 17, vstart: 0, vcsr: 0,
    capabilities: capabilities))
  #expect(!rv64GuestVectorControlValid(
    fcsr: 0, vtype: e8m1, vl: 0, vstart: 16, vcsr: 0,
    capabilities: capabilities))

  // vill is portable only as the canonical failed-vset shape.
  #expect(rv64GuestVectorControlValid(
    fcsr: 0, vtype: 1 << 63, vl: 0, vstart: 0, vcsr: 0,
    capabilities: capabilities))
  #expect(!rv64GuestVectorControlValid(
    fcsr: 0, vtype: 1 << 63, vl: 1, vstart: 0, vcsr: 0,
    capabilities: capabilities))
}

@Test func guestVectorResetImageIsSelfDescribingAndValid() throws {
  let capabilities = guestVectorCapabilities(vlenb: 16)
  let bytes = try #require(Rv64GuestVectorStateLayout.byteCount(vlenb: 16))
  #expect(bytes == Rv64GuestVectorStateLayout.fixedHeaderBytes + 32 * 16)
  #expect(Rv64GuestVectorStateLayout.wordCount(vlenb: 16) == bytes / 8)
  let image = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
  defer { image.deallocate() }
  #expect(unsafe rv64GuestVectorImageReset(into: image, capabilities: capabilities))
  #expect(rv64GuestVectorImageValid(UnsafeRawBufferPointer(image), capabilities: capabilities))
  let control = try #require(rv64GuestVectorControl(
    in: UnsafeRawBufferPointer(image), capabilities: capabilities))
  #expect(control == Rv64GuestVectorControl(
    fcsr: 0, vectorType: 0, vectorLength: 0, vectorStart: 0, vectorCSR: 0,
    capabilities: capabilities))
  #expect(image.loadUnaligned(
    fromByteOffset: Rv64GuestVectorStateLayout.vectorLengthBytes, as: UInt64.self) == 16)
}

@Test func malformedGuestVectorImagesAreRefusedWithoutInterpretation() throws {
  let capabilities = guestVectorCapabilities(vlenb: 16)
  let bytes = try #require(Rv64GuestVectorStateLayout.byteCount(vlenb: 16))
  let image = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
  defer { image.deallocate() }
  #expect(unsafe rv64GuestVectorImageReset(into: image, capabilities: capabilities))

  image[Rv64GuestVectorStateLayout.reservedBase] = 1
  #expect(!rv64GuestVectorImageValid(UnsafeRawBufferPointer(image), capabilities: capabilities))
  image[Rv64GuestVectorStateLayout.reservedBase] = 0

  storeGuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLengthBytes, 32)
  #expect(!rv64GuestVectorImageValid(UnsafeRawBufferPointer(image), capabilities: capabilities))
  storeGuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLengthBytes, 16)

  storeGuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLength, 17)
  #expect(!rv64GuestVectorImageValid(UnsafeRawBufferPointer(image), capabilities: capabilities))
  storeGuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLength, 16)
  storeGuestVectorWord(image, Rv64GuestVectorStateLayout.vectorStart, 15)
  #expect(rv64GuestVectorImageValid(UnsafeRawBufferPointer(image), capabilities: capabilities))

  // A short image is not a prefix-valid image, and excess bytes are not
  // discarded as inert tail padding.
  #expect(!rv64GuestVectorImageValid(
    UnsafeRawBufferPointer(rebasing: image[..<(bytes - 1)]), capabilities: capabilities))
  let larger = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 8, alignment: 64)
  defer { larger.deallocate() }
  larger.copyMemory(from: UnsafeRawBufferPointer(image))
  larger[bytes] = 0
  #expect(!rv64GuestVectorImageValid(UnsafeRawBufferPointer(larger), capabilities: capabilities))
}

@Test func guestVectorImageScalesToTheArchitecturalMaximumWidth() throws {
  let capabilities = guestVectorCapabilities(vlenb: 8192)
  let bytes = try #require(Rv64GuestVectorStateLayout.byteCount(vlenb: 8192))
  #expect(bytes == 320 + 32 * 8192)
  let image = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
  defer { image.deallocate() }
  #expect(unsafe rv64GuestVectorImageReset(into: image, capabilities: capabilities))
  // Every byte of the vector register payload is architectural data. Set the
  // first and last lanes and validate the complete maximum-width image.
  image[Rv64GuestVectorStateLayout.vectorRegisters] = 0xaa
  image[bytes - 1] = 0x55
  #expect(rv64GuestVectorImageValid(UnsafeRawBufferPointer(image), capabilities: capabilities))
  #expect(Rv64GuestVectorStateLayout.validStorage(
    address: UInt64(UInt(bitPattern: image.baseAddress)), count: bytes, vlenb: 8192))
  #expect(!Rv64GuestVectorStateLayout.validStorage(
    address: UInt64(UInt(bitPattern: image.baseAddress)) + 1, count: bytes, vlenb: 8192))
  #expect(!Rv64GuestVectorStateLayout.validStorage(
    address: UInt64(UInt(bitPattern: image.baseAddress)), count: bytes - 1, vlenb: 8192))
}

@Test func guestVectorImageDisjointnessIsExactAtBothBoundaries() throws {
  let bytes = try #require(Rv64GuestVectorStateLayout.byteCount(vlenb: 16))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes * 2, alignment: 64)
  defer { storage.deallocate() }
  let first = UnsafeRawBufferPointer(rebasing: storage[..<bytes])
  let adjacent = UnsafeRawBufferPointer(rebasing: storage[bytes..<(bytes * 2)])
  let overlapping = UnsafeRawBufferPointer(rebasing: storage[1..<(bytes + 1)])

  #expect(rv64GuestVectorImagesDisjoint(first, adjacent))
  #expect(rv64GuestVectorImagesDisjoint(adjacent, first))
  #expect(!rv64GuestVectorImagesDisjoint(first, overlapping))
  #expect(!rv64GuestVectorImagesDisjoint(overlapping, first))
}

private func storeMachineContextWord(
  _ context: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt64
) {
  guard let base = context.baseAddress else { preconditionFailure("allocated context has no base") }
  base.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
}

private func loadMachineContextWord(
  _ context: UnsafeRawBufferPointer, _ offset: Int
) -> UInt64 {
  context.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
}

@Test func guestVectorExportCapturesStoppedMachineStateWithoutReadingTheWrongHart() throws {
  let capabilities = guestVectorCapabilities(vlenb: 16)
  let contextBytes = try #require(Rv64MachineContextLayout.size(vlenb: 16))
  let imageBytes = try #require(Rv64GuestVectorStateLayout.byteCount(vlenb: 16))
  let context = UnsafeMutableRawBufferPointer.allocate(byteCount: contextBytes, alignment: 64)
  let image = UnsafeMutableRawBufferPointer.allocate(byteCount: imageBytes, alignment: 64)
  defer { context.deallocate(); image.deallocate() }
  context.initializeMemory(as: UInt8.self, repeating: 0)
  image.initializeMemory(as: UInt8.self, repeating: 0xff)

  storeMachineContextWord(context, Rv64MachineContextLayout.fcsr, 0x9f)
  storeMachineContextWord(context, Rv64MachineContextLayout.vectorType, 0)
  storeMachineContextWord(context, Rv64MachineContextLayout.vectorLength, 16)
  storeMachineContextWord(context, Rv64MachineContextLayout.vectorStart, 15)
  storeMachineContextWord(context, Rv64MachineContextLayout.vectorCSR, 7)
  storeMachineContextWord(context, Rv64MachineContextLayout.vectorLengthBytes, 16)
  context[Rv64MachineContextLayout.f0] = 0x5a
  context[Rv64MachineContextLayout.vectorRegisters] = 0xa5
  context[contextBytes - 1] = 0x3c

  #expect(unsafe exportRv64GuestVectorState(
    from: UnsafeRawBufferPointer(context), into: image, capabilities: capabilities))
  #expect(rv64GuestVectorImageValid(UnsafeRawBufferPointer(image), capabilities: capabilities))
  #expect(image[Rv64GuestVectorStateLayout.f0] == 0x5a)
  #expect(image[Rv64GuestVectorStateLayout.vectorRegisters] == 0xa5)
  #expect(image[imageBytes - 1] == 0x3c)
  #expect(image.loadUnaligned(
    fromByteOffset: Rv64GuestVectorStateLayout.fcsr, as: UInt64.self) == 0x9f)
  #expect(image.loadUnaligned(
    fromByteOffset: Rv64GuestVectorStateLayout.vectorLength, as: UInt64.self) == 16)
  #expect(image.loadUnaligned(
    fromByteOffset: Rv64GuestVectorStateLayout.vectorStart, as: UInt64.self) == 15)
  for offset in Rv64GuestVectorStateLayout.reservedBase..<Rv64GuestVectorStateLayout.vectorRegisters {
    #expect(image[offset] == 0)
  }
}

@Test func guestVectorExportRefusesMalformedStoppedStateBeforeWriting() throws {
  let capabilities = guestVectorCapabilities(vlenb: 16)
  let contextBytes = try #require(Rv64MachineContextLayout.size(vlenb: 16))
  let imageBytes = try #require(Rv64GuestVectorStateLayout.byteCount(vlenb: 16))
  let context = UnsafeMutableRawBufferPointer.allocate(byteCount: contextBytes, alignment: 64)
  let image = UnsafeMutableRawBufferPointer.allocate(byteCount: imageBytes, alignment: 64)
  defer { context.deallocate(); image.deallocate() }
  context.initializeMemory(as: UInt8.self, repeating: 0)
  image.initializeMemory(as: UInt8.self, repeating: 0xee)
  storeMachineContextWord(context, Rv64MachineContextLayout.vectorLengthBytes, 32)

  let exportRefused = unsafe exportRv64GuestVectorState(
    from: UnsafeRawBufferPointer(context), into: image, capabilities: capabilities)
  #expect(!exportRefused)
  #expect(image[Rv64GuestVectorStateLayout.f0] == 0xee)

  storeMachineContextWord(context, Rv64MachineContextLayout.vectorLengthBytes, 16)
  storeMachineContextWord(context, Rv64MachineContextLayout.vectorLength, 17)
  let malformedExportRefused = unsafe exportRv64GuestVectorState(
    from: UnsafeRawBufferPointer(context), into: image, capabilities: capabilities)
  #expect(!malformedExportRefused)
  #expect(image[Rv64GuestVectorStateLayout.f0] == 0xee)
}

@Test func guestVectorInstallUpdatesOnlyFloatingPointAndVectorContextFields() throws {
  let capabilities = guestVectorCapabilities(vlenb: 16)
  let contextBytes = try #require(Rv64MachineContextLayout.size(vlenb: 16))
  let imageBytes = try #require(Rv64GuestVectorStateLayout.byteCount(vlenb: 16))
  let context = UnsafeMutableRawBufferPointer.allocate(byteCount: contextBytes, alignment: 64)
  let image = UnsafeMutableRawBufferPointer.allocate(byteCount: imageBytes, alignment: 64)
  defer { context.deallocate(); image.deallocate() }
  context.initializeMemory(as: UInt8.self, repeating: 0)
  #expect(unsafe rv64GuestVectorImageReset(into: image, capabilities: capabilities))

  storeMachineContextWord(context, Rv64MachineContextLayout.s0, 0x1122_3344_5566_7788)
  storeMachineContextWord(context, Rv64MachineContextLayout.shadowPointer, 0x8888)
  image[Rv64GuestVectorStateLayout.f0] = 0x11
  image[Rv64GuestVectorStateLayout.vectorRegisters] = 0x22
  image[imageBytes - 1] = 0x33
  storeGuestVectorWord(image, Rv64GuestVectorStateLayout.fcsr, 0x1f)
  storeGuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLength, 16)

  #expect(unsafe installRv64GuestVectorState(
    UnsafeRawBufferPointer(image), into: context, capabilities: capabilities))
  #expect(context[Rv64MachineContextLayout.f0] == 0x11)
  #expect(context[Rv64MachineContextLayout.vectorRegisters] == 0x22)
  #expect(context[contextBytes - 1] == 0x33)
  #expect(loadMachineContextWord(
    UnsafeRawBufferPointer(context), Rv64MachineContextLayout.fcsr) == 0x1f)
  #expect(loadMachineContextWord(
    UnsafeRawBufferPointer(context), Rv64MachineContextLayout.vectorLength) == 16)
  #expect(loadMachineContextWord(
    UnsafeRawBufferPointer(context), Rv64MachineContextLayout.vectorLengthBytes) == 16)
  #expect(loadMachineContextWord(
    UnsafeRawBufferPointer(context), Rv64MachineContextLayout.s0) == 0x1122_3344_5566_7788)
  #expect(loadMachineContextWord(
    UnsafeRawBufferPointer(context), Rv64MachineContextLayout.shadowPointer) == 0x8888)

  storeGuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLength, 17)
  let f0Before = context[Rv64MachineContextLayout.f0]
  let installRefused = unsafe installRv64GuestVectorState(
    UnsafeRawBufferPointer(image), into: context, capabilities: capabilities)
  #expect(!installRefused)
  #expect(context[Rv64MachineContextLayout.f0] == f0Before)
}
