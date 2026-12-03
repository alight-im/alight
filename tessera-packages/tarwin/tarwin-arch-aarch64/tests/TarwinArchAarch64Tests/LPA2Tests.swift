import KCore
import TarwinArchAarch64
import Testing

// FEAT_LPA2 regime (Tarwin §13.1, §13.2; decision AA-059). The tests decode
// descriptors the way the hardware walker does under each TCR_ELx.DS value,
// so they hold whatever the encoders' internal constants are.

/// The output address a walker reads from a leaf or table descriptor.
private func walkerAddress(_ descriptor: UInt64, ds: Bool) -> UInt64 {
  let low = descriptor & ((1 << (ds ? 50 : 48)) - 1) & ~0x3fff
  return ds ? low | ((descriptor >> 8) & 3) << 50 : low
}

@Test func lpa2DescriptorsRoundTripEveryOutputAddressBit() {
  var bit: UInt64 = 14
  while bit < 52 {
    let pa = UInt64(1) << bit
    let page = armKernelPage(pa, access: .data, format: .bits52)
    let user = armUserPage(pa, write: true, execute: false, lpa2: true)
    let device = armKernelDevicePage(pa, write: true, format: .bits52)
    let table = armTableDescriptor(pa, format: .bits52)
    for descriptor in [page, user, device, table] {
      #expect(descriptor & 1 == 1)
      #expect(walkerAddress(descriptor, ds: true) == pa)
      #expect(ArmDescriptorFormat.bits52.outputAddress(descriptor) == pa)
    }
    #expect(armTableDescriptorTarget(table, level: 2, format: .bits52) == pa)
    // The 48-bit format holds the same frame only below 2^48, and then a
    // 48-bit walker reads the same address from it.
    let narrow = armKernelPage(pa, access: .data)
    if bit < 48 {
      #expect(walkerAddress(narrow, ds: false) == pa)
    } else {
      #expect(narrow == 0)
      #expect(armTableDescriptor(pa) == 0)
      #expect(armUserPage(pa, write: true, execute: false, lpa2: false) == 0)
    }
    bit += 1
  }
  #expect(armKernelPage(1 << 52, access: .data, format: .bits52) == 0)
  #expect(armTableDescriptor(1 << 52, format: .bits52) == 0)
  #expect(armUserPage(1 << 52, write: false, execute: false, lpa2: true) == 0)
  #expect(armKernelPage(0x4001, access: .data, format: .bits52) == 0)
}

@Test func lpa2LeavesKeepPermissionsAndNeverCarryShareabilityAsAddress() {
  // A frame below 2^50 has address bits [51:50] clear, so its 52-bit leaf
  // has bits [9:8] clear, and every other field equals the 48-bit leaf's.
  let pa: UInt64 = 0x0000_1234_5678_c000
  for access in [ArmKernelLeafAccess.code, .readOnly, .data] {
    for layout in [ArmPermissionLayout.direct, .guarded] {
      let wide = armKernelPage(pa, access: access, layout: layout, format: .bits52)
      let narrow = armKernelPage(pa, access: access, layout: layout)
      #expect(wide & 0x300 == 0)
      #expect(wide == narrow & ~0x300)
    }
  }
  let user = armUserPageCached(pa, write: true, execute: false, lpa2: true, cachePolicy: .device)
  let narrowUser = armUserPageCached(
    pa, write: true, execute: false, lpa2: false, cachePolicy: .device)
  #expect(user == narrowUser & ~0x300)
  // A 48-bit leaf read by a 52-bit walker names another frame: the reason
  // the two formats never share a table.
  #expect(walkerAddress(narrowUser, ds: true) != pa)
  #expect(armUserPage(pa, write: true, execute: true, lpa2: true) == 0)
}

