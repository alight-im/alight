import KCore
import TarwinArchRv64
import Testing

private let frame: UInt64 = 0x8020_0000
private let accessed = RvPageTableAccessDirty.accessed
private let dirty = RvPageTableAccessDirty.dirty
private let tracked = RvPageTableAccessDirty.dirtyTracked
private let adue = RvEnvironmentConfigurationBit.accessDirtyUpdateEnable

@Test func svaduAdmissionAndFirmwareControlAreSeparateFacts() {
  // ADUE is machine-mode configuration evidence. A writable control without
  // it enabled is still Svade behavior; a set bit without the architectural
  // feature is malformed and admits no hardware-update mode.
  #expect(rvAccessDirtyUpdateMode(menvcfg: 0, svadu: false) == .softwareFaults)
  #expect(rvAccessDirtyUpdateMode(menvcfg: 0, svadu: true) == .softwareFaults)
  #expect(rvAccessDirtyUpdateMode(menvcfg: adue, svadu: true) == .hardware)
  #expect(rvAccessDirtyUpdateMode(menvcfg: adue, svadu: false) == nil)
  #expect(rvAccessDirtyUpdateMode(menvcfg: adue | 1, svadu: true) == .hardware)
}

@Test func accessAgingPreservesDirtyEvidenceAndRequiresInvalidation() {
  let clean = rvUserDirtyTrackedPage(frame, sv57: false)
  let written = rvDirtyAfterWriteEntry(clean, level: 0, sv57: false)
  #expect(rvLeafAccessEvidence(written, level: 0, sv57: false) == true)
  #expect(rvLeafDirtyEvidence(written, level: 0, sv57: false) == true)

  let aged = rvAccessAgeClearedEntry(written, level: 0, sv57: false)
  #expect(aged == written & ~accessed)
  #expect(aged & dirty != 0)
  #expect(aged & tracked != 0)
  #expect(rvLeafAccessEvidence(aged, level: 0, sv57: false) == false)
  #expect(rvLeafDirtyEvidence(aged, level: 0, sv57: false) == true)
  #expect(rvLiveEdit(old: written, new: aged, level: 0, sv57: false, svvptc: false) == .storeThenInvalidate)
  #expect(rvAccessAgeClearedEntry(aged, level: 0, sv57: false) == 0)
  #expect(rvAccessAgeClearedEntry(0, level: 0, sv57: false) == 0)
  #expect(rvLeafAccessEvidence(0, level: 0, sv57: false) == nil)

  // Aging applies to every leaf kind. A read of shadow-stack memory or an
  // instruction fetch is access evidence even though neither is dirty data.
  let shadow = rvUserShadowStackPage(frame) | accessed
  #expect(rvAccessAgeClearedEntry(shadow, level: 0, sv57: false) == shadow & ~accessed)
}

@Test func dirtyTrackedPublicationStartsReadableAndWriteObserved() {
  let ordinary = rvUserPage(frame, write: true, execute: false)
  #expect(ordinary != 0)
  #expect(ordinary & (accessed | dirty) == 0)

  let tracked = rvUserDirtyTrackedPage(frame, sv57: false)
  #expect(tracked == ordinary | accessed | RvPageTableAccessDirty.dirtyTracked)
  #expect(rvDirtyTrackingState(of: ordinary, level: 0, sv57: false) == nil)
  #expect(rvDirtyTrackingState(of: tracked, level: 0, sv57: false) == .writableClean)

  // A leaf that has already been accessed is not silently re-laundered into
  // first-publication state, and neither is dirty evidence erased.
  #expect(rvDirtyTrackingInitialEntry(tracked, level: 0, sv57: false) == 0)
  #expect(rvDirtyTrackingInitialEntry(tracked | dirty, level: 0, sv57: false) == 0)
}

