import Testing

@testable import TarwinArchAarch64

private func liveEditAllocator() -> ArmVMIDAllocator {
  guard var allocator = ArmVMIDAllocator(vmidBits: 8) else {
    preconditionFailure("test VMID allocator malformed")
  }
  var allocated: UInt16?
  while let vmid = allocator.allocate() {
    if vmid == 3 { allocated = vmid; break }
  }
  guard allocated == 3 else { preconditionFailure("test VMID must allocate") }
  return allocator
}

/// A canonical direct stage-two leaf: 16 KiB write-back page at output
/// frame zero, read-write untracked, accessed, inner+outer-shareable in the
/// 48-bit format.
private func liveLeaf(
  frame: UInt64 = 0x2_0000,
  memoryType: UInt64 = 0xf,
  contiguous: Bool = false
) -> UInt64 {
  frame | 3 | memoryType << 2 | 1 << 6 | 1 << 7 | UInt64(3) << 8 | 1 << 10
    | (contiguous ? UInt64(1) << 52 : 0) | UInt64(2) << 53
}

private func liveTable(frame: UInt64 = 0x3_0000) -> UInt64 {
  frame | 3
}

/// The exact 40-bit-input stage-two context used to admit live-edit
/// shootdowns. Its root is aligned to the architectural sixteen-page
/// concatenated initial lookup of that width.
private func liveEditContext(vmid: UInt16) -> ArmGuestTranslationContext {
  guard
    let control = ArmStage2TranslationControl(
      inputAddressBits: 40, outputAddressBits: 48, vmidBits: 8,
      format: .bits48, hardwareAccessFlag: false, hardwareDirtyState: false,
      optionalFeatures: []),
    let context = ArmGuestTranslationContext(
      control: control, physicalRoot: 0x4_0000, vmid: vmid)
  else { preconditionFailure("test stage-two context must construct") }
  return context
}

@Test func stage2DescriptorKindClassifiesTheArchitecturalEncodings() {
  #expect(armStage2DescriptorKind(0, level: 3) == .invalid)
  #expect(armStage2DescriptorKind(liveTable(), level: 2) == .table)
  #expect(armStage2DescriptorKind(liveTable(), level: 1) == .table)
  #expect(armStage2DescriptorKind(liveLeaf(), level: 3) == .leaf)
  // The block encoding is a leaf at level two, reserved at level three, and
  // a level-one block only in the 52-bit format.
  let block = liveLeaf() & ~UInt64(3) | 1
  #expect(armStage2DescriptorKind(block, level: 2) == .leaf)
  #expect(armStage2DescriptorKind(block, level: 3) == nil)
  #expect(armStage2DescriptorKind(block, level: 1) == nil)
  #expect(armStage2DescriptorKind(block, level: 1, format: .bits52) == .leaf)
  // Tarwin's stage-two walk never uses level zero.
  #expect(armStage2DescriptorKind(liveTable(), level: 0) == nil)
  #expect(armStage2DescriptorKind(0, level: 4) == nil)
}

@Test func stage2LiveEditStoresOverInvalidWithoutInvalidation() {
  #expect(armStage2LiveEdit(old: 0, new: 0, level: 3) == .unchanged)
  #expect(armStage2LiveEdit(old: 0, new: liveLeaf(), level: 3) == .store)
  #expect(armStage2LiveEdit(old: 0, new: liveTable(), level: 2) == .store)
  // Invalid-to-invalid bit motion still needs no invalidation.
  #expect(armStage2LiveEdit(old: 0, new: UInt64(1) << 63, level: 3) == .store)
  // A reserved level or encoding is malformed evidence, not a guess.
  #expect(armStage2LiveEdit(old: 0, new: liveLeaf(), level: 0) == nil)
  #expect(armStage2LiveEdit(old: 0, new: liveLeaf() & ~UInt64(3) | 1, level: 3) == nil)
}

