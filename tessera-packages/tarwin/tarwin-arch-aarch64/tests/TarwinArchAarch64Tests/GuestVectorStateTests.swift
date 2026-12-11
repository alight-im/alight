import Testing

@testable import TarwinArchAarch64

private func vectorImage(fill: UInt8 = 0xa5) -> UnsafeMutableRawBufferPointer {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmGuestVectorStateLayout.byteCount,
    alignment: ArmGuestVectorStateLayout.alignment)
  storage.initializeMemory(as: UInt8.self, repeating: fill)
  return storage
}

private func machineContext(fill: UInt8 = 0) -> UnsafeMutableRawBufferPointer {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmMachineContextLayout.size,
    alignment: ArmMachineContextLayout.alignment)
  storage.initializeMemory(as: UInt8.self, repeating: fill)
  return storage
}

@Test func controlValidationAdmitsExactlyDefinedFPCRAndFPSRBits() {
  #expect(armGuestVectorControlValid(fpcr: 0, fpsr: 0))
  #expect(armGuestVectorControlValid(fpcr: 0x07c8_9f07, fpsr: 0x0800_009f))
  #expect(armGuestVectorControlValid(fpcr: 0x0040_0000, fpsr: 0))

  // Undefined or high-half control bits are not migration state.
  #expect(!armGuestVectorControlValid(fpcr: 1 << 3, fpsr: 0))
  #expect(!armGuestVectorControlValid(fpcr: 1 << 18, fpsr: 0))
  #expect(!armGuestVectorControlValid(fpcr: 1 << 27, fpsr: 0))
  #expect(!armGuestVectorControlValid(fpcr: 1 << 32, fpsr: 0))
  #expect(!armGuestVectorControlValid(fpcr: 0, fpsr: 1 << 5))
  #expect(!armGuestVectorControlValid(fpcr: 0, fpsr: 1 << 8))
  #expect(!armGuestVectorControlValid(fpcr: 0, fpsr: 1 << 28))
  #expect(!armGuestVectorControlValid(fpcr: 0, fpsr: 1 << 32))
}

@Test func resetProducesTheArchitecturalZeroImage() {
  let storage = vectorImage()
  defer { storage.deallocate() }
  #expect(unsafe resetArmGuestVectorState(into: storage))
  #expect(armGuestVectorImageValid(UnsafeRawBufferPointer(storage)))
  #expect(storage.allSatisfy { $0 == 0 })
}

@Test func imageValidationCopiesVectorBitsExactlyButRejectsControlBits() {
  let storage = vectorImage()
  defer { storage.deallocate() }
  #expect(unsafe resetArmGuestVectorState(into: storage))
  for offset in 0..<512 { storage[offset] = UInt8(truncatingIfNeeded: offset * 37) }
  #expect(armGuestVectorImageValid(UnsafeRawBufferPointer(storage)))
  #expect(storage[0] == 0)
  #expect(storage[1] == 37)
  #expect(storage[511] == UInt8(truncatingIfNeeded: 511 * 37))

  storage.storeBytes(of: UInt64(1 << 24), toByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self)
  #expect(armGuestVectorImageValid(UnsafeRawBufferPointer(storage)))
  storage.storeBytes(of: UInt64(1 << 31), toByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self)
  #expect(!armGuestVectorImageValid(UnsafeRawBufferPointer(storage)))
  storage.storeBytes(of: UInt64(0), toByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self)

  storage.storeBytes(of: UInt64(1 << 27), toByteOffset: ArmGuestVectorStateLayout.fpsr, as: UInt64.self)
  #expect(armGuestVectorImageValid(UnsafeRawBufferPointer(storage)))
  storage.storeBytes(of: UInt64(1 << 30), toByteOffset: ArmGuestVectorStateLayout.fpsr, as: UInt64.self)
  #expect(!armGuestVectorImageValid(UnsafeRawBufferPointer(storage)))

  let short = UnsafeRawBufferPointer(start: storage.baseAddress, count: 527)
  #expect(!armGuestVectorImageValid(short))
}

@Test func storageAndDisjointnessEvidenceIsExact() {
  let first = vectorImage()
  let second = vectorImage()
  defer {
    first.deallocate()
    second.deallocate()
  }
  #expect(armGuestVectorImagesDisjoint(UnsafeRawBufferPointer(first), UnsafeRawBufferPointer(second)))
  #expect(!armGuestVectorImagesDisjoint(UnsafeRawBufferPointer(first), UnsafeRawBufferPointer(first)))

  let overlapping = UnsafeRawBufferPointer(start: second.baseAddress, count: 16)
  #expect(!armGuestVectorImagesDisjoint(overlapping, UnsafeRawBufferPointer(second)))

  #expect(ArmGuestVectorStateLayout.validStorage(
    address: UInt64(UInt(bitPattern: first.baseAddress!)), count: 528))
  #expect(!ArmGuestVectorStateLayout.validStorage(
    address: UInt64(UInt(bitPattern: first.baseAddress!)), count: 527))
  #expect(!ArmGuestVectorStateLayout.validStorage(
    address: UInt64(UInt(bitPattern: first.baseAddress!) + 8), count: 528))
  #expect(!ArmGuestVectorStateLayout.validStorage(address: 0, count: 528))
}