@Test func dirtyStateTransitionsPreserveIdentityAndEvidence() {
  let clean = rvUserDirtyTrackedPage(frame, sv57: false)
  #expect(clean != 0)
  let written = rvDirtyAfterWriteEntry(clean, level: 0, sv57: false)
  #expect(written == clean | dirty)
  #expect(rvDirtyTrackingState(of: written, level: 0, sv57: false) == .writableDirty)

  // The transition is idempotent as evidence, not a toggle: a second write
  // adds no new bit and software must scan the dirty bit itself.
  #expect(rvDirtyAfterWriteEntry(written, level: 0, sv57: false) == written)

  let rearmed = rvDirtyRearmedEntry(written, level: 0, sv57: false)
  #expect(rearmed == clean)
  #expect(rvLiveEdit(old: written, new: rearmed, level: 0, sv57: false, svvptc: false) == .storeThenInvalidate)
  #expect(rvLiveEdit(old: written, new: rearmed, level: 0, sv57: false, svvptc: true) == .storeThenInvalidate)
  #expect(rearmed & dirty == 0)
  #expect(rearmed & accessed != 0)
  #expect(rvDirtyRearmedEntry(clean, level: 0, sv57: false) == 0)
  #expect(rvDirtyRearmedEntry((written & ~accessed) | dirty, level: 0, sv57: false) == 0)

  // Sealing withdraws W but keeps D. The memory manager can therefore
  // write back a dirty page after revoking writes without losing the fact
  // that writeback is owed; re-arming before sealing is the clean-page path.
  let sealedDirty = rvDirtySealedReadOnlyEntry(written, level: 0, sv57: false)
  #expect(sealedDirty == (written & ~UInt64(4)))
  #expect(rvDirtyTrackingState(of: sealedDirty, level: 0, sv57: false) == .readOnly)
  #expect(sealedDirty & dirty != 0)
  let sealedClean = rvDirtySealedReadOnlyEntry(clean, level: 0, sv57: false)
  #expect(sealedClean & (UInt64(4) | dirty) == 0)
  #expect(rvDirtyTrackingReleasedEntry(sealedClean, level: 0, sv57: false) == sealedClean & ~tracked)
  #expect(rvDirtyTrackingReleasedEntry(sealedDirty, level: 0, sv57: false) == 0)
  #expect(rvDirtyTrackingReleasedEntry(clean, level: 0, sv57: false) == 0)
}

@Test func accessDirtyFaultTransitionChecksPermissionBeforeAccounting() {
  let writable = rvUserDirtyTrackedPage(frame, sv57: false)
  #expect(writable != 0)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .write, cause: .translation, leaf: writable, level: 0, sv57: false)
      == writable | dirty)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .read, cause: .translation, leaf: writable, level: 0, sv57: false) == 0)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .write, cause: .permission, leaf: writable, level: 0, sv57: false) == 0)

  // Constructor output before tracked publication has both accounting bits
  // clear: any permitted access sets A, and a permitted write sets D too.
  let untouched = rvUserPage(frame, write: true, execute: false)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .read, cause: .translation, leaf: untouched, level: 0, sv57: false)
      == untouched | accessed)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .write, cause: .translation, leaf: untouched, level: 0, sv57: false)
      == untouched | accessed | dirty)

  // Missing permission never widens under the accounting interpretation,
  // even when A/D are clear and therefore translation-looking to the walker.
  let readOnly = rvUserPage(frame, write: false, execute: false)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .write, cause: .translation, leaf: readOnly, level: 0, sv57: false) == 0)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .execute, cause: .translation, leaf: readOnly, level: 0, sv57: false) == 0)
  let executeOnly = (untouched & ~UInt64(0x16)) | 0x19  // V/X/U, no R/W.
  #expect(
    rvAccessDirtyFaultTransition(
      access: .execute, cause: .translation, leaf: executeOnly, level: 0, sv57: false)
      == executeOnly | accessed)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .read, cause: .translation, leaf: executeOnly, level: 0, sv57: false) == 0)

  // A shadow-stack page participates in architectural accounting only for
  // the instruction form that may write it. Ordinary stores never become
  // repairable writes, while reads remain readable under Zicfiss.
  let shadow = rvUserShadowStackPage(frame)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .write, cause: .translation, leaf: shadow, level: 0, sv57: false) == 0)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .write, cause: .translation, leaf: shadow, level: 0, sv57: false,
      shadowStackInstruction: true) == shadow | accessed | dirty)
  #expect(
    rvAccessDirtyFaultTransition(
      access: .read, cause: .translation, leaf: shadow, level: 0, sv57: false)
      == shadow | accessed)
}