@Test func lpa2BlocksExistAtLevelOneOnlyInTheWideFormat() {
  let size = armBlock64GiBSize
  let pa = 5 * size
  let block = armKernelDirectMapBlock64GiB(pa)
  #expect(block & 3 == 1)
  #expect(walkerAddress(block, ds: true) == pa)
  #expect(armStageOneDescriptorKind(block, level: 1, format: .bits52) == .leaf)
  #expect(armStageOneDescriptorKind(block, level: 1) == nil)
  #expect(armStageOneDescriptorKind(block, level: 0, format: .bits52) == nil)
  #expect(armKernelDirectMapBlock64GiB(pa + armBlock32MiBSize) == 0)
  #expect(armKernelDirectMapBlock64GiB((1 << 52) - size) != 0)
  #expect(armKernelDirectMapBlock64GiB(1 << 52) == 0)
  let top = armKernelDirectMapBlock64GiB((1 << 52) - size)
  #expect(walkerAddress(top, ds: true) == (1 << 52) - size)
  // Tagged differs from untagged in the memory attribute index only.
  let tagged = armKernelDirectMapBlock64GiB(pa, tagged: true)
  #expect(tagged != block && tagged & ~0x1c == block & ~0x1c)
  let wide32 = armKernelDirectMapBlock32MiB(1 << 51, tagged: false, format: .bits52)
  #expect(walkerAddress(wide32, ds: true) == 1 << 51)
  #expect(armKernelDirectMapBlock32MiB(1 << 51, tagged: false, format: .bits48) == 0)
  #expect(
    armKernelDirectMapBlock32MiB(pa, tagged: false, format: .bits48)
      == armKernelDirectMapBlock32MiB(pa))
  // Live edits: replacing a level-one block by a table is break-before-make
  // in the wide format and not an edit at all in the narrow one.
  let table = armTableDescriptor(0x8000_0000, format: .bits52)
  #expect(armStageOneLiveEdit(old: block, new: table, level: 1, format: .bits52) != nil)
  #expect(armStageOneLiveEdit(old: block, new: table, level: 1) == nil)
  // A changed output address in bits [51:50] is an identity change.
  let low = armKernelPage(0x4000, access: .data, format: .bits52)
  let high = armKernelPage(0x4000 | 1 << 51, access: .data, format: .bits52)
  let same = armStageOneLiveEdit(old: low, new: low, level: 3, format: .bits52)
  let moved = armStageOneLiveEdit(old: low, new: high, level: 3, format: .bits52)
  #expect(moved != nil && moved != same)
}

@Test func lpa2WalkIndexCoversAFiftyTwoBitKernelHalf() {
  // Thirty-two root entries, each of 2^47 bytes, tile the 2^52 half.
  let base: UInt64 = 0xfff0_0000_0000_0000
  for entry in 0..<32 as Range<UInt64> {
    let va = base + entry << 47
    #expect(armWalkIndex(va, level: 0, inputBits: 52) == entry)
    #expect(armWalkIndex(va + ((1 << 47) - 1), level: 0, inputBits: 52) == entry)
  }
  // The top 2^48 of the wide half are root entries 30 and 31, where the
  // narrow half has its entries 0 and 1.
  #expect(armWalkIndex(0xffff_0000_0000_0000, level: 0, inputBits: 52) == 30)
  #expect(armWalkIndex(0xffff_0000_0000_0000, level: 0, inputBits: 48) == 0)
  let va: UInt64 = 0xfff1_2345_6789_c000
  for level in 1...3 as ClosedRange<UInt8> {
    #expect(armWalkIndex(va, level: level, inputBits: 52) == armWalkIndex(va, level: level))
  }
  #expect(armWalkIndex(va, level: 0, inputBits: 50) == 2048)
  #expect(armWalkIndex(va, level: 4, inputBits: 52) == 2048)
}

