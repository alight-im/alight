import TarwinArchX64
import Testing

private let root: UInt64 = 0x1_0000_0000
private let eptp = root | 0x1e

/// A canonical EPT leaf: WB memory at the frame, read-write-execute rights,
/// 4 KiB at level zero.
private func eptLeaf(
  frame: UInt64 = 0x2_0000_0000,
  rights: UInt64 = 7,
  memoryType: UInt64 = 6
) -> UInt64 {
  frame | rights | memoryType << 3
}

/// A canonical EPT table entry: rights 7 for the walk, child frame in the
/// architecture's position.
private func eptTable(frame: UInt64 = 0x3_0000_0000) -> UInt64 {
  frame | 7
}

/// A canonical NPT leaf: present, user, read-write, executable, with the
/// accessed bit a walker may have set.
private func nptLeaf(frame: UInt64 = 0x2_0000_0000, write: Bool = true) -> UInt64 {
  frame | 1 | 4 | (write ? 2 : 0)
}

private func nptTable(frame: UInt64 = 0x3_0000_0000) -> UInt64 {
  frame | 7
}

/// Issue one real CPU-local SVM lease through the production pool and keep
/// its exact number/owner/generation triple as live-edit context evidence.
private func svmLiveContext(processor: UInt64 = 5) -> X64SVMLiveEditContext {
  guard var pool = X64SVMASIDPool(count: 128, processor: processor),
    let assignment = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    let context = X64SVMLiveEditContext(assignment: assignment)
  else { preconditionFailure("test ASID pool must issue a first lease") }
  return context
}

@Test func x64GuestEntryKindClassifiesBothPresentEncodings() {
  // The structural geometry is shared; only the present encoding differs.
  #expect(x64GuestEntryKind(0, level: 0, format: .ept) == .notPresent)
  #expect(x64GuestEntryKind(0, level: 0, format: .npt) == .notPresent)
  // EPT has no present bit: any access right is presence. Bit 0 alone in
  // NPT is presence even without write.
  #expect(x64GuestEntryKind(1, level: 0, format: .ept) == .leaf)
  #expect(x64GuestEntryKind(1, level: 0, format: .npt) == .leaf)
  // An NPT entry with only write or user bits is not present; the same bits
  // are read-write rights in EPT and therefore present.
  #expect(x64GuestEntryKind(6, level: 0, format: .npt) == .notPresent)
  #expect(x64GuestEntryKind(6, level: 0, format: .ept) == .leaf)
  #expect(x64GuestEntryKind(eptTable(), level: 1, format: .ept) == .table)
  #expect(x64GuestEntryKind(nptTable(), level: 3, format: .npt) == .table)
  // The large-leaf bit makes a leaf at levels one and two and is reserved
  // at the root; level zero is always the final leaf.
  #expect(x64GuestEntryKind(eptTable() | 0x80, level: 1, format: .ept) == .leaf)
  #expect(x64GuestEntryKind(eptTable() | 0x80, level: 2, format: .ept) == .leaf)
  #expect(x64GuestEntryKind(eptTable() | 0x80, level: 3, format: .ept) == nil)
  #expect(x64GuestEntryKind(nptTable() | 0x80, level: 3, format: .npt) == nil)
  // Both Tarwin guest formats are four-level walks.
  #expect(x64GuestEntryKind(eptLeaf(), level: 4, format: .ept) == nil)
  #expect(x64GuestEntryKind(nptLeaf(), level: 4, format: .npt) == nil)
}

@Test func x64GuestEntrySpanIsTheSharedFourLevelGeometry() {
  #expect(x64GuestEntrySpan(level: 0) == 4096)
  #expect(x64GuestEntrySpan(level: 1) == 2 * 1024 * 1024)
  #expect(x64GuestEntrySpan(level: 2) == 1024 * 1024 * 1024)
  #expect(x64GuestEntrySpan(level: 3) == UInt64(512) * 1024 * 1024 * 1024)
  #expect(x64GuestEntrySpan(level: 4) == nil)
}

@Test func x64GuestLiveEditStoresOverNotPresentWithoutInvalidation() {
  for format in [X64GuestTableFormat.ept, .npt] {
    #expect(x64GuestLiveEdit(old: 0, new: 0, level: 0, format: format) == .unchanged)
    #expect(x64GuestLiveEdit(old: 0, new: eptLeaf(), level: 0, format: format) == .store)
    // Not-present-to-not-present bit motion is still cacheless.
    #expect(x64GuestLiveEdit(old: 0, new: UInt64(1) << 63, level: 0, format: format) == .store)
    // A reserved level or the root large-bit encoding is malformed evidence.
    #expect(x64GuestLiveEdit(old: 0, new: eptLeaf(), level: 4, format: format) == nil)
    #expect(
      x64GuestLiveEdit(old: 0, new: eptTable() | 0x80, level: 3, format: format) == nil)
  }
  // NPT-specific presence: dropping bit zero makes even a fully populated
  // entry not present, so installing one is a plain store.
  #expect(
    x64GuestLiveEdit(old: 0x2_0000_0000 | 6, new: nptLeaf(), level: 0, format: .npt) == .store)
}