@Test func dirtyTrackingRefusesMemoryOutsideTheOwnershipDomain() {
  let tracked = rvUserDirtyTrackedPage(frame, sv57: false)
  #expect(tracked != 0)
  let invalid = tracked & ~UInt64(1)
  let global = tracked | UInt64(1) << 5
  let executable = tracked | UInt64(1) << 3
  let shadow = rvUserShadowStackPage(frame) | accessed
  let device = rvUserPageCached(frame, write: true, execute: false, cachePolicy: .device)
    | accessed
  let table = (frame >> 12) << 10 | 1

  let unmarkedWritable = rvUserPage(frame, write: true, execute: false) | accessed
  #expect(rvDirtyTrackingState(of: unmarkedWritable, level: 0, sv57: false) == nil)
  for leaf in [invalid, global, executable, shadow, device, table, unmarkedWritable, 0] {
    #expect(rvDirtyTrackingState(of: leaf, level: 0, sv57: false) == nil)
    #expect(rvDirtyAfterWriteEntry(leaf, level: 0, sv57: false) == 0)
  }
  #expect(rvUserDirtyTrackedPageCached(frame, cachePolicy: .device, sv57: false) == 0)
  #expect(rvUserDirtyTrackedPage(frame + 1, sv57: false) == 0)
  #expect(rvUserDirtyTrackedPage(frame, sv57: true) != 0)

  // Device memory is outside dirty ownership, but its architectural A/D
  // accounting is still exact: excluding it from repair would fault-loop a
  // valid device mapping on an Svade machine.
  #expect(
    rvAccessDirtyFaultTransition(
      access: .write, cause: .translation, leaf: device & ~dirty, level: 0, sv57: false)
      == device | dirty)
}

@Test func dirtyTrackingCoversLargeAndNapotLeaves() {
  let twoMiB = rvUserDirtyTrackedLargePage(0x20_0000, level: .page2MiB, sv57: false)
  let oneGiB = rvUserDirtyTrackedLargePage(0x4000_0000, level: .page1GiB, sv57: false)
  let napot = rvUserDirtyTrackedNapot64KiBPage(0x1_0000, sv57: false)
  #expect(twoMiB != 0)
  #expect(oneGiB != 0)
  #expect(napot != 0)
  #expect(rvDirtyTrackingState(of: twoMiB, level: 1, sv57: false) == .writableClean)
  #expect(rvDirtyTrackingState(of: oneGiB, level: 2, sv57: false) == .writableClean)
  #expect(rvDirtyTrackingState(of: napot, level: 0, sv57: false) == .writableClean)
  #expect(rvDirtyAfterWriteEntry(twoMiB, level: 1, sv57: false) == twoMiB | dirty)
  #expect(rvDirtyRearmedEntry(napot | dirty, level: 0, sv57: false) == napot)

  // A large leaf and a base leaf can have the same bit pattern when their
  // alignment permits it; depth is ownership metadata supplied with the leaf,
  // not information encoded in it. The composition must retain the published
  // level and must not re-read that evidence as constituent base pages after
  // a split.
  #expect(rvUserDirtyTrackedLargePage(0x20_1000, level: .page2MiB, sv57: false) == 0)
  #expect(
    rvUserDirtyTrackedLargePageCached(
      0x20_0000, cachePolicy: .device, level: .page2MiB, sv57: false) == 0)
}