@Test func stage2LiveEditInvalidationFollowsTheReplacedKind() {
  #expect(
    armStage2LiveEdit(old: liveLeaf(), new: 0, level: 3) == .storeThenInvalidate(leafOnly: true))
  #expect(
    armStage2LiveEdit(old: liveTable(), new: 0, level: 2) == .storeThenInvalidate(leafOnly: false))
  // A table replaced by anything valid, or a leaf by a table, can conflict
  // in a live walker and must pass through invalid.
  #expect(
    armStage2LiveEdit(old: liveTable(), new: liveTable(frame: 0x4_0000), level: 2)
      == .breakBeforeMake(leafOnly: false))
  // At level two the block encoding is a leaf and the table encoding a
  // table: replacing one with the other must pass through invalid.
  let block = liveLeaf() & ~UInt64(3) | 1
  #expect(
    armStage2LiveEdit(old: block, new: liveTable(), level: 2)
      == .breakBeforeMake(leafOnly: true))
}

@Test func stage2LiveEditLeafIdentityIsExactlyTheConflictClosure() {
  let leaf = liveLeaf()
  // Permission, access-flag, dirty and execute-never motion is in place.
  let permissionOnly = leaf & ~(UInt64(1) << 7) // drop write permission
  #expect(
    armStage2LiveEdit(old: leaf, new: permissionOnly, level: 3)
      == .storeThenInvalidate(leafOnly: true))
  let accessFlagClear = leaf & ~(UInt64(1) << 10)
  #expect(
    armStage2LiveEdit(old: leaf, new: accessFlagClear, level: 3)
      == .storeThenInvalidate(leafOnly: true))
  let dirtyTracked = leaf & ~(UInt64(1) << 7) | UInt64(1) << 51
  #expect(
    armStage2LiveEdit(old: leaf, new: dirtyTracked, level: 3)
      == .storeThenInvalidate(leafOnly: true))
  let executable = leaf & ~(UInt64(2) << 53)
  #expect(
    armStage2LiveEdit(old: leaf, new: executable, level: 3)
      == .storeThenInvalidate(leafOnly: true))
  // Overlay-index motion is permission interpretation, in place as well.
  let overlay = leaf | UInt64(3) << 59
  #expect(
    armStage2LiveEdit(old: leaf, new: overlay, level: 3)
      == .storeThenInvalidate(leafOnly: true))

  // Output address, memory type, shareability and the contiguous hint are
  // translation identity and must break before make.
  #expect(
    armStage2LiveEdit(old: leaf, new: liveLeaf(frame: 0x5_0000), level: 3)
      == .breakBeforeMake(leafOnly: true))
  #expect(
    armStage2LiveEdit(old: leaf, new: liveLeaf(memoryType: 0x1), level: 3)
      == .breakBeforeMake(leafOnly: true))
  let noShare = leaf & ~(UInt64(3) << 8)
  #expect(
    armStage2LiveEdit(old: leaf, new: noShare, level: 3) == .breakBeforeMake(leafOnly: true))
  #expect(
    armStage2LiveEdit(old: leaf, new: liveLeaf(contiguous: true), level: 3)
      == .breakBeforeMake(leafOnly: true))
}

