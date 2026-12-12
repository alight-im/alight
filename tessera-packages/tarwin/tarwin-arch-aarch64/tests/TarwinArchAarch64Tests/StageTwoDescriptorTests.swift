import Testing
@testable import TarwinArchAarch64

private func makeStage2Control(
  input: UInt8 = 36,
  output: UInt8 = 40,
  format: ArmStage2DescriptorFormat = .bits48
) -> ArmStage2TranslationControl {
  guard let control = ArmStage2TranslationControl(
    inputAddressBits: input,
    outputAddressBits: output,
    vmidBits: 8,
    format: format,
    hardwareAccessFlag: false,
    hardwareDirtyState: false,
    optionalFeatures: format == .bits52 ? ArmOptionalProcessorFeatures([.lpa2Stage2]) : []
  ) else {
    Issue.record("test control must construct")
    fatalError()
  }
  return control
}

private struct Stage2Memory: ArmStage2TableMemory {
  var words: [UInt64: UInt64] = [:]

  mutating func readWord(at physicalAddress: UInt64) -> UInt64? {
    words[physicalAddress]
  }

  mutating func write(_ word: UInt64, at physicalAddress: UInt64) {
    words[physicalAddress] = word
  }
}

private func hypervisorPrototypeLeaf(
  _ pa: UInt64, access: ArmStage2Access
) -> UInt64 {
  let permissions = access == .readWrite ? 3 : access == .readExecute ? 5 : 1
  let accessBits: UInt64 = permissions == 3 ? 0xc0 : 0x40
  let xn: UInt64 = permissions == 5 ? 0 : UInt64(1) << 54
  return pa | UInt64(0x73f) | accessBits | xn
}

@Test func stageTwoPageConstructorPreservesTheRunningHypervisorEncoding() throws {
  let pa: UInt64 = 0x1_2345_0000
  for access in [ArmStage2Access.readOnly, .readWrite, .readExecute] {
    let descriptor = try #require(
      armStage2LeafDescriptor(
        physicalAddress: pa,
        level: 3,
        access: access,
        memoryType: .normalWriteBack,
        format: .bits48))
    #expect(descriptor == hypervisorPrototypeLeaf(pa, access: access))
    let leaf = try #require(
      armStage2LeafDecode(descriptor, intermediatePhysicalBase: pa, level: 3, format: .bits48))
    #expect(leaf.access == access)
    #expect(leaf.memoryType == .normalWriteBack)
    #expect(leaf.hostAddress(for: pa + 0x1234) == pa + 0x1234)
    #expect(leaf.hostAddress(for: pa + 0x4000) == nil)
  }
}

@Test func stageTwoWriteOnlyUsesTheArchitecturalHAPShape() throws {
  let descriptor = try #require(
    armStage2LeafDescriptor(
      physicalAddress: 0x3000_0000,
      level: 3,
      access: .writeOnly,
      memoryType: .deviceNGnRE,
      format: .bits48))
  #expect(descriptor & (UInt64(1) << 6) == 0)
  #expect(descriptor & (UInt64(1) << 7) != 0)
  let leaf = try #require(armStage2LeafDecode(descriptor, level: 3, format: .bits48))
  #expect(leaf.access == .writeOnly)
  #expect(!leaf.access.permits(.read))
  #expect(leaf.access.permits(.write))
  #expect(!leaf.access.permits(.instructionFetch))
  #expect(
    armStage2LeafDescriptor(
      physicalAddress: 0x3000_0000,
      level: 3,
      access: .writeOnly,
      memoryType: .deviceNGnRE,
      format: .bits48,
      dirtyState: .clean) == nil)
}