@Test func lpa2ConfigurationNeedsTheFeatureAndProgramsTheWideRegime() {
  let without = ArmOptionalProcessorFeatures(rawValue: 0)
  let with: ArmOptionalProcessorFeatures = [.lpa2Stage1]
  #expect(
    ArmEL2TranslationConfiguration(
      physicalAddressBits: 52, asidBits: 16, layout: .direct, machineWideFeatures: without,
      format: .bits52) == nil)
  guard
    let wide = ArmEL2TranslationConfiguration(
      physicalAddressBits: 52, asidBits: 16, layout: .direct, machineWideFeatures: with,
      format: .bits52),
    let narrow = ArmEL2TranslationConfiguration(
      physicalAddressBits: 52, asidBits: 16, layout: .direct, machineWideFeatures: with)
  else {
    Issue.record("configuration refused")
    return
  }
  // The same machine: the narrow regime reaches 2^48, the wide one 2^52.
  #expect(narrow.format == .bits48 && narrow.physicalOutputBits == 48)
  #expect(narrow.kernelInputBits == 48)
  #expect(wide.format == .bits52 && wide.physicalOutputBits == 52)
  #expect(wide.kernelInputBits == 52)
  let t1sz = { (tcr: UInt64) in (tcr >> 16) & 0x3f }
  #expect(64 - t1sz(wide.translationControl) == UInt64(wide.kernelInputBits))
  #expect(64 - t1sz(narrow.translationControl) == UInt64(narrow.kernelInputBits))
  // The user half is 2^48 in both (Tarwin §13.1: TTBR0, four levels).
  #expect(wide.translationControl & 0x3f == narrow.translationControl & 0x3f)
  // DS distinguishes them; the narrow regime never sets it.
  #expect(wide.translationControl >> 59 & 1 == 1)
  #expect(narrow.translationControl >> 59 & 1 == 0)
  // A machine with fewer physical bits keeps its own output size.
  let small = ArmEL2TranslationConfiguration(
    physicalAddressBits: 44, asidBits: 16, layout: .direct, machineWideFeatures: with,
    format: .bits52)
  #expect(small?.physicalOutputBits == 44)
  #expect(small?.kernelInputBits == 52)
}

@Test func lpa2RootRegistersCarryTheHighAddressBits() {
  func rootOf(_ register: UInt64) -> UInt64 {
    register & 0x0000_ffff_ffff_c000 | ((register >> 2) & 0xf) << 48
  }
  var bit: UInt64 = 14
  while bit < 52 {
    let root = UInt64(1) << bit
    let kernel = armKernelRootTTBR1Value(physicalRoot: root, format: .bits52)
    let user = armUserRootTTBR0Value(physicalRoot: root, asid: 0x1234, asidBits: 16, format: .bits52)
    #expect(kernel.map(rootOf) == root)
    #expect(user.map(rootOf) == root)
    #expect(user.map { $0 >> 48 } == 0x1234)
    if bit < 48 {
      #expect(armKernelRootTTBR1Value(physicalRoot: root) == kernel)
      #expect(armUserRootTTBR0Value(physicalRoot: root, asid: 0x1234, asidBits: 16) == user)
    } else {
      #expect(armKernelRootTTBR1Value(physicalRoot: root) == nil)
      #expect(armUserRootTTBR0Value(physicalRoot: root, asid: 0x1234, asidBits: 16) == nil)
    }
    bit += 1
  }
  #expect(armKernelRootTTBR1Value(physicalRoot: 1 << 52, format: .bits52) == nil)
}

/// The pages a plan's steps invalidate, decoded the way the instruction
/// reads its operand under the given DS value.
private func coveredPages(_ plan: consuming ArmTlbiInvalidationPlan, ds: Bool) -> (Set<UInt64>, Int)
{
  var pages = Set<UInt64>()
  var steps = 0
  while let step = plan.nextStep() {
    steps += 1
    switch step {
    case .single(_, _, let operand):
      let va = (operand & ((1 << 44) - 1)) << 12
      #expect(pages.insert(va).inserted)
    case .range(_, _, _, _, _, let operand):
      let base = (operand & ((1 << 37) - 1)) << (ds ? 16 : 14)
      let num = (operand >> 39) & 0x1f
      let scale = (operand >> 44) & 3
      #expect((operand >> 46) & 3 == 2)
      let count = (num + 1) << (5 * scale + 1)
      for index in 0..<count { #expect(pages.insert(base + index * 16384).inserted) }
    }
  }
  return (pages, steps)
}

@Test func lpa2RangeInvalidationCoversExactlyTheRangeFromAnyAlignment() {
  // Addresses within the low 2^52 of the encoded field; sign bits are not
  // part of the operand.
  let origin: UInt64 = 0x0000_4000_0000_0000
  for skew in 0..<4 as Range<UInt64> {
    for count in [1, 2, 3, 4, 5, 7, 64, 129, 1000] as [UInt64] {
      let start = origin + skew * 16384
      guard
        let plan = ArmTlbiInvalidationPlan(
          startVA: start, endVA: start + count * 16384, asid: 7, asidBits: 16, leafOnly: true,
          rangeInstructionsAvailable: true, format: .bits52)
      else {
        Issue.record("plan refused")
        continue
      }
      let (pages, steps) = coveredPages(plan, ds: true)
      let expected = Set((0..<count).map { start + $0 * 16384 })
      #expect(pages == expected)
      // Logarithmic in the page count plus the pages before the boundary.
      #expect(steps <= 3 + 12)
    }
  }
  // A range operand is refused off the 64 KiB boundary in the wide format
  // and accepted there in the narrow one.
  #expect(
    armTlbiRangeOperand(
      .rvae1is, va: origin + 16384, asid: 7, asidBits: 16, scale: 0, num: 0, format: .bits52) == nil)
  #expect(
    armTlbiRangeOperand(.rvae1is, va: origin + 16384, asid: 7, asidBits: 16, scale: 0, num: 0) != nil)
}

