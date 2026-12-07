import KCore
import TarwinArchRv64
import Testing

private let guestTablePhysical: UInt64 = 0x20_0000
private let guestMemoryPhysical: UInt64 = 0x4000_0000

private func guestCapabilities(
  physicalAddressBits: UInt8 = 48,
  sv39x4: Bool = true,
  sv48x4: Bool = true,
  sv57x4: Bool = true,
  svnapot: Bool = true
) -> Rv64GuestTranslationCapabilities {
  guard let capabilities = Rv64GuestTranslationCapabilities(
    physicalAddressBits: physicalAddressBits,
    sv39x4: sv39x4,
    sv48x4: sv48x4,
    sv57x4: sv57x4,
    svnapot: svnapot)
  else {
    Issue.record("capabilities")
    return Rv64GuestTranslationCapabilities(
      physicalAddressBits: 48, sv39x4: false, sv48x4: true, sv57x4: false)!
  }
  return capabilities
}

private func guestBacking(_ frames: Int = 32) -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer.allocate(byteCount: frames * 4096, alignment: 16)
}

private func ownedVMIDAllocator(upTo vmid: UInt16) -> Rv64VMIDAllocator {
  guard var allocator = Rv64VMIDAllocator(vmidBits: 14) else {
    preconditionFailure("test VMID allocator shape must be valid")
  }
  while let allocated = allocator.allocate() {
    if allocated == vmid { return allocator }
  }
  preconditionFailure("test VMID must be allocatable")
}

@Test func x4GeometryAndAdmissionFollowTheArchitecturalModes() {
  #expect(Rv64GuestTranslationGeometry.guestPhysicalBits(.sv39x4) == 41)
  #expect(Rv64GuestTranslationGeometry.guestPhysicalBits(.sv48x4) == 50)
  #expect(Rv64GuestTranslationGeometry.guestPhysicalBits(.sv57x4) == 59)
  #expect(Rv64GuestTranslationGeometry.guestPhysicalBits(.bare) == 0)
  #expect(Rv64GuestTranslationGeometry.topLevel(.sv39x4) == 2)
  #expect(Rv64GuestTranslationGeometry.topLevel(.sv48x4) == 3)
  #expect(Rv64GuestTranslationGeometry.topLevel(.sv57x4) == 4)
  #expect(Rv64GuestTranslationGeometry.topLevel(.bare) == nil)

  // The root is the architectural x4 exception: eleven bits rather than the
  // nine bits used by every lower table.
  #expect(Rv64GuestTranslationGeometry.walkIndex(1 << 39, levelFromLeaf: 3, mode: .sv48x4) == 1)
  #expect(Rv64GuestTranslationGeometry.walkIndex(1 << 30, levelFromLeaf: 2, mode: .sv39x4) == 1)
  #expect(Rv64GuestTranslationGeometry.walkIndex(1 << 39, levelFromLeaf: 2, mode: .sv48x4) == 0)
  #expect(Rv64GuestTranslationGeometry.walkIndex(1 << 39, levelFromLeaf: 4, mode: .sv48x4) == nil)

  let capabilities = guestCapabilities(sv48x4: false)
  #expect(!capabilities.admits(.bare))
  #expect(capabilities.admits(.sv39x4))
  #expect(!capabilities.admits(.sv48x4))
  #expect(capabilities.admits(.sv57x4))
  #expect(rv64GuestPhysicalRangeValid((UInt64(1) << 50) - 1, bytes: 1, mode: .sv48x4))
  #expect(!rv64GuestPhysicalRangeValid(UInt64(1) << 50, bytes: 1, mode: .sv48x4))
  #expect(rv64GuestPhysicalRangeValid(UInt64(1) << 50, bytes: 1, mode: .sv57x4))
  #expect(Rv64GuestTranslationCapabilities(
    physicalAddressBits: 57, sv39x4: true, sv48x4: true, sv57x4: true) == nil)
}