@Test func stageTwoConstructorRefusesForeignPermissionAndMemoryShapes() {
  let alignedPage: UInt64 = 0x2000_0000
  #expect(
    armStage2LeafDescriptor(
      physicalAddress: alignedPage,
      level: 3,
      access: .readExecute,
      memoryType: .deviceNGnRE,
      format: .bits48) == nil)
  #expect(
    armStage2LeafDescriptor(
      physicalAddress: alignedPage,
      level: 3,
      access: .readExecute,
      memoryType: .normalNonCacheable,
      format: .bits48) == nil)
  #expect(
    armStage2LeafDescriptor(
      physicalAddress: alignedPage + 1,
      level: 3,
      access: .readOnly,
      memoryType: .normalWriteBack,
      format: .bits48) == nil)
  #expect(
    armStage2LeafDescriptor(
      physicalAddress: 0,
      level: 2,
      access: .readWrite,
      memoryType: .normalWriteBack,
      format: .bits48,
      contiguous: true) == nil)
  #expect(
    armStage2LeafDescriptor(
      physicalAddress: 0,
      level: 1,
      access: .readWrite,
      memoryType: .normalWriteBack,
      format: .bits48) == nil)
}

@Test func stageTwoDecodeRejectsMalformedDescriptorBits() throws {
  let valid = try #require(
    armStage2LeafDescriptor(
      physicalAddress: 0x4000_0000,
      level: 3,
      access: .readWrite,
      memoryType: .normalWriteBack,
      format: .bits48))

  for corruptingBit in [UInt64(1) << 11, UInt64(1) << 50, UInt64(1) << 55, UInt64(1) << 56] {
    #expect(armStage2LeafDecode(valid | corruptingBit, level: 3, format: .bits48) == nil)
  }
  // Clearing the readable bit while retaining the writable bit is the
  // architectural write-only HAP encoding, which decodes as write-only
  // memory rather than malformed evidence.
  #expect(armStage2LeafDecode(valid & ~(UInt64(1) << 6), level: 3, format: .bits48)?.access == .writeOnly)
  #expect(armStage2LeafDecode((valid & ~(UInt64(3) << 53)) | (UInt64(1) << 53), level: 3, format: .bits48) == nil)
  #expect(armStage2LeafDecode((valid & ~(UInt64(3) << 53)) | (UInt64(3) << 53), level: 3, format: .bits48) == nil)
  // Clearing the writable bit while retaining execute-never produces valid
  // read-only memory, so it is intentionally not malformed evidence here.
  #expect(armStage2LeafDecode(valid & ~(UInt64(1) << 7), level: 3, format: .bits48) != nil)
}

@Test func stageTwoLpa2OutputAddressBitsRoundTripThroughDescriptorBitsEightAndNine() throws {
  let frame = (UInt64(3) << 50) + 0x8_0000
  let descriptor = try #require(
    armStage2LeafDescriptor(
      physicalAddress: frame,
      level: 3,
      access: .readOnly,
      memoryType: .normalWriteBack,
      format: .bits52))
  #expect((descriptor >> 8) & 3 == 3)
  #expect(armStage2OutputAddress(of: descriptor, format: .bits52) == frame)
  let leaf = try #require(armStage2LeafDecode(descriptor, level: 3, format: .bits52))
  #expect(leaf.physicalBase == frame)

  let bits48Copy = (descriptor & ~(UInt64(3) << 8)) | (UInt64(3) << 8)
  // In a base-format leaf bits [9:8] are shareability, not address evidence.
  // The same bit pattern therefore cannot round-trip as the 52-bit frame.
  #expect(armStage2OutputAddress(of: bits48Copy, format: .bits48) != frame)
}

