import TarwinArchAarch64
import Testing

@Test func upperRootUsesPrivilegedOnlyLeavesAndRejectsInvalidMappings() {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { arena.deallocate() }
  let base: UInt64 = 0xffff_8000_0000_0000
  let root: UInt64 = 0x80_000
  guard var tables = ArmKernelTranslation(backing: arena, physical: root) else {
    Issue.record("could not initialize a private root")
    return
  }
  func insert(_ va: UInt64, _ pa: UInt64, _ w: Bool, _ x: Bool) -> Bool {
    tables.insert(virtual: va, physical: pa, write: w, execute: x)
  }
  #expect(insert(base, 0x40000, false, true))
  #expect(insert(base + 16384, 0x44000, true, false))
  #expect(insert(base + 32768, 0x48000, false, false))
  let words = arena.bindMemory(to: UInt64.self)
  #expect(tables.usedPages == 4 && tables.physicalRoot == root)
  #expect(words[0] == 0 && words[1] == root + 16384 + 3)
  #expect(words[6144] == 0x0044_0000_0004_0783)
  #expect(words[6145] == 0x0060_0000_0004_4703)
  #expect(words[6146] == 0x0060_0000_0004_8783)
  let before = Array(words)
  for (va, pa, w, x) in [
    (base, 0x40000 as UInt64, true, false), (base + 49152, root, false, false),
    (base + 49152, 0x4c000, true, true), (base + 49152, 1 << 48, false, false),
    (base + 49152, 0x4c001, false, false), (base + 49153, 0x4c000, false, false),
    (base - 16384, 0x4c000, false, false), (1 << 32, 0x4c000, false, false),
    (base + (1 << 38), 0x4c000, false, false),
  ] {
    #expect(!insert(va, pa, w, x))
  }
  #expect(Array(words) == before)
}

@Test func directMapUses32MiBPrivilegedNonExecutableBlocks() {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 3 * 16384, alignment: 16)
  defer { arena.deallocate() }
  let base: UInt64 = 0xffff_8000_0000_0000
  let root: UInt64 = 0x80_000
  let size = armBlock32MiBSize
  let pa = 4 * size
  guard var tables = ArmKernelTranslation(backing: arena, physical: root) else {
    Issue.record("could not initialize a private root")
    return
  }
  func insertRun(_ va: UInt64, _ frame: UInt64, _ bytes: UInt64) -> Bool {
    tables.insertDirectMap(virtual: va, physical: frame, byteCount: bytes)
  }
  func mapsBlock(_ va: UInt64, _ frame: UInt64) -> Bool {
    tables.mapsDirectMapBlock32MiB(va, physical: frame)
  }
  #expect(insertRun(base, pa, 3 * size))
  // One level-one and one level-two table: no 64 GiB level-one block, which
  // the 48-bit descriptor format does not have with the 16 KiB granule.
  #expect(tables.usedPages == 3)
  for index in 0..<3 as Range<UInt64> {
    #expect(mapsBlock(base + index * size, pa + index * size))
  }
  #expect(!mapsBlock(base, pa + size))
  #expect(!mapsBlock(base + 3 * size, pa + 3 * size))
  func mapsTagged() -> Bool { tables.mapsDirectMapBlock32MiB(base, physical: pa, tagged: true) }
  #expect(!mapsTagged())

  let words = arena.bindMemory(to: UInt64.self)
  #expect(words[1] == root + 16384 + 3)
  #expect(words[2048] == root + 2 * 16384 + 3)
  #expect(armStageOneDescriptorKind(words[2048], level: 1) == .table)
  #expect(words[4096] == pa | 1 | 0x700 | (UInt64(1) << 53) | (UInt64(1) << 54))
  #expect(armStageOneDescriptorKind(words[4096], level: 2) == .leaf)
  #expect(armStageOneDescriptorKind(words[4096], level: 1) == nil)
  let before = Array(words)
  for (va, frame, bytes) in [
    (base + 16384, pa, size),
    (UInt64(1) << 32, pa, size),
    (base + 4 * size, pa + 16384, size),
    (base + 4 * size, pa, size + 16384),
    (base + 4 * size, pa, 0),
    (base + 4 * size, UInt64(1) << 48, size),
    (base + 4 * size, (UInt64(1) << 48) - size, 2 * size),
    (0xffff_ffff_fe00_0000, pa, 2 * size),
    // The third block of this run is occupied: nothing of it is inserted.
    (base, pa, size),
    (base + 2 * size, pa, 4 * size),
  ] {
    #expect(!insertRun(va, frame, bytes))
  }
  #expect(Array(words) == before)
  #expect(tables.usedPages == 3)

  #expect(armKernelDirectMapBlock32MiB((UInt64(1) << 48) - size) != 0)
  #expect(armKernelDirectMapBlock32MiB(UInt64(1) << 48) == 0)
  #expect(armKernelDirectMapBlock32MiB(size + 16384) == 0)
  #expect(armKernelDirectMapBlock32MiB(0) == 1 | 0x700 | (UInt64(1) << 53) | (UInt64(1) << 54))
}