@Test func stage2LiveEditInvalidationUsesVMIDScopedSpans() {
  // One level-three page is exactly one page at its natural base.
  #expect(
    armStage2LiveEditInvalidation(
      ipa: 0x1234_5678, level: 3, leafOnly: true, vmid: 3,
      inputAddressBits: 40, rangeInstructionsAvailable: false)
      == .pages(start: 0x1234_4000, end: 0x1234_8000, leafOnly: true, vmid: 3))
  // A level-two block covers its whole 32 MiB span. Without range
  // instructions that is 2048 single-page broadcasts, past the cutoff, so
  // the whole VMID space is cheaper; with them one instruction covers the
  // aligned span exactly.
  #expect(
    armStage2LiveEditInvalidation(
      ipa: 0x1234_5678, level: 2, leafOnly: false, vmid: 3,
      inputAddressBits: 40, rangeInstructionsAvailable: false)
      == .guestAddressSpace(vmid: 3))
  #expect(
    armStage2LiveEditInvalidation(
      ipa: 0x1234_5678, level: 2, leafOnly: false, vmid: 3,
      inputAddressBits: 40, rangeInstructionsAvailable: true)
      == .pages(start: 0x1200_0000, end: 0x1400_0000, leafOnly: false, vmid: 3))
  // VMID zero is architecturally valid on AArch64: the TLBI operation is
  // selected by the whole VTTBR context and has no zero-valued wildcard
  // operand. Its ownership is allocator evidence rather than malformed
  // arithmetic here.
  #expect(
    armStage2LiveEditInvalidation(
      ipa: 0x4000, level: 3, leafOnly: true, vmid: 0,
      inputAddressBits: 40, rangeInstructionsAvailable: false)
      == .pages(start: 0x4000, end: 0x8000, leafOnly: true, vmid: 0))
  // Outside the input width is malformed evidence.
  #expect(
    armStage2LiveEditInvalidation(
      ipa: UInt64(1) << 40, level: 3, leafOnly: true, vmid: 3,
      inputAddressBits: 40, rangeInstructionsAvailable: false) == nil)
  #expect(
    armStage2LiveEditInvalidation(
      ipa: 0x4000, level: 0, leafOnly: true, vmid: 3,
      inputAddressBits: 40, rangeInstructionsAvailable: false) == nil)
  // A level-one span is 2048 pages without range instructions: past the
  // cutoff, the whole VMID space is cheaper.
  #expect(
    armStage2LiveEditInvalidation(
      ipa: 0x4000_0000, level: 1, leafOnly: false, vmid: 3,
      inputAddressBits: 44, rangeInstructionsAvailable: false)
      == .guestAddressSpace(vmid: 3))
  // With range instructions one instruction covers the aligned span exactly.
  #expect(
    armStage2LiveEditInvalidation(
      ipa: 0x4000_0000, level: 1, leafOnly: false, vmid: 3,
      inputAddressBits: 44, rangeInstructionsAvailable: true)
      == .pages(
        start: 0, end: UInt64(1) << 36, leafOnly: false, vmid: 3))
}

@Test func stage2LiveEditShootdownBindsTheExactTranslationContext() {
  let allocator = liveEditAllocator()
  let context = liveEditContext(vmid: 3)
  guard
    let invalidation = armStage2LiveEditInvalidation(
      ipa: 0x1234_5678, level: 2, leafOnly: false, vmid: 3,
      inputAddressBits: 40, rangeInstructionsAvailable: true),
    let shootdown = armStage2LiveEditShootdown(
      invalidation, context: context, allocator: allocator,
      rangeInstructionsAvailable: true)
  else {
    Issue.record("owned page invalidation shootdown must construct")
    return
  }
  #expect(shootdown.context == context)
  #expect(
    shootdown.extent
      == .pages(startIPA: 0x1200_0000, endIPA: 0x1400_0000, leafOnly: false))
  guard var plan = shootdown.invalidationPlan(),
    case .range(
      operation: .ripas2e1is, ipa: 0x1200_0000, pageCount: 2048,
      scale: 2, num: 0, operand: _)? = plan.nextStep()
  else {
    Issue.record("aligned 32 MiB span must execute as its exact single range operation")
    return
  }
  #expect(plan.isFinished)

  // VMID zero is live allocator evidence here. The broad edit extent becomes
  // the same whole-context shootdown the remote execution surface already
  // admits, with zero carried as ordinary VTTBR context identity rather than
  // as a wildcard operand.
  let zeroContext = liveEditContext(vmid: 0)
  let whole = armStage2LiveEditShootdown(
    .guestAddressSpace(vmid: 0), context: zeroContext, allocator: allocator,
    rangeInstructionsAvailable: false)
  #expect(whole?.extent == .context)
  #expect(whole?.context == zeroContext)

  // Neither a numerically different installed VMID nor a merely numeric VMID
  // outside allocator ownership can be substituted for the edit's proof.
  #expect(
    armStage2LiveEditShootdown(
      .guestAddressSpace(vmid: 3), context: zeroContext, allocator: allocator,
      rangeInstructionsAvailable: false) == nil)
  #expect(
    armStage2LiveEditShootdown(
      .guestAddressSpace(vmid: 4), context: liveEditContext(vmid: 4), allocator: allocator,
      rangeInstructionsAvailable: false) == nil)
  #expect(
    armStage2LiveEditShootdown(
      .guestAddressSpace(vmid: 3), context: context, allocator: allocator,
      machine: ArmProcessorSetFeatures()) == nil)
}