@Test func stageTwoBlocksAndTablesHaveExactAlignmentAndFormatRules() throws {
  let block32 = try #require(
    armStage2LeafDescriptor(
      physicalAddress: 0x4000_0000,
      level: 2,
      access: .readWrite,
      memoryType: .normalWriteBack,
      format: .bits48))
  #expect(block32 & 3 == 1)
  #expect(armStage2LeafDecode(block32, level: 2, format: .bits48)?.byteCount == 1 << 25)
  #expect(
    armStage2LeafDescriptor(
      physicalAddress: 0x4000_0000 + 0x4000,
      level: 2,
      access: .readWrite,
      memoryType: .normalWriteBack,
      format: .bits48) == nil)

  let block64 = try #require(
    armStage2LeafDescriptor(
      physicalAddress: 0,
      level: 1,
      access: .readWrite,
      memoryType: .normalWriteBack,
      format: .bits52))
  #expect(armStage2LeafDecode(block64, level: 1, format: .bits52)?.byteCount == 1 << 36)
  #expect(armStage2LeafDecode(block64, level: 1, format: .bits48) == nil)

  let table = try #require(armStage2TableDescriptor(physicalTable: 0x4000, level: 2, format: .bits48))
  #expect(armStage2TableAddress(of: table, level: 2, format: .bits48) == 0x4000)
  #expect(armStage2TableAddress(of: table | (UInt64(1) << 11), level: 2, format: .bits48) == nil)
  #expect(armStage2TableDescriptor(physicalTable: 0x2000, level: 2, format: .bits48) == nil)
  #expect(armStage2TableDescriptor(physicalTable: 0x4000, level: 3, format: .bits48) == nil)
}

@Test func stageTwoContiguousHintKeepsIPAAndOutputInTheSameGroupPosition() throws {
  let ipaBase: UInt64 = 0x20_0000 + 17 * 0x4000
  let paBase: UInt64 = 0x40_0000 + 17 * 0x4000
  let hinted = try #require(
    armStage2LeafDescriptor(
      physicalAddress: paBase,
      level: 3,
      access: .readWrite,
      memoryType: .normalWriteBack,
      format: .bits48,
      contiguous: true))
  let leaf = try #require(
    armStage2LeafDecode(hinted, intermediatePhysicalBase: ipaBase, level: 3, format: .bits48))
  #expect(leaf.contiguous)
  #expect(armStage2ContiguousGeometryMatches(ipa: ipaBase, physicalBase: paBase))
  #expect(!armStage2ContiguousGeometryMatches(ipa: ipaBase, physicalBase: paBase + 0x4000))
  #expect(!armStage2ContiguousGeometryMatches(ipa: ipaBase, physicalBase: paBase & ~(0x20_0000 - 1)))
}

@Test func stageTwoAccessFlagMutationIsExactAndRejectsForeignInput() throws {
  let accessed = try #require(
    armStage2LeafDescriptor(
      physicalAddress: 0x8000_0000,
      level: 3,
      access: .readOnly,
      memoryType: .normalWriteBack,
      format: .bits48,
      accessed: true))
  let clean = try #require(
    armStage2LeafWithAccessFlag(accessed, accessed: false, level: 3, format: .bits48))
  #expect(clean == accessed & ~(UInt64(1) << 10))
  #expect(armStage2LeafDecode(clean, level: 3, format: .bits48)?.accessed == false)
  #expect(armStage2LeafWithAccessFlag(accessed | (UInt64(1) << 11), accessed: false, level: 3, format: .bits48) == nil)
}

@Test func stageTwoDirtyTrackingFollowsTheDirectDBMStateMachine() throws {
  let untracked = try #require(
    armStage2LeafDescriptor(
      physicalAddress: 0x6000_0000,
      level: 3,
      access: .readWrite,
      memoryType: .normalWriteBack,
      format: .bits48))
  let clean = try #require(armStage2DirtyTrackingInitialEntry(untracked, level: 3, format: .bits48))
  #expect(clean & (UInt64(1) << 51) != 0)
  #expect(clean & (UInt64(1) << 7) == 0)
  let cleanLeaf = try #require(armStage2LeafDecode(clean, level: 3, format: .bits48))
  #expect(cleanLeaf.access == .readWrite)
  #expect(cleanLeaf.dirtyState == .clean)

  let dirty = try #require(armStage2DirtyAfterWriteEntry(clean, level: 3, format: .bits48))
  #expect(armStage2LeafDecode(dirty, level: 3, format: .bits48)?.dirtyState == .dirty)
  #expect(armStage2DirtyAfterWriteEntry(untracked, level: 3, format: .bits48) == nil)
  let rearmed = try #require(armStage2DirtyRearmedEntry(dirty, level: 3, format: .bits48))
  #expect(rearmed == clean)
  let sealed = try #require(armStage2DirtySealedReadOnlyEntry(dirty, level: 3, format: .bits48))
  let sealedLeaf = try #require(armStage2LeafDecode(sealed, level: 3, format: .bits48))
  #expect(sealedLeaf.access == .readOnly)
  #expect(sealedLeaf.dirtyState == .notTracked)
  #expect(sealed & (UInt64(1) << 51) == 0)

  #expect(
    armStage2LeafDescriptor(
      physicalAddress: 0x6000_0000,
      level: 3,
      access: .readOnly,
      memoryType: .normalWriteBack,
      format: .bits48,
      dirtyState: .clean) == nil)
  #expect(
    armStage2LeafDescriptor(
      physicalAddress: 0x6000_0000,
      level: 3,
      access: .readWrite,
      memoryType: .deviceNGnRE,
      format: .bits48,
      dirtyState: .clean) == nil)
}