@Test func directMapRunIsAllOrNothingAcrossTables() {
  let size = armBlock32MiBSize
  let base: UInt64 = 0xffff_8000_0000_0000
  // A run that starts 2 blocks before a 64 GiB boundary needs the level-one
  // table and two level-two tables: three pages beyond the root.
  let start = base + armLevel2TableSpan - 2 * size
  let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 3 * 16384, alignment: 16)
  defer { small.deallocate() }
  guard var short = ArmKernelTranslation(backing: small, physical: 0x80_000) else {
    Issue.record("could not initialize a private root")
    return
  }
  let before = Array(small.bindMemory(to: UInt64.self))
  func insertShort() -> Bool {
    short.insertDirectMap(virtual: start, physical: 1 << 30, byteCount: 4 * size)
  }
  #expect(!insertShort())
  #expect(short.usedPages == 1)
  #expect(Array(small.bindMemory(to: UInt64.self)) == before)

  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { arena.deallocate() }
  guard var tables = ArmKernelTranslation(backing: arena, physical: 0x80_000) else {
    Issue.record("could not initialize a private root")
    return
  }
  func insertTagged() -> Bool {
    tables.insertDirectMap(virtual: start, physical: 1 << 30, byteCount: 4 * size, tagged: true)
  }
  #expect(insertTagged())
  #expect(tables.usedPages == 4)
  for index in 0..<4 as Range<UInt64> {
    let va = start + index * size
    let frame = (1 << 30) + index * size
    func maps(_ tagged: Bool) -> Bool {
      tables.mapsDirectMapBlock32MiB(va, physical: frame, tagged: tagged)
    }
    #expect(maps(true))
    #expect(!maps(false))
  }
  let words = arena.bindMemory(to: UInt64.self)
  #expect(words[2 * 2048 + 2046] & 1 == 1 && words[2 * 2048 + 2047] & 1 == 1)
  #expect(words[3 * 2048] & 1 == 1 && words[3 * 2048 + 1] & 1 == 1 && words[3 * 2048 + 2] == 0)
}

