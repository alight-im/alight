import Foundation
import Testing
import TarwinArchX64

private func rmpImageBuffer() -> UnsafeMutableRawBufferPointer {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64RMPUpdateState.imageBytes, alignment: 16)
  storage.initializeMemory(as: UInt8.self, repeating: 0xff)
  return storage
}

@Test func rmpUpdateGuestPrivateImageHasExactArchitecturalByteLayout() {
  let state = X64RMPUpdateState.guestPrivate(
    guestPhysicalAddress: 0x0000_0001_2345_6000,
    asid: 0x0123_4567,
    immutable: true,
    pageSize: .page4KiB,
    maximumASID: 0x0fff_ffff)
  #expect(state != nil)
  let storage = rmpImageBuffer()
  defer { storage.deallocate() }
  #expect(state?.writeImage(into: storage) == true)

  let expected: [UInt8] = [
    0x00, 0x60, 0x45, 0x23, 0x01, 0x00, 0x00, 0x00,
    0x01, 0x00, 0x01, 0x00, 0x67, 0x45, 0x23, 0x01,
  ]
  for index in 0..<16 { #expect(storage[index] == expected[index]) }
  #expect(X64RMPUpdateState(image: UnsafeRawBufferPointer(storage), maximumASID: 0x0fff_ffff) == state)
}

@Test func rmpUpdateSharedImageIsCanonicalAndPageSized() {
  let small = X64RMPUpdateState.hypervisorShared(pageSize: .page4KiB)
  let large = X64RMPUpdateState.hypervisorShared(pageSize: .page2MiB)
  #expect(!small.assigned)
  #expect(small.guestPhysicalAddress == 0)
  #expect(small.asid == 0)
  #expect(!small.immutable)
  #expect(small.pageSize == .page4KiB)
  #expect(large.pageSize == .page2MiB)

  let storage = rmpImageBuffer()
  defer { storage.deallocate() }
  #expect(large.writeImage(into: storage))
  #expect(storage[8] == 0)
  #expect(storage[9] == 1)
  #expect(storage[10] == 0)
  #expect(storage[11] == 0)
  #expect(X64RMPUpdateState(image: UnsafeRawBufferPointer(storage), maximumASID: 0) == large)
}

@Test func rmpUpdateStateRejectsMisalignedAndNoncanonicalOwnershipBeforeSerialization() {
  #expect(X64RMPUpdateState.guestPrivate(
    guestPhysicalAddress: 0x1001, asid: 1, immutable: false,
    pageSize: .page4KiB, maximumASID: 7) == nil)
  #expect(X64RMPUpdateState.guestPrivate(
    guestPhysicalAddress: 0x20_0000, asid: 1, immutable: false,
    pageSize: .page2MiB, maximumASID: 7) != nil)
  #expect(X64RMPUpdateState.guestPrivate(
    guestPhysicalAddress: 0x10_0000, asid: 1, immutable: false,
    pageSize: .page2MiB, maximumASID: 7) == nil)
  #expect(X64RMPUpdateState.guestPrivate(
    guestPhysicalAddress: 0, asid: 0, immutable: false,
    pageSize: .page4KiB, maximumASID: 7) == nil)
  #expect(X64RMPUpdateState.guestPrivate(
    guestPhysicalAddress: 0, asid: 8, immutable: false,
    pageSize: .page4KiB, maximumASID: 7) == nil)
  #expect(X64RMPUpdateState(
    guestPhysicalAddress: 0x1000, assigned: false, pageSize: .page4KiB,
    immutable: false, asid: 0, maximumASID: 0) == nil)
  #expect(X64RMPUpdateState(
    guestPhysicalAddress: 0, assigned: false, pageSize: .page4KiB,
    immutable: true, asid: 0, maximumASID: 0) == nil)
  #expect(X64RMPUpdateState(
    guestPhysicalAddress: 0, assigned: false, pageSize: .page4KiB,
    immutable: false, asid: 1, maximumASID: 7) == nil)
}

@Test func rmpUpdateImageDecodeRejectsReservedAndMalformedFields() {
  let state = X64RMPUpdateState.guestPrivate(
    guestPhysicalAddress: 0x2000, asid: 3, immutable: false,
    pageSize: .page4KiB, maximumASID: 7)
  let storage = rmpImageBuffer()
  defer { storage.deallocate() }
  #expect(state?.writeImage(into: storage) == true)
  let image = UnsafeRawBufferPointer(storage)
  #expect(X64RMPUpdateState(image: image, maximumASID: 7) == state)

  storage[8] = 2
  #expect(X64RMPUpdateState(image: image, maximumASID: 7) == nil)
  #expect(state?.writeImage(into: storage) == true)
  storage[9] = 2
  #expect(X64RMPUpdateState(image: image, maximumASID: 7) == nil)
  #expect(state?.writeImage(into: storage) == true)
  storage[10] = 2
  #expect(X64RMPUpdateState(image: image, maximumASID: 7) == nil)
  #expect(state?.writeImage(into: storage) == true)
  storage[11] = 1
  #expect(X64RMPUpdateState(image: image, maximumASID: 7) == nil)
}

