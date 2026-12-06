import KCore
import TarwinArchAarch64
import Testing

private let dirtyBit = UInt64(1) << 51
private let readOnlyBit = UInt64(1) << 7

@Test func directDirtyStatesDecodeEveryWritableShapeExactly() {
  let pa: UInt64 = 0x24000
  let readOnly = armUserPage(pa, write: false, execute: false, lpa2: false)
  let untracked = armUserPage(pa, write: true, execute: false, lpa2: false)
  #expect(readOnly != 0 && untracked != 0)
  #expect(
    armDirectDirtyState(of: readOnly, level: 3, layout: .direct) == .readOnly)
  #expect(
    armDirectDirtyState(of: untracked, level: 3, layout: .direct) == .writableUntracked)

  let clean = armDirectDirtyTrackingInitialEntry(untracked, level: 3, layout: .direct)
  #expect(clean == untracked | dirtyBit | readOnlyBit)
  #expect(
    armDirectDirtyState(of: clean, level: 3, layout: .direct) == .writableClean)

  let dirty = armDirectDirtyAfterWriteEntry(clean, level: 3, layout: .direct)
  #expect(dirty == clean & ~readOnlyBit)
  #expect(dirty & dirtyBit != 0)
  #expect(
    armDirectDirtyState(of: dirty, level: 3, layout: .direct) == .writableDirty)
  #expect(armDirectDirtyAfterWriteEntry(dirty, level: 3, layout: .direct) == dirty)
  #expect(armDirectDirtyRearmedEntry(dirty, level: 3, layout: .direct) == clean)
}

@Test func dirtyTrackingRefusesLossyOrPermissionWideningTransitions() {
  let pa: UInt64 = 0x24000
  let readOnly = armUserPage(pa, write: false, execute: false, lpa2: false)
  let untracked = armUserPage(pa, write: true, execute: false, lpa2: false)
  let clean = armDirectDirtyTrackingInitialEntry(untracked, level: 3, layout: .direct)
  let dirty = armDirectDirtyAfterWriteEntry(clean, level: 3, layout: .direct)
  #expect(readOnly != 0 && clean != 0 && dirty != 0)

  // Read-only state is never widened as a side effect, clean state cannot be
  // rearmed before a write, and untracked state cannot acquire tracking after
  // writes software did not observe.
  #expect(armDirectDirtyAfterWriteEntry(readOnly, level: 3, layout: .direct) == 0)
  #expect(armDirectDirtyRearmedEntry(clean, level: 3, layout: .direct) == 0)
  #expect(armDirectDirtyRearmedEntry(untracked, level: 3, layout: .direct) == 0)
  #expect(armDirectDirtyTrackingInitialEntry(clean, level: 3, layout: .direct) == 0)
  #expect(armDirectDirtyTrackingInitialEntry(readOnly, level: 3, layout: .direct) == 0)

  // Sealing writable state clears DBM as well as setting AP[2]; merely setting
  // AP[2] would leave the writable-clean encoding rather than read-only memory.
  for writable in [untracked, clean, dirty] {
    let sealed = armDirectDirtySealedReadOnlyEntry(writable, level: 3, layout: .direct)
    #expect(sealed != 0)
    #expect(sealed & dirtyBit == 0)
    #expect(sealed & readOnlyBit != 0)
    #expect(armDirectDirtyState(of: sealed, level: 3, layout: .direct) == .readOnly)
  }
  #expect(armDirectDirtySealedReadOnlyEntry(readOnly, level: 3, layout: .direct) == 0)
}

@Test func dirtyTrackingRejectsTablesAndThePermissionIndirectionLayout() {
  let pa: UInt64 = 0x24000
  let untracked = armUserPage(pa, write: true, execute: false, lpa2: false)
  let table = armTableDescriptor(0x40000)
  #expect(untracked != 0 && table != 0)

  #expect(armDirectDirtyState(of: table, level: 2, layout: .direct) == nil)
  #expect(armDirectDirtyState(of: untracked, level: 2, layout: .direct) == nil)
  #expect(armDirectDirtyState(of: untracked, level: 3, layout: .guarded) == nil)
  #expect(armDirectDirtyTrackingInitialEntry(table, level: 2, layout: .direct) == 0)
  #expect(armDirectDirtyTrackingInitialEntry(untracked, level: 3, layout: .guarded) == 0)
  #expect(armUserDirtyTrackedPage(pa, lpa2: false, layout: .guarded) == 0)
  #expect(armUserDirtyTrackedBlock32MiB(armBlock32MiBSize, lpa2: false, layout: .guarded) == 0)
}

