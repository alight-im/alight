import TarwinArchRv64
import Testing

/// A canonical G-stage leaf: valid, user-accessed, global clear, with the
/// architectural permission triple and A/D state the arguments select. The
/// frame is a host physical address; the encoding is the architectural PPN
/// position used by every Sv x4 mode.
private func guestLeaf(
  frame: UInt64 = 0x4000_0000,
  read: Bool = true,
  write: Bool = true,
  execute: Bool = false,
  pbmt: UInt64 = 0,
  accessed: Bool = true,
  dirty: Bool = false,
  napot: Bool = false
) -> UInt64 {
  var permissions: UInt64 = 0
  if read { permissions |= 2 }
  if write { permissions |= 4 }
  if execute { permissions |= 8 }
  var entry = ((frame >> 12) << 10) | 1 | permissions | 0x10
    | (accessed ? RvPageTableAccessDirty.accessed : 0)
    | (dirty ? RvPageTableAccessDirty.dirty : 0)
    | pbmt << 61
  if napot {
    let lowPpnMask = UInt64(0xf) << 10
    entry = (entry & ~lowPpnMask) | (UInt64(8) << 10) | (UInt64(1) << 63)
  }
  return entry
}

/// A canonical G-stage branch pointer: valid with R/W/X clear and no other
/// architectural state, pointing at the child table frame.
private func guestBranch(frame: UInt64 = 0x20_0000) -> UInt64 {
  ((frame >> 12) << 10) | 1
}

/// An allocator that owns exactly the VMIDs up to and including `vmid`.
private func liveEditAllocator(upTo vmid: UInt16 = 3) -> Rv64VMIDAllocator {
  guard var allocator = Rv64VMIDAllocator(vmidBits: 14) else {
    preconditionFailure("test VMID allocator shape must be valid")
  }
  while let allocated = allocator.allocate() {
    if allocated == vmid { return allocator }
  }
  preconditionFailure("test VMID must be allocatable")
}

@Test func guestEntryKindClassifiesTheArchitecturalEncodings() {
  // Exactly zero is the empty slot in every translated mode; a level above
  // the mode's top or Bare itself is malformed evidence rather than a kind.
  #expect(rv64GuestEntryKind(0, levelFromLeaf: 0, mode: .sv48x4) == .empty)
  #expect(rv64GuestEntryKind(0, levelFromLeaf: 3, mode: .sv48x4) == .empty)
  #expect(rv64GuestEntryKind(0, levelFromLeaf: 4, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind(0, levelFromLeaf: 0, mode: .bare) == .malformed)
  #expect(rv64GuestEntryKind(0, levelFromLeaf: 3, mode: .sv39x4) == .malformed)
  #expect(rv64GuestEntryKind(0, levelFromLeaf: 4, mode: .sv57x4) == .empty)

  // A branch is V with R/W/X clear and no other state, never at the final
  // level. Software, cache, NAPOT and A/D bits are all malformed on one.
  #expect(rv64GuestEntryKind(guestBranch(), levelFromLeaf: 1, mode: .sv48x4) == .branch)
  #expect(rv64GuestEntryKind(guestBranch(), levelFromLeaf: 3, mode: .sv48x4) == .branch)
  #expect(rv64GuestEntryKind(guestBranch(), levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(
    rv64GuestEntryKind(guestBranch() | 0x40, levelFromLeaf: 1, mode: .sv48x4) == .malformed)
  #expect(
    rv64GuestEntryKind(guestBranch() | UInt64(1) << 63, levelFromLeaf: 1, mode: .sv48x4)
      == .malformed)
  #expect(
    rv64GuestEntryKind(guestBranch() | UInt64(1) << 61, levelFromLeaf: 1, mode: .sv48x4)
      == .malformed)
  #expect(
    rv64GuestEntryKind(guestBranch() | UInt64(1) << 54, levelFromLeaf: 1, mode: .sv48x4)
      == .malformed)
  // V clear on a nonzero word is malformed, never a second empty encoding.
  #expect(rv64GuestEntryKind(0x10, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
}

