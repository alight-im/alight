import KCore
import TarwinArchRv64
import TarwinArchX64
@testable import TarwinMM
import TarwinMMPorts
import Testing

// The x64 and rv64 invalidators against a processor that caches what it
// walks. The tables are the architecture's real entries in frames of a block
// of host memory; the carrier is the only thing that ever drops a cached
// translation. After any edit, what the processor still has cached must be
// what the tables say.

/// The translations one processor holds for the address space, by page.
private final class Processor {
  var cached: [UInt64: TranslationLeaf] = [:]
  var rounds = 0
  var wholeSpaceRounds = 0
  var refuse = false
  var refuseEverything = false
}

private struct X64Model: X64ShootdownCarrier {
  let processor: Processor
  mutating func shootDown(_ invalidation: X64LiveEditInvalidation) -> Bool {
    switch invalidation {
    case .pages(let start, let end, let stride, _):
      if processor.refuse { return false }
      var address = start
      while address < end {
        processor.cached[address & ~4095] = nil
        address += stride
      }
    case .addressSpace, .everything:
      if processor.refuseEverything { return false }
      processor.cached.removeAll()
      processor.wholeSpaceRounds += 1
    }
    processor.rounds += 1
    return true
  }
}

private struct RvModel: RvShootdownCarrier {
  let processor: Processor
  mutating func shootDown(_ invalidation: RvLiveEditInvalidation) -> Bool {
    switch invalidation {
    case .page(let virtual, _):
      if processor.refuse { return false }
      processor.cached[virtual] = nil
    case .addressSpace, .everything:
      if processor.refuseEverything { return false }
      processor.cached.removeAll()
      processor.wholeSpaceRounds += 1
    }
    processor.rounds += 1
    return true
  }
}

private struct Frames: TableFrameSource {
  var next: UInt64
  let end: UInt64
  var released: [UInt64] = []
  mutating func allocateTableFrame() -> UInt64? {
    if let frame = released.popLast() { return frame }
    guard next < end else { return nil }
    defer { next += 4096 }
    return next
  }
  mutating func releaseTableFrame(_ physical: UInt64) { released.append(physical) }
}

private struct Generator {
  var state: UInt64
  mutating func next(_ bound: Int) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((state >> 33) % UInt64(bound))
  }
}

private let physicalBase: UInt64 = 0x1_0000_0000
private let tableFrames = 64
private let pageCount = 96

/// Publish, touch, take write away from and remove translations at random,
/// and after every edit compare everything still cached with the tables.
private func cachedTranslationsFollowTheTables<
  Format: TranslationFormat, Invalidator: TranslationInvalidator & ~Copyable
>(
  _ format: Format, _ invalidator: consuming Invalidator, _ processor: Processor, base: UInt64,
  seed: UInt64
) {
  let ram = UnsafeMutableRawBufferPointer.allocate(byteCount: tableFrames * 4096, alignment: 4096)
  defer { ram.deallocate() }
  let end = physicalBase + UInt64(tableFrames * 4096)
  guard
    var memory = unsafe DirectMapTableMemory(
      frames: Frames(next: physicalBase, end: end), writer: DirectMapEntryWriter(),
      invalidator: invalidator, directMapBase: UInt(bitPattern: ram.baseAddress!),
      physicalBase: physicalBase, physicalEnd: end, pageShift: format.pageShift,
      indexBits: format.indexBits),
    var table = UserPageTable(format: format, memory: &memory)
  else {
    Issue.record("tables")
    return
  }
  var random = Generator(state: seed)
  var stale = 0
  for _ in 0..<4000 {
    let page = random.next(pageCount)
    let address = base + UInt64(page) * 4096
    switch random.next(5) {
    case 0, 1:
      let leaf = TranslationLeaf(
        physical: 0x4000_0000 + UInt64(random.next(1 << 16)) * 4096, writable: random.next(2) == 0,
        executable: false, cachePolicy: .writeBack, tagged: false)
      _ = table.publish(virtual: address, leaf: leaf, memory: &memory)
    case 2:
      let span = UInt64(1 + random.next(8)) * 4096
      _ = table.revokeWrite(base: address, size: span, memory: &memory)
    case 3:
      let span = UInt64(1 + random.next(24)) * 4096
      _ = table.remove(base: address, size: span, memory: &memory)
    default:
      break
    }
    // The processor may hold nothing the tables do not say.
    for (cachedAddress, leaf) in processor.cached {
      let found = table.lookup(cachedAddress, memory: &memory)
      if found?.leaf != leaf { stale += 1 }
    }
    // An access walks the tables and caches what it finds.
    let touched = base + UInt64(random.next(pageCount)) * 4096
    if let found = table.lookup(touched, memory: &memory) {
      processor.cached[touched] = found.leaf
    }
  }
  #expect(stale == 0)
  #expect(processor.rounds > 0)
}