@Test func exportCopiesOnlyTheBaseVectorUnitFromAStoppedContext() {
  let context = machineContext()
  let image = vectorImage()
  defer {
    context.deallocate()
    image.deallocate()
  }
  context.storeBytes(of: UInt64(0x1122_3344_5566_7788), toByteOffset: ArmMachineContextLayout.x19, as: UInt64.self)
  context.storeBytes(of: UInt64(1 << 24), toByteOffset: ArmMachineContextLayout.fpcr, as: UInt64.self)
  context.storeBytes(of: UInt64(1 << 27), toByteOffset: ArmMachineContextLayout.fpsr, as: UInt64.self)
  for index in 0..<512 {
    context[ArmMachineContextLayout.vectors + index] = UInt8(truncatingIfNeeded: 255 - index)
  }

  #expect(unsafe exportArmGuestVectorState(
    from: UnsafeRawBufferPointer(context), into: image))
  #expect(armGuestVectorImageValid(UnsafeRawBufferPointer(image)))
  #expect(image[0] == 255)
  #expect(image[511] == UInt8(truncatingIfNeeded: 255 - 511))
  #expect(image.loadUnaligned(fromByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self) == 1 << 24)
  #expect(image.loadUnaligned(fromByteOffset: ArmGuestVectorStateLayout.fpsr, as: UInt64.self) == 1 << 27)
  #expect(context.loadUnaligned(fromByteOffset: ArmMachineContextLayout.x19, as: UInt64.self) == 0x1122_3344_5566_7788)
}

@Test func installReplacesOnlyTheBaseVectorUnitAfterWholeImageValidation() {
  let context = machineContext(fill: 0xcc)
  let image = vectorImage()
  defer {
    context.deallocate()
    image.deallocate()
  }
  #expect(unsafe resetArmGuestVectorState(into: image))
  image.storeBytes(of: UInt64(1 << 24), toByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self)
  image.storeBytes(of: UInt64(1 << 27), toByteOffset: ArmGuestVectorStateLayout.fpsr, as: UInt64.self)
  for index in 0..<512 { image[index] = UInt8(truncatingIfNeeded: index * 3) }
  context.storeBytes(of: UInt64(0xdead_beef), toByteOffset: ArmMachineContextLayout.x19, as: UInt64.self)

  #expect(unsafe installArmGuestVectorState(
    UnsafeRawBufferPointer(image), into: context))
  #expect(context[ArmMachineContextLayout.vectors] == 0)
  #expect(context[ArmMachineContextLayout.vectors + 1] == 3)
  #expect(context[ArmMachineContextLayout.vectors + 511] == UInt8(truncatingIfNeeded: 511 * 3))
  #expect(context.loadUnaligned(fromByteOffset: ArmMachineContextLayout.fpcr, as: UInt64.self) == 1 << 24)
  #expect(context.loadUnaligned(fromByteOffset: ArmMachineContextLayout.fpsr, as: UInt64.self) == 1 << 27)
  #expect(context.loadUnaligned(fromByteOffset: ArmMachineContextLayout.x19, as: UInt64.self) == 0xdead_beef)

  let sentinel = context.loadUnaligned(
    fromByteOffset: ArmMachineContextLayout.vectors, as: UInt64.self)
  image.storeBytes(of: UInt64(1 << 31), toByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self)
  let installRefused = unsafe installArmGuestVectorState(
    UnsafeRawBufferPointer(image), into: context)
  #expect(!installRefused)
  #expect(context.loadUnaligned(fromByteOffset: ArmMachineContextLayout.vectors, as: UInt64.self) == sentinel)
}

@Test func exportRejectsMalformedStoppedContextControlState() {
  let context = machineContext()
  let image = vectorImage()
  defer {
    context.deallocate()
    image.deallocate()
  }
  context.storeBytes(of: UInt64(1 << 31), toByteOffset: ArmMachineContextLayout.fpcr, as: UInt64.self)
  let exportRefused = unsafe exportArmGuestVectorState(
    from: UnsafeRawBufferPointer(context), into: image)
  #expect(!exportRefused)
}
