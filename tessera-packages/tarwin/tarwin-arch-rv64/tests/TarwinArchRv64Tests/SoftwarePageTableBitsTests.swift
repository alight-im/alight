import TarwinArchRv64
import Testing

@Test func extendedMetadataEncodingRoundTripsEveryValueWithoutDisturbingArchitecturalBits() throws {
  let base = rvUserPageCached(0x1234_5000, write: true, execute: false, cachePolicy: .writeBack)
  try #require(base != 0)
  for raw in UInt8(0)..<4 {
    let metadata = try #require(RvExtendedPTEMetadata(rawValue: raw))
    let written = try #require(rvExtendedPTEMetadataWrite(
      metadata, into: base, extendedSoftwareBits: true))
    #expect(rvExtendedPTEMetadata(in: written, extendedSoftwareBits: true) == metadata)
    #expect(written & ~RvExtendedPTEMetadataEncoding.mask == base)
    #expect((written ^ base) & ~RvExtendedPTEMetadataEncoding.mask == 0)
  }
  #expect(RvExtendedPTEMetadata(rawValue: 4) == nil)
}

@Test func extendedMetadataIsFailClosedWithoutMachineWideEvidence() throws {
  let base = rvUserPageCached(0x2000_0000, write: false, execute: true, cachePolicy: .writeBack)
  try #require(base != 0)
  let metadata = try #require(RvExtendedPTEMetadata(rawValue: 3))
  #expect(rvExtendedPTEMetadataWrite(
    metadata, into: base, extendedSoftwareBits: false) == nil)
  #expect(rvExtendedPTEMetadataWrite(
    .clear, into: base, extendedSoftwareBits: false) == nil)

  let tagged = base | RvExtendedPTEMetadataEncoding.mask
  #expect(rvExtendedPTEMetadata(in: tagged, extendedSoftwareBits: false) == nil)
  #expect(rvExtendedPTEMetadata(in: base, extendedSoftwareBits: false) == .clear)
  #expect(!rvExtendedPTEMetadataMachineWide([]))
  #expect(rvExtendedPTEMetadataMachineWide(.extendedSoftwarePageTableBits))
}

@Test func alwaysReservedHighBitsRejectBothFeatureStates() throws {
  let base = rvUserPageCached(0x3000_0000, write: false, execute: false, cachePolicy: .writeBack)
  try #require(base != 0)
  for bit in UInt64(54)...58 {
    let malformed = base | (UInt64(1) << bit)
    #expect(rvExtendedPTEMetadata(in: malformed, extendedSoftwareBits: true) == nil)
    #expect(rvExtendedPTEMetadataWrite(
      .clear, into: malformed, extendedSoftwareBits: true) == nil)
  }
}

@Test func stageOneEntryClassificationAdmitsLeafMetadataOnlyWithTheExtension() throws {
  let base = rvUserPageCached(0x4000_0000, write: true, execute: false, cachePolicy: .writeBack)
  try #require(base != 0)
  let metadata = try #require(RvExtendedPTEMetadata(rawValue: 2))
  let tagged = try #require(rvExtendedPTEMetadataWrite(
    metadata, into: base, extendedSoftwareBits: true))

  #expect(rvEntryKind(base, level: 0, sv57: false) == .leaf)
  #expect(rvEntryKind(tagged, level: 0, sv57: false) == nil)
  #expect(rvEntryKind(
    tagged, level: 0, sv57: false, extendedSoftwareBits: true) == .leaf)

  // A branch may not carry the extension bits in Tarwin's leaf-local ownership
  // contract even when hardware would ignore them there.
  let branch = (UInt64(0x5000_0000 >> 12) << 10) | 1
  let taggedBranch = try #require(rvExtendedPTEMetadataWrite(
    metadata, into: branch, extendedSoftwareBits: true))
  #expect(rvEntryKind(branch, level: 1, sv57: false) == .table)
  #expect(rvEntryKind(
    taggedBranch, level: 1, sv57: false, extendedSoftwareBits: true) == nil)
}