@Test func x64GuestLiveEditInvalidationFollowsTheReplacedPresence() {
  #expect(
    x64GuestLiveEdit(old: eptLeaf(), new: 0, level: 0, format: .ept) == .storeThenInvalidate)
  #expect(
    x64GuestLiveEdit(old: nptLeaf(), new: 0, level: 0, format: .npt) == .storeThenInvalidate)
  #expect(
    x64GuestLiveEdit(old: eptTable(), new: 0, level: 2, format: .ept) == .storeThenInvalidate)
  // A table replaced by another table or a leaf, and a leaf by a table,
  // must pass through not-present.
  #expect(
    x64GuestLiveEdit(old: eptTable(), new: eptTable(frame: 0x4_0000_0000), level: 2, format: .ept)
      == .breakBeforeMake)
  #expect(
    x64GuestLiveEdit(old: eptTable() | 0x80, new: eptTable(), level: 2, format: .ept)
      == .breakBeforeMake)
  #expect(
    x64GuestLiveEdit(old: eptTable(), new: eptTable() | 0x80, level: 2, format: .ept)
      == .breakBeforeMake)
}

@Test func x64GuestLiveEditEPTLeafIdentityIsRightsAndAccountingClosure() {
  let leaf = eptLeaf()
  // Rights motion in either direction is in place.
  #expect(
    x64GuestLiveEdit(old: leaf, new: leaf & ~UInt64(2), level: 0, format: .ept)
      == .storeThenInvalidate)
  #expect(
    x64GuestLiveEdit(old: leaf & ~UInt64(2), new: leaf, level: 0, format: .ept)
      == .storeThenInvalidate)
  // Accessed, dirty and user-execute accounting motion is in place.
  #expect(
    x64GuestLiveEdit(old: leaf, new: leaf | 1 << 8 | 1 << 9 | 1 << 10, level: 0, format: .ept)
      == .storeThenInvalidate)
  // A frame change is a different translation.
  #expect(
    x64GuestLiveEdit(
      old: leaf, new: eptLeaf(frame: 0x5_0000_0000), level: 0, format: .ept)
      == .breakBeforeMake)
  // A memory-type change alters what the cached translation means.
  #expect(
    x64GuestLiveEdit(
      old: leaf, new: eptLeaf(memoryType: 0), level: 0, format: .ept)
      == .breakBeforeMake)
  // The ignore-PAT bit is memory-type interpretation, not accounting.
  #expect(
    x64GuestLiveEdit(old: leaf, new: leaf | 1 << 6, level: 0, format: .ept)
      == .breakBeforeMake)
}

@Test func x64GuestLiveEditNPTLeafIdentityMatchesTheStageOneRule() {
  let leaf = nptLeaf()
  // Write, user, accessed, dirty and no-execute motion is in place.
  #expect(
    x64GuestLiveEdit(old: leaf, new: leaf & ~UInt64(2), level: 0, format: .npt)
      == .storeThenInvalidate)
  #expect(
    x64GuestLiveEdit(old: leaf, new: leaf | 0x20 | 0x40, level: 0, format: .npt)
      == .storeThenInvalidate)
  #expect(
    x64GuestLiveEdit(old: leaf, new: leaf | UInt64(1) << 63, level: 0, format: .npt)
      == .storeThenInvalidate)
  // Frame, cache-control and global-scope motion passes through not-present.
  #expect(
    x64GuestLiveEdit(old: leaf, new: nptLeaf(frame: 0x5_0000_0000), level: 0, format: .npt)
      == .breakBeforeMake)
  #expect(
    x64GuestLiveEdit(old: leaf, new: leaf | 0x18, level: 0, format: .npt)
      == .breakBeforeMake)
  #expect(
    x64GuestLiveEdit(old: leaf, new: leaf | 1 << 8, level: 0, format: .npt)
      == .breakBeforeMake)
}

