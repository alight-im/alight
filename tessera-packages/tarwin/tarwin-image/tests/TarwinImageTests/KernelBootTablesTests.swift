import Testing

@testable import TarwinImage

/// A table encoding with the structure every supported ISA shares: bit 0
/// valid, bit 1 table, protection in bits 2...3, address above the granule.
private struct TestEncoding: KernelTableEncoding {
  let format: KernelTableFormat
  func table(_ physical: UInt64) -> UInt64 { physical | 3 }
  func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64 {
    physical | 1 | UInt64(protection.rawValue) << 2
  }
  func child(_ entry: UInt64, level: Int) -> UInt64? {
    entry & 2 != 0 ? entry & ~(format.pageBytes - 1) : nil
  }
  func protection(_ entry: UInt64) -> KernelImageProtection? {
    KernelImageProtection(rawValue: UInt8(entry >> 2 & 3))
  }
  func physical(_ entry: UInt64, level: Int, virtual: UInt64) -> UInt64 {
    (entry & ~(format.pageBytes - 1)) + (virtual & (format.span(level) - 1))
  }
}

/// An encoding that refuses large leaves intersecting one physical range,
/// as a supervisor shadow-stack encoding does for memory that must carry a
/// page-granular leaf.
private struct LargeLeafRefusingEncoding: KernelTableEncoding {
  let format: KernelTableFormat
  let refused: Range<UInt64>
  func table(_ physical: UInt64) -> UInt64 { physical | 3 }
  func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64 {
    if level > 0 {
      let end = physical + format.span(level)
      if physical < refused.upperBound && refused.lowerBound < end { return 0 }
    }
    return physical | 1 | UInt64(protection.rawValue) << 2
  }
  func child(_ entry: UInt64, level: Int) -> UInt64? {
    entry & 2 != 0 ? entry & ~(format.pageBytes - 1) : nil
  }
}

private func format(_ architecture: KernelImageArchitecture) -> KernelTableFormat {
  architecture == .aarch64
    ? KernelTableFormat(pageShift: 14, indexBits: 11, levels: 4, largestLeafLevel: 1, rootIndexBits: 1)!
    : KernelTableFormat(pageShift: 12, indexBits: 9, levels: 4, largestLeafLevel: 2)!
}

private func withTables<R>(
  _ architecture: KernelImageArchitecture, pages: Int,
  _ body: (inout KernelBootTables<TestEncoding>) -> R
) -> R {
  let encoding = TestEncoding(format: format(architecture))
  let bytes = pages * Int(encoding.format.pageBytes)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  defer { storage.deallocate() }
  // Dirty storage: the builder owns zeroing.
  storage.initializeMemory(as: UInt8.self, repeating: 0xa5)
  var tables = KernelBootTables(encoding: encoding, storage: storage, physical: 0x4000_0000)!
  return body(&tables)
}

private func image(_ architecture: KernelImageArchitecture, position: UInt64) -> KernelImageMap {
  let page = architecture.pageBytes
  let extents = KernelImageExtents(
    architecture: architecture, codeStart: page, codeEnd: 40 * page, readOnlyEnd: 55 * page,
    relocatedEnd: 58 * page, imageEnd: 90 * page)!
  return KernelImageMap(
    extents: extents, virtualBase: kernelImagePosition(architecture, index: position)!,
    physicalBase: 0x8020_0000 + 3 * page)!
}

private let architectures: [KernelImageArchitecture] = [.aarch64, .x64, .rv64]