@Test func guestEntryKindLeafPermissionAndStateRules() {
  // Every architectural R/W/X combination except write-without-read is a
  // leaf when U is set and G clear.
  #expect(rv64GuestEntryKind(guestLeaf(), levelFromLeaf: 0, mode: .sv48x4) == .leaf)
  #expect(
    rv64GuestEntryKind(guestLeaf(write: false, execute: true), levelFromLeaf: 0, mode: .sv48x4)
      == .leaf)
  #expect(
    rv64GuestEntryKind(guestLeaf(read: false, write: false, execute: true),
      levelFromLeaf: 0, mode: .sv48x4) == .leaf)
  #expect(
    rv64GuestEntryKind(guestLeaf(read: false, write: true), levelFromLeaf: 0, mode: .sv48x4)
      == .malformed)
  #expect(
    rv64GuestEntryKind(guestLeaf(read: false, write: true, execute: true),
      levelFromLeaf: 0, mode: .sv48x4) == .malformed)

  // G-stage accesses are checked as user accesses: U clear or G set is not
  // a Tarwin guest leaf at all.
  let noUser = guestLeaf() & ~UInt64(0x10)
  #expect(rv64GuestEntryKind(noUser, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  let global = guestLeaf() | 0x20
  #expect(rv64GuestEntryKind(global, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  // PBMT value three is reserved.
  #expect(rv64GuestEntryKind(guestLeaf(pbmt: 3), levelFromLeaf: 0, mode: .sv48x4) == .malformed)
  #expect(rv64GuestEntryKind(guestLeaf(pbmt: 1), levelFromLeaf: 0, mode: .sv48x4) == .leaf)
}

@Test func guestEntryKindLargeAndNapotAlignment() {
  // A large leaf at level one is 2 MiB naturally aligned: low PPN bits
  // above the flag bits are the misalignment evidence.
  let aligned2MiB = guestLeaf(frame: 0x20_0000)
  #expect(rv64GuestEntryKind(aligned2MiB, levelFromLeaf: 1, mode: .sv48x4) == .leaf)
  let misaligned = guestLeaf(frame: 0x20_1000)
  #expect(rv64GuestEntryKind(misaligned, levelFromLeaf: 1, mode: .sv48x4) == .malformed)
  // The same frame at the final level is an ordinary page: low PPN bits
  // inside one page do not exist, so there is nothing to misalign.
  #expect(rv64GuestEntryKind(misaligned, levelFromLeaf: 0, mode: .sv48x4) == .leaf)
  // A level-two large leaf must be 1 GiB aligned.
  #expect(rv64GuestEntryKind(aligned2MiB, levelFromLeaf: 2, mode: .sv48x4) == .malformed)
  #expect(
    rv64GuestEntryKind(guestLeaf(frame: 0x4000_0000), levelFromLeaf: 2, mode: .sv48x4) == .leaf)

  // NAPOT exists only as the final-level 64 KiB encoding with the exact low
  // PPN pattern; anywhere else the bit is malformed.
  let napot = guestLeaf(frame: 0x4000_0000, napot: true)
  #expect(rv64GuestEntryKind(napot, levelFromLeaf: 0, mode: .sv48x4) == .leaf)
  #expect(rv64GuestEntryKind(napot, levelFromLeaf: 1, mode: .sv48x4) == .malformed)
  let wrongPattern = (napot & ~(UInt64(0xf) << 10)) | (UInt64(4) << 10)
  #expect(rv64GuestEntryKind(wrongPattern, levelFromLeaf: 0, mode: .sv48x4) == .malformed)
}