@Test func directMapRejectsTableOverlapAndSplitTranslations() {
  let size = armBlock32MiBSize
  let pa = 8 * size
  let rootInsideBlock = pa + 16384
  let overlapping = UnsafeMutableRawBufferPointer.allocate(byteCount: 3 * 16384, alignment: 16)
  defer { overlapping.deallocate() }
  guard var overlapTables = ArmKernelTranslation(backing: overlapping, physical: rootInsideBlock)
  else {
    Issue.record("could not initialize overlapping private root")
    return
  }
  let before = Array(overlapping.bindMemory(to: UInt64.self))
  func insertOverlap(_ frame: UInt64, _ bytes: UInt64) -> Bool {
    overlapTables.insertDirectMap(
      virtual: 0xffff_8000_0000_0000, physical: frame, byteCount: bytes)
  }
  #expect(!insertOverlap(pa, size))
  #expect(!insertOverlap(pa - size, 3 * size))
  #expect(overlapTables.usedPages == 1)
  #expect(Array(overlapping.bindMemory(to: UInt64.self)) == before)
  // Physical frame zero is an ordinary frame for the direct map.
  #expect(insertOverlap(0, 8 * size))
  func mapsFrameZero() -> Bool {
    overlapTables.mapsDirectMapBlock32MiB(0xffff_8000_0000_0000, physical: 0)
  }
  #expect(mapsFrameZero())

  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { arena.deallocate() }
  guard var smallPages = ArmKernelTranslation(backing: arena, physical: 0x80_000)
  else {
    Issue.record("could not initialize small-page private root")
    return
  }
  func insertSmall() -> Bool {
    smallPages.insert(
      virtual: 0xffff_8000_0000_0000, physical: 0x40_000, write: true, execute: false)
  }
  #expect(insertSmall())
  func mapsSmallAsBlock() -> Bool {
    smallPages.mapsDirectMapBlock32MiB(0xffff_8000_0000_0000, physical: pa)
  }
  #expect(!mapsSmallAsBlock())
  let smallBefore = Array(arena.bindMemory(to: UInt64.self))
  func insertOverSmall() -> Bool {
    smallPages.insertDirectMap(
      virtual: 0xffff_8000_0000_0000, physical: pa, byteCount: size)
  }
  #expect(!insertOverSmall())
  #expect(Array(arena.bindMemory(to: UInt64.self)) == smallBefore)

  let guardedArena = UnsafeMutableRawBufferPointer.allocate(byteCount: 3 * 16384, alignment: 16)
  defer { guardedArena.deallocate() }
  guard var guarded = ArmKernelTranslation(
    backing: guardedArena, physical: 0x80_000, layout: .guarded)
  else {
    Issue.record("could not initialize guarded private root")
    return
  }
  func insertGuarded() -> Bool {
    guarded.insertDirectMap(virtual: 0xffff_8000_0000_0000, physical: pa, byteCount: size)
  }
  #expect(insertGuarded())
  func mapsGuarded() -> Bool {
    guarded.mapsDirectMapBlock32MiB(0xffff_8000_0000_0000, physical: pa)
  }
  #expect(mapsGuarded())
}

/// Building the direct map costs one store per 32 MiB block and one table
/// page per 64 GiB, whatever is already mapped: 1 TiB (32,768 blocks, 16
/// level-two tables) is built in well under a millisecond per gigabyte.
@Test func directMapInsertionScalesWithBlocksInserted() {
  let size = armBlock32MiBSize
  let base: UInt64 = 0xffff_9000_0000_0000
  let tebibyte: UInt64 = 1 << 40
  let pages = 1 + 1 + 16
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: pages * 16384, alignment: 16)
  defer { arena.deallocate() }
  let clock = ContinuousClock()
  var inserted = false
  var used = 0
  var first = false
  var last = false
  let elapsed = clock.measure {
    guard var tables = ArmKernelTranslation(backing: arena, physical: tebibyte) else { return }
    inserted = tables.insertDirectMap(virtual: base, physical: 0, byteCount: tebibyte)
    used = tables.usedPages
    first = tables.mapsDirectMapBlock32MiB(base, physical: 0)
    last = tables.mapsDirectMapBlock32MiB(
      base + tebibyte - size, physical: tebibyte - size)
  }
  #expect(inserted && first && last)
  #expect(used == pages)
  let blocks = Double(tebibyte / size)
  let nanoseconds =
    Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
  print("direct map: \(Int(blocks)) blocks in \(nanoseconds / 1e6) ms, \(nanoseconds / blocks) ns per block")
  // Generous for an unoptimized, shared host; a rescan per block would be
  // orders of magnitude over it.
  #expect(nanoseconds / blocks < 20_000)
}