@Test func rmpUpdateImageDecodeUsesCurrentMachineASIDEvidence() {
  let state = X64RMPUpdateState.guestPrivate(
    guestPhysicalAddress: 0x4000, asid: 8, immutable: true,
    pageSize: .page4KiB, maximumASID: 8)
  let storage = rmpImageBuffer()
  defer { storage.deallocate() }
  #expect(state?.writeImage(into: storage) == true)
  let image = UnsafeRawBufferPointer(storage)
  #expect(X64RMPUpdateState(image: image, maximumASID: 8) == state)
  #expect(X64RMPUpdateState(image: image, maximumASID: 7) == nil)
  #expect(X64RMPUpdateState(image: image, maximumASID: 0) == nil)
}

@Test func rmpReadEntryDecodesEvidenceWithoutConfusingItWithUpdateInput() {
  let storage = rmpImageBuffer()
  defer { storage.deallocate() }
  let bytes: [UInt8] = [
    0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x01, 0x03, 0x01, 0x00, 0x2a, 0x00, 0x00, 0x00,
  ]
  for index in 0..<16 { storage[index] = bytes[index] }
  let entry = X64RMPReadEntry(image: UnsafeRawBufferPointer(storage))
  #expect(entry?.guestPhysicalAddress == 0x2000)
  #expect(entry?.assigned == true)
  #expect(entry?.pageSize == .page2MiB)
  #expect(entry?.hugePageRegionStatus == true)
  #expect(entry?.immutable == true)
  #expect(entry?.asid == 42)

  // Bit one of byte nine is read evidence, not part of an update input.
  #expect(X64RMPUpdateState(image: UnsafeRawBufferPointer(storage), maximumASID: 42) == nil)
  storage[9] = 0x83
  #expect(X64RMPReadEntry(image: UnsafeRawBufferPointer(storage)) == nil)
  storage[9] = 0x01
  storage[11] = 1
  #expect(X64RMPReadEntry(image: UnsafeRawBufferPointer(storage)) == nil)
}

@Test func rmpTargetValidationCoversArchitecturalEdges() {
  #expect(x64RMPTargetValid(0, pageSize: .page4KiB, physicalAddressBits: 32))
  #expect(x64RMPTargetValid(0xffff_f000, pageSize: .page4KiB, physicalAddressBits: 32))
  #expect(!x64RMPTargetValid(0x1_0000_0000, pageSize: .page4KiB, physicalAddressBits: 32))
  #expect(!x64RMPTargetValid(0x1001, pageSize: .page4KiB, physicalAddressBits: 32))

  #expect(x64RMPTargetValid(0xffe0_0000, pageSize: .page2MiB, physicalAddressBits: 32))
  #expect(!x64RMPTargetValid(0xffe0_1000, pageSize: .page2MiB, physicalAddressBits: 32))
  #expect(!x64RMPTargetValid(0xfff0_0000, pageSize: .page2MiB, physicalAddressBits: 32))
  #expect(!x64RMPTargetValid(0x1000, pageSize: .page4KiB, physicalAddressBits: 31))
  #expect(!x64RMPTargetValid(0x1000, pageSize: .page4KiB, physicalAddressBits: 53))

  let top52 = (UInt64(1) << 52) - 0x20_0000
  #expect(x64RMPTargetValid(top52, pageSize: .page2MiB, physicalAddressBits: 52))
  #expect(!x64RMPTargetValid(top52 + 0x20_0000, pageSize: .page2MiB, physicalAddressBits: 52))
}

@Test func pvalidateTargetValidationCoversBothCanonicalHalvesAndEdges() {
  #expect(x64SNPCanonicalPageTargetValid(0x1000, pageSize: .page4KiB, la57: false))
  #expect(x64SNPCanonicalPageTargetValid(
    (UInt64(1) << 47) - 0x20_0000, pageSize: .page2MiB, la57: false))
  #expect(!x64SNPCanonicalPageTargetValid(
    (UInt64(1) << 47) - 0x1000, pageSize: .page2MiB, la57: false))
  #expect(!x64SNPCanonicalPageTargetValid(UInt64(1) << 47, pageSize: .page4KiB, la57: false))
  #expect(x64SNPCanonicalPageTargetValid(
    UInt64(1) << 47, pageSize: .page4KiB, la57: true))
  #expect(x64SNPCanonicalPageTargetValid(
    ~((UInt64(1) << 47) - 1) + 0x1000, pageSize: .page4KiB, la57: false))
  #expect(x64SNPCanonicalPageTargetValid(
    UInt64.max - 0xfff, pageSize: .page4KiB, la57: false))
  #expect(!x64SNPCanonicalPageTargetValid(
    UInt64.max - 0xfff, pageSize: .page2MiB, la57: false))
  #expect(!x64SNPCanonicalPageTargetValid(0x1001, pageSize: .page4KiB, la57: false))
  #expect(!x64SNPCanonicalPageTargetValid(0x10_0000, pageSize: .page2MiB, la57: false))
}