@Test func stageTwoWalkerTranslatesAndDistinguishesFaultShapes() throws {
  let control = makeStage2Control()
  let root: UInt64 = 0x10_0000
  let table: UInt64 = 0x20_0000
  let frame: UInt64 = 0x80_0000
  let ipa: UInt64 = 0x0123_4567
  let walker = try #require(ArmStage2Walker(physicalRoot: root, control: control))
  var memory = Stage2Memory()

  let rootIndex = try #require(control.geometry.walkIndex(ipa: ipa, level: control.geometry.startLevel))
  let leafIndex = try #require(control.geometry.walkIndex(ipa: ipa, level: 3))
  let rootAddress = root + rootIndex * 8
  let leafAddress = table + leafIndex * 8
  memory.write(try #require(armStage2TableDescriptor(physicalTable: table, level: 2, format: .bits48)), at: rootAddress)
  memory.write(try #require(armStage2LeafDescriptor(
    physicalAddress: frame,
    level: 3,
    access: .readExecute,
    memoryType: .normalWriteBack,
    format: .bits48)), at: leafAddress)

  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .instructionFetch, memory: &memory) {
  case .translated(let leaf, let hostAddress):
    #expect(hostAddress == frame + (ipa & 0x3fff))
    #expect(leaf.access == .readExecute)
  case .dirtyStateWrite(let leaf):
    Issue.record("executable memory cannot require a dirty transition: \(leaf)")
  case .accessFlagUpdate(let leaf):
    Issue.record("new executable memory must start accessed: \(leaf)")
  case .failed(let failure):
    Issue.record("executable read translation failed: \(failure)")
  }
  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .write, memory: &memory) {
  case .failed(.permissionFault(leaf: _, operation: _)): break
  case let other: Issue.record("write must be a permission fault, got \(other)")
  }

  let aged = try #require(armStage2LeafDescriptor(
    physicalAddress: frame,
    level: 3,
    access: .readOnly,
    memoryType: .normalWriteBack,
    format: .bits48,
    accessed: false))
  memory.write(aged, at: leafAddress)
  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .read, memory: &memory) {
  case .accessFlagUpdate(let leaf):
    #expect(!leaf.accessed)
  case let other: Issue.record("a clear access flag must not silently translate: \(other)")
  }
  memory.write(try #require(
    armStage2LeafWithAccessFlag(aged, accessed: true, level: 3, format: .bits48)), at: leafAddress)
  if case .failed(let failure) = walker.translate(
    intermediatePhysicalAddress: ipa, operation: .read, memory: &memory)
  {
    Issue.record("setting the access flag must complete the read walk: \(failure)")
  }

  let untrackedWritable = try #require(armStage2LeafDescriptor(
    physicalAddress: frame,
    level: 3,
    access: .readWrite,
    memoryType: .normalWriteBack,
    format: .bits48))
  let cleanWritable = try #require(
    armStage2DirtyTrackingInitialEntry(untrackedWritable, level: 3, format: .bits48))
  memory.write(cleanWritable, at: leafAddress)
  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .write, memory: &memory) {
  case .dirtyStateWrite(let leaf):
    #expect(leaf.dirtyState == .clean)
  case let other: Issue.record("a clean DBM write must request the exact transition, got \(other)")
  }
  memory.write(try #require(
    armStage2DirtyAfterWriteEntry(cleanWritable, level: 3, format: .bits48)), at: leafAddress)
  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .write, memory: &memory) {
  case .translated(let leaf, let hostAddress):
    #expect(leaf.dirtyState == .dirty)
    #expect(hostAddress == frame + (ipa & 0x3fff))
  case let other: Issue.record("a dirty writable leaf must admit writes, got \(other)")
  }

  memory.write(0, at: leafAddress)
  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .read, memory: &memory) {
  case .failed(.translationFault(level: 3, ipa: ipa)): break
  case let other: Issue.record("absent leaf must be a translation fault, got \(other)")
  }

  memory.write(UInt64(1) << 11, at: leafAddress)
  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .read, memory: &memory) {
  case .failed(.malformedDescriptor(level: 3, descriptorAddress: leafAddress)): break
  case let other: Issue.record("reserved leaf bits must be malformed evidence, got \(other)")
  }

  memory.write(try #require(armStage2TableDescriptor(physicalTable: table + 0x4000, level: 2, format: .bits48)), at: rootAddress)
  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .read, memory: &memory) {
  case .failed(.unreadableTable(level: 3, descriptorAddress: table + 0x4000 + leafIndex * 8)): break
  case let other: Issue.record("missing backing table memory must not become a guest fault, got \(other)")
  }
}

