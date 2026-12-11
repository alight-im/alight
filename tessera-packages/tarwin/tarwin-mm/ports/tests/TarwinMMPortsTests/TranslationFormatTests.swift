import KCore
import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
@testable import TarwinMM
import TarwinMMPorts
import Testing

private struct Slot: Hashable {
  let table: UInt64
  let index: Int
}

/// Table pages in a dictionary. Every store is held to the architecture
/// package's own rule for editing a live entry, which the format under test
/// only forwards, and to section 25.2.1's rule that no leaf is writable and
/// executable.
private struct TableMemory<Format: TranslationFormat>: TranslationTableMemory {
  let format: Format
  var tables: [UInt64: [UInt64]] = [:]
  var next: UInt64 = 0x4000_0000
  var broken: Set<Slot> = []
  var unfenced: Set<Slot> = []
  var invalidations = 0
  var violations: [String] = []

  init(format: Format) { self.format = format }

  mutating func allocateTable() -> UInt64? {
    next += UInt64(1) << UInt64(format.pageShift)
    tables[next] = [UInt64](repeating: 0, count: 1 << format.indexBits)
    return next
  }

  mutating func releaseTable(_ physical: UInt64) {
    if tables.removeValue(forKey: physical) == nil { violations.append("released twice") }
  }

  func load(table: UInt64, index: Int) -> UInt64 { tables[table]![index] }

  mutating func store(table: UInt64, index: Int, depth: Int, entry: UInt64) -> Bool {
    let old = tables[table]![index]
    let slot = Slot(table: table, index: index)
    guard let kind = format.kind(entry, depth: depth) else {
      violations.append("reserved encoding stored")
      return false
    }
    if kind == .leaf {
      guard let decoded = format.decode(entry, depth: depth, index: index) else {
        violations.append("leaf stored that does not read back")
        return false
      }
      if decoded.leaf.writable && decoded.leaf.executable {
        violations.append("writable and executable")
      }
    }
    if old != 0 && entry != 0 && old != entry
      && format.replacementNeedsBreak(old: old, new: entry, depth: depth)
    {
      violations.append("valid entry replaced without a break")
    }
    if old != 0 && entry == 0 { broken.insert(slot) }
    if entry != 0 && broken.contains(slot) {
      violations.append("made before the break was invalidated")
    }
    if old == 0 && entry != 0 && format.newEntryNeedsInvalidation { unfenced.insert(slot) }
    tables[table]![index] = entry
    return true
  }

  mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
    invalidations += 1
    broken = []
    unfenced = []
  }
}

private struct Generator {
  var state: UInt64
  mutating func next(_ bound: Int) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((state >> 33) % UInt64(bound))
  }
}

/// A leaf a format wrote must read back as what was asked for, at every
/// size the architecture has and under every cache policy it can express.
private func roundTrips<Format: TranslationFormat>(
  _ format: Format, policies: [MemoryCachePolicy], tagged: Bool
) {
  for depth in 0..<format.levels {
    let extent = UInt64(1) << UInt64(format.pageShift + format.indexBits * depth)
    for policy in policies {
      for (write, execute) in [(false, false), (true, false), (false, true)] {
        let asked = TranslationLeaf(
          physical: 8 * extent, writable: write, executable: execute, cachePolicy: policy,
          tagged: tagged && policy == .writeBack)
        let entry = format.leaf(asked, depth: depth, grouped: false)
        if entry == 0 { continue }
        #expect(format.kind(entry, depth: depth) == .leaf)
        let read = format.decode(entry, depth: depth, index: 0)
        #expect(read?.grouped == false)
        #expect(read?.leaf.physical == asked.physical)
        #expect(read?.leaf.writable == write)
        #expect(read?.leaf.executable == execute)
        #expect(read?.leaf.tagged == asked.tagged)
        // Policies that are one memory type on this architecture read back
        // as one of them; what matters is that it encodes the same.
        if let read {
          #expect(format.leaf(read.leaf, depth: depth, grouped: false) == entry)
        }
      }
    }
    #expect(
      format.leaf(
        TranslationLeaf(physical: 8 * extent, writable: true, executable: true), depth: depth,
        grouped: false) == 0)
    #expect(
      format.leaf(
        TranslationLeaf(physical: 8 * extent + 8, writable: false, executable: false),
        depth: depth, grouped: false) == 0)
  }
  let table = format.table(physical: UInt64(3) << 30)
  #expect(format.tablePhysical(table) == UInt64(3) << 30)
  for depth in 1..<format.levels { #expect(format.kind(table, depth: depth) == .table) }
  #expect(format.kind(0, depth: 0) == .invalid)
}