@Test func x64GuestLiveEditTargetBindsFormatAndContextEvidence() {
  let svm = svmLiveContext()
  #expect(X64GuestLiveEditTarget.ept(eptp: eptp).format == .ept)
  #expect(X64GuestLiveEditTarget.svm(context: svm).format == .npt)

  #expect(
    x64GuestLiveEditInvalidation(target: .ept(eptp: eptp), physicalBits: 48)
      == .eptContext(eptp: eptp))
  #expect(
    x64GuestLiveEditInvalidation(target: .svm(context: svm), physicalBits: 48)
      == .svmCurrentASID(context: svm))
  // The SVM context is the whole CPU-local lease, not a bare ASID number:
  // another processor's pool can use the same number for a different guest
  // in the same generation and is a different invalidation obligation.
  let sameNumberOtherOwner = svmLiveContext(processor: 6)
  #expect(sameNumberOtherOwner.asid == svm.asid)
  #expect(sameNumberOtherOwner != svm)
  #expect(
    x64GuestLiveEditInvalidation(target: .svm(context: sameNumberOtherOwner), physicalBits: 48)
      == .svmCurrentASID(context: sameNumberOtherOwner))
  // Malformed EPT context evidence is nil, never a fence scoped to the
  // wrong guest.
  #expect(
    x64GuestLiveEditInvalidation(target: .ept(eptp: eptp | 1 << 6), physicalBits: 48) == nil)
  #expect(
    x64GuestLiveEditInvalidation(target: .ept(eptp: eptp), physicalBits: 31) == nil)
}

@Test func x64GuestLiveEditSequenceStepsThroughTheArchitecturalOrder() {
  let invalidation = X64GuestLiveEditInvalidation.eptContext(eptp: eptp)

  // Store-only: one step.
  var store = X64GuestLiveEditSequence(
    old: 0, new: eptLeaf(), guestPhysical: 0x40_0000, level: 0,
    target: .ept(eptp: eptp), physicalBits: 48)
  #expect(store != nil && store?.stepCount == 1)
  #expect(store?.nextStep() == .store(eptLeaf()))
  #expect(store?.isFinished == true && store?.nextStep() == nil)

  // Store-then-invalidate: store first, fence second.
  var removal = X64GuestLiveEditSequence(
    old: eptLeaf(), new: 0, guestPhysical: 0x40_0000, level: 0,
    target: .ept(eptp: eptp), physicalBits: 48)
  #expect(removal?.stepCount == 2)
  #expect(removal?.nextStep() == .store(0))
  #expect(removal?.nextStep() == .invalidate(invalidation))
  #expect(removal?.nextStep() == nil)

  // Break-before-make: zero, fence, make — and no trailing fence, because
  // a not-present x64 guest entry is never cached.
  var reframe = X64GuestLiveEditSequence(
    old: eptLeaf(), new: eptLeaf(frame: 0x5_0000_0000), guestPhysical: 0x40_0000, level: 0,
    target: .ept(eptp: eptp), physicalBits: 48)
  #expect(reframe?.stepCount == 3)
  #expect(reframe?.nextStep() == .store(0))
  #expect(reframe?.nextStep() == .invalidate(invalidation))
  #expect(reframe?.nextStep() == .store(eptLeaf(frame: 0x5_0000_0000)))
  #expect(reframe?.nextStep() == nil)

  // Unchanged entries have no steps at all.
  let unchanged = X64GuestLiveEditSequence(
    old: eptLeaf(), new: eptLeaf(), guestPhysical: 0x40_0000, level: 0,
    target: .ept(eptp: eptp), physicalBits: 48)
  #expect(unchanged?.stepCount == 0 && unchanged?.isFinished == true)
}

@Test func x64GuestLiveEditSequenceCarriesTheSVMContextExactly() {
  let svm = svmLiveContext()
  var sequence = X64GuestLiveEditSequence(
    old: nptLeaf(), new: 0, guestPhysical: 0x80_0000, level: 0,
    target: .svm(context: svm), physicalBits: 48)
  #expect(sequence?.invalidation == .svmCurrentASID(context: svm))
  #expect(sequence?.nextStep() == .store(0))
  #expect(sequence?.nextStep() == .invalidate(.svmCurrentASID(context: svm)))
  #expect(sequence?.nextStep() == nil)

  // Migration evidence is distinct even when two CPU pools issue the same
  // numeric ASID: a flush consumed on one owner's VMRUN cannot retire the
  // other owner's TLB entries.
  let migrated = svmLiveContext(processor: 6)
  var migration = X64GuestLiveEditSequence(
    old: nptLeaf(), new: 0, guestPhysical: 0x80_0000, level: 0,
    target: .svm(context: migrated), physicalBits: 48)
  #expect(migration?.invalidation != sequence?.invalidation)
  #expect(migration?.nextStep() == .store(0))
  #expect(migration?.nextStep() == .invalidate(.svmCurrentASID(context: migrated)))
}