@Test func lpa2KernelHalfAddressesAreCanonicalOnlyInTheWideFormat() {
  let low: UInt64 = 0xfff0_0000_0000_0000
  #expect(armStage1CanonicalAddress(low, format: .bits52))
  #expect(!armStage1CanonicalAddress(low, format: .bits48))
  #expect(!armStage1CanonicalAddress(low - 16384, format: .bits52))
  #expect(armStage1CanonicalAddress(0xffff_8000_0000_0000, format: .bits52))
  #expect(armStage1CanonicalAddress(0x0000_7fff_ffff_c000, format: .bits52))
  #expect(!armStage1CanonicalAddress(1 << 48, format: .bits52))
  #expect(armTlbiOperand(.vae1is, va: low, asid: 0, format: .bits52) != nil)
  #expect(armTlbiOperand(.vae1is, va: low, asid: 0) == nil)
  #expect(
    armLiveEditInvalidation(
      virtual: low, level: 1, leafOnly: true, global: true, rangeInstructionsAvailable: true,
      format: .bits52) != nil)
  #expect(
    armLiveEditInvalidation(
      virtual: low, level: 1, leafOnly: true, global: true, rangeInstructionsAvailable: true)
      == nil)
}

@Test func lpa2KernelRootMapsTheDirectMapWith64GiBBlocks() {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 6 * 16384, alignment: 16)
  defer { arena.deallocate() }
  let size = armBlock64GiBSize
  let base: UInt64 = 0xfff0_0000_0000_0000
  let root: UInt64 = 0x8_0000
  guard var tables = ArmKernelTranslation(backing: arena, physical: root, format: .bits52) else {
    Issue.record("could not initialize a private root")
    return
  }
  let words = arena.bindMemory(to: UInt64.self)
  func insert64(_ va: UInt64, _ pa: UInt64, _ bytes: UInt64) -> Bool {
    tables.insertDirectMap64GiB(virtual: va, physical: pa, byteCount: bytes)
  }
  func maps64(_ va: UInt64, _ pa: UInt64) -> Bool {
    tables.mapsDirectMapBlock64GiB(va, physical: pa)
  }
  func insertPage(_ va: UInt64, _ pa: UInt64) -> Bool {
    tables.insert(virtual: va, physical: pa, write: true, execute: false)
  }
  // Three blocks across a root-entry boundary (2^47 bytes = 2048 blocks):
  // two level-one tables, no level-two table.
  let start = base + (1 << 47) - 2 * size
  let physical = (UInt64(1) << 51) + 8 * size
  #expect(insert64(start, physical, 3 * size))
  let afterRun = tables.usedPages
  #expect(afterRun == 3)
  for index in 0..<3 as Range<UInt64> {
    #expect(maps64(start + index * size, physical + index * size))
  }
  #expect(!maps64(start + 3 * size, physical + 3 * size))
  #expect(!maps64(start, physical + size))
  // Follow the walk a DS=1 walker makes for the last block.
  let va = start + 2 * size
  let l0 = words[Int(armWalkIndex(va, level: 0, inputBits: 52))]
  let l1Table = Int((walkerAddress(l0, ds: true) - root) / 8)
  let l1 = words[l1Table + Int(armWalkIndex(va, level: 1, inputBits: 52))]
  #expect(l0 & 3 == 3 && l1 & 3 == 1)
  #expect(walkerAddress(l1, ds: true) == physical + 2 * size)
  // Refusals change nothing.
  let before = Array(words)
  let used = tables.usedPages
  #expect(!insert64(start, 0, size))
  #expect(!insert64(base, 0, size))  // own tables
  #expect(!insert64(base + size, size, size / 2))
  #expect(!insert64(base - size, size, size))
  #expect(
    !insert64(base + size, (1 << 52) - size, 2 * size))
  // A run that would need more tables than remain, part of it over a block
  // already present.
  #expect(
    !insert64(start - size, size, 2 * size))
  let usedAfter = tables.usedPages
  #expect(Array(words) == before && usedAfter == used)
  // Pages and 32 MiB blocks at 52-bit addresses in the same root.
  #expect(insertPage(base, (1 << 50) + 0x4000))
  let mapsHigh = tables.mapsPrivateDataPage(base, physical: (1 << 50) + 0x4000)
  let mapsLow = tables.mapsPrivateDataPage(base, physical: 0x4000)
  #expect(mapsHigh && !mapsLow)
  // An entry under an existing 64 GiB block is refused, not walked through.
  #expect(!insertPage(start, 0x10_0000))
  let under = tables.insertDirectMap(
    virtual: start, physical: 0x1000_0000_0000, byteCount: armBlock32MiBSize)
  #expect(!under)

  // The narrow format has neither the block nor the low kernel half.
  let narrowArena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { narrowArena.deallocate() }
  guard var narrow = ArmKernelTranslation(backing: narrowArena, physical: root) else { return }
  let narrowBlock = narrow.insertDirectMap64GiB(
    virtual: 0xffff_8000_0000_0000, physical: size, byteCount: size)
  let narrowLow = narrow.insert(virtual: base, physical: 0x10_0000, write: true, execute: false)
  let narrowUsed = narrow.usedPages
  #expect(!narrowBlock && !narrowLow && narrowUsed == 1)
}