@Test func dirtyTrackedInsertionPublishesExactLeafShapes() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 12 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var translation = RvUserTranslation(backing: storage, physical: 0x100000) else {
    Issue.record("init")
    return
  }

  let smallVA = UInt64(1) << 32
  let smallPA: UInt64 = 0x2000_0000
  let smallInserted = translation.insertDirtyTracked(virtual: smallVA, physical: smallPA)
  #expect(smallInserted)
  let small = translation.leaf(smallVA)
  #expect(small == rvUserDirtyTrackedPage(smallPA, sv57: false))
  #expect(rvDirtyTrackingState(of: small ?? 0, level: 0, sv57: false) == .writableClean)
  let duplicateSmall = translation.insertDirtyTracked(virtual: smallVA, physical: smallPA + 4096)
  #expect(!duplicateSmall)

  let largeVA = UInt64(1) << 33
  let largePA: UInt64 = 0x4000_0000
  let largeInserted = translation.insertDirtyTrackedLarge(
    virtual: largeVA, physical: largePA, level: .page2MiB)
  #expect(largeInserted)
  let large = translation.largeLeaf(largeVA, level: .page2MiB)
  #expect(large == rvUserDirtyTrackedLargePage(largePA, level: .page2MiB, sv57: false))
  let largeEnd = translation.largeLeaf(largeVA + 0x1f_f000, level: .page2MiB)
  let largeAsSmall = translation.leaf(largeVA)
  #expect(largeEnd == large)
  #expect(largeAsSmall == nil)

  let napotVA = UInt64(1) << 34
  let napotPA: UInt64 = 0x4010_0000
  let napotInserted = translation.insertDirtyTrackedNapot64KiB(
    virtual: napotVA, physical: napotPA)
  #expect(napotInserted)
  let napot = rvUserDirtyTrackedNapot64KiBPage(napotPA, sv57: false)
  var replicated = true
  for page in 0..<16 {
    replicated = replicated && translation.leaf(napotVA + UInt64(page) * 4096) == napot
  }
  let afterNapot = translation.leaf(napotVA + 65536)
  #expect(replicated)
  #expect(afterNapot == nil)

  // Refusal is atomic and domain-exact: device memory, misalignment, write
  // overlap and noncanonical user addresses publish nothing at those slots.
  let before = translation.leaf(smallVA + 4096)
  let deviceRefused = translation.insertDirtyTrackedCached(
    virtual: smallVA + 4096, physical: smallPA + 4096, cachePolicy: .device)
  let afterDeviceRefusal = translation.leaf(smallVA + 4096)
  #expect(!deviceRefused)
  #expect(afterDeviceRefusal == before)
  let misalignedLarge = translation.insertDirtyTrackedLarge(
    virtual: largeVA + 4096, physical: largePA, level: .page2MiB)
  let misalignedNapot = translation.insertDirtyTrackedNapot64KiB(
    virtual: napotVA + 4096, physical: napotPA)
  #expect(!misalignedLarge)
  #expect(!misalignedNapot)
}

@Test func dirtyScanScalesWithoutReencodingLeaves() {
  // Scale/behavior check across the architectural state matrix: independent
  // frame identities and cache policies retain every non-accounting bit while
  // write observation and re-arming are constant-size word operations.
  for index in 0..<128 {
    let pa = frame + UInt64(index) * 4096
    let policy: MemoryCachePolicy = index % 3 == 0 ? .writeCombining : (index % 3 == 1 ? .uncached : .writeBack)
    let clean = rvUserDirtyTrackedPageCached(pa, cachePolicy: policy, sv57: index % 2 == 0)
    #expect(clean != 0)
    #expect(rvDirtyTrackingState(of: clean, level: 0, sv57: index % 2 == 0) == .writableClean)
    let written = rvDirtyAfterWriteEntry(clean, level: 0, sv57: index % 2 == 0)
    #expect(written & dirty != 0)
    #expect(written >> 10 == clean >> 10)
    #expect((written >> 61) & 3 == (clean >> 61) & 3)
    #expect(rvDirtyRearmedEntry(written, level: 0, sv57: index % 2 == 0) == clean)
  }
}