/// The live table over a real format against a dictionary of pages, through
/// faults, private copies, write revocation, removal and every large-page
/// kind the format has.
private func agreesWithAPageModel<Format: TranslationFormat>(
  _ format: Format, kinds: [(kind: LargePageKind, size: UInt64)], seed: UInt64
) {
  var memory = TableMemory(format: format)
  guard var table = UserPageTable(format: format, memory: &memory) else {
    Issue.record("no root")
    return
  }
  let page = UInt64(1) << UInt64(format.pageShift)
  // One region per kind, each large enough for two of its large pages.
  let regionSpan = UInt64(1) << 31
  let userBase = UInt64(1) << 40
  var model: [UInt64: TranslationLeaf] = [:]
  var random = Generator(state: seed)
  func physical(_ region: Int, _ index: UInt64) -> UInt64 {
    (UInt64(region + 1) << 32) + index * page
  }
  // Each kind really becomes one translation of its size, and comes apart
  // again when one page of it is taken away.
  for (region, (kind, size)) in kinds.enumerated() where size / page <= 4096 {
    let base = userBase + UInt64(region) * regionSpan + regionSpan / 2
    for index in 0..<(size / page) {
      let leaf = TranslationLeaf(
        physical: physical(region, index), writable: true, executable: false)
      let result = table.publish(virtual: base + index * page, leaf: leaf, memory: &memory)
      #expect(result == .done)
    }
    let tablesBefore = table.tablePages
    var result = table.promote(
      LargePagePromotionProof(base: base, kind: kind, size: size), memory: &memory)
    #expect(result == .done)
    #expect(table.tablePages <= tablesBefore)
    let merged = table.lookup(base + size - page, memory: &memory)
    #expect(merged?.size == size)
    #expect(merged?.leaf.physical == physical(region, size / page - 1))
    #expect(merged?.leaf.writable == true)
    result = table.remove(base: base + page, size: page, memory: &memory)
    #expect(result == .done)
    #expect(table.lookup(base, memory: &memory)?.size == page)
    #expect(table.lookup(base + page, memory: &memory) == nil)
    #expect(table.lookup(base + 2 * page, memory: &memory)?.leaf.physical == physical(region, 2))
    result = table.remove(base: base, size: size, memory: &memory)
    #expect(result == .done)
    #expect(memory.violations == [])
  }
  let steps = 1500
  for step in 0..<steps {
    let region = random.next(kinds.count)
    let (kind, size) = kinds[region]
    let pages = size / page
    let base = userBase + UInt64(region) * regionSpan
    // Work near the start of the extent so that large extents stay cheap,
    // except when filling one to merge it.
    let window = pages < 256 ? pages : 256
    switch random.next(8) {
    case 0, 1:
      let first = UInt64(random.next(Int(window)))
      let write = random.next(2) == 0
      for index in first..<Swift.min(window, first + 24) {
        let leaf = TranslationLeaf(
          physical: physical(region, index), writable: write, executable: false)
        let result = table.publish(virtual: base + index * page, leaf: leaf, memory: &memory)
        #expect(result == .done || result == .unchanged)
        model[base + index * page] = leaf
      }
    case 2 where pages <= 4096:
      for index in 0..<pages {
        let leaf = TranslationLeaf(
          physical: physical(region, index), writable: true, executable: false)
        _ = table.publish(virtual: base + index * page, leaf: leaf, memory: &memory)
        model[base + index * page] = leaf
      }
    case 3:
      let result = table.promote(
        LargePagePromotionProof(base: base, kind: kind, size: size), memory: &memory)
      #expect(result == .done || result == .unchanged || result == .invalid)
    case 4:
      let index = UInt64(random.next(Int(window)))
      let leaf = TranslationLeaf(
        physical: (UInt64(0x70) << 32) + UInt64(step) * page, writable: true, executable: false)
      let result = table.publish(virtual: base + index * page, leaf: leaf, memory: &memory)
      #expect(result == .done)
      model[base + index * page] = leaf
    case 5:
      let first = UInt64(random.next(Int(window)))
      let count = 1 + UInt64(random.next(Int(window - first)))
      let result = table.revokeWrite(
        base: base + first * page, size: count * page, memory: &memory)
      #expect(result == .done || result == .unchanged)
      for index in first..<(first + count) { model[base + index * page]?.writable = false }
    case 6:
      let first = UInt64(random.next(Int(window)))
      let count = 1 + UInt64(random.next(Int(window - first)))
      let result = table.remove(base: base + first * page, size: count * page, memory: &memory)
      #expect(result == .done || result == .unchanged)
      for index in first..<(first + count) { model[base + index * page] = nil }
    default:
      let result = table.remove(base: base, size: size, memory: &memory)
      #expect(result == .done || result == .unchanged)
      if pages <= 4096 {
        for index in 0..<pages { model[base + index * page] = nil }
      } else {
        for index in 0..<window { model[base + index * page] = nil }
      }
    }
    #expect(memory.violations == [])
    #expect(memory.broken.isEmpty)
    #expect(memory.unfenced.isEmpty)
    #expect(table.tablePages == memory.tables.count)
    if step % 100 == 0 || step == steps - 1 {
      for check in 0..<kinds.count {
        let checkBase = userBase + UInt64(check) * regionSpan
        let checkPages = kinds[check].size / page
        for index in 0..<(checkPages < 4096 ? checkPages : 256) {
          let virtual = checkBase + index * page
          let found = table.lookup(virtual, memory: &memory)?.leaf
          #expect(found?.physical == model[virtual]?.physical)
          #expect(found?.writable == model[virtual]?.writable)
        }
      }
    }
  }
  let destroyed = table.destroy(memory: &memory)
  #expect(destroyed)
  #expect(memory.tables.isEmpty)
}