@Test func guestLeafEncodingCarriesUserAccessADAndPBMTWithoutGlobal() {
  let capabilities = guestCapabilities()
  let readable = rv64GuestPageCached(
    guestMemoryPhysical, read: true, write: false, execute: false,
    cachePolicy: .writeBack, capabilities: capabilities)
  let writable = rv64GuestPageCached(
    guestMemoryPhysical, read: true, write: true, execute: false,
    cachePolicy: .writeCombining, capabilities: capabilities)
  #expect(readable != 0)
  #expect(writable != 0)
  #expect(readable & 0x10 != 0) // G-stage accesses are checked as U-mode.
  #expect(readable & 0x20 == 0) // VMID ownership forbids global translations.
  #expect(readable & RvPageTableAccessDirty.accessed != 0)
  #expect(readable & RvPageTableAccessDirty.dirty == 0)
  #expect(writable & RvPageTableAccessDirty.dirty != 0)
  #expect((writable >> 61) & 3 == rvCachePbmt(.writeCombining))
  #expect(readable & (UInt64(1) << 63) == 0)
  #expect((readable >> 54) & 0x7f == 0)

  // rv64 reserves write-without-read, but execute-only and read-write-execute
  // remain valid guest permission contracts.
  #expect(rv64GuestPageCached(
    guestMemoryPhysical, read: false, write: true, execute: false,
    cachePolicy: .writeBack, capabilities: capabilities) == 0)
  #expect(rv64GuestPageCached(
    guestMemoryPhysical, read: false, write: false, execute: true,
    cachePolicy: .writeBack, capabilities: capabilities) != 0)
  #expect(rv64GuestPageCached(
    guestMemoryPhysical, read: true, write: true, execute: true,
    cachePolicy: .writeBack, capabilities: capabilities) != 0)
  #expect(rv64GuestPageCached(
    guestMemoryPhysical + 4095, read: true, write: false, execute: false,
    cachePolicy: .writeBack, capabilities: capabilities) == 0)

  let narrow = guestCapabilities(physicalAddressBits: 32)
  #expect(rv64GuestPageCached(
    UInt64(1) << 32, read: true, write: false, execute: false,
    cachePolicy: .writeBack, capabilities: narrow) == 0)
  #expect(rv64GuestPageCached(
    (UInt64(1) << 32) - 4096, read: true, write: false, execute: false,
    cachePolicy: .writeBack, capabilities: narrow) != 0)
}

@Test func entryClassificationRejectsMalformedAndMisalignedEncodings() {
  let capabilities = guestCapabilities()
  let page = rv64GuestPageCached(
    guestMemoryPhysical, read: true, write: false, execute: false,
    cachePolicy: .writeBack, capabilities: capabilities)
  let large = rv64GuestLargePageCached(
    guestMemoryPhysical, read: true, write: false, execute: false,
    cachePolicy: .writeBack, level: .page2MiB, capabilities: capabilities)
  #expect(rv64GuestEntryKind(0, levelFromLeaf: 0, mode: .sv48x4) == .empty)
  #expect(rv64GuestEntryKind(page, levelFromLeaf: 0, mode: .sv48x4) == .leaf)
  #expect(rv64GuestEntryKind(large, levelFromLeaf: 1, mode: .sv48x4) == .leaf)
  #expect(rv64GuestEntryKind(large, levelFromLeaf: 0, mode: .sv48x4) == .leaf)

  // A nonzero invalid word is never silently empty, W-without-R remains
  // reserved, U must be present and G must remain absent.
  #expect(rv64GuestEntryKind(0x100, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind((page & ~UInt64(2)) | 4, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind(page & ~UInt64(0x10), levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind(page | 0x20, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind((page & ~(UInt64(0xf) << 10)) | (UInt64(1) << 63),
    levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind(page | (UInt64(3) << 61), levelFromLeaf: 0, mode: .sv48x4) == .malformed)
}

