import TarwinArchX64
import Testing

@Test func accessEvidenceDecodesAndClearsOnlyTheAccessBit() {
  let leaf = x64UserPage(0x300000, paBits: 44, write: true, execute: false)
    | X64TranslationEvidence.accessedBit | (UInt64(1) << 11) | X64TranslationEvidence.dirtyBit
  let cleared = x64ClearingLeafAccess(leaf, level: 0, la57: false, paBits: 44)
  #expect(
    x64LeafAccessed(leaf, level: 0, la57: false, paBits: 44) == true
      && cleared == leaf & ~X64TranslationEvidence.accessedBit
      && cleared & X64TranslationEvidence.dirtyBit != 0
      && cleared & (UInt64(1) << 11) != 0)
}

@Test func accessEvidenceRefusesTablesAndImpossibleLevelsWithoutZeroingALeaf() {
  let table = UInt64(0x200000) | 3
  let leaf = x64UserPage(0x300000, paBits: 44, write: false, execute: true)
  let beyondPhysicalWidth = leaf | (UInt64(1) << 44)
  #expect(
    x64LeafAccessed(table, level: 1, la57: false, paBits: 44) == nil
      && x64LeafAccessed(beyondPhysicalWidth, level: 0, la57: false, paBits: 44) == nil
      && x64LeafAccessed(leaf, level: 4, la57: false, paBits: 44) == nil
      && x64ClearingLeafAccess(table, level: 1, la57: false, paBits: 44) == 0
      && x64ClearingLeafAccess(leaf, level: 0, la57: false, paBits: 44) != 0)
}

@Test func dirtyStatesDecodeEveryOrdinaryWritableShapeExactly() {
  let clean = x64UserPage(0x300000, paBits: 44, write: true, execute: false)
  let dirty = clean | X64TranslationEvidence.dirtyBit
  let readOnly = x64UserPage(0x300000, paBits: 44, write: false, execute: false)
  #expect(
    x64LeafDirtyState(of: clean, level: 0, la57: false, paBits: 44) == .writableClean
      && x64LeafDirtyState(of: dirty, level: 0, la57: false, paBits: 44) == .writableDirty
      && x64LeafDirtyState(of: readOnly, level: 0, la57: false, paBits: 44) == .notWritable)
}

@Test func dirtyWriteRearmAndSealTransitionsPreserveOnlyLegalEvidence() {
  let clean = x64UserPage(0x300000, paBits: 44, write: true, execute: false)
    | X64TranslationEvidence.accessedBit | (UInt64(1) << 10)
  let dirty = x64DirtyAfterWriteEntry(clean, level: 0, la57: false, paBits: 44)
  let rearmed = x64DirtyRearmedEntry(dirty, level: 0, la57: false, paBits: 44)
  let sealed = x64DirtySealedReadOnlyEntry(dirty, level: 0, la57: false, paBits: 44)
  #expect(
    dirty == clean | X64TranslationEvidence.dirtyBit
      && rearmed == clean
      && sealed & X64TranslationEvidence.writableBit == 0
      && sealed & X64TranslationEvidence.dirtyBit == 0
      && sealed & X64TranslationEvidence.accessedBit != 0
      && sealed & (UInt64(1) << 10) != 0)
}

@Test func dirtyOperationsRefuseShadowStackAndReadOnlyEncodings() {
  let shadow = x64UserShadowStackPage(0x300000, paBits: 44)
  let readOnly = x64UserPage(0x300000, paBits: 44, write: false, execute: false)
  #expect(
    x64LeafDirtyState(of: shadow, level: 0, la57: false, paBits: 44) == nil
      && x64DirtyAfterWriteEntry(shadow, level: 0, la57: false, paBits: 44) == 0
      && x64DirtyRearmedEntry(readOnly, level: 0, la57: false, paBits: 44) == 0
      && x64DirtySealedReadOnlyEntry(readOnly, level: 0, la57: false, paBits: 44) == 0)
}

@Test func dirtyTrackedUserPagesPublishCleanAccessedWritableEvidence() {
  let page = x64UserDirtyTrackedPage(0x300000, paBits: 44)
  #expect(
    page != 0
      && x64LeafAccessed(page, level: 0, la57: false, paBits: 44) == true
      && x64LeafDirtyState(of: page, level: 0, la57: false, paBits: 44) == .writableClean
      && x64UserDirtyTrackedPageCached(0x300000, paBits: 44, cachePolicy: .device) == 0)
}

@Test func evidenceEpochsRemainExactWhenRepeatedAtScale() {
  let clean = x64UserPage(0x300000, paBits: 44, write: true, execute: false)
    | X64TranslationEvidence.accessedBit
  var leaf = clean
  for _ in 0..<64 {
    leaf = x64DirtyAfterWriteEntry(leaf, level: 0, la57: false, paBits: 44)
    #expect(x64LeafDirtyState(of: leaf, level: 0, la57: false, paBits: 44) == .writableDirty)
    leaf = x64DirtyRearmedEntry(leaf, level: 0, la57: false, paBits: 44)
    leaf = x64ClearingLeafAccess(leaf, level: 0, la57: false, paBits: 44) | X64TranslationEvidence.accessedBit
    #expect(
      x64LeafDirtyState(of: leaf, level: 0, la57: false, paBits: 44) == .writableClean
        && x64LeafAccessed(leaf, level: 0, la57: false, paBits: 44) == true)
  }
  #expect(leaf == clean)
}

@Test func dirtyTrackedLargePagesAreIndependentTranslationGrains() {
  let small = x64UserDirtyTrackedLargePage(
    0x200000, paBits: 44, level: .page2MiB)
  let large = x64UserDirtyTrackedLargePage(
    0x40000000, paBits: 44, level: .page1GiB)
  #expect(
    small != 0 && large != 0
      && x64LeafDirtyState(of: small, level: 1, la57: false, paBits: 44) == .writableClean
      && x64LeafDirtyState(of: large, level: 2, la57: false, paBits: 44) == .writableClean
      && x64LeafDirtyState(of: small, level: 2, la57: false, paBits: 44) == nil)
}