@Test func aarch64FormatReadsBackWhatItWrites() {
  let policies: [MemoryCachePolicy] = [.writeBack, .writeCombining, .uncached, .device]
  for layout in [ArmPermissionLayout.direct, .guarded] {
    roundTrips(Aarch64TranslationFormat(layout: layout, tagging: false), policies: policies, tagged: false)
    roundTrips(Aarch64TranslationFormat(layout: layout, tagging: true), policies: policies, tagged: true)
  }
  // No tagged leaf on a machine that has not proved tagging.
  #expect(
    Aarch64TranslationFormat(layout: .direct, tagging: false).leaf(
      TranslationLeaf(physical: 1 << 30, writable: true, executable: false, tagged: true),
      depth: 0, grouped: false) == 0)
}

/// Parity with the architecture package: a page this format encodes is the
/// leaf the package's own address-space builder accepts as that page.
@Test func aarch64FormatWritesTheArchitecturePackagesLeaves() {
  let format = Aarch64TranslationFormat(layout: .direct, tagging: true)
  let physical = UInt64(5) << 30
  for (write, execute) in [(false, false), (true, false), (false, true)] {
    let leaf = TranslationLeaf(physical: physical, writable: write, executable: execute)
    let guardBit: UInt64 = execute ? 1 << 50 : 0
    #expect(
      format.leaf(leaf, depth: 0, grouped: false)
        == armUserPage(physical, write: write, execute: execute, lpa2: false) | guardBit)
    #expect(
      format.leaf(leaf, depth: 1, grouped: false)
        == armUserBlock32MiB(physical, write: write, execute: execute, lpa2: false) | guardBit)
    #expect(
      armStageOneLeafIsTaggedMemory(
        format.leaf(
          TranslationLeaf(physical: physical, writable: write, executable: execute, tagged: true),
          depth: 0, grouped: false)))
  }
  for policy in [MemoryCachePolicy.writeBack, .writeCombining, .uncached, .device] {
    let entry = format.leaf(
      TranslationLeaf(physical: physical, writable: false, executable: false, cachePolicy: policy),
      depth: 0, grouped: false)
    #expect(armUserLeafMatchesCachePolicy(entry, cachePolicy: policy))
  }
}