@Test func x64GuestLiveEditInvalidationAdmissionBindsExactExecutionEvidence() {
  let invalidation = X64GuestLiveEditInvalidation.eptContext(eptp: eptp)
  let eptCaps = X64EPTInvalidationCapabilities(
    rawValue: X64EPTInvalidationCapabilities.instructionBit
      | X64EPTInvalidationCapabilities.singleContextBit)
  let shootdown = x64GuestLiveEditEPTShootdown(
    invalidation, capabilities: eptCaps, physicalBits: 48)
  #expect(shootdown?.invalidation == .context(eptp: eptp))
  #expect(shootdown?.descriptor?.low == eptp)
  #expect(shootdown?.descriptor?.high == 0)

  let broadOnly = X64EPTInvalidationCapabilities(
    rawValue: X64EPTInvalidationCapabilities.instructionBit
      | X64EPTInvalidationCapabilities.allContextsBit)
  #expect(
    x64GuestLiveEditEPTShootdown(invalidation, capabilities: broadOnly, physicalBits: 48)?
      .invalidation == .fallbackAllContexts)
  #expect(
    x64GuestLiveEditEPTShootdown(
      invalidation,
      capabilities: X64EPTInvalidationCapabilities(
        rawValue: X64EPTInvalidationCapabilities.instructionBit),
      physicalBits: 48) == nil)

  let svm = svmLiveContext()
  let svmInvalidation = X64GuestLiveEditInvalidation.svmCurrentASID(context: svm)
  #expect(
    x64GuestLiveEditEPTShootdown(svmInvalidation, capabilities: eptCaps, physicalBits: 48) == nil)
  #expect(
    x64GuestLiveEditSVMFlush(
      invalidation,
      capabilities: X64SVMTLBFlushCapabilities(
        featuresEDX: X64SVMTLBFlushCapabilities.flushByASIDBit)) == nil)

  let selective = x64GuestLiveEditSVMFlush(
    svmInvalidation,
    capabilities: X64SVMTLBFlushCapabilities(
      featuresEDX: X64SVMTLBFlushCapabilities.flushByASIDBit))
  #expect(selective?.context == svm)
  #expect(selective?.flush == .currentASID)
  #expect(selective?.controlJoining(pending: .none) == .currentASID)
  #expect(selective?.controlJoining(pending: .allASIDs) == .allASIDs)

  let fallback = x64GuestLiveEditSVMFlush(
    svmInvalidation, capabilities: X64SVMTLBFlushCapabilities(featuresEDX: 0))
  #expect(fallback?.flush == .fallbackAllASIDs)
  #expect(fallback?.controlJoining(pending: .currentASIDNonGlobal) == .allASIDs)
  // The non-global flush form can never satisfy a guest-physical live edit:
  // it would leave global-scope NPT translations of the old frame usable.
  #expect(X64SVMLiveEditFlush(context: svm, flush: .currentASIDNonGlobal) == nil)
}

@Test func x64GuestLiveEditSequenceRefusesEvidenceOutsideTheWalk() {
  // A leaf base inside the space but whose span crosses 2^48 is malformed.
  let topEntry = (UInt64(1) << 48) - 4096
  #expect(
    X64GuestLiveEditSequence(
      old: 0, new: eptLeaf(), guestPhysical: topEntry, level: 0,
      target: .ept(eptp: eptp), physicalBits: 48) != nil)
  // At level one the same address lies in the naturally aligned final 2 MiB
  // leaf, which ends exactly at 2^48: every aligned span fits inside the
  // walk because the boundary is a multiple of every span.
  #expect(
    X64GuestLiveEditSequence(
      old: 0, new: eptLeaf(), guestPhysical: topEntry, level: 1,
      target: .ept(eptp: eptp), physicalBits: 48) != nil)
  #expect(
    X64GuestLiveEditSequence(
      old: 0, new: eptLeaf(), guestPhysical: UInt64(1) << 48, level: 0,
      target: .ept(eptp: eptp), physicalBits: 48) == nil)
  // Unaligned interior addresses still name the leaf they land in: a large
  // leaf's natural base is what the entry translates.
  #expect(
    X64GuestLiveEditSequence(
      old: 0, new: eptLeaf(), guestPhysical: 0x20_0000 + 0x1234, level: 1,
      target: .ept(eptp: eptp), physicalBits: 48) != nil)
  // Malformed edit evidence or context is nil rather than a sequence.
  #expect(
    X64GuestLiveEditSequence(
      old: 0, new: eptLeaf(), guestPhysical: 0x40_0000, level: 4,
      target: .ept(eptp: eptp), physicalBits: 48) == nil)
  #expect(
    X64GuestLiveEditSequence(
      old: 0, new: eptLeaf(), guestPhysical: 0x40_0000, level: 0,
      target: .ept(eptp: eptp | 1 << 6), physicalBits: 48) == nil)
}