@Test func guestLiveEditStoresOverEmptyWithoutAConflict() {
  // Equal values are no edit at all, whatever they encode.
  #expect(
    rv64GuestLiveEdit(old: 0, new: 0, levelFromLeaf: 0, mode: .sv48x4, svvptc: false)
      == .unchanged)
  #expect(
    rv64GuestLiveEdit(
      old: guestLeaf(), new: guestLeaf(), levelFromLeaf: 0, mode: .sv48x4, svvptc: false)
      == .unchanged)
  // Installing over empty is a plain store with Svvptc; without it the
  // walker may have cached the invalid entry and the store needs a fence.
  #expect(
    rv64GuestLiveEdit(
      old: 0, new: guestLeaf(), levelFromLeaf: 0, mode: .sv48x4, svvptc: true) == .store)
  #expect(
    rv64GuestLiveEdit(
      old: 0, new: guestLeaf(), levelFromLeaf: 0, mode: .sv48x4, svvptc: false)
      == .storeThenInvalidate)
  #expect(
    rv64GuestLiveEdit(
      old: 0, new: guestBranch(), levelFromLeaf: 2, mode: .sv48x4, svvptc: true) == .store)
  // A level above the mode's walk or a malformed new value is nil evidence,
  // never a conservative break-before-make guess.
  #expect(
    rv64GuestLiveEdit(
      old: 0, new: guestLeaf(), levelFromLeaf: 4, mode: .sv48x4, svvptc: true) == nil)
  #expect(
    rv64GuestLiveEdit(
      old: 0, new: guestLeaf() & ~UInt64(0x10), levelFromLeaf: 0, mode: .sv48x4, svvptc: true)
      == nil)
  #expect(
    rv64GuestLiveEdit(
      old: guestLeaf() & ~UInt64(0x10), new: 0, levelFromLeaf: 0, mode: .sv48x4, svvptc: true)
      == nil)
}

@Test func guestLiveEditInvalidationFollowsTheReplacedKind() {
  // Removing any valid entry invalidates after the store.
  #expect(
    rv64GuestLiveEdit(
      old: guestLeaf(), new: 0, levelFromLeaf: 0, mode: .sv48x4, svvptc: true)
      == .storeThenInvalidate)
  #expect(
    rv64GuestLiveEdit(
      old: guestBranch(), new: 0, levelFromLeaf: 2, mode: .sv48x4, svvptc: true)
      == .storeThenInvalidate)
  // A branch replaced by a branch or a leaf, and a leaf by a branch, can
  // conflict in a live walker and must pass through empty.
  #expect(
    rv64GuestLiveEdit(
      old: guestBranch(), new: guestBranch(frame: 0x30_0000), levelFromLeaf: 2,
      mode: .sv48x4, svvptc: true) == .breakBeforeMake)
  #expect(
    rv64GuestLiveEdit(
      old: guestBranch(), new: guestLeaf(frame: 0x4000_0000), levelFromLeaf: 2,
      mode: .sv48x4, svvptc: true) == .breakBeforeMake)
  #expect(
    rv64GuestLiveEdit(
      old: guestLeaf(frame: 0x4000_0000), new: guestBranch(), levelFromLeaf: 2,
      mode: .sv48x4, svvptc: true) == .breakBeforeMake)
}

@Test func guestLiveEditLeafIdentityIsFrameTypeAndNapotExactly() {
  let leaf = guestLeaf()
  // Permission, accessed, dirty and software-bit motion is one translation
  // with changed rights or accounting: store then invalidate in place.
  #expect(
    rv64GuestLiveEdit(
      old: leaf, new: guestLeaf(write: false), levelFromLeaf: 0, mode: .sv48x4, svvptc: true)
      == .storeThenInvalidate)
  #expect(
    rv64GuestLiveEdit(
      old: leaf, new: guestLeaf(accessed: false), levelFromLeaf: 0, mode: .sv48x4,
      svvptc: true) == .storeThenInvalidate)
  #expect(
    rv64GuestLiveEdit(
      old: leaf, new: guestLeaf(dirty: true), levelFromLeaf: 0, mode: .sv48x4, svvptc: true)
      == .storeThenInvalidate)
  #expect(
    rv64GuestLiveEdit(
      old: leaf, new: leaf | RvPageTableAccessDirty.dirtyTracked, levelFromLeaf: 0,
      mode: .sv48x4, svvptc: true) == .storeThenInvalidate)
  // Frame, memory type and the NAPOT size encoding are the translation
  // itself: both must never be usable at once.
  #expect(
    rv64GuestLiveEdit(
      old: leaf, new: guestLeaf(frame: 0x8000_0000), levelFromLeaf: 0, mode: .sv48x4,
      svvptc: true) == .breakBeforeMake)
  #expect(
    rv64GuestLiveEdit(
      old: leaf, new: guestLeaf(pbmt: 1), levelFromLeaf: 0, mode: .sv48x4, svvptc: true)
      == .breakBeforeMake)
  #expect(
    rv64GuestLiveEdit(
      old: leaf, new: guestLeaf(frame: 0x4000_0000, napot: true), levelFromLeaf: 0,
      mode: .sv48x4, svvptc: true) == .breakBeforeMake)
}