/// FEAT_LPA2 changes where a descriptor carries the top physical-output
/// bits. The user translation format must therefore be a format-of-regime
/// rather than a 48-bit encoding with the same virtual layout: frames and
/// table pages at or above 2^48 encode and read back exactly in the 52-bit
/// format, while remaining impossible in the 48-bit one.
@Test func aarch64LPA2FormatNames52BitPhysicalOutput() {
  let bits48 = Aarch64TranslationFormat(layout: .direct, tagging: true)
  let bits52 = Aarch64TranslationFormat(
    layout: .direct, tagging: true, descriptorFormat: .bits52)
  let pagePhysical = (UInt64(1) << 50) + 0x4000
  let blockPhysical = (UInt64(1) << 50) + armBlock32MiBSize

  for (write, execute) in [(false, false), (true, false), (false, true)] {
    let page = TranslationLeaf(physical: pagePhysical, writable: write, executable: execute)
    let guardBit: UInt64 = execute ? 1 << 50 : 0
    #expect(bits48.leaf(page, depth: 0, grouped: false) == 0)
    #expect(
      bits52.leaf(page, depth: 0, grouped: false)
        == armUserPage(pagePhysical, write: write, execute: execute, lpa2: true) | guardBit)
    #expect(
      bits52.decode(bits52.leaf(page, depth: 0, grouped: false), depth: 0, index: 0)?.leaf
        .physical == pagePhysical)

    let block = TranslationLeaf(physical: blockPhysical, writable: write, executable: execute)
    #expect(bits48.leaf(block, depth: 1, grouped: false) == 0)
    #expect(
      bits52.leaf(block, depth: 1, grouped: false)
        == armUserBlock32MiB(blockPhysical, write: write, execute: execute, lpa2: true) | guardBit)
    #expect(
      bits52.decode(bits52.leaf(block, depth: 1, grouped: false), depth: 1, index: 0)?.leaf
        .physical == blockPhysical)
  }

  let tagged = TranslationLeaf(
    physical: pagePhysical, writable: true, executable: false, tagged: true)
  #expect(
    armStageOneLeafIsTaggedMemory(bits52.leaf(tagged, depth: 0, grouped: false)))
  #expect(bits52.decode(bits52.leaf(tagged, depth: 0, grouped: false), depth: 0, index: 0)?
    .leaf.tagged == true)

  let tablePhysical = (UInt64(1) << 50) + 0x4000
  #expect(bits48.table(physical: tablePhysical) == 0)
  let table = bits52.table(physical: tablePhysical)
  #expect(table == armTableDescriptor(tablePhysical, format: .bits52))
  #expect(bits52.tablePhysical(table) == tablePhysical)
  for depth in 1..<bits52.levels { #expect(bits52.kind(table, depth: depth) == .table) }

  // The descriptor-format bit is also part of foreign-entry classification:
  // a level-one block is architecturally a leaf only in the LPA2 format.
  #expect(bits48.kind(1, depth: 2) == nil)
  #expect(bits52.kind(1, depth: 2) == .leaf)
}

/// The live table editor sees the same format at both edges: table backing
/// above 2^48 is linked through 52-bit table descriptors and a high user
/// frame publishes, reads back and tears down without a reserved-encoding
/// or break-before-make violation.
@Test func aarch64LPA2PageTableUses52BitTableAndFrameBacking() {
  let format = Aarch64TranslationFormat(
    layout: .direct, tagging: false, descriptorFormat: .bits52)
  var memory = TableMemory(format: format)
  memory.next = UInt64(1) << 50
  guard var table = UserPageTable(format: format, memory: &memory) else {
    Issue.record("no LPA2 root table")
    return
  }
  let virtual = UInt64(1) << 40
  let frame = (UInt64(3) << 50) + 0x4000
  let leaf = TranslationLeaf(physical: frame, writable: true, executable: false)
  #expect(table.publish(virtual: virtual, leaf: leaf, memory: &memory) == .done)
  #expect(table.lookup(virtual, memory: &memory)?.leaf.physical == frame)
  #expect(
    table.remove(
      base: virtual, size: UInt64(1) << UInt64(format.pageShift), memory: &memory) == .done)
  let destroyed = table.destroy(memory: &memory)
  #expect(destroyed)
  #expect(memory.violations == [])
  #expect(memory.tables.isEmpty)
}

@Test func aarch64TableAgreesWithAPageModel() {
  for layout in [ArmPermissionLayout.direct, .guarded] {
    agreesWithAPageModel(
      Aarch64TranslationFormat(layout: layout, tagging: false),
      kinds: [(.aarch64Contiguous2MiB, 2 << 20), (.aarch64Block32MiB, 32 << 20)], seed: 0xA64)
  }
}

@Test func x64FormatReadsBackWhatItWrites() {
  let policies: [MemoryCachePolicy] = [.writeBack, .writeCombining, .uncached, .device]
  roundTrips(X64TranslationFormat(la57: false, paBits: 46, page1GiB: true), policies: policies, tagged: false)
  roundTrips(X64TranslationFormat(la57: true, paBits: 52, page1GiB: false), policies: policies, tagged: false)
  let format = X64TranslationFormat(la57: false, paBits: 40, page1GiB: false)
  // Beyond the machine's physical width, and a size the processor lacks.
  #expect(
    format.leaf(
      TranslationLeaf(physical: 1 << 41, writable: false, executable: false), depth: 0,
      grouped: false) == 0)
  #expect(
    format.leaf(
      TranslationLeaf(physical: 1 << 30, writable: false, executable: false), depth: 2,
      grouped: false) == 0)
  #expect(format.largePage(.x64Page1GiB) == nil)
}