@Test func dirtyTrackedConstructorsPreserveTranslationAndMemoryType() {
  let pa: UInt64 = 0x24000
  for policy in [MemoryCachePolicy.writeBack, .writeCombining, .uncached] {
    let ordinary = armUserPageCached(
      pa, write: true, execute: false, lpa2: false, cachePolicy: policy)
    let tracked = armUserDirtyTrackedPageCached(pa, lpa2: false, cachePolicy: policy)
    #expect(ordinary != 0 && tracked != 0)
    #expect(tracked & ~(dirtyBit | readOnlyBit) == ordinary)
    #expect(armUserLeafMatchesCachePolicy(tracked, cachePolicy: policy))
    #expect(armDirectDirtyState(of: tracked, level: 3, layout: .direct) == .writableClean)
  }
  #expect(armUserDirtyTrackedPageCached(pa, lpa2: false, cachePolicy: .device) == 0)

  let tagged = armUserDirtyTrackedTaggedPage(pa, lpa2: false)
  #expect(tagged != 0)
  #expect(armStageOneLeafIsTaggedMemory(tagged))
  #expect(armDirectDirtyState(of: tagged, level: 3, layout: .direct) == .writableClean)

  let blockPA = armBlock32MiBSize
  let ordinaryBlock = armUserBlock32MiB(blockPA, write: true, execute: false, lpa2: false)
  let trackedBlock = armUserDirtyTrackedBlock32MiB(blockPA, lpa2: false)
  #expect(ordinaryBlock != 0 && trackedBlock != 0)
  #expect(trackedBlock & ~(dirtyBit | readOnlyBit) == ordinaryBlock)
  #expect(armDirectDirtyState(of: trackedBlock, level: 2, layout: .direct) == .writableClean)
  #expect(armUserDirtyTrackedBlock32MiBCached(blockPA, lpa2: false, cachePolicy: .device) == 0)

  let taggedBlock = armUserDirtyTrackedTaggedBlock32MiB(blockPA, lpa2: false)
  #expect(taggedBlock != 0)
  #expect(armStageOneLeafIsTaggedMemory(taggedBlock))
  #expect(armDirectDirtyState(of: taggedBlock, level: 2, layout: .direct) == .writableClean)
}

@Test func dirtyTrackingAppliesInTheLPA2DescriptorFormat() {
  let pa: UInt64 = 0x24000
  let tracked = armUserDirtyTrackedPage(pa, lpa2: true)
  #expect(tracked != 0)
  #expect(
    armDirectDirtyState(of: tracked, level: 3, layout: .direct, format: .bits52)
      == .writableClean)
  let dirty = armDirectDirtyAfterWriteEntry(tracked, level: 3, layout: .direct, format: .bits52)
  #expect(dirty != 0)
  #expect(armDirectDirtyRearmedEntry(dirty, level: 3, layout: .direct, format: .bits52) == tracked)

  let block = armUserDirtyTrackedBlock32MiB(armBlock32MiBSize, lpa2: true)
  #expect(block != 0)
  #expect(
    armDirectDirtyState(of: block, level: 2, layout: .direct, format: .bits52)
      == .writableClean)
}

