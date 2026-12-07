import TarwinArchAarch64
import Testing

@Test func tableAccessDescriptorRoundTripsAndRearmsExactly() {
  let pa: UInt64 = 0x20_0000
  for format in [ArmDescriptorFormat.bits48, .bits52] {
    let clean = armTableDescriptor(pa, format: format)
    let accessed = armTableDescriptor(pa, format: format, accessed: true)
    #expect(clean != 0)
    #expect(accessed == clean | armTableAccessFlagBit)
    #expect(armTableDescriptorValid(clean, format: format))
    #expect(armTableDescriptorValid(accessed, format: format))
    #expect(armTableDescriptorAccessed(clean, format: format) == false)
    #expect(armTableDescriptorAccessed(accessed, format: format) == true)
    #expect(armTableDescriptorTarget(accessed, level: 0, format: format) == pa)
    #expect(armTableDescriptorRearmedEntry(accessed, format: format) == clean)
    #expect(armTableDescriptorRearmedEntry(clean, format: format) == 0)
    #expect(armTableDescriptorAccessedEntry(clean, format: format) == accessed)
    #expect(armTableDescriptorTarget(accessed, level: 3, format: format) == nil)
  }
}

@Test func tableAccessValidationRejectsForeignStateAndInvalidInput() {
  let valid = armTableDescriptor(0x20_0000, accessed: true)
  #expect(valid != 0)
  #expect(!armTableDescriptorValid(0))
  #expect(!armTableDescriptorValid(valid & ~UInt64(3) | 1))
  #expect(!armTableDescriptorValid(valid | (UInt64(1) << 2)))
  #expect(!armTableDescriptorValid(valid | (UInt64(1) << 59)))
  #expect(armTableDescriptorAccessed(valid & ~UInt64(3) | 1) == nil)
  #expect(armTableDescriptorRearmedEntry(valid | (UInt64(1) << 59)) == 0)
  #expect(armTableDescriptorAccessedEntry(valid | (UInt64(1) << 59)) == 0)
  #expect(armTableDescriptor(3, accessed: true) == 0)
}

@Test func hardwareUpdatedTableLinksRemainUsableInPrivateRoots() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 5 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80_000
  guard var tables = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let va: UInt64 = 1 << 32
  let inserted = tables.insert(virtual: va, physical: 0x40_000, write: true, execute: false)
  #expect(inserted)

  // Simulate the exact architectural side effect of FEAT_HAFT on every link
  // of the already published path. The bit is aging evidence, not corruption
  // or a permission change, so the same path must remain traversable.
  let words = storage.bindMemory(to: UInt64.self)
  for cell in [0, 2048, 4096 + 128] {
    words[cell] = armTableDescriptorAccessedEntry(words[cell])
    #expect(words[cell] != 0)
  }
  let insertedSibling = tables.insert(virtual: va + 16384, physical: 0x44_000, write: true, execute: false)
  #expect(insertedSibling)
  let originalStillMapped = tables.mapsPrivateDataPage(va, physical: 0x40_000)
  let siblingMapped = tables.mapsPrivateDataPage(va + 16384, physical: 0x44_000)
  #expect(originalStillMapped)
  #expect(siblingMapped)
}

@Test func foreignTableLinkBitsStillRefusePrivateRootTraversal() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 5 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80_000
  guard var tables = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let va: UInt64 = 1 << 32
  let inserted = tables.insert(virtual: va, physical: 0x40_000, write: true, execute: false)
  #expect(inserted)
  let words = storage.bindMemory(to: UInt64.self)
  words[0] |= UInt64(1) << 59
  let insertedAfterForeignBits = tables.insert(
    virtual: va + 16384, physical: 0x44_000, write: true, execute: false)
  #expect(!insertedAfterForeignBits)
  let originalMappedAfterForeignBits = tables.mapsPrivateDataPage(va, physical: 0x40_000)
  #expect(!originalMappedAfterForeignBits)
}

@Test func tableAccessScanAndRearmAreExactAndAllOrNothing() {
  var entries = [UInt64](repeating: 0, count: armTableDescriptorCount)
  let clean = armTableDescriptor(0x20_0000)
  let accessed = armTableDescriptor(0x40_0000, accessed: true)
  entries[0] = clean
  entries[7] = accessed
  entries[2047] = accessed
  let scanned = entries.withUnsafeBufferPointer { armScanTableAccess(in: $0) }
  #expect(scanned?.emptyEntries == armTableDescriptorCount - 3)
  #expect(scanned?.cleanLinks == 1)
  #expect(scanned?.accessedLinks == 2)
  #expect(scanned?.nonLinkEntries == 0)

  let rearmed = entries.withUnsafeMutableBufferPointer { armRearmTableAccess(in: $0) }
  #expect(rearmed == 2)
  #expect(entries[0] == clean)
  #expect(entries[7] == accessed & ~armTableAccessFlagBit)
  #expect(entries[2047] == accessed & ~armTableAccessFlagBit)

  var foreign = entries
  foreign[11] = accessed | (UInt64(1) << 59)
  let before = foreign
  let refused = foreign.withUnsafeMutableBufferPointer { armRearmTableAccess(in: $0) }
  #expect(refused == nil)
  #expect(foreign == before)
  let foreignScan = foreign.withUnsafeBufferPointer { armScanTableAccess(in: $0) }
  #expect(foreignScan?.nonLinkEntries == 1)

  var short = [UInt64](repeating: 0, count: armTableDescriptorCount - 1)
  #expect(short.withUnsafeBufferPointer { armScanTableAccess(in: $0) } == nil)
  #expect(short.withUnsafeMutableBufferPointer { armRearmTableAccess(in: $0) } == nil)
}

/// Aging scan cost is one fixed table page at a time, so it is independent
/// of address-space size; repeating it across many tables is linear work.
@Test func tableAccessScanAndRearmScaleAcrossManyTables() {
  var entries = [UInt64](repeating: 0, count: armTableDescriptorCount)
  for index in stride(from: 0, to: armTableDescriptorCount, by: 8) {
    entries[index] = armTableDescriptor(
      UInt64(0x20_0000 + index * 16384), accessed: index & 16 != 0)
  }
  let clock = ContinuousClock()
  var links = 0
  var rearmed = 0
  let elapsed = clock.measure {
    for _ in 0..<512 {
      entries.withUnsafeBufferPointer { table in
        if let scan = armScanTableAccess(in: table) { links += scan.links }
      }
      entries.withUnsafeMutableBufferPointer { table in
        if let count = armRearmTableAccess(in: table) { rearmed += count }
      }
    }
  }
  #expect(links == 512 * armTableDescriptorCount / 8)
  #expect(rearmed > 0)
  print("HAFT table aging: 512 scan-and-rearm passes of 2048 entries in \(elapsed)")
  #expect(elapsed < .seconds(10))
}