@Test func transitionRootMapsOnlyPrivilegedIdentityCode() {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { arena.deallocate() }
  guard var transition = ArmTransitionTranslation(backing: arena, physical: 0x4100_0000) else {
    Issue.record("could not initialize a transition root")
    return
  }
  let code: UInt64 = 0x4008_4000
  let inserted = transition.insertIdentityCode(physical: code)
  let mapped = transition.mapsIdentityCode(code)
  let mappedNext = transition.mapsIdentityCode(code + 16384)
  #expect(inserted && mapped && !mappedNext)
  let used = transition.usedPages
  #expect(used == 4)
  let words = arena.bindMemory(to: UInt64.self)
  // Level 3 index of 0x4008_4000 is 0x21; the leaf is the kernel text
  // encoding: AF, inner shareable, privileged read-only, guarded, UXN.
  let leaf = words[3 * 2048 + 0x21]
  #expect(leaf == code | 0x783 | (UInt64(1) << 50) | (UInt64(1) << 54))
  #expect(leaf & (UInt64(1) << 53) == 0 && leaf & 0x40 == 0)
  let before = Array(words)
  for bad in [0 as UInt64, code + 4, UInt64(1) << 48, 0x4100_0000, code] {
    let refused = !transition.insertIdentityCode(physical: bad)
    #expect(refused)
  }
  #expect(Array(words) == before)
  let finished = finishedTransitionRoot(transition)
  #expect(finished == 0x4100_0000)

  let empty = UnsafeMutableRawBufferPointer.allocate(byteCount: 16384, alignment: 16)
  defer { empty.deallocate() }
  guard let unused = ArmTransitionTranslation(backing: empty, physical: 0x4100_0000) else {
    Issue.record("could not initialize an empty transition root")
    return
  }
  // A root that maps no trampoline page cannot be the transition root.
  let unusedFinished = finishedTransitionRoot(unused)
  #expect(unusedFinished == nil)
}

private func finishedTransitionRoot(_ root: consuming ArmTransitionTranslation) -> UInt64? {
  switch root.finish() {
  case .some(let finished): return finished.physical
  case .none: return nil
  }
}

// The architecture's stage-one descriptor fields (Arm ARM D8.3), read back
// from an encoded kernel leaf.
private struct KernelLeafFields {
  let entry: UInt64
  var valid: Bool { entry & 1 != 0 }
  var isPageOrTable: Bool { entry & 3 == 3 }
  var memoryIndex: UInt64 { (entry >> 2) & 7 }
  var userAccessible: Bool { entry & (1 << 6) != 0 }
  var readOnly: Bool { entry & (1 << 7) != 0 }
  var accessFlag: Bool { entry & (1 << 10) != 0 }
  var notGlobal: Bool { entry & (1 << 11) != 0 }
  var guarded: Bool { entry & (1 << 50) != 0 }
  var privilegedExecuteNever: Bool { entry & (1 << 53) != 0 }
  var userExecuteNever: Bool { entry & (1 << 54) != 0 }
  var frame: UInt64 { entry & ((1 << 48) - 1) & ~0x3fff }
}

@Test func kernelLeavesArePrivilegedGlobalAndNeverWritableExecutable() {
  let frame: UInt64 = 0x4000_0000
  for access in [ArmKernelLeafAccess.code, .readOnly, .data] {
    for (entry, page) in [
      (armKernelPage(frame, access: access), true),
      (armKernelBlock32MiB(frame, access: access), false),
    ] {
      let fields = KernelLeafFields(entry: entry)
      #expect(fields.valid && fields.isPageOrTable == page && fields.frame == frame)
      #expect(!fields.userAccessible && fields.userExecuteNever && fields.accessFlag)
      #expect(!fields.notGlobal)
      #expect(fields.memoryIndex == armCacheAttrIndex(.writeBack))
      #expect(fields.readOnly == (access != .data))
      // Executable exactly when it is code, and code is a guarded page.
      #expect(fields.privilegedExecuteNever == (access != .code))
      #expect(fields.guarded == (access == .code))
    }
  }
  // The direct map's block is the writable data block.
  #expect(armKernelBlock32MiB(frame, access: .data) == armKernelDirectMapBlock32MiB(frame))
  // Frame zero is a frame; misaligned and out-of-range frames are refused.
  #expect(armKernelPage(0, access: .data) != 0)
  #expect(armKernelPage(0x4001, access: .data) == 0)
  #expect(armKernelPage(1 << 48, access: .data) == 0)
  #expect(armKernelBlock32MiB(0x4000, access: .data) == 0)
  #expect(armKernelBlock32MiB((1 << 48) - 0x4000, access: .code) == 0)
}