@Suite struct KernelBootTablesTests {
  @Test func everyImagePageTranslatesToItsPlacementWithItsProtection() {
    for architecture in architectures {
      let map = image(architecture, position: 77_123)
      withTables(architecture, pages: 16) { tables in
        let root = tables.allocateTable()!
        do { let checked = tables.mapImage(root: root, map, identity: false); #expect(checked) }
        let page = architecture.pageBytes
        var rva: UInt64 = 0
        while rva < map.extents.imageEnd + page {
          let virtual = map.virtualBase + rva
          let found = tables.walk(root: root, virtual: virtual)
          if let expected = map.protection(at: virtual) {
            #expect(found != nil)
            if let found {
              do { let checked = tables.encoding.protection(found.entry) == expected; #expect(checked) }
              do { let checked = tables.encoding.physical(found.entry, level: found.level, virtual: virtual)
                  == map.physical(for: virtual); #expect(checked) }
            }
          } else {
            // The header page and everything past the image stay unmapped.
            #expect(found == nil)
          }
          rva += page
        }
      }
    }
  }

  @Test func anImageWithoutAClassOfDataMapsTheRest() {
    for architecture in architectures {
      let page = architecture.pageBytes
      // No read-only and no relocated read-only data: code, then data.
      let extents = KernelImageExtents(
        architecture: architecture, codeStart: page, codeEnd: 9 * page, readOnlyEnd: 9 * page,
        relocatedEnd: 9 * page, imageEnd: 20 * page)!
      let map = KernelImageMap(
        extents: extents, virtualBase: kernelImagePosition(architecture, index: 5)!,
        physicalBase: 0x8020_0000)!
      withTables(architecture, pages: 16) { tables in
        let root = tables.allocateTable()!
        do { let checked = tables.mapImage(root: root, map, identity: false); #expect(checked) }
        var rva = page
        while rva < extents.imageEnd {
          let virtual = map.virtualBase + rva
          let found = tables.walk(root: root, virtual: virtual)
          #expect(found != nil)
          if let found {
            do { let checked = tables.encoding.protection(found.entry) == map.protection(at: virtual); #expect(checked) }
          }
          rva += page
        }
      }
    }
  }

  @Test func nothingMappedIsBothWritableAndExecutable() {
    for architecture in architectures {
      let map = image(architecture, position: 5)
      for i in 0..<KernelImageMap.mappingCount {
        let segment = map.mapping(i)!
        #expect(!(segment.protection.writable && segment.protection.executable))
      }
    }
  }

  @Test func transitionWindowMapsTheImageAtItsPhysicalAddressAndCanBeDropped() {
    for architecture in architectures {
      let map = image(architecture, position: 9)
      withTables(architecture, pages: 24) { tables in
        let root = tables.allocateTable()!
        do { let checked = tables.mapImage(root: root, map, identity: false); #expect(checked) }
        do { let checked = tables.mapImage(root: root, map, identity: true); #expect(checked) }
        let code = map.mapping(0)!
        let low = tables.walk(root: root, virtual: code.physicalAddress)
        do { let checked = low.map { tables.encoding.protection($0.entry) } == .code; #expect(checked) }
        do { let checked = tables.clearRoot(root, covering: map.physicalBase, bytes: map.extents.imageEnd); #expect(checked) }
        do { let checked = tables.walk(root: root, virtual: code.physicalAddress) == nil; #expect(checked) }
        do { let checked = tables.walk(root: root, virtual: code.virtualAddress) != nil; #expect(checked) }
      }
    }
  }

  @Test func anAdoptedPoolContinuesTheSameTablesThroughAnotherAddress() {
    for architecture in architectures {
      let map = image(architecture, position: 31)
      let encoding = TestEncoding(format: format(architecture))
      let bytes = 24 * Int(encoding.format.pageBytes)
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
      defer { storage.deallocate() }
      var first = KernelBootTables(encoding: encoding, storage: storage, physical: 0x4000_0000)!
      let root = first.allocateTable()!
      do { let ok = first.mapImage(root: root, map, identity: false); #expect(ok) }
      let used = first.usedPages
      // The same pool seen through a second mapping of its memory.
      let alias = UnsafeMutableRawBufferPointer(start: storage.baseAddress, count: bytes)
      var second = KernelBootTables(
        encoding: encoding, adopting: alias, physical: 0x4000_0000, usedPages: used)!
      let code = map.mapping(0)!
      #expect(second.walk(root: root, virtual: code.virtualAddress) != nil)
      let direct = kernelStartupWindow(.directMap).lowerBound
      do {
        let ok = second.map(
          root: root, virtual: direct, physical: 0, bytes: encoding.format.span(1),
          protection: .data)
        #expect(ok)
      }
      #expect(second.usedPages > used)
      #expect(second.walk(root: root, virtual: code.virtualAddress) != nil)
      // More live tables than the pool holds is not a pool.
      if KernelBootTables(
        encoding: encoding, adopting: alias, physical: 0x4000_0000, usedPages: 25) != nil
      {
        Issue.record("adopted an impossible pool")
      }
    }
  }

  @Test func alignedRangesUseLargeLeavesAndEdgesUsePages() {
    for architecture in architectures {
      withTables(architecture, pages: 16) { tables in
        let f = tables.encoding.format
        let root = tables.allocateTable()!
        let window = kernelStartupWindow(.directMap)
        let base = window.lowerBound
        // One page short of a block, then exactly two blocks.
        let block = f.span(1)
        do { let checked = tables.map(
            root: root, virtual: base + f.pageBytes, physical: block + f.pageBytes,
            bytes: 3 * block - f.pageBytes, protection: .data); #expect(checked) }
        do { let checked = tables.walk(root: root, virtual: base) == nil; #expect(checked) }
        do { let checked = tables.walk(root: root, virtual: base + f.pageBytes)?.level == 0; #expect(checked) }
        do { let checked = tables.walk(root: root, virtual: base + block)?.level == 1; #expect(checked) }
        let last = tables.walk(root: root, virtual: base + 3 * block - 1)!
        do { let checked = tables.encoding.physical(last.entry, level: last.level, virtual: base + 3 * block - 1)
            == 4 * block - 1; #expect(checked) }
        do { let checked = tables.walk(root: root, virtual: base + 3 * block) == nil; #expect(checked) }
      }
    }
  }

  @Test func aRefusedLargeLeafFallsBackToPageLeaves() {
    let architecture = KernelImageArchitecture.x64
    let f = format(architecture)
    let block = f.span(1)
    let virtual = UInt64(1) << 30
    let physical = UInt64(1) << 30
    let encoding = LargeLeafRefusingEncoding(
      format: f, refused: (physical + block / 2)..<(physical + block / 2 + f.pageBytes))
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: 10 * Int(f.pageBytes), alignment: Int(f.pageBytes))
    defer { storage.deallocate() }
    var tables = KernelBootTables(encoding: encoding, storage: storage, physical: 0x4000_0000)!
    let root = tables.allocateTable()!
    do {
      let checked = tables.map(
        root: root, virtual: virtual, physical: physical, bytes: 4 * block, protection: .data)
      #expect(checked)
    }
    // The first block intersects the refused page, so it is page encoded;
    // the next block is not and keeps its large leaf.
    do {
      let checked = tables.walk(root: root, virtual: virtual + block / 2)?.level == 0
      #expect(checked)
    }
    do {
      let checked = tables.walk(root: root, virtual: virtual + 2 * block)?.level == 1
      #expect(checked)
    }
  }

  @Test func refusesRemappingMisalignmentAndPoolExhaustion() {
    withTables(.x64, pages: 6) { tables in
      let root = tables.allocateTable()!
      let base = kernelImagePosition(.x64, index: 1)!
      do { let checked = tables.map(root: root, virtual: base, physical: 0x10_0000, bytes: 8192, protection: .data); #expect(checked) }
      // An occupied slot is never replaced.
      do { let checked = !tables.map(root: root, virtual: base + 4096, physical: 0x20_0000, bytes: 4096, protection: .code); #expect(checked) }
      do { let checked = tables.walk(root: root, virtual: base + 4096).map { tables.encoding.protection($0.entry) } == .data; #expect(checked) }
      do { let checked = !tables.map(root: root, virtual: base + 1, physical: 0x30_0000, bytes: 4096, protection: .data); #expect(checked) }
      do { let checked = !tables.map(root: root, virtual: base + 0x10000, physical: 0x30_0000, bytes: 0, protection: .data); #expect(checked) }
      do { let checked = !tables.map(root: root, virtual: UInt64.max - 4095, physical: 0x30_0000, bytes: 8192, protection: .data); #expect(checked) }
      // Each distant mapping needs fresh tables until the pool is gone.
      var mapped = 0
      for i in 2..<40 {
        let far = kernelStartupWindow(.directMap).lowerBound + UInt64(i) << 39
        if tables.map(root: root, virtual: far, physical: 0x40_0000, bytes: 4096, protection: .data) {
          mapped += 1
        }
      }
      #expect(mapped < 38)
      do { let checked = tables.allocateTable() == nil; #expect(checked) }
    }
  }

  @Test func placementAdmissionRequiresAppliedRelocationsAndTheRunningAddress() {
    for architecture in architectures {
      let map = image(architecture, position: 200_000)
      let e = map.extents
      let v = map.virtualBase
      let bounds = (
        codeStart: v + e.codeStart, codeEnd: v + e.codeEnd, readOnlyEnd: v + e.readOnlyEnd,
        relocatedEnd: v + e.relocatedEnd, imageEnd: v + e.imageEnd
      )
      let running = map.physicalBase + e.codeStart
      #expect(
        admitKernelPlacement(
          architecture, virtualBase: v, physicalBase: map.physicalBase,
          runningCodeStart: running, boundaries: bounds) == map)
      // Not executing where the handoff says the image was placed.
      #expect(
        admitKernelPlacement(
          architecture, virtualBase: v, physicalBase: map.physicalBase,
          runningCodeStart: running + architecture.pageBytes, boundaries: bounds) == nil)
      // Relocations never applied: the slots still hold link-time offsets.
      #expect(
        admitKernelPlacement(
          architecture, virtualBase: v, physicalBase: map.physicalBase, runningCodeStart: running,
          boundaries: (e.codeStart, e.codeEnd, e.readOnlyEnd, e.relocatedEnd, e.imageEnd)) == nil)
      // A base that is not one of the kernel's positions.
      let off = v + architecture.pageBytes
      #expect(
        admitKernelPlacement(
          architecture, virtualBase: off, physicalBase: map.physicalBase, runningCodeStart: running,
          boundaries: (
            off + e.codeStart, off + e.codeEnd, off + e.readOnlyEnd, off + e.relocatedEnd,
            off + e.imageEnd
          )) == nil)
      // Relocated for a different position than the one handed off.
      let other = kernelImagePosition(architecture, index: 3)!
      #expect(
        admitKernelPlacement(
          architecture, virtualBase: other, physicalBase: map.physicalBase,
          runningCodeStart: running, boundaries: bounds) == nil)
    }
  }

  @Test func benchmarkMappingAGibibyteImageAndDirectMap() {
    let clock = ContinuousClock()
    for architecture in architectures {
      let page = architecture.pageBytes
      let quarter = kernelImageByteLimit / 4
      let extents = KernelImageExtents(
        architecture: architecture, codeStart: page, codeEnd: quarter, readOnlyEnd: 2 * quarter,
        relocatedEnd: 3 * quarter, imageEnd: kernelImageByteLimit)!
      let map = KernelImageMap(
        extents: extents, virtualBase: kernelImagePosition(architecture, index: 1)!,
        physicalBase: 1 << 32)!
      withTables(architecture, pages: 2048) { tables in
        let root = tables.allocateTable()!
        let direct = kernelStartupWindow(.directMap).lowerBound
        let elapsed = clock.measure {
          do { let checked = tables.mapImage(root: root, map, identity: false); #expect(checked) }
          do { let checked = tables.map(root: root, virtual: direct, physical: 0, bytes: 1 << 40, protection: .data); #expect(checked) }
        }
        print("KernelBootTables \(architecture): 1 GiB image + 1 TiB direct map in \(elapsed), \(tables.usedPages) table pages")
      }
    }
  }

  // Frames beyond the pool (the memory stage's supply of table pages).

  @Test func mappingsContinueInSuppliedFramesOnceThePoolIsUsedUp() {
    for architecture in architectures {
      withFrames(architecture, frames: 64) { supply in
        withTables(architecture, pages: 2) { tables in
          let page = architecture.pageBytes
          let root = tables.allocateTable()!
          do { let named = tables.reachFrames(directMapBase: supply.directBase, physicalBytes: supply.physicalEnd); #expect(named) }
          // Pages far apart, so each needs table pages of its own.
          let stride = tables.encoding.format.span(tables.encoding.format.levels - 2)
          let base = kernelStartupWindow(.kernelStacks).lowerBound
          var taken = 0
          for index in 0..<8 {
            let mapped = tables.map(
              root: root, virtual: base + UInt64(index) * stride, physical: (1 << 32) + UInt64(index) * page,
              bytes: page, protection: .data,
              tableFrame: {
                taken += 1
                return supply.take()
              })
            #expect(mapped)
          }
          #expect(taken > 0)
          for index in 0..<8 {
            let virtual = base + UInt64(index) * stride
            let found = tables.walk(root: root, virtual: virtual)
            #expect(found != nil)
            if let found {
              #expect(found.level == 0)
              do { let at = tables.encoding.physical(found.entry, level: 0, virtual: virtual); #expect(at == (1 << 32) + UInt64(index) * page) }
              do { let kind = tables.encoding.protection(found.entry); #expect(kind == .data) }
            }
            // The supplied frames were dirty: nothing beside the mapping translates.
            do { let beside = tables.walk(root: root, virtual: virtual + page); #expect(beside == nil) }
            do { let beside = tables.walk(root: root, virtual: virtual - page); #expect(beside == nil) }
          }
        }
      }
    }
  }

  @Test func suppliedFramesAreRefusedUnlessReachableAlignedAndOutsideThePool() {
    for architecture in architectures {
      withFrames(architecture, frames: 16) { supply in
        let page = architecture.pageBytes
        let base = kernelStartupWindow(.perCPU).lowerBound
        // No direct map named: a frame cannot be written, so it is not used.
        withTables(architecture, pages: 1) { tables in
          let root = tables.allocateTable()!
          let mapped = tables.map(
            root: root, virtual: base, physical: 1 << 32, bytes: page, protection: .data,
            tableFrame: { supply.take() })
          #expect(!mapped)
        }
        withTables(architecture, pages: 1) { tables in
          let root = tables.allocateTable()!
          do { let named = tables.reachFrames(directMapBase: supply.directBase, physicalBytes: supply.physicalEnd); #expect(named) }
          // The direct map is named once.
          do { let again = tables.reachFrames(directMapBase: supply.directBase, physicalBytes: supply.physicalEnd); #expect(!again) }
          for refused in [
              nil, 0, supply.physicalStart + 8, root, supply.physicalEnd,
              UInt64.max - page + 1,
            ] as [UInt64?] {
            let mapped = tables.map(
              root: root, virtual: base, physical: 1 << 32, bytes: page, protection: .data,
              tableFrame: { refused })
            #expect(!mapped)
            do { let found = tables.walk(root: root, virtual: base); #expect(found == nil) }
          }
        }
      }
    }
  }

  @Test func benchmarkMappingScatteredPagesThroughSuppliedFrames() {
    let clock = ContinuousClock()
    for architecture in architectures {
      let count = 4096
      withFrames(architecture, frames: 3 * count + 8) { supply in
        withTables(architecture, pages: 1) { tables in
          let page = architecture.pageBytes
          let root = tables.allocateTable()!
          do { let named = tables.reachFrames(directMapBase: supply.directBase, physicalBytes: supply.physicalEnd); #expect(named) }
          let stride = tables.encoding.format.span(1)
          let base = kernelStartupWindow(.kernelStacks).lowerBound
          var failures = 0
          let elapsed = clock.measure {
            for index in 0..<count {
              if !tables.map(
                root: root, virtual: base + UInt64(index) * stride, physical: (1 << 32) + UInt64(index) * page,
                bytes: page, protection: .data, tableFrame: { supply.take() })
              { failures += 1 }
            }
          }
          #expect(failures == 0)
          print("KernelBootTables \(architecture): \(count) scattered pages through supplied frames in \(elapsed), \(supply.taken) frames")
        }
      }
    }
  }
}

/// Host memory standing in for physical frames reached through a direct map.
private final class FrameSupply {
  let directBase: UInt64
  let physicalStart: UInt64
  let physicalEnd: UInt64
  let page: UInt64
  private(set) var taken = 0
  init(directBase: UInt64, physicalStart: UInt64, physicalEnd: UInt64, page: UInt64) {
    self.directBase = directBase
    self.physicalStart = physicalStart
    self.physicalEnd = physicalEnd
    self.page = page
  }
  func take() -> UInt64? {
    let address = physicalStart + UInt64(taken) * page
    guard address + page <= physicalEnd else { return nil }
    taken += 1
    return address
  }
}

private func withFrames<R>(
  _ architecture: KernelImageArchitecture, frames: Int, _ body: (FrameSupply) -> R
) -> R {
  let page = architecture.pageBytes
  let memory = UnsafeMutableRawBufferPointer.allocate(
    byteCount: frames * Int(page), alignment: Int(page))
  defer { memory.deallocate() }
  // Dirty frames: the builder owns zeroing.
  memory.initializeMemory(as: UInt8.self, repeating: 0x5a)
  let physicalStart: UInt64 = 16 * page
  let host = UInt64(UInt(bitPattern: memory.baseAddress!))
  return body(
    FrameSupply(
      directBase: host - physicalStart, physicalStart: physicalStart,
      physicalEnd: physicalStart + UInt64(frames) * page, page: page))
}