@Test func lpa2UserRootUsesWideLeaves() {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { arena.deallocate() }
  guard var user = ArmUserTranslation(backing: arena, physical: 0x8_0000, format: .bits52) else {
    Issue.record("could not initialize a user root")
    return
  }
  let va: UInt64 = 1 << 32
  let pa: UInt64 = (1 << 51) + 0x8000
  let inserted = user.insert(virtual: va, physical: pa, write: true, execute: false)
  #expect(inserted)
  let words = arena.bindMemory(to: UInt64.self)
  let leaf = words[3 * 2048 + Int(armWalkIndex(va, level: 3))]
  #expect(walkerAddress(leaf, ds: true) == pa)
  #expect(leaf == armUserPage(pa, write: true, execute: false, lpa2: true))
  guard let finished = user.finish() else {
    Issue.record("finish refused")
    return
  }
  let finishedFormat = finished.format
  #expect(finishedFormat == .bits52)
}

@Test func lpa2DirectMapOfTheWholePhysicalSpaceStaysCheap() {
  // 2^52 bytes of physical space is 65536 blocks under 32 root entries:
  // the root and 32 level-one tables.
  let size = armBlock64GiBSize
  let base: UInt64 = 0xfff0_0000_0000_0000
  let pages = 1 + 32
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: pages * 16384, alignment: 16)
  defer { arena.deallocate() }
  let tablesAt: UInt64 = 0x4000_0000
  let clock = ContinuousClock()
  var inserted = false
  var used = 0
  var last = false
  // The tables' own frames are outside the mapped run, which starts at the
  // second block.
  let bytes = (UInt64(1) << 52) - size
  let elapsed = clock.measure {
    guard var tables = ArmKernelTranslation(backing: arena, physical: tablesAt, format: .bits52)
    else { return }
    inserted = tables.insertDirectMap64GiB(virtual: base + size, physical: size, byteCount: bytes)
    used = tables.usedPages
    last = tables.mapsDirectMapBlock64GiB(base + bytes, physical: bytes)
  }
  #expect(inserted && last)
  #expect(used == pages)
  let blocks = Double(bytes / size)
  let nanoseconds =
    Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
  print("lpa2 direct map: \(Int(blocks)) blocks in \(nanoseconds / 1e6) ms, \(nanoseconds / blocks) ns per block")
  // Generous for an unoptimized, shared host; a rescan per block would be
  // orders of magnitude over it.
  #expect(nanoseconds / blocks < 20_000)
}