@Test func rmpAdjustAttributesEncodeOnlyRepresentableArchitecturalBits() {
  guard let attributes = X64RMPAdjustAttributes(
    targetVMPL: 2, read: true, write: false, executeUser: true,
    executeSupervisor: false, vmsaPage: true)
  else { Issue.record("representable RMPADJUST attributes refused"); return }
  let value = attributes.machineValue
  #expect(X64RMPAdjustAttributes(machineValue: value) == attributes)
  #expect(value & 0xff == 2)
  #expect(value & (1 << 8) != 0)
  #expect(value & (1 << 9) == 0)
  #expect(value & (1 << 10) != 0)
  #expect(value & (1 << 11) == 0)
  #expect(value & (1 << 16) != 0)
  #expect(X64RMPAdjustAttributes(
    targetVMPL: 4, read: true, write: true, executeUser: true,
    executeSupervisor: true, vmsaPage: false) == nil)
  #expect(X64RMPAdjustAttributes(machineValue: value | (UInt64(1) << 12)) == nil)
  #expect(X64RMPAdjustAttributes(machineValue: value | (UInt64(1) << 17)) == nil)
}

@Test func pvalidateMachineOutputsRemainDistinctEvidence() {
  let plain = X64PValidateResult(status: 0, validationUnchanged: false)
  let unchanged = X64PValidateResult(status: 0, validationUnchanged: true)
  let failed = X64PValidateResult(
    status: X64PValidateMachineStatus.sizeMismatch, validationUnchanged: false)
  #expect(plain != unchanged)
  #expect(unchanged != failed)
  #expect(!plain.validationUnchanged)
  #expect(unchanged.validationUnchanged)
  #expect(failed.status == X64PValidateMachineStatus.sizeMismatch)
}

/// Serialization and validation are fixed sixteen-byte operations. Folding
/// many updates must never scan an RMP, a guest or earlier update history.
@Test func rmpImageSerializationCostIsFlatAtMachineScale() {
  let storage = rmpImageBuffer()
  defer { storage.deallocate() }
  let image = UnsafeRawBufferPointer(storage)
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  var failed = false
  let elapsed = clock.measure {
    for index in UInt64(0)..<100_000 {
      let state = X64RMPUpdateState.guestPrivate(
        guestPhysicalAddress: (index & 0xff) << 21,
        asid: UInt32(index & 0xff) + 1,
        immutable: index & 1 != 0,
        pageSize: index & 1 == 0 ? .page4KiB : .page2MiB,
        maximumASID: 256)
      if state?.writeImage(into: storage) != true { failed = true }
      let decoded = X64RMPUpdateState(image: image, maximumASID: 256)
      checksum &+= UInt64(decoded?.asid ?? 0)
    }
  }
  #expect(!failed)
  #expect(checksum != 0)
  print("x64 SNP RMP images: 100000 serialize/validate rounds in \(elapsed)")
  #expect(elapsed < .seconds(20))
}

/// Canonical target validation is closed-form integer geometry. It must stay
/// constant-work even when a guest validates a large private-memory batch.
@Test func pvalidateTargetValidationCostIsFlatAtMachineScale() {
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  var failed = false
  let elapsed = clock.measure {
    for index in UInt64(0)..<100_000 {
      let address = ((index & 0xff) + 1) << 21
      let accepted = x64SNPCanonicalPageTargetValid(
        address, pageSize: index & 1 == 0 ? .page4KiB : .page2MiB,
        la57: index & 2 != 0)
      if !accepted { failed = true }
      checksum &+= accepted ? 1 : 0
    }
  }
  #expect(!failed)
  #expect(checksum == 100_000)
  print("x64 SNP PVALIDATE targets: 100000 validation rounds in \(elapsed)")
  #expect(elapsed < .seconds(20))
}

/// RMPADJUST attribute canonicalization is fixed-bit integer work. Batching
/// permission changes must never scan pages or earlier adjustments here.
@Test func rmpAdjustAttributeCostIsFlatAtMachineScale() {
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  var failed = false
  let elapsed = clock.measure {
    for index in UInt64(0)..<100_000 {
      let input = (index & 3)
        | (UInt64(1) << 8)
        | ((index & 1) << 9)
        | ((index & 2) << 9)
        | ((index & 4) << 14)
      guard let attributes = X64RMPAdjustAttributes(machineValue: input)
      else { failed = true; continue }
      if attributes.machineValue != input { failed = true }
      checksum &+= attributes.machineValue & 1
    }
  }
  #expect(!failed)
  #expect(checksum != 0)
  print("x64 SNP RMPADJUST attributes: 100000 decode/encode rounds in \(elapsed)")
  #expect(elapsed < .seconds(20))
}