@Test func liveEditTreatsMetadataAsSoftwareStateRatherThanTranslationIdentity() throws {
  let base = rvUserPageCached(0x6000_0000, write: true, execute: false, cachePolicy: .writeBack)
  try #require(base != 0)
  let one = try #require(RvExtendedPTEMetadata(rawValue: 1))
  let tagged = try #require(rvExtendedPTEMetadataWrite(
    one, into: base, extendedSoftwareBits: true))

  #expect(rvEntriesDifferOnlyInExtendedPTEMetadata(base, tagged))
  #expect(rvLiveEdit(
    old: base,
    new: tagged,
    level: 0,
    sv57: false,
    svvptc: true,
    extendedSoftwareBits: true) == .storeThenInvalidate)
  #expect(rvLiveEdit(
    old: base,
    new: tagged,
    level: 0,
    sv57: false,
    svvptc: true) == nil)

  let otherFrame = rvUserPageCached(0x6000_1000, write: true, execute: false, cachePolicy: .writeBack)
  #expect(!rvEntriesDifferOnlyInExtendedPTEMetadata(base, otherFrame))
}

@Test func stageOnePublicationCarriesMetadataOnlyWithMachineWideEvidence() throws {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 4096, alignment: 16)
  defer { backing.deallocate() }
  let metadata = try #require(RvExtendedPTEMetadata(rawValue: 1))
  let virtual: UInt64 = 0x1_0000_0000
  let physical: UInt64 = 0x7000_0000

  guard var denied = RvUserTranslation(
    backing: backing,
    physical: 0x20_0000,
    sv57: false,
    extendedSoftwareBits: false)
  else {
    Issue.record("user translation construction")
    return
  }
  let deniedUserInsertion = denied.insertDirtyTrackedWithExtendedMetadata(
    virtual: virtual,
    physical: physical,
    metadata: metadata)
  #expect(!deniedUserInsertion)

  guard var translation = RvUserTranslation(
    backing: backing,
    physical: 0x20_0000,
    sv57: false,
    extendedSoftwareBits: true)
  else {
    Issue.record("capable user translation construction")
    return
  }
  let userInsertion = translation.insertDirtyTrackedWithExtendedMetadata(
    virtual: virtual,
    physical: physical,
    metadata: metadata)
  #expect(userInsertion)
  guard let leaf = translation.leaf(virtual) else {
    Issue.record("missing metadata leaf")
    return
  }
  #expect(rvExtendedPTEMetadata(in: leaf, extendedSoftwareBits: true) == metadata)
  #expect(rvDirtyTrackingState(
    of: leaf,
    level: 0,
    sv57: false,
    extendedSoftwareBits: true) == .writableClean)
}

@Test func stageOneDirtyTrackingKeepsExtendedMetadataThroughAccountingTransitions() throws {
  let base = rvUserDirtyTrackedPageCached(0x7000_0000, cachePolicy: .writeBack, sv57: false)
  try #require(base != 0)
  let metadata = try #require(RvExtendedPTEMetadata(rawValue: 2))
  let tagged = try #require(rvExtendedPTEMetadataWrite(
    metadata, into: base, extendedSoftwareBits: true))

  #expect(rvDirtyTrackingState(of: tagged, level: 0, sv57: false) == nil)
  #expect(rvDirtyTrackingState(
    of: tagged,
    level: 0,
    sv57: false,
    extendedSoftwareBits: true) == .writableClean)
  let dirty = rvDirtyAfterWriteEntry(
    tagged,
    level: 0,
    sv57: false,
    extendedSoftwareBits: true)
  try #require(dirty != 0)
  #expect(rvExtendedPTEMetadata(in: dirty, extendedSoftwareBits: true) == metadata)
  let rearmed = rvDirtyRearmedEntry(
    dirty,
    level: 0,
    sv57: false,
    extendedSoftwareBits: true)
  try #require(rearmed != 0)
  #expect(rvExtendedPTEMetadata(in: rearmed, extendedSoftwareBits: true) == metadata)
}