@Test func guestLiveEditInvalidationSelectsTheArchitecturalFenceScope() {
  // A leaf is exactly one translation at its natural span base.
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x1234_5000, levelFromLeaf: 0, replaced: .leaf, mode: .sv48x4, vmid: 3)
      == .page(guestPhysical: 0x1234_5000, vmid: 3))
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x1234_5000, levelFromLeaf: 1, replaced: .leaf, mode: .sv48x4, vmid: 3)
      == .page(guestPhysical: 0x1200_0000, vmid: 3))
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x1_4234_5000, levelFromLeaf: 2, replaced: .leaf, mode: .sv48x4, vmid: 3)
      == .page(guestPhysical: 0x1_4000_0000, vmid: 3))
  // A branch covers an implementation-unknown population below it: only the
  // whole-VMID fence is correct evidence.
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x1234_5000, levelFromLeaf: 2, replaced: .branch, mode: .sv48x4, vmid: 3)
      == .guestAddressSpace(vmid: 3))
  // Page zero has no single-page HFENCE.GVMA representation because rs1=x0
  // selects all guest addresses; the broad form is the only correct fence.
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x800, levelFromLeaf: 0, replaced: .leaf, mode: .sv48x4, vmid: 3)
      == .guestAddressSpace(vmid: 3))
  // VMID zero is the all-VMID wildcard in the fence encoding, and a value
  // outside the architectural fourteen-bit field is reserved input.
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x1234_5000, levelFromLeaf: 0, replaced: .leaf, mode: .sv48x4, vmid: 0)
      == nil)
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x1234_5000, levelFromLeaf: 0, replaced: .leaf, mode: .sv48x4,
      vmid: 16_384) == nil)
  // Malformed replaced evidence, a level outside the mode's walk and a
  // guest-physical input outside the mode's width all fail closed.
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x1234_5000, levelFromLeaf: 0, replaced: .malformed, mode: .sv48x4,
      vmid: 3) == nil)
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: 0x1234_5000, levelFromLeaf: 4, replaced: .leaf, mode: .sv48x4, vmid: 3)
      == nil)
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: UInt64(1) << 50, levelFromLeaf: 0, replaced: .leaf, mode: .sv48x4, vmid: 3)
      == nil)
  #expect(
    rv64GuestLiveEditInvalidation(
      guestPhysical: UInt64(1) << 50, levelFromLeaf: 0, replaced: .leaf, mode: .sv57x4, vmid: 3)
      == .page(guestPhysical: UInt64(1) << 50, vmid: 3))
}

@Test func guestLiveEditSequenceRejectsFreeReservedAndUnownedVMIDs() {
  let allocator = liveEditAllocator(upTo: 3)
  // Reserved zero and a VMID this allocator does not own are never live-edit
  // evidence; retirement has separate coverage in the translation suite.
  #expect(
    Rv64GuestLiveEditSequence(
      old: 0, new: guestLeaf(), guestPhysical: 0x1000, levelFromLeaf: 0, mode: .sv48x4,
      vmid: 4, allocator: allocator, svvptc: true) == nil)
  #expect(
    Rv64GuestLiveEditSequence(
      old: 0, new: guestLeaf(), guestPhysical: 0x1000, levelFromLeaf: 0, mode: .sv48x4,
      vmid: 0, allocator: allocator, svvptc: true) == nil)
  #expect(
    Rv64GuestLiveEditSequence(
      old: 0, new: guestLeaf(), guestPhysical: 0x1000, levelFromLeaf: 0, mode: .sv48x4,
      vmid: 3, allocator: allocator, svvptc: true) != nil)
}