@Test func x64CachedTranslationsFollowTheTables() {
  for la57 in [false, true] {
    let processor = Processor()
    cachedTranslationsFollowTheTables(
      X64TranslationFormat(la57: la57, paBits: 46, page1GiB: false),
      X64UserInvalidator(carrier: X64Model(processor: processor), la57: la57), processor,
      base: 0x7f00_0000_0000, seed: la57 ? 11 : 7)
  }
}

@Test func rv64CachedTranslationsFollowTheTables() {
  for sv57 in [false, true] {
    let processor = Processor()
    cachedTranslationsFollowTheTables(
      Rv64TranslationFormat(sv57: sv57, svvptc: !sv57, svnapot: false, svpbmt: false),
      RvUserInvalidator(carrier: RvModel(processor: processor), sv57: sv57), processor,
      base: 0x3f_0000_0000, seed: sv57 ? 5 : 3)
  }
}

@Test func aRangeTooLargeToNameIsTheWholeAddressSpaceOnce() {
  let processor = Processor()
  var x64 = X64UserInvalidator(carrier: X64Model(processor: processor), la57: false)
  x64.invalidate(base: 0x10_0000, size: 8 * 4096, tables: false)
  #expect(processor.rounds == 1 && processor.wholeSpaceRounds == 0)
  // A gigabyte is one round, not a quarter of a million page invalidations.
  x64.invalidate(base: 0x4000_0000, size: 1 << 30, tables: true)
  #expect(processor.rounds == 2 && processor.wholeSpaceRounds == 1)
  // A range that is not a page range still removes everything it could mean.
  x64.invalidate(base: 0x10_0800, size: 4096, tables: false)
  x64.invalidate(base: 0xffff_ffff_ffff_f000, size: 8192, tables: false)
  #expect(processor.wholeSpaceRounds == 3)
  // Nothing to invalidate is no round.
  x64.invalidate(base: 0x10_0000, size: 0, tables: false)
  #expect(processor.rounds == 4)
  let intact = x64.intact
  #expect(intact)

  let hart = Processor()
  var rv = RvUserInvalidator(carrier: RvModel(processor: hart), sv57: false)
  rv.invalidate(base: 0x10_0000, size: 4096, tables: false)
  #expect(hart.rounds == 1 && hart.wholeSpaceRounds == 0)
  rv.invalidate(base: 0x10_0000, size: 16 * 4096, tables: false)
  #expect(hart.rounds == 2 && hart.wholeSpaceRounds == 1)
  // Address zero and an unaligned page are not fence operands.
  rv.invalidate(base: 0, size: 4096, tables: false)
  rv.invalidate(base: 0x10_0010, size: 4096, tables: false)
  #expect(hart.wholeSpaceRounds == 3)
}

@Test func anInvalidationTheCarrierCannotCompleteWidensAndThenEndsTheAddressSpace() {
  let processor = Processor()
  processor.cached[0x10_0000] = TranslationLeaf(
    physical: 0x4000_0000, writable: true, executable: false, cachePolicy: .writeBack,
    tagged: false)
  processor.refuse = true
  var x64 = X64UserInvalidator(carrier: X64Model(processor: processor), la57: false)
  x64.invalidate(base: 0x10_0000, size: 4096, tables: false)
  // The page form failed; the whole address space went instead.
  var intact = x64.intact
  #expect(intact && processor.cached.isEmpty && processor.wholeSpaceRounds == 1)
  processor.refuseEverything = true
  x64.invalidate(base: 0x10_0000, size: 4096, tables: false)
  intact = x64.intact
  #expect(!intact)

  let hart = Processor()
  hart.refuse = true
  hart.refuseEverything = true
  var rv = RvUserInvalidator(carrier: RvModel(processor: hart), sv57: true)
  rv.invalidate(base: 0x10_0000, size: 4096, tables: true)
  let rvIntact = rv.intact
  #expect(!rvIntact && hart.rounds == 0)
}