@Test func userTranslationPublishesAndSealsDirtyTrackedPages() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  guard var tables = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let va: UInt64 = 1 << 32
  let pa: UInt64 = 0x24000
  let inserted = tables.insertCached(
    virtual: va, physical: pa, write: true, execute: false, cachePolicy: .writeBack,
    dirtyTracked: true)
  let mapsPrivate = tables.mapsPrivateDataPage(va, physical: pa)
  #expect(inserted)
  #expect(mapsPrivate)

  let words = storage.bindMemory(to: UInt64.self)
  let published = words.first {
    armStageOneDescriptorKind($0, level: 3) == .leaf
      && ArmDescriptorFormat.bits48.outputAddress($0) == pa
  }
  let leaf = try #require(published)
  #expect(armDirectDirtyState(of: leaf, level: 3, layout: .direct) == .writableClean)

  // A logically mutable clean dirty-tracked page is valid input to RELRO
  // sealing. The seal must clear DBM, not merely set AP[2], so the result is
  // genuinely read-only rather than a re-armed write trap.
  let sealedRange = tables.sealReadOnly(va..<(va + 16384))
  #expect(sealedRange)
  let sealed = try #require(words.first {
    armStageOneDescriptorKind($0, level: 3) == .leaf
      && ArmDescriptorFormat.bits48.outputAddress($0) == pa
  })
  #expect(armDirectDirtyState(of: sealed, level: 3, layout: .direct) == .readOnly)
  #expect(sealed & dirtyBit == 0)
}

@Test func dirtyTrackedPrivateDataRemainsWritableEvidenceAfterWriteTransition() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  guard var tables = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let va: UInt64 = 1 << 32
  let pa: UInt64 = 0x24000
  let inserted = tables.insertCached(
    virtual: va, physical: pa, write: true, execute: false, cachePolicy: .writeBack,
    dirtyTracked: true)
  #expect(inserted)

  let words = storage.bindMemory(to: UInt64.self)
  let leafIndex = try #require(words.indices.first {
    armStageOneDescriptorKind(words[$0], level: 3) == .leaf
      && ArmDescriptorFormat.bits48.outputAddress(words[$0]) == pa
  })
  let clean = words[leafIndex]
  #expect(armDirectDirtyState(of: clean, level: 3, layout: .direct) == .writableClean)
  let dirty = armDirectDirtyAfterWriteEntry(clean, level: 3, layout: .direct)
  #expect(dirty != 0)
  words[leafIndex] = dirty

  // The AP transition is evidence consumption, not loss of the page's
  // writable-private-data role. Exact physical ownership still has to match.
  let exactPage = tables.mapsPrivateDataPage(va, physical: pa)
  let wrongPage = tables.mapsPrivateDataPage(va, physical: pa + 16384)
  #expect(exactPage)
  #expect(!wrongPage)
}

@Test func userTranslationRefusesImpossibleDirtyTracking() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  guard var tables = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let va: UInt64 = 1 << 32
  let pa: UInt64 = 0x24000
  let before = Array(storage.bindMemory(to: UInt64.self))
  let readOnlyTracked = tables.insertCached(
    virtual: va, physical: pa, write: false, execute: false, cachePolicy: .writeBack,
    dirtyTracked: true)
  let executableTracked = tables.insertCached(
    virtual: va, physical: pa, write: true, execute: true, cachePolicy: .writeBack,
    dirtyTracked: true)
  let deviceTracked = tables.insertCached(
    virtual: va, physical: pa, write: true, execute: false, cachePolicy: .device,
    dirtyTracked: true)
  #expect(!readOnlyTracked)
  #expect(!executableTracked)
  #expect(!deviceTracked)
  #expect(Array(storage.bindMemory(to: UInt64.self)) == before)

  let guardedStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { guardedStorage.deallocate() }
  guard var guarded = ArmUserTranslation(backing: guardedStorage, physical: root, layout: .guarded) else {
    Issue.record("failed to open guarded arena")
    return
  }
  let guardedTracked = guarded.insertCached(
    virtual: va, physical: pa, write: true, execute: false, cachePolicy: .writeBack,
    dirtyTracked: true)
  #expect(!guardedTracked)
}