@Test func x64FormatWritesTheArchitecturePackagesLeaves() {
  let format = X64TranslationFormat(la57: false, paBits: 46, page1GiB: true)
  let physical = UInt64(5) << 30
  // Accessed and dirty are the processor's to set; all else is the package's.
  let state: UInt64 = 0x60
  for (write, execute) in [(false, false), (true, false), (false, true)] {
    let leaf = TranslationLeaf(physical: physical, writable: write, executable: execute)
    #expect(
      format.leaf(leaf, depth: 0, grouped: false) & ~state
        == x64UserPage(physical, paBits: 46, write: write, execute: execute))
    #expect(
      format.leaf(leaf, depth: 1, grouped: false) & ~state
        == x64UserLargePage(physical, paBits: 46, write: write, execute: execute, level: .page2MiB))
    #expect(
      format.leaf(leaf, depth: 2, grouped: false) & ~state
        == x64UserLargePage(physical, paBits: 46, write: write, execute: execute, level: .page1GiB))
    // Never the shadow-stack encoding: dirty without write.
    #expect(format.leaf(leaf, depth: 0, grouped: false) & 0x42 != 0x40)
  }
  for policy in [MemoryCachePolicy.writeBack, .writeCombining, .uncached, .device] {
    let entry = format.leaf(
      TranslationLeaf(physical: physical, writable: false, executable: false, cachePolicy: policy),
      depth: 0, grouped: false)
    #expect(x64UserLeafMatchesCachePolicy(entry, cachePolicy: policy))
  }
}

@Test func x64TableAgreesWithAPageModel() {
  agreesWithAPageModel(
    X64TranslationFormat(la57: false, paBits: 46, page1GiB: true),
    kinds: [(.x64Page2MiB, 2 << 20), (.x64Page1GiB, 1 << 30)], seed: 0x64)
  agreesWithAPageModel(
    X64TranslationFormat(la57: true, paBits: 52, page1GiB: false),
    kinds: [(.x64Page2MiB, 2 << 20)], seed: 0x57)
}

@Test func rv64FormatReadsBackWhatItWrites() {
  let policies: [MemoryCachePolicy] = [.writeBack, .writeCombining, .uncached, .device]
  roundTrips(
    Rv64TranslationFormat(sv57: false, svvptc: true, svnapot: true, svpbmt: true),
    policies: policies, tagged: false)
  roundTrips(
    Rv64TranslationFormat(sv57: true, svvptc: false, svnapot: false, svpbmt: false),
    policies: policies, tagged: false)
  // Without the override extension the bits it would use stay clear.
  let plain = Rv64TranslationFormat(sv57: false, svvptc: true, svnapot: false, svpbmt: false)
  let device = plain.leaf(
    TranslationLeaf(physical: 1 << 30, writable: true, executable: false, cachePolicy: .device),
    depth: 0, grouped: false)
  #expect(device != 0)
  #expect(rvUserLeafMatchesCachePolicy(device, cachePolicy: .writeBack))
  #expect(plain.largePage(.rv64Napot64KiB) == nil)
}

@Test func rv64FormatWritesTheArchitecturePackagesLeaves() {
  let format = Rv64TranslationFormat(sv57: false, svvptc: true, svnapot: true, svpbmt: true)
  let physical = UInt64(5) << 30
  let state: UInt64 = 0xc0
  for (write, execute) in [(false, false), (true, false), (false, true)] {
    let leaf = TranslationLeaf(physical: physical, writable: write, executable: execute)
    #expect(
      format.leaf(leaf, depth: 0, grouped: false) & ~state
        == rvUserPage(physical, write: write, execute: execute))
    #expect(
      format.leaf(leaf, depth: 1, grouped: false) & ~state
        == rvUserLargePage(physical, write: write, execute: execute, level: .page2MiB))
    // Every entry of a 64 KiB run is the run's one entry, and each reads
    // back as its own page.
    for index in [0, 5, 15] {
      var piece = leaf
      piece.physical += UInt64(index) * 4096
      let entry = format.leaf(piece, depth: 0, grouped: true)
      #expect(entry & ~state == rvUserNapot64KiBPage(physical, write: write, execute: execute))
      let read = format.decode(entry, depth: 0, index: 32 + index)
      #expect(read?.grouped == true)
      #expect(read?.leaf.physical == piece.physical)
    }
    // A hart that does not update accessed and dirty itself must not fault
    // on a leaf the fault handler has just published.
    let published = format.leaf(leaf, depth: 0, grouped: false)
    #expect(published & 0x40 != 0)
    #expect((published & 0x80 != 0) == write)
  }
}