@Test func guestLiveEditSequenceOrdersStoreAndFenceSteps() {
  let allocator = liveEditAllocator(upTo: 3)
  // The plain store of an Svvptc machine is one step and no trailing fence.
  guard var store = Rv64GuestLiveEditSequence(
    old: 0, new: guestLeaf(), guestPhysical: 0x1000, levelFromLeaf: 0, mode: .sv48x4,
    vmid: 3, allocator: allocator, svvptc: true)
  else { preconditionFailure("store sequence must construct") }
  #expect(store.stepCount == 1)
  #expect(store.trailing == nil)
  #expect(!store.isFinished)
  #expect(store.nextStep() == .store(guestLeaf()))
  #expect(store.isFinished)
  #expect(store.nextStep() == nil)

  // Store-then-invalidate is the store before the fence, in that order.
  guard var update = Rv64GuestLiveEditSequence(
    old: guestLeaf(), new: guestLeaf(write: false), guestPhysical: 0x4000,
    levelFromLeaf: 0, mode: .sv48x4, vmid: 3, allocator: allocator, svvptc: true)
  else { preconditionFailure("update sequence must construct") }
  #expect(update.stepCount == 2)
  #expect(update.nextStep() == .store(guestLeaf(write: false)))
  #expect(
    update.nextStep()
      == .invalidate(.page(guestPhysical: 0x4000, vmid: 3)))
  #expect(update.nextStep() == nil)

  // An unchanged edit has no steps at all.
  guard var unchanged = Rv64GuestLiveEditSequence(
    old: guestLeaf(), new: guestLeaf(), guestPhysical: 0x4000, levelFromLeaf: 0,
    mode: .sv48x4, vmid: 3, allocator: allocator, svvptc: true)
  else { preconditionFailure("unchanged sequence must construct") }
  #expect(unchanged.stepCount == 0)
  #expect(unchanged.isFinished)
  #expect(unchanged.nextStep() == nil)
}

@Test func guestLiveEditSequenceBreakBeforeMakePassesThroughEmpty() {
  let allocator = liveEditAllocator(upTo: 3)
  let old = guestLeaf()
  let new = guestLeaf(frame: 0x8000_0000)
  // Without Svvptc the republication of a valid entry over the empty one
  // needs its own fence: break, invalidate, make, invalidate.
  guard var sequence = Rv64GuestLiveEditSequence(
    old: old, new: new, guestPhysical: 0x8000, levelFromLeaf: 0, mode: .sv48x4,
    vmid: 3, allocator: allocator, svvptc: false)
  else { preconditionFailure("break-before-make sequence must construct") }
  #expect(sequence.edit == .breakBeforeMake)
  #expect(sequence.stepCount == 4)
  #expect(sequence.trailing != nil)
  #expect(sequence.nextStep() == .store(0))
  #expect(sequence.nextStep() == .invalidate(.page(guestPhysical: 0x8000, vmid: 3)))
  #expect(sequence.nextStep() == .store(new))
  #expect(sequence.nextStep() == .invalidate(.page(guestPhysical: 0x8000, vmid: 3)))
  #expect(sequence.isFinished)
  #expect(sequence.nextStep() == nil)

  // With Svvptc coherent visibility the trailing fence does not exist.
  guard var coherent = Rv64GuestLiveEditSequence(
    old: old, new: new, guestPhysical: 0x8000, levelFromLeaf: 0, mode: .sv48x4,
    vmid: 3, allocator: allocator, svvptc: true)
  else { preconditionFailure("coherent break-before-make sequence must construct") }
  #expect(coherent.stepCount == 3)
  #expect(coherent.trailing == nil)
  #expect(coherent.nextStep() == .store(0))
  #expect(coherent.nextStep() == .invalidate(.page(guestPhysical: 0x8000, vmid: 3)))
  #expect(coherent.nextStep() == .store(new))
  #expect(coherent.nextStep() == nil)
}

@Test func guestLiveEditSequenceBranchInvalidationCoversTheWholeVMID() {
  let allocator = liveEditAllocator(upTo: 3)
  // Replacing a branch table breaks before make, and both fences are the
  // whole guest address space because the population below a branch is not
  // one translation.
  guard var sequence = Rv64GuestLiveEditSequence(
    old: guestBranch(), new: guestBranch(frame: 0x30_0000), guestPhysical: 0x40_0000,
    levelFromLeaf: 2, mode: .sv48x4, vmid: 3, allocator: allocator, svvptc: false)
  else { preconditionFailure("branch sequence must construct") }
  #expect(sequence.stepCount == 4)
  #expect(sequence.nextStep() == .store(0))
  #expect(sequence.nextStep() == .invalidate(.guestAddressSpace(vmid: 3)))
  #expect(sequence.nextStep() == .store(guestBranch(frame: 0x30_0000)))
  #expect(sequence.nextStep() == .invalidate(.guestAddressSpace(vmid: 3)))
  #expect(sequence.nextStep() == nil)
}