@Test func stage2LiveEditSequenceRequiresLiveVMIDOwnership() {
  let allocator = liveEditAllocator()
  guard
    let sequence = ArmStage2LiveEditSequence(
      old: liveLeaf(), new: 0, ipa: 0x2_0000, level: 3, vmid: 3,
      inputAddressBits: 40, allocator: allocator, rangeInstructionsAvailable: false)
  else {
    Issue.record("owned live edit must construct")
    return
  }
  #expect(sequence.stepCount == 2)

  // The helper allocator allocated zero before identifier three, so a guest
  // owning the architecturally valid zero VMID can construct the same exact
  // sequence rather than being refused by a wildcard rule AArch64 does not
  // have.
  #expect(
    ArmStage2LiveEditSequence(
      old: liveLeaf(), new: 0, ipa: 0x2_0000, level: 3, vmid: 0,
      inputAddressBits: 40, allocator: allocator, rangeInstructionsAvailable: false) != nil)

  // An allocator that never owned identifier three refuses the edit.
  guard let fresh = ArmVMIDAllocator(vmidBits: 8) else {
    preconditionFailure("test VMID allocator malformed")
  }
  #expect(
    ArmStage2LiveEditSequence(
      old: liveLeaf(), new: 0, ipa: 0x2_0000, level: 3, vmid: 3,
      inputAddressBits: 40, allocator: fresh, rangeInstructionsAvailable: false) == nil)
}

@Test func stage2LiveEditSequenceOrdersBreakBeforeMake() {
  let allocator = liveEditAllocator()
  let moved = liveLeaf(frame: 0x6_0000)
  guard
    var sequence = ArmStage2LiveEditSequence(
      old: liveLeaf(), new: moved, ipa: 0x2_0000, level: 3, vmid: 3,
      inputAddressBits: 40, allocator: allocator, rangeInstructionsAvailable: false)
  else {
    Issue.record("owned live edit must construct")
    return
  }
  #expect(sequence.edit == .breakBeforeMake(leafOnly: true))
  #expect(sequence.stepCount == 3)
  #expect(sequence.nextStep() == .store(0))
  #expect(
    sequence.nextStep()
      == .invalidate(.pages(start: 0x2_0000, end: 0x2_4000, leafOnly: true, vmid: 3)))
  #expect(sequence.nextStep() == .store(moved))
  #expect(sequence.isFinished)
  #expect(sequence.nextStep() == nil)
}

@Test func stage2LiveEditSequenceIsFixedWorkAtScale() {
  let allocator = liveEditAllocator()
  var count = 0
  for index: UInt64 in 0..<1024 {
    let frame = (index & 0xff) << 14 | 0x2_0000
    guard
      var sequence = ArmStage2LiveEditSequence(
        old: liveLeaf(), new: liveLeaf(frame: frame), ipa: frame, level: 3, vmid: 3,
        inputAddressBits: 40, allocator: allocator, rangeInstructionsAvailable: false)
    else {
      Issue.record("owned live edit must construct")
      return
    }
    while sequence.nextStep() != nil {}
    count += 1
  }
  #expect(count == 1024)
}