@Test func rv64TableAgreesWithAPageModel() {
  agreesWithAPageModel(
    Rv64TranslationFormat(sv57: false, svvptc: true, svnapot: true, svpbmt: true),
    kinds: [(.rv64Napot64KiB, 64 << 10), (.rv64Page2MiB, 2 << 20), (.rv64Page1GiB, 1 << 30)],
    seed: 0x48)
  // No Svvptc: every new entry is fenced; no Svnapot: no 64 KiB runs.
  agreesWithAPageModel(
    Rv64TranslationFormat(sv57: true, svvptc: false, svnapot: false, svpbmt: false),
    kinds: [(.rv64Page2MiB, 2 << 20)], seed: 0x57)
}

@Test func x64DirtyTrackedLeavesRecordAndRearmWriteEvidence() {
  let format = X64TranslationFormat(la57: false, paBits: 46, page1GiB: true, dirtyTracking: true)
  let physical = UInt64(7) << 30
  for depth in 0...2 {
    let entry = format.leaf(
      TranslationLeaf(physical: physical, writable: true, executable: false),
      depth: depth, grouped: false)
    #expect(entry != 0)
    #expect(entry & X64TranslationEvidence.accessedBit != 0)
    #expect(entry & X64TranslationEvidence.dirtyBit == 0)
    #expect(entry & 0x800 != 0)
    #expect(format.decode(entry, depth: depth, index: 0)?.leaf.dirtyState == .clean)
    #expect(
      format.accessDirtyFaultTransition(
        entry, depth: depth, access: .write, cause: .permission) == 0)

    let dirty = x64DirtyAfterWriteEntry(entry, level: UInt8(depth), la57: false, paBits: 46)
    #expect(format.decode(dirty, depth: depth, index: 0)?.leaf.dirtyState == .dirty)
    let rearmed = format.clearingLeafDirty(dirty, depth: depth)
    #expect(rearmed == entry)
    #expect(format.decode(rearmed, depth: depth, index: 0)?.leaf.dirtyState == .clean)
  }

  let device = format.leaf(
    TranslationLeaf(
      physical: physical, writable: true, executable: false, cachePolicy: .device),
    depth: 0, grouped: false)
  #expect(format.decode(device, depth: 0, index: 0)?.leaf.dirtyState == .untracked)
  let executable = format.leaf(
    TranslationLeaf(physical: physical, writable: false, executable: true),
    depth: 0, grouped: false)
  #expect(format.decode(executable, depth: 0, index: 0)?.leaf.dirtyState == .untracked)
}

@Test func rv64DirtyTrackedLeavesUseTheArchitecturalFaultTransition() {
  let format = Rv64TranslationFormat(
    sv57: false, svvptc: true, svnapot: true, svpbmt: true, dirtyTracking: true)
  let physical = UInt64(7) << 30
  for depth in 0...2 {
    let entry = format.leaf(
      TranslationLeaf(physical: physical, writable: true, executable: false),
      depth: depth, grouped: false)
    #expect(entry != 0)
    #expect(entry & RvPageTableAccessDirty.accessed != 0)
    #expect(entry & RvPageTableAccessDirty.dirty == 0)
    #expect(entry & RvPageTableAccessDirty.dirtyTracked != 0)
    #expect(format.decode(entry, depth: depth, index: 0)?.leaf.dirtyState == .clean)

    #expect(
      format.accessDirtyFaultTransition(
        entry, depth: depth, access: .write, cause: .permission) == 0)
    let dirty = format.accessDirtyFaultTransition(
      entry, depth: depth, access: .write, cause: .translation)
    #expect(dirty != 0)
    #expect(dirty & RvPageTableAccessDirty.dirty != 0)
    #expect(format.decode(dirty, depth: depth, index: 0)?.leaf.dirtyState == .dirty)
    let rearmed = format.clearingLeafDirty(dirty, depth: depth)
    #expect(rearmed == entry)
  }

  let executable = format.leaf(
    TranslationLeaf(physical: physical, writable: false, executable: true),
    depth: 0, grouped: false)
  #expect(format.decode(executable, depth: 0, index: 0)?.leaf.dirtyState == .untracked)
}