@Test func kernelDevicePagesAreDeviceMemoryAndNeverExecutable() {
  let frame: UInt64 = 0x0800_0000
  for write in [false, true] {
    for layout in [ArmPermissionLayout.direct, .guarded] {
      let fields = KernelLeafFields(
        entry: armKernelDevicePage(frame, write: write, layout: layout))
      #expect(fields.valid && fields.isPageOrTable && fields.frame == frame)
      #expect(fields.memoryIndex == armCacheAttrIndex(.device))
      #expect(!fields.userAccessible && fields.userExecuteNever && !fields.guarded)
      #expect(fields.readOnly == !write && fields.accessFlag && !fields.notGlobal)
    }
    // Direct permissions: PXN denies the kernel's own fetch.
    #expect(KernelLeafFields(entry: armKernelDevicePage(frame, write: write)).privilegedExecuteNever)
  }
  #expect(armKernelDevicePage(0x0800_0001, write: true) == 0)
  #expect(armKernelDevicePage(1 << 48, write: false) == 0)
}

@Test func kernelTranslationBuildsItsLeavesFromTheExportedEncoders() {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16384, alignment: 16)
  defer { arena.deallocate() }
  let base: UInt64 = 0xffff_8000_0000_0000
  guard var tables = ArmKernelTranslation(backing: arena, physical: 0x80_000) else {
    Issue.record("could not initialize a private root")
    return
  }
  let code = tables.insert(virtual: base, physical: 0x40000, write: false, execute: true)
  let data = tables.insert(virtual: base + 16384, physical: 0x44000, write: true, execute: false)
  let registers = tables.insertDevice(virtual: base + 32768, physical: 0x0800_0000, write: true)
  let readOnly = tables.insertReadOnlyDevice(virtual: base + 49152, physical: 0x0801_0000)
  #expect(code && data && registers && readOnly)
  let words = arena.bindMemory(to: UInt64.self)
  #expect(words[6144] == armKernelPage(0x40000, access: .code))
  #expect(words[6145] == armKernelPage(0x44000, access: .data))
  #expect(words[6146] == armKernelDevicePage(0x0800_0000, write: true))
  #expect(words[6147] == armKernelDevicePage(0x0801_0000, write: false))
  // Device registers are not mapped below the kernel half or twice.
  let low = tables.insertDevice(virtual: 1 << 32, physical: 0x0802_0000, write: true)
  let again = tables.insertDevice(virtual: base + 32768, physical: 0x0802_0000, write: true)
  #expect(!low && !again)
}

@Test func tableDescriptorsNameTheirTableAndLeavesNameNone() {
  let table: UInt64 = 0x4123_4000
  let entry = armTableDescriptor(table)
  #expect(entry != 0)
  for level in 0..<3 as Range<UInt8> {
    #expect(armTableDescriptorTarget(entry, level: level) == table)
    // A block at the same level is a leaf, and so is an invalid entry.
    #expect(armTableDescriptorTarget(armKernelBlock32MiB(0, access: .data), level: level) == nil)
    #expect(armTableDescriptorTarget(0, level: level) == nil)
  }
  // At the last level the same low bits are a page.
  #expect(armTableDescriptorTarget(armKernelPage(table, access: .data), level: 3) == nil)
  #expect(armTableDescriptorTarget(armTableDescriptor(0), level: 2) == 0)
  #expect(armTableDescriptor(table + 8) == 0)
  #expect(armTableDescriptor(1 << 48) == 0)
}