@Test func dirtyTrackingAndExtendedMetadataComposeWithoutOwnershipConfusion() throws {
  let capabilities = try #require(Rv64GuestTranslationCapabilities(
    physicalAddressBits: 56, sv39x4: false, sv48x4: true, sv57x4: false, svnapot: true))
  let base = rv64GuestDirtyTrackedPageCached(
    0x9000_0000,
    cachePolicy: .writeBack,
    capabilities: capabilities,
    mode: .sv48x4)
  try #require(base != 0)
  let metadata = try #require(RvExtendedPTEMetadata(rawValue: 3))
  let tagged = try #require(rvExtendedPTEMetadataWrite(
    metadata, into: base, extendedSoftwareBits: true))

  #expect(rv64GuestDirtyState(of: tagged, levelFromLeaf: 0, mode: .sv48x4) == nil)
  #expect(rv64GuestDirtyState(
    of: tagged,
    levelFromLeaf: 0,
    mode: .sv48x4,
    extendedSoftwareBits: true) == .writableClean)
  let dirty = rv64GuestDirtyAfterWriteEntry(
    tagged,
    levelFromLeaf: 0,
    mode: .sv48x4,
    extendedSoftwareBits: true)
  #expect(dirty != 0)
  #expect(rvExtendedPTEMetadata(in: dirty, extendedSoftwareBits: true) == metadata)
  #expect(dirty & RvPageTableAccessDirty.dirty != 0)
}

@Test func guestPublicationCarriesMetadataOnlyWhenCapabilitiesProveTheExtension() throws {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 4096, alignment: 16)
  defer { backing.deallocate() }
  let metadata = try #require(RvExtendedPTEMetadata(rawValue: 2))
  let guestPhysical: UInt64 = 0x40_0000
  let hostPhysical: UInt64 = 0x9000_0000
  let tablePhysical: UInt64 = 0x20_0000

  let deniedCapabilities = try #require(Rv64GuestTranslationCapabilities(
    physicalAddressBits: 56, sv39x4: false, sv48x4: true, sv57x4: false, svnapot: true))
  guard var denied = Rv64GuestTranslation(
    backing: backing,
    physical: tablePhysical,
    mode: .sv48x4,
    capabilities: deniedCapabilities)
  else {
    Issue.record("guest translation construction")
    return
  }
  let deniedGuestInsertion = denied.insertDirtyTrackedWithExtendedMetadata(
    guestPhysical: guestPhysical,
    physical: hostPhysical,
    metadata: metadata)
  #expect(!deniedGuestInsertion)

  let capabilities = try #require(Rv64GuestTranslationCapabilities(
    physicalAddressBits: 56,
    sv39x4: false,
    sv48x4: true,
    sv57x4: false,
    svnapot: true,
    extendedSoftwareBits: true))
  guard var translation = Rv64GuestTranslation(
    backing: backing,
    physical: tablePhysical,
    mode: .sv48x4,
    capabilities: capabilities)
  else {
    Issue.record("capable guest translation construction")
    return
  }
  let guestInsertion = translation.insertDirtyTrackedWithExtendedMetadata(
    guestPhysical: guestPhysical,
    physical: hostPhysical,
    metadata: metadata)
  #expect(guestInsertion)
  guard let leaf = translation.leaf(guestPhysical) else {
    Issue.record("missing guest metadata leaf")
    return
  }
  #expect(rvExtendedPTEMetadata(in: leaf, extendedSoftwareBits: true) == metadata)
  #expect(rv64GuestDirtyState(
    of: leaf,
    levelFromLeaf: 0,
    mode: .sv48x4,
    extendedSoftwareBits: true) == .writableClean)
}

@Test func guestEntryClassificationUsesTheSameFailClosedBoundary() throws {
  let capabilities = try #require(Rv64GuestTranslationCapabilities(
    physicalAddressBits: 56, sv39x4: false, sv48x4: true, sv57x4: true, svnapot: true))
  let base = rv64GuestPageCached(
    0x8000_0000,
    read: true,
    write: true,
    execute: false,
    cachePolicy: .writeBack,
    capabilities: capabilities)
  try #require(base != 0)
  let metadata = try #require(RvExtendedPTEMetadata(rawValue: 1))
  let tagged = try #require(rvExtendedPTEMetadataWrite(
    metadata, into: base, extendedSoftwareBits: true))

  #expect(rv64GuestEntryKind(base, levelFromLeaf: 0, mode: .sv48x4) == .leaf)
  #expect(rv64GuestEntryKind(tagged, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind(
    tagged,
    levelFromLeaf: 0,
    mode: .sv48x4,
    extendedSoftwareBits: true) == .leaf)

  #expect(rv64GuestLiveEdit(
    old: base,
    new: tagged,
    levelFromLeaf: 0,
    mode: .sv48x4,
    svvptc: true,
    extendedSoftwareBits: true) == .storeThenInvalidate)
}