@Test func stageTwoWalkerTreatsOutputBeyondVTCRWidthAsMalformedEvidence() throws {
  let control = makeStage2Control(input: 36, output: 40)
  let root: UInt64 = 0x10_0000
  let table: UInt64 = 0x20_0000
  let walker = try #require(ArmStage2Walker(physicalRoot: root, control: control))
  let ipa: UInt64 = 0x4000
  var memory = Stage2Memory()
  let rootIndex = try #require(control.geometry.walkIndex(ipa: ipa, level: control.geometry.startLevel))
  let leafIndex = try #require(control.geometry.walkIndex(ipa: ipa, level: 3))
  let rootAddress = root + rootIndex * 8
  let leafAddress = table + leafIndex * 8
  memory.write(try #require(armStage2TableDescriptor(physicalTable: table, level: 2, format: .bits48)), at: rootAddress)
  memory.write(try #require(armStage2LeafDescriptor(
    physicalAddress: 1 << 40,
    level: 3,
    access: .readWrite,
    memoryType: .normalWriteBack,
    format: .bits48)), at: leafAddress)

  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .read, memory: &memory) {
  case .failed(.malformedDescriptor(level: 3, descriptorAddress: leafAddress)): break
  case let other: Issue.record("a frame outside VTCR.PS must not translate: \(other)")
  }
}

@Test func stageTwoWalkerReadsAcrossConcatenatedRootPagesInThreeLevelGeometry() throws {
  let control = makeStage2Control(input: 51, output: 52, format: .bits52)
  #expect(control.geometry.startLevel == 1)
  #expect(control.geometry.rootConcatenatedTableCount == 16)
  let root: UInt64 = 0x40_0000
  let level2Table: UInt64 = 0x80_0000
  let level3Table: UInt64 = 0xc0_0000
  let frame: UInt64 = 0x1_0000_0000
  let ipa = (UInt64(3000) << 36) | (UInt64(123) << 25) | (UInt64(45) << 14) | 0xabc
  let walker = try #require(ArmStage2Walker(physicalRoot: root, control: control))
  var memory = Stage2Memory()
  let rootIndex = try #require(control.geometry.walkIndex(ipa: ipa, level: 1))
  let level2Index = try #require(control.geometry.walkIndex(ipa: ipa, level: 2))
  let level3Index = try #require(control.geometry.walkIndex(ipa: ipa, level: 3))
  #expect(rootIndex == 3000)
  #expect(root + rootIndex * 8 >= root + 0x4000)
  memory.write(try #require(
    armStage2TableDescriptor(physicalTable: level2Table, level: 1, format: .bits52)),
    at: root + rootIndex * 8)
  memory.write(try #require(
    armStage2TableDescriptor(physicalTable: level3Table, level: 2, format: .bits52)),
    at: level2Table + level2Index * 8)
  memory.write(try #require(armStage2LeafDescriptor(
    physicalAddress: frame,
    level: 3,
    access: .readOnly,
    memoryType: .normalWriteBack,
    format: .bits52)), at: level3Table + level3Index * 8)

  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .read, memory: &memory) {
  case .translated(_, let hostAddress):
    #expect(hostAddress == frame + 0xabc)
  case let other:
    Issue.record("three-level concatenated walk failed: \(other)")
  }
}