@Test func dirtyTrackedLargeTranslationsPublishAndReadBackExactly() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 16384, alignment: 16)
  defer { storage.deallocate() }
  let root: UInt64 = 0x80000
  guard var tables = ArmUserTranslation(backing: storage, physical: root) else {
    Issue.record("failed to open owned arena")
    return
  }
  let contiguousVA: UInt64 = 1 << 32
  let contiguousPA: UInt64 = 0x200_0000
  let insertedContiguous = tables.insertContiguous2MiB(
    virtual: contiguousVA, physical: contiguousPA, write: true, execute: false,
    dirtyTracked: true)
  let mapsTrackedContiguous = tables.mapsContiguous2MiB(
    contiguousVA, physical: contiguousPA, write: true, execute: false, dirtyTracked: true)
  let mapsUntrackedContiguous = tables.mapsContiguous2MiB(
    contiguousVA, physical: contiguousPA, write: true, execute: false)
  #expect(insertedContiguous)
  #expect(mapsTrackedContiguous)
  #expect(!mapsUntrackedContiguous)

  let blockVA = contiguousVA + armBlock32MiBSize
  let blockPA = contiguousPA + armBlock32MiBSize
  let insertedBlock = tables.insertBlock32MiB(
    virtual: blockVA, physical: blockPA, write: true, execute: false, dirtyTracked: true)
  let mapsTrackedBlock = tables.mapsBlock32MiB(
    blockVA, physical: blockPA, write: true, execute: false, dirtyTracked: true)
  let mapsUntrackedBlock = tables.mapsBlock32MiB(
    blockVA, physical: blockPA, write: true, execute: false)
  #expect(insertedBlock)
  #expect(mapsTrackedBlock)
  #expect(!mapsUntrackedBlock)

  let words = storage.bindMemory(to: UInt64.self)
  #expect(
    words.contains {
      armDirectDirtyState(of: $0, level: 2, layout: .direct) == .writableClean
        && ArmDescriptorFormat.bits48.outputAddress($0) == blockPA
    })

  // Once hardware or the software fault path consumes the first write, the
  // same large translations remain writable dirty-tracked translations. Exact
  // physical and permission evidence must survive the per-leaf AP transition.
  for index in words.indices {
    let state = armDirectDirtyState(of: words[index], level: 3, layout: .direct)
    let output = ArmDescriptorFormat.bits48.outputAddress(words[index])
    if state == .writableClean,
      output >= contiguousPA, output < contiguousPA + armContiguous2MiBSize {
      words[index] = armDirectDirtyAfterWriteEntry(words[index], level: 3, layout: .direct)
    }
    if armDirectDirtyState(of: words[index], level: 2, layout: .direct) == .writableClean,
      output == blockPA {
      words[index] = armDirectDirtyAfterWriteEntry(words[index], level: 2, layout: .direct)
    }
  }
  let mapsWrittenContiguous = tables.mapsContiguous2MiB(
    contiguousVA, physical: contiguousPA, write: true, execute: false, dirtyTracked: true)
  let mapsWrittenBlock = tables.mapsBlock32MiB(
    blockVA, physical: blockPA, write: true, execute: false, dirtyTracked: true)
  #expect(mapsWrittenContiguous)
  #expect(mapsWrittenBlock)
}

@Test func softwareDirtyTransitionAcceptsOnlyAWritePermissionFaultOfACleanLeaf() {
  let pa: UInt64 = 0x24000
  let clean = armUserDirtyTrackedPage(pa, lpa2: false)
  #expect(clean != 0)
  let dirty = armDirectDirtyWriteFaultTransition(
    access: .write, cause: .permission, leaf: clean, level: 3, layout: .direct)
  #expect(dirty != 0)
  #expect(armDirectDirtyState(of: dirty, level: 3, layout: .direct) == .writableDirty)

  for access in [ArmMemoryFaultAccess.read, .execute] {
    #expect(
      armDirectDirtyWriteFaultTransition(
        access: access, cause: .permission, leaf: clean, level: 3, layout: .direct) == 0)
  }
  for cause in [ArmMemoryFaultCause.translation, .tagCheck] {
    #expect(
      armDirectDirtyWriteFaultTransition(
        access: .write, cause: cause, leaf: clean, level: 3, layout: .direct) == 0)
  }
  #expect(
    armDirectDirtyWriteFaultTransition(
      access: .write, cause: .permission, leaf: dirty, level: 3, layout: .direct) == 0)
  #expect(
    armDirectDirtyWriteFaultTransition(
      access: .write, cause: .permission, leaf: clean, level: 3, layout: .guarded) == 0)
}