@Test func sv48x4InsertionUsesElevenBitRootAndRejectsTableMemoryAliasing() {
  let backing = guestBacking()
  defer { backing.deallocate() }
  guard var translation = Rv64GuestTranslation(
    backing: backing, physical: guestTablePhysical,
    mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let highGPA = UInt64(1) << 39
  let mutationResult1 = translation.insert(
    guestPhysical: highGPA, physical: guestMemoryPhysical,
    read: true, write: false, execute: false)
  #expect(mutationResult1)
  #expect(translation.rootEntry(1) != 0)
  #expect(translation.rootEntry(0) == 0)
  #expect(translation.leaf(highGPA) != nil)

  // The translation frames themselves are host physical memory, not guest
  // memory. Even a valid leaf encoding must not alias that ownership.
  let before = translation.usedFrames
  let mutationResult2 = translation.insert(
    guestPhysical: highGPA + 4096, physical: guestTablePhysical,
    read: true, write: false, execute: false)
  #expect(!mutationResult2)
  #expect(translation.usedFrames == before)
  #expect(translation.leaf(highGPA + 4096) == nil)
}

@Test func insertionRefusalIsAtomicAndDetachPreservesNoRecycleOwnership() {
  let backing = guestBacking()
  defer { backing.deallocate() }
  guard var translation = Rv64GuestTranslation(
    backing: backing, physical: guestTablePhysical,
    mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let gpa = UInt64(2) << 30
  let mutationResult3 = translation.insert(
    guestPhysical: gpa, physical: guestMemoryPhysical,
    read: true, write: true, execute: false)
  #expect(mutationResult3)
  let framesAfterInsert = translation.usedFrames

  // A duplicate destination is discovered before allocation, so refusal is
  // non-mutating rather than half-inserted.
  let mutationResult4 = translation.insert(
    guestPhysical: gpa, physical: guestMemoryPhysical + 4096,
    read: true, write: true, execute: false)
  #expect(!mutationResult4)
  #expect(translation.usedFrames == framesAfterInsert)
  #expect(translation.leaf(gpa) != nil)

  let mutationResult5 = translation.insert(
    guestPhysical: gpa + 1, physical: guestMemoryPhysical + 8192,
    read: true, write: false, execute: false)
  #expect(!mutationResult5)
  #expect(translation.usedFrames == framesAfterInsert)

  // Detach removes exactly the leaf. Branch memory stays allocated for the
  // owning composition until VMID quiescence and invalidation; reinsertion
  // through the surviving path remains possible.
  let mutationResult6 = translation.detach(guestPhysical: gpa)
  #expect(mutationResult6)
  #expect(translation.leaf(gpa) == nil)
  #expect(translation.usedFrames == framesAfterInsert)
  let mutationResult7 = translation.detach(guestPhysical: gpa)
  #expect(!mutationResult7)
  let mutationResult8 = translation.insert(
    guestPhysical: gpa, physical: guestMemoryPhysical + 4096,
    read: true, write: false, execute: false)
  #expect(mutationResult8)
  #expect(translation.usedFrames == framesAfterInsert)
}

@Test func largeLeafAdmissionAndExactLevelAuditingFollowModeGeometry() {
  let backing = guestBacking()
  defer { backing.deallocate() }
  guard var translation = Rv64GuestTranslation(
    backing: backing, physical: guestTablePhysical,
    mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let twoMiB = UInt64(2) << 20
  let gpa = UInt64(3) << 30
  let alignedPA = UInt64(0x4000_0000)
  let mutationResult9 = translation.insertLarge(
    guestPhysical: gpa, physical: alignedPA,
    read: true, write: true, execute: false, level: .page2MiB)
  #expect(mutationResult9)
  #expect(translation.largeLeaf(gpa, level: .page2MiB) != nil)
  #expect(translation.leaf(gpa) == nil)
  #expect(translation.largeLeaf(gpa, level: .page1GiB) == nil)
  let mutationResult10 = translation.insertLarge(
    guestPhysical: gpa + twoMiB, physical: alignedPA + 4096,
    read: true, write: false, execute: false, level: .page2MiB)
  #expect(!mutationResult10)
  let inside = gpa + 4096
  #expect(translation.leaf(inside) == nil)
  let mutationResult11 = translation.insert(
    guestPhysical: inside, physical: alignedPA + twoMiB,
    read: true, write: false, execute: false)
  #expect(!mutationResult11)
  let mutationResult12 = translation.detach(guestPhysical: inside)
  #expect(!mutationResult12)
  let mutationResult13 = translation.detachLarge(guestPhysical: gpa, level: .page2MiB)
  #expect(mutationResult13)
  #expect(translation.largeLeaf(gpa, level: .page2MiB) == nil)
}

@Test func modeWidthAndLevelBoundariesRefuseOutOfRangeTranslations() {
  let backing39 = guestBacking()
  let backing48 = guestBacking()
  defer { backing39.deallocate(); backing48.deallocate() }
  guard var sv39 = Rv64GuestTranslation(
    backing: backing39, physical: guestTablePhysical,
    mode: .sv39x4, capabilities: guestCapabilities()),
    var sv48 = Rv64GuestTranslation(
      backing: backing48, physical: 0x30_0000,
      mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  // Sv39x4 has only three levels; a 512 GiB level-three leaf has no parent
  // slot in that walk and is refused instead of being encoded as level noise.
  let mutationResult14 = sv39.insertLarge(
    guestPhysical: 0, physical: UInt64(1) << 39,
    read: true, write: false, execute: false, level: .page512GiB)
  #expect(!mutationResult14)
  let mutationResult15 = sv39.insert(
    guestPhysical: UInt64(1) << 41, physical: guestMemoryPhysical,
    read: true, write: false, execute: false)
  #expect(!mutationResult15)
  // Sv48x4's 50-bit width is beyond Sv39x4 but still narrower than Sv57x4.
  let mutationResult16 = sv48.insert(
    guestPhysical: UInt64(1) << 50, physical: guestMemoryPhysical,
    read: true, write: false, execute: false)
  #expect(!mutationResult16)
  let mutationResult17 = sv48.insert(
    guestPhysical: (UInt64(1) << 50) - 4096, physical: guestMemoryPhysical,
    read: true, write: false, execute: false)
  #expect(mutationResult17)
}

@Test func napotPublicationReplicatesIdenticalEntriesAndRequiresMachineEvidence() {
  let backing = guestBacking()
  defer { backing.deallocate() }
  guard var translation = Rv64GuestTranslation(
    backing: backing, physical: guestTablePhysical,
    mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let gpa = UInt64(4) << 30
  let physical = UInt64(0x4200_0000)
  #expect(physical & 65_535 == 0)
  let mutationResult18 = translation.insertNapot64KiB(
    guestPhysical: gpa, physical: physical,
    read: true, write: true, execute: false)
  #expect(mutationResult18)
  var observed = Set<UInt64>()
  var missing = 0
  for page in 0..<16 {
    if let leaf = translation.leaf(gpa + UInt64(page) * 4096) {
      observed.insert(leaf)
    } else {
      missing += 1
    }
  }
  #expect(missing == 0)
  #expect(observed.count == 1)
  #expect(observed.first.map { $0 & (UInt64(1) << 63) != 0 } == true)
  #expect(translation.leaf(gpa + 65_536) == nil)

  let mutationResult19 = translation.insertNapot64KiB(
    guestPhysical: gpa + 65_536, physical: physical + 4096,
    read: true, write: false, execute: false)
  #expect(!mutationResult19)
  let noNapotBacking = guestBacking()
  defer { noNapotBacking.deallocate() }
  guard var noNapot = Rv64GuestTranslation(
    backing: noNapotBacking, physical: 0x30_0000,
    mode: .sv48x4, capabilities: guestCapabilities(svnapot: false))
  else {
    Issue.record("init")
    return
  }
  let mutationResult20 = noNapot.insertNapot64KiB(
    guestPhysical: 0, physical: physical,
    read: true, write: false, execute: false)
  #expect(!mutationResult20)
  #expect(noNapot.usedFrames == 4)
}

@Test func guestDirtyTrackingTransitionsPreserveEvidenceOwnership() {
  let capabilities = guestCapabilities()
  let clean = rv64GuestDirtyTrackedPageCached(
    guestMemoryPhysical, cachePolicy: .writeBack,
    capabilities: capabilities, mode: .sv48x4)
  #expect(clean != 0)
  #expect(rv64GuestDirtyState(of: clean, levelFromLeaf: 0, mode: .sv48x4) == .writableClean)
  #expect(clean & RvPageTableAccessDirty.accessed != 0)
  #expect(clean & RvPageTableAccessDirty.dirty == 0)

  let written = rv64GuestDirtyAfterWriteEntry(clean, levelFromLeaf: 0, mode: .sv48x4)
  #expect(written == clean | RvPageTableAccessDirty.dirty)
  #expect(rv64GuestDirtyAfterWriteEntry(written, levelFromLeaf: 0, mode: .sv48x4) == written)
  #expect(rv64GuestDirtyState(of: written, levelFromLeaf: 0, mode: .sv48x4) == .writableDirty)

  let rearmed = rv64GuestDirtyRearmedEntry(written, levelFromLeaf: 0, mode: .sv48x4)
  #expect(rearmed == clean)
  #expect(rv64GuestDirtyRearmedEntry(clean, levelFromLeaf: 0, mode: .sv48x4) == 0)

  let sealedDirty = rv64GuestDirtySealedReadOnlyEntry(written, levelFromLeaf: 0, mode: .sv48x4)
  #expect(sealedDirty & 4 == 0)
  #expect(sealedDirty & RvPageTableAccessDirty.dirty != 0)
  #expect(rv64GuestDirtyState(of: sealedDirty, levelFromLeaf: 0, mode: .sv48x4) == .readOnly)
  #expect(rv64GuestDirtyTrackingReleasedEntry(sealedDirty, levelFromLeaf: 0, mode: .sv48x4) == 0)

  let sealedClean = rv64GuestDirtySealedReadOnlyEntry(clean, levelFromLeaf: 0, mode: .sv48x4)
  let released = rv64GuestDirtyTrackingReleasedEntry(sealedClean, levelFromLeaf: 0, mode: .sv48x4)
  #expect(released != 0)
  #expect(released & RvPageTableAccessDirty.dirtyTracked == 0)
  #expect(rv64GuestDirtyState(of: released, levelFromLeaf: 0, mode: .sv48x4) == nil)

  // Device and executable leaves are outside dirty-data ownership.
  #expect(rv64GuestDirtyTrackedPageCached(
    guestMemoryPhysical, cachePolicy: .device,
    capabilities: capabilities, mode: .sv48x4) == 0)
  let ordinary = rv64GuestPageCached(
    guestMemoryPhysical, read: true, write: true, execute: false,
    cachePolicy: .writeBack, capabilities: capabilities)
  #expect(rv64GuestDirtyState(of: ordinary, levelFromLeaf: 0, mode: .sv48x4) == nil)

  // Adoption of an already writable leaf never launders existing D state:
  // the bit may represent hardware write evidence, so it remains dirty. The
  // marker alone distinguishes the newly owned state machine.
  let adopted = rv64GuestDirtyTrackingAdoptedEntry(ordinary, levelFromLeaf: 0, mode: .sv48x4)
  #expect(adopted == ordinary | RvPageTableAccessDirty.dirtyTracked)
  #expect(rv64GuestDirtyState(of: adopted, levelFromLeaf: 0, mode: .sv48x4) == .writableDirty)
  #expect(rv64GuestDirtyTrackingAdoptedEntry(adopted, levelFromLeaf: 0, mode: .sv48x4) == 0)
  let readOnlyOrdinary = rv64GuestPageCached(
    guestMemoryPhysical, read: true, write: false, execute: false,
    cachePolicy: .writeBack, capabilities: capabilities)
  #expect(rv64GuestDirtyTrackingAdoptedEntry(readOnlyOrdinary, levelFromLeaf: 0, mode: .sv48x4) == 0)
}

@Test func dirtyTrackedLargeAndNapotTranslationsPublishFirstWriteState() {
  let backing = guestBacking()
  defer { backing.deallocate() }
  guard var translation = Rv64GuestTranslation(
    backing: backing, physical: guestTablePhysical,
    mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let largeGPA = UInt64(8) << 30
  let mutationResult21 = translation.insertDirtyTrackedLarge(
    guestPhysical: largeGPA, physical: UInt64(0x4000_0000), level: .page2MiB)
  #expect(mutationResult21)
  guard let large = translation.largeLeaf(largeGPA, level: .page2MiB) else {
    Issue.record("large")
    return
  }
  #expect(rv64GuestDirtyState(of: large, levelFromLeaf: 1, mode: .sv48x4) == .writableClean)
  #expect(rv64GuestDirtyAfterWriteEntry(large, levelFromLeaf: 1, mode: .sv48x4) != 0)

  let napotGPA = UInt64(12) << 30
  let mutationResult22 = translation.insertDirtyTrackedNapot64KiB(
    guestPhysical: napotGPA, physical: UInt64(0x4200_0000))
  #expect(mutationResult22)
  var cleanCopies = 0
  for page in 0..<16 {
    if let leaf = translation.leaf(napotGPA + UInt64(page) * 4096),
      rv64GuestDirtyState(of: leaf, levelFromLeaf: 0, mode: .sv48x4) == .writableClean
    {
      cleanCopies += 1
    }
  }
  #expect(cleanCopies == 16)
  let detachedNapot = translation.detachNapot64KiB(guestPhysical: napotGPA)
  #expect(detachedNapot)
  var remainingCopies = 0
  for page in 0..<16 where translation.leaf(napotGPA + UInt64(page) * 4096) != nil {
    remainingCopies += 1
  }
  #expect(remainingCopies == 0)
  let repeatedDetach = translation.detachNapot64KiB(guestPhysical: napotGPA)
  #expect(!repeatedDetach)
}

@Test func denseGuestPopulationKeepsEveryMappingDistinctAndAuditable() {
  let backing = guestBacking(64)
  defer { backing.deallocate() }
  guard var translation = Rv64GuestTranslation(
    backing: backing, physical: guestTablePhysical,
    mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let baseGPA = UInt64(32) << 30
  let basePA = UInt64(0x5000_0000)
  let count = 2048
  var inserted = 0
  for index in 0..<count {
    if translation.insert(
      guestPhysical: baseGPA + UInt64(index) * 4096,
      physical: basePA + UInt64(index) * 4096,
      read: true, write: index & 1 == 0, execute: false)
    {
      inserted += 1
    }
  }
  #expect(inserted == count)

  // Audit every mapping rather than sampling: dense population must not
  // collapse or alias distinct host frames as table occupancy grows.
  var correct = 0
  var writable = 0
  for index in 0..<count {
    guard let leaf = translation.leaf(baseGPA + UInt64(index) * 4096) else { continue }
    let physical = (leaf >> 10) << 12
    if physical == basePA + UInt64(index) * 4096 { correct += 1 }
    if leaf & 4 != 0 { writable += 1 }
  }
  #expect(correct == count)
  #expect(writable == count / 2)

  // Removing every odd page leaves exactly the even mappings observable.
  var detached = 0
  for index in stride(from: 1, to: count, by: 2)
  where translation.detach(guestPhysical: baseGPA + UInt64(index) * 4096) {
    detached += 1
  }
  #expect(detached == count / 2)
  var remaining = 0
  var holes = 0
  for index in 0..<count {
    if translation.leaf(baseGPA + UInt64(index) * 4096) == nil {
      holes += index & 1
    } else {
      remaining += 1
    }
  }
  #expect(remaining == count / 2)
  #expect(holes == count / 2)
}

@Test func finishedGuestRootBuildsOnlyMachineAdmittedHGATP() {
  let emptyBacking = guestBacking()
  let backing = guestBacking()
  defer { emptyBacking.deallocate(); backing.deallocate() }
  guard var empty = Rv64GuestTranslation(
    backing: emptyBacking, physical: 0x30_0000,
    mode: .sv48x4, capabilities: guestCapabilities()),
    var translation = Rv64GuestTranslation(
      backing: backing, physical: guestTablePhysical,
      mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let emptyFinished = empty.finish()
  #expect(emptyFinished == nil)
  let mutationResult23 = translation.insert(
    guestPhysical: 0, physical: guestMemoryPhysical,
    read: true, write: false, execute: false)
  #expect(mutationResult23)
  guard let hypervisor = Rv64HypervisorExecutionCapabilities(
    physicalAddressBits: 48, vmidBits: 14, guestExternalInterrupts: 1,
    sv39x4: false, sv48x4: true, sv57x4: false)
  else {
    Issue.record("hypervisor capabilities")
    return
  }
  let finished = translation.finish()
  #expect(finished?.physical == guestTablePhysical)
  let admittedHGATP = finished?.hgatp(vmid: 7, capabilities: hypervisor)
  #expect(admittedHGATP != nil)
  #expect((admittedHGATP ?? 0) >> 60 == Rv64GuestTranslationMode.sv48x4.rawValue)
  #expect(((admittedHGATP ?? 0) & ((UInt64(1) << 44) - 1)) << 12 == guestTablePhysical)

  guard let noSv48 = Rv64HypervisorExecutionCapabilities(
    physicalAddressBits: 48, vmidBits: 14, guestExternalInterrupts: 1,
    sv39x4: true, sv48x4: false, sv57x4: false)
  else {
    Issue.record("restricted hypervisor capabilities")
    return
  }
  #expect(finished?.hgatp(vmid: 7, capabilities: noSv48) == nil)
}

@Test func hfenceGvmaOperandsFollowTheSelectedX4AddressWidth() {
  let all = rvHfenceGvmaOperands(gpa: 0, vmid: 3, mode: .sv57x4)
  #expect(all?.rs1 == 0)
  #expect(all?.rs2 == 3)
  let high = rvHfenceGvmaOperands(gpa: 1 << 50, vmid: 3, mode: .sv57x4)
  #expect(high?.rs1 == (UInt64(1) << 50) >> 2)
  #expect(high?.rs2 == 3)
  #expect(rvHfenceGvmaOperands(gpa: 1 << 50, vmid: 3, mode: .sv48x4) == nil)
  #expect(rvHfenceGvmaOperands(gpa: 1 << 41, vmid: 3, mode: .sv39x4) == nil)
  #expect(rvHfenceGvmaOperands(gpa: 1 << 41, vmid: 3, mode: .sv48x4) != nil)
  #expect(rvHfenceGvmaOperands(gpa: 4097, vmid: 3, mode: .sv48x4) == nil)
  #expect(rvHfenceGvmaOperands(gpa: 4096, vmid: 16_384, mode: .sv48x4) == nil)
  #expect(rvHfenceGvmaOperands(gpa: 4096, vmid: 3, mode: .bare) == nil)
}

@Test func contiguousRangeInsertionPreflightsTheWholeRunAndPreservesDistinctPPNs() {
  let backing = guestBacking(64)
  defer { backing.deallocate() }
  guard var translation = Rv64GuestTranslation(
    backing: backing, physical: guestTablePhysical,
    mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let gpa = UInt64(48) << 30
  let physical = UInt64(0x6000_0000)
  let bytes = UInt64(1536) * 4096
  let mutationResult24 = translation.insertRange(
    guestPhysical: gpa, physical: physical, bytes: bytes,
    read: true, write: true, execute: false)
  #expect(mutationResult24)
  var exact = 0
  for index in 0..<1536 {
    if let leaf = translation.leaf(gpa + UInt64(index) * 4096),
      (leaf >> 10) << 12 == physical + UInt64(index) * 4096,
      leaf & 6 == 6
    {
      exact += 1
    }
  }
  #expect(exact == 1536)

  // Refusing a malformed overlapping run does not remove or alter the valid
  // population already owned by the root.
  let frames = translation.usedFrames
  let mutationResult25 = translation.insertRange(
    guestPhysical: gpa + 4096, physical: physical, bytes: 8192,
    read: true, write: false, execute: false)
  #expect(!mutationResult25)
  #expect(translation.usedFrames == frames)
  #expect(translation.leaf(gpa + 4096) != nil)

  let mutationResult26 = translation.insertRange(
    guestPhysical: gpa + bytes, physical: physical, bytes: 0,
    read: true, write: false, execute: false)
  #expect(!mutationResult26)
  let mutationResult27 = translation.insertRange(
    guestPhysical: gpa + bytes, physical: physical + 4095, bytes: 4096,
    read: true, write: false, execute: false)
  #expect(!mutationResult27)
  // Device ranges share the same atomic population path but carry strongly
  // ordered PBMT and never become executable.
  let deviceGPA = UInt64(52) << 30
  let mutationResult28 = translation.insertDeviceRange(
    guestPhysical: deviceGPA, physical: physical + bytes, bytes: 8192, write: true)
  #expect(mutationResult28)
  guard let device = translation.leaf(deviceGPA) else {
    Issue.record("device leaf")
    return
  }
  #expect((device >> 61) & 3 == rvCachePbmt(.device))
  #expect(device & 8 == 0)
  #expect(rv64GuestDirtyState(of: device, levelFromLeaf: 0, mode: .sv48x4) == nil)
}

@Test func guestLiveEditSequencesSeparateInPlaceRightsFromTranslationIdentity() {
  let capabilities = guestCapabilities()
  let clean = rv64GuestDirtyTrackedPageCached(
    guestMemoryPhysical, cachePolicy: .writeBack,
    capabilities: capabilities, mode: .sv48x4)
  let written = rv64GuestDirtyAfterWriteEntry(clean, levelFromLeaf: 0, mode: .sv48x4)
  let rearmed = rv64GuestDirtyRearmedEntry(written, levelFromLeaf: 0, mode: .sv48x4)
  #expect(rearmed == clean)
  #expect(rv64GuestLiveEdit(
    old: written, new: rearmed, levelFromLeaf: 0,
    mode: .sv48x4, svvptc: false) == .storeThenInvalidate)

  let moved = rv64GuestPageCached(
    guestMemoryPhysical + 4096, read: true, write: true, execute: false,
    cachePolicy: .writeBack, capabilities: capabilities)
  #expect(rv64GuestLiveEdit(
    old: written, new: moved, levelFromLeaf: 0,
    mode: .sv48x4, svvptc: true) == .breakBeforeMake)
  #expect(rv64GuestLiveEdit(
    old: 0, new: moved, levelFromLeaf: 0,
    mode: .sv48x4, svvptc: true) == .store)
  #expect(rv64GuestLiveEdit(
    old: 0, new: moved, levelFromLeaf: 0,
    mode: .sv48x4, svvptc: false) == .storeThenInvalidate)
  #expect(rv64GuestLiveEdit(
    old: moved, new: 0, levelFromLeaf: 0,
    mode: .sv48x4, svvptc: true) == .storeThenInvalidate)
  #expect(rv64GuestLiveEdit(
    old: written, new: written, levelFromLeaf: 0,
    mode: .sv48x4, svvptc: false) == .unchanged)
  #expect(rv64GuestLiveEdit(
    old: written | 0x20, new: written, levelFromLeaf: 0,
    mode: .sv48x4, svvptc: false) == nil)

  let gpa = UInt64(3) << 30
  guard var sequence = Rv64GuestLiveEditSequence(
    old: written, new: rearmed, guestPhysical: gpa,
    levelFromLeaf: 0, mode: .sv48x4, vmid: 9,
    allocator: ownedVMIDAllocator(upTo: 9), svvptc: false)
  else {
    Issue.record("sequence")
    return
  }
  #expect(sequence.nextStep() == .store(rearmed))
  #expect(sequence.nextStep() == .invalidate(.page(guestPhysical: gpa, vmid: 9)))
  #expect(sequence.nextStep() == nil)
  #expect(sequence.isFinished)
}