@Test func aarch64DirtyTrackedLeavesUseTheDirectPermissionFaultTransition() {
  let format = Aarch64TranslationFormat(
    layout: .direct, tagging: true, dirtyTracking: true)
  #expect(format.dirtyTracking)
  let physical = UInt64(7) << 30
  for depth in 0...1 {
    let entry = format.leaf(
      TranslationLeaf(physical: physical, writable: true, executable: false),
      depth: depth, grouped: false)
    #expect(entry != 0)
    #expect(format.decode(entry, depth: depth, index: 0)?.leaf.writable == true)
    #expect(format.decode(entry, depth: depth, index: 0)?.leaf.dirtyState == .clean)

    #expect(
      format.accessDirtyFaultTransition(
        entry, depth: depth, access: .write, cause: .translation) == 0)
    let dirty = format.accessDirtyFaultTransition(
      entry, depth: depth, access: .write, cause: .permission)
    #expect(dirty != 0)
    #expect(format.decode(dirty, depth: depth, index: 0)?.leaf.dirtyState == .dirty)
    let rearmed = format.clearingLeafDirty(dirty, depth: depth)
    #expect(rearmed == entry)

    // After an aging scan clears the access flag, a write's first
    // translation-class accounting fault restores only that flag. Because
    // the clean DBM form is architecturally AP-read-only, the resumed write
    // then takes the separate permission fault whose transition is dirty.
    let aged = format.clearingLeafAccess(entry, depth: depth)
    #expect(aged != entry)
    let accessRestored = format.accessDirtyFaultTransition(
      aged, depth: depth, access: .write, cause: .translation)
    #expect(accessRestored == entry)
    #expect(
      format.accessDirtyFaultTransition(
        aged, depth: depth, access: .execute, cause: .translation) == 0)
  }

  let tagged = format.leaf(
    TranslationLeaf(physical: physical, writable: true, executable: false, tagged: true),
    depth: 0, grouped: false)
  #expect(format.decode(tagged, depth: 0, index: 0)?.leaf.dirtyState == .clean)

  let indirect = Aarch64TranslationFormat(
    layout: .guarded, tagging: false, dirtyTracking: true)
  #expect(!indirect.dirtyTracking)
  let untracked = indirect.leaf(
    TranslationLeaf(physical: physical, writable: true, executable: false),
    depth: 0, grouped: false)
  #expect(indirect.decode(untracked, depth: 0, index: 0)?.leaf.dirtyState == .untracked)
}

private func leafSlot<Format: TranslationFormat>(
  table: borrowing UserPageTable<Format>, memory: borrowing TableMemory<Format>, address: UInt64
) -> Slot? {
  var physical = table.root
  var depth = table.format.levels - 1
  while true {
    let shift = table.format.pageShift + table.format.indexBits * depth
    let index = Int((address >> UInt64(shift)) & UInt64((1 << table.format.indexBits) - 1))
    guard let entries = memory.tables[physical] else { return nil }
    let entry = entries[index]
    guard table.format.kind(entry, depth: depth) == .table, depth > 0 else {
      return Slot(table: physical, index: index)
    }
    physical = table.format.tablePhysical(entry)
    depth -= 1
  }
}

@Test func dirtyEvidenceScansConsumeBeforeRearmingAndRefuseLoss() {
  let format = X64TranslationFormat(la57: false, paBits: 46, page1GiB: false, dirtyTracking: true)
  var memory = TableMemory(format: format)
  guard var table = UserPageTable(format: format, memory: &memory) else {
    Issue.record("no dirty-scan root")
    return
  }
  let virtual = UInt64(1) << 40
  let physical = UInt64(9) << 30
  #expect(
    table.publish(
      virtual: virtual,
      leaf: TranslationLeaf(physical: physical, writable: true, executable: false),
      memory: &memory) == .done)
  guard let slot = leafSlot(table: table, memory: memory, address: virtual) else {
    Issue.record("no dirty-scan leaf slot")
    return
  }
  let clean = memory.tables[slot.table]![slot.index]
  #expect(format.decode(clean, depth: 0, index: slot.index)?.leaf.dirtyState == .clean)
  let dirty = x64DirtyAfterWriteEntry(clean, level: 0, la57: false, paBits: 46)
  memory.tables[slot.table]![slot.index] = dirty

  var evidence: [(virtual: UInt64, physical: UInt64, size: UInt64, dirty: Bool)] = []
  #expect(
    table.collectAccessAndDirtyEvidence(memory: &memory) { virtual, physical, size, _, dirty in
      evidence.append((virtual, physical, size, dirty))
      return true
    } == .done)
  #expect(evidence.count == 1)
  #expect(evidence.first?.virtual == virtual)
  #expect(evidence.first?.physical == physical)
  #expect(evidence.first?.size == UInt64(1) << 12)
  #expect(evidence.first?.dirty == true)
  #expect(memory.tables[slot.table]![slot.index] == format.clearingLeafAccess(clean, depth: 0))

  memory.tables[slot.table]![slot.index] = dirty
  #expect(
    table.collectAccessAndDirtyEvidence(memory: &memory) { _, _, _, _, _ in false } == .refused)
  #expect(memory.tables[slot.table]![slot.index] == dirty)

  var consumed: [(virtual: UInt64, physical: UInt64, size: UInt64)] = []
  #expect(
    table.consumeDirtyEvidence(
      base: virtual, size: UInt64(1) << 12, memory: &memory
    ) { virtual, physical, size in
      consumed.append((virtual, physical, size))
      return true
    } == .done)
  #expect(consumed.count == 1)
  #expect(consumed.first?.virtual == virtual)
  #expect(memory.tables[slot.table]![slot.index] == clean)

  // The table editor itself fails closed rather than discarding live write
  // evidence in either write revocation or removal.
  memory.tables[slot.table]![slot.index] = dirty
  #expect(
    table.revokeWrite(base: virtual, size: UInt64(1) << 12, memory: &memory) == .refused)
  #expect(
    table.consumeDirtyEvidence(
      base: virtual, size: UInt64(1) << 12, memory: &memory
    ) { _, _, _ in true } == .done)
  #expect(
    table.revokeWrite(base: virtual, size: UInt64(1) << 12, memory: &memory) == .done)
  #expect(memory.tables[slot.table]![slot.index] != 0)

  let destroyed = table.destroy(memory: &memory)
  #expect(destroyed)
  #expect(memory.violations == [])
}