@Test func stageTwoWalkerRejectsInputOutsideThePublishedWidth() throws {
  let control = makeStage2Control(input: 25)
  let walker = try #require(ArmStage2Walker(physicalRoot: 0x4000, control: control))
  var memory = Stage2Memory()
  switch walker.translate(intermediatePhysicalAddress: control.geometry.inputLimit, operation: .read, memory: &memory) {
  case .failed(.outsideInput(ipa: control.geometry.inputLimit)): break
  case let other: Issue.record("out-of-range input did not fail closed: \(other)")
  }
}

@Test func stageTwoLargestExtentChoosesArchitecturalBlocksWithoutPageScans() throws {
  let control = makeStage2Control(input: 51, output: 52, format: .bits52)
  let pageAligned = try #require(
    armStage2LargestExtent(ipa: 0x4000, endIPA: 0x8000, control: control))
  #expect(pageAligned.level == 3)
  #expect(pageAligned.byteCount == 0x4000)

  let blockAligned = try #require(
    armStage2LargestExtent(ipa: 0x200_0000, endIPA: 0x400_0000, control: control))
  #expect(blockAligned.level == 2)
  #expect(blockAligned.byteCount == 0x200_0000)

  let giantAligned = try #require(
    armStage2LargestExtent(ipa: 0, endIPA: 1 << 36, control: control))
  #expect(giantAligned.level == 1)
  #expect(giantAligned.byteCount == 1 << 36)

  let baseControl = makeStage2Control(input: 48, output: 48, format: .bits48)
  let noGiantInBaseFormat = try #require(
    armStage2LargestExtent(ipa: 0, endIPA: 1 << 36, control: baseControl))
  #expect(noGiantInBaseFormat.level == 2)

  #expect(armStage2LargestExtent(ipa: 1, endIPA: 0x4001, control: control) == nil)
  #expect(armStage2LargestExtent(ipa: 0, endIPA: control.geometry.inputLimit + 1, control: control) == nil)
}

@Test func stageTwoDescriptorOperationsRunAtScaleWithFixedArchitecturalCost() throws {
  let control = makeStage2Control(input: 51, output: 52, format: .bits52)
  var checksum: UInt64 = 0
  let clock = ContinuousClock()
  let elapsed = clock.measure {
    for i in 0..<100_000 {
      let frame = UInt64(i % 1024) << 14
      if let descriptor = armStage2LeafDescriptor(
        physicalAddress: frame,
        level: 3,
        access: i & 1 == 0 ? .readWrite : .readOnly,
        memoryType: .normalWriteBack,
        format: .bits52,
        accessed: i & 2 != 0),
        let leaf = armStage2LeafDecode(descriptor, level: 3, format: .bits52),
        let extent = armStage2LargestExtent(ipa: frame, endIPA: frame + 0x4000, control: control)
      {
        checksum &+= leaf.physicalBase ^ UInt64(extent.level)
      }
    }
  }
  #expect(checksum != 0)
  print("aarch64 stage-two descriptors: 100000 encode/decode/extent operations in \(elapsed)")
}