@Test func guestLiveEditSequenceRequiresLiveVMIDOwnership() {
  let valid = rv64GuestPageCached(
    guestMemoryPhysical, read: true, write: false, execute: false,
    cachePolicy: .writeBack, capabilities: guestCapabilities())
  guard var allocator = Rv64VMIDAllocator(vmidBits: 4) else {
    Issue.record("allocator")
    return
  }
  let unowned = Rv64GuestLiveEditSequence(
    old: 0, new: valid, guestPhysical: 4096, levelFromLeaf: 0,
    mode: .sv48x4, vmid: 1, allocator: allocator, svvptc: false)
  #expect(unowned == nil)

  guard let vmid = allocator.allocate(),
    let retirement = allocator.beginRetirement(of: vmid, cachedHarts: Rv64HartBitmap())
  else {
    Issue.record("retirement")
    return
  }
  _ = retirement
  let retiring = Rv64GuestLiveEditSequence(
    old: 0, new: valid, guestPhysical: 4096, levelFromLeaf: 0,
    mode: .sv48x4, vmid: vmid, allocator: allocator, svvptc: false)
  #expect(retiring == nil)
}

@Test func guestLiveInvalidationCoversBranchesAndArchitecturalPageZero() {
  let branchPhysical = guestTablePhysical + 4 * 4096
  let branch = ((branchPhysical >> 12) << 10) | 1
  #expect(rv64GuestEntryKind(branch, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind(branch, levelFromLeaf: 1, mode: .sv48x4) == .branch)

  #expect(rv64GuestLiveEditInvalidation(
    guestPhysical: UInt64(5) << 30, levelFromLeaf: 1,
    replaced: .branch, mode: .sv48x4, vmid: 4) == .guestAddressSpace(vmid: 4))
  #expect(rv64GuestLiveEditInvalidation(
    guestPhysical: 0, levelFromLeaf: 0,
    replaced: .leaf, mode: .sv48x4, vmid: 4) == .guestAddressSpace(vmid: 4))
  #expect(rv64GuestLiveEditInvalidation(
    guestPhysical: (UInt64(5) << 30) + 4096, levelFromLeaf: 1,
    replaced: .leaf, mode: .sv48x4, vmid: 4)
    == .page(guestPhysical: UInt64(5) << 30, vmid: 4))

  let replacement = rv64GuestLargePageCached(
    guestMemoryPhysical, read: true, write: false, execute: false,
    cachePolicy: .writeBack, level: .page2MiB, capabilities: guestCapabilities())
  guard var breaking = Rv64GuestLiveEditSequence(
    old: branch, new: replacement, guestPhysical: UInt64(5) << 30,
    levelFromLeaf: 1, mode: .sv48x4, vmid: 4,
    allocator: ownedVMIDAllocator(upTo: 4), svvptc: false)
  else {
    Issue.record("breaking sequence")
    return
  }
  #expect(breaking.nextStep() == .store(0))
  #expect(breaking.nextStep() == .invalidate(.guestAddressSpace(vmid: 4)))
  #expect(breaking.nextStep() == .store(replacement))
  #expect(breaking.nextStep() == .invalidate(.guestAddressSpace(vmid: 4)))
  #expect(breaking.nextStep() == nil)
}