@Test func rv64EvidenceScansRearmDirtyBeforeAgingAccess() {
  let format = Rv64TranslationFormat(
    sv57: false, svvptc: true, svnapot: false, svpbmt: true, dirtyTracking: true)
  var memory = TableMemory(format: format)
  guard var table = UserPageTable(format: format, memory: &memory) else {
    Issue.record("no rv64 dirty-scan root")
    return
  }
  let virtual = UInt64(1) << 40
  let physical = UInt64(5) << 30
  #expect(
    table.publish(
      virtual: virtual,
      leaf: TranslationLeaf(physical: physical, writable: true, executable: false),
      memory: &memory) == .done)
  guard let slot = leafSlot(table: table, memory: memory, address: virtual) else {
    Issue.record("no rv64 dirty-scan leaf slot")
    return
  }
  let clean = memory.tables[slot.table]![slot.index]
  let dirty = rvDirtyAfterWriteEntry(clean, level: 0, sv57: false)
  #expect(dirty != 0)
  memory.tables[slot.table]![slot.index] = dirty

  var sawDirty = false
  #expect(
    table.collectAccessAndDirtyEvidence(memory: &memory) { _, _, _, _, dirty in
      sawDirty = dirty
      return true
    } == .done)
  #expect(sawDirty)
  let rearmedAndAged = memory.tables[slot.table]![slot.index]
  #expect(rearmedAndAged & RvPageTableAccessDirty.accessed == 0)
  #expect(rearmedAndAged & RvPageTableAccessDirty.dirty == 0)
  #expect(rearmedAndAged & RvPageTableAccessDirty.dirtyTracked != 0)

  // The scan leaves the architectural Svade state machine armed: a read
  // restores only access evidence, while a write is both access and write
  // evidence in one accounting transition.
  let afterRead = format.accessDirtyFaultTransition(
    rearmedAndAged, depth: 0, access: .read, cause: .translation)
  #expect(afterRead == clean)
  let afterWrite = format.accessDirtyFaultTransition(
    rearmedAndAged, depth: 0, access: .write, cause: .translation)
  #expect(afterWrite == dirty)

  let destroyed = table.destroy(memory: &memory)
  #expect(destroyed)
  #expect(memory.violations == [])
}

@Test func softwareDirtyFaultTransitionsUpdateLiveLeaves() {
  let format = Rv64TranslationFormat(
    sv57: false, svvptc: true, svnapot: false, svpbmt: false, dirtyTracking: true)
  var memory = TableMemory(format: format)
  guard var table = UserPageTable(format: format, memory: &memory) else {
    Issue.record("no accounting-fault root")
    return
  }
  let virtual = UInt64(1) << 40
  let physical = UInt64(9) << 30
  #expect(
    table.publish(
      virtual: virtual,
      leaf: TranslationLeaf(physical: physical, writable: true, executable: false),
      memory: &memory) == .done)
  guard let slot = leafSlot(table: table, memory: memory, address: virtual) else {
    Issue.record("no accounting-fault leaf slot")
    return
  }
  #expect(
    table.consumeAccessDirtyFault(
      virtual: virtual, access: .read, cause: .translation, memory: &memory) == .unchanged)
  #expect(
    table.consumeAccessDirtyFault(
      virtual: virtual, access: .write, cause: .translation, memory: &memory) == .done)
  let entry = memory.tables[slot.table]![slot.index]
  #expect(format.decode(entry, depth: 0, index: slot.index)?.leaf.dirtyState == .dirty)
  #expect(memory.violations == [])
  let destroyed = table.destroy(memory: &memory)
  #expect(destroyed)
}