@Test func contiguousRangeDetachIsAllOrNothing() {
  let backing = guestBacking(48)
  defer { backing.deallocate() }
  guard var translation = Rv64GuestTranslation(
    backing: backing, physical: guestTablePhysical,
    mode: .sv48x4, capabilities: guestCapabilities())
  else {
    Issue.record("init")
    return
  }
  let gpa = UInt64(56) << 30
  let physical = UInt64(0x6800_0000)
  let populated = translation.insertRange(
    guestPhysical: gpa, physical: physical, bytes: 16 * 4096,
    read: true, write: true, execute: false)
  #expect(populated)

  // A range including one hole is refused before the first clear, including
  // at both ends of the otherwise occupied run.
  let refused = translation.detachRange(guestPhysical: gpa + 8 * 4096, bytes: 16 * 4096)
  #expect(!refused)
  var intact = 0
  for index in 0..<16 where translation.leaf(gpa + UInt64(index) * 4096) != nil {
    intact += 1
  }
  #expect(intact == 16)

  let detached = translation.detachRange(guestPhysical: gpa + 4 * 4096, bytes: 8 * 4096)
  #expect(detached)
  var middleHoles = 0
  var edgeMappings = 0
  for index in 0..<16 {
    if translation.leaf(gpa + UInt64(index) * 4096) == nil {
      if index >= 4 && index < 12 { middleHoles += 1 }
    } else if index < 4 || index >= 12 {
      edgeMappings += 1
    }
  }
  #expect(middleHoles == 8)
  #expect(edgeMappings == 8)
}
