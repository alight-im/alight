import Foundation
import KCore
import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
@testable import TarwinMM
import TarwinMMPorts
import Testing

// Section 14.4, "Allocations larger than 64 KiB are mapped individually with
// guard pages" (MM-218, MM-219): the large range's page leaves, changed in
// place in real table pages. The tables here are built in host memory that
// stands for the direct map; whether an entry translates is asked of each
// architecture package's own classifier, never of the format under test.

/// The architecture's encodings the tests need besides the format's.
private struct Encoding<Format: KernelLeafFormat> {
  let format: Format
  let table: (UInt64) -> UInt64
  let leaf: (UInt64) -> UInt64
  /// A leaf above the page level, which the range must refuse.
  let largeLeaf: (UInt64) -> UInt64
  /// The architecture package's answer: does the processor translate
  /// through this depth-0 entry.
  let translates: (UInt64) -> Bool
  /// The frame a translating depth-0 entry names.
  let frame: (UInt64) -> UInt64
  let rangeBase: UInt64
}

nonisolated(unsafe) private let aarch64 = Encoding(
  format: Aarch64KernelLeafFormat(),
  table: { $0 | 3 },
  // A page: AF, inner shareable, privileged read-write, UXN and PXN.
  leaf: { $0 | 3 | (1 << 10) | (3 << 8) | (3 << 53) },
  largeLeaf: { $0 | 1 | (1 << 10) },
  translates: { armStageOneDescriptorKind($0, level: 3) == .leaf },
  frame: { $0 & 0x0000_ffff_ffff_c000 },
  rangeBase: 0xffff_a000_0000_0000)

nonisolated(unsafe) private let x64 = Encoding(
  format: X64KernelLeafFormat(la57: false),
  table: { $0 | 3 },
  // Present, writable, global, accessed, dirty, no-execute.
  leaf: { $0 | 3 | (1 << 8) | (1 << 5) | (1 << 6) | (1 << 63) },
  largeLeaf: { $0 | 3 | (1 << 7) },
  translates: { x64EntryKind($0, level: 0, la57: false) == .leaf },
  frame: { $0 & 0x000f_ffff_ffff_f000 },
  rangeBase: 0xffff_a000_0000_0000)

nonisolated(unsafe) private let rv64 = Encoding(
  format: Rv64KernelLeafFormat(sv57: false),
  table: { ($0 >> 12) << 10 | 1 },
  // V, R, W, G, A, D.
  leaf: { ($0 >> 12) << 10 | 0xe7 },
  largeLeaf: { ($0 >> 12) << 10 | 0xe7 },
  translates: { rvEntryKind($0, level: 0, sv57: false) == .leaf },
  frame: { (($0 >> 10) & ((UInt64(1) << 44) - 1)) << 12 },
  rangeBase: 0xffff_a000_0000_0000)

/// The composition's gated writer, as a test double: it stores where the
/// table frame and index it is given say, counts, and can refuse.
private final class StoreGate {
  var memory: UnsafeMutableRawPointer?
  var physicalBase: UInt64 = 0
  var stores = 0
  var refuse = false

  var store: KernelEntryStore {
    KernelEntryStore(
      context: UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()),
      store: { context, table, index, entry, slot in
        let gate = Unmanaged<StoreGate>.fromOpaque(context!).takeUnretainedValue()
        let named = (gate.memory! + Int(table - gate.physicalBase) + Int(index) * 8)
          .assumingMemoryBound(to: UInt64.self)
        guard !gate.refuse, slot == named else { return false }
        gate.stores += 1
        named.pointee = entry
        return true
      })
  }
}

/// Table pages in host memory that stands for the direct map of
/// `[physicalBase, physicalEnd)`.
private final class Tables<Format: KernelLeafFormat> {
  let encoding: Encoding<Format>
  let memory: UnsafeMutableRawPointer
  let physicalBase: UInt64 = 0x8000_0000
  let capacity: Int
  var used = 1
  let gate = StoreGate()
  var gatedStores: Int { gate.stores }
  var refuseStores: Bool {
    get { gate.refuse }
    set { gate.refuse = newValue }
  }

  var format: Format { encoding.format }
  var page: UInt64 { UInt64(1) << UInt64(format.pageShift) }
  var physicalEnd: UInt64 { physicalBase + UInt64(capacity) * page }
  var root: UInt64 { physicalBase }

  init(_ encoding: Encoding<Format>, tablePages: Int) {
    self.encoding = encoding
    capacity = tablePages
    let bytes = tablePages << encoding.format.pageShift
    memory = UnsafeMutableRawPointer.allocate(
      byteCount: bytes, alignment: 1 << encoding.format.pageShift)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    gate.memory = memory
    gate.physicalBase = physicalBase
  }

  deinit { memory.deallocate() }

  func slot(_ table: UInt64, _ index: Int) -> UnsafeMutablePointer<UInt64> {
    (memory + Int(table - physicalBase) + index * 8).assumingMemoryBound(to: UInt64.self)
  }

  func index(_ address: UInt64, depth: Int) -> Int {
    let bits = depth == format.levels - 1 ? format.rootIndexBits : format.indexBits
    return Int((address >> UInt64(format.pageShift + format.indexBits * depth)) & ((1 << UInt64(bits)) - 1))
  }

  /// The slot of the entry translating `address` at `depth`, making the
  /// tables above it.
  func entry(_ address: UInt64, depth: Int) -> UnsafeMutablePointer<UInt64> {
    var table = root
    var level = format.levels - 1
    while level > depth {
      let slot = slot(table, index(address, depth: level))
      if slot.pointee == 0 {
        precondition(used < capacity, "the test gave too few table pages")
        slot.pointee = encoding.table(physicalBase + UInt64(used) * page)
        used += 1
      }
      table = format.tablePhysical(slot.pointee, depth: level)!
      level -= 1
    }
    return slot(table, index(address, depth: depth))
  }

  /// Map `pages` pages from `virtual` to frames from `physical`.
  func map(_ virtual: UInt64, physical: UInt64, pages: Int) {
    for number in 0..<pages {
      let offset = UInt64(number) * page
      entry(virtual + offset, depth: 0).pointee = encoding.leaf(physical + offset)
    }
  }

  func range(
    base: UInt64, pages: Int, gated: Bool = false, root: UInt64? = nil, physicalEnd: UInt64? = nil
  ) -> KernelLargeRangeTables<Format>? {
    let store = gated ? gate.store : .direct
    return KernelLargeRangeTables(
      format: format, store: store, root: root ?? self.root,
      directMapBase: UInt(bitPattern: memory), physicalBase: physicalBase,
      physicalEnd: physicalEnd ?? self.physicalEnd, base: base, length: UInt64(pages) * page)
  }

  /// Whether the processor would translate `address`, walked from the root.
  func translates(_ address: UInt64) -> Bool {
    encoding.translates(entry(address, depth: 0).pointee)
  }
}

private func refused<T>(_ value: T?) -> Bool { value == nil }

private func rangeIsFoundOnlyOverPageLeaves<Format: KernelLeafFormat>(_ encoding: Encoding<Format>) {
  let tables = Tables(encoding, tablePages: 16)
  let page = tables.page
  let perTable = 1 << encoding.format.indexBits
  // The range starts two pages before the end of one leaf table and runs
  // into the next.
  let base = encoding.rangeBase + UInt64(perTable - 2) * page
  tables.map(base, physical: 0x1_0000_0000, pages: 40)
  #expect(!refused(tables.range(base: base, pages: 40)))
  #expect(!refused(tables.range(base: base + page, pages: 3)))
  // One page more than is mapped, on either side.
  #expect(refused(tables.range(base: base, pages: 41)))
  #expect(refused(tables.range(base: base - page, pages: 4)))
  // Not whole pages, empty, or wrapping.
  #expect(refused(tables.range(base: base + 8, pages: 2)))
  #expect(refused(tables.range(base: base, pages: 0)))
  #expect(refused(tables.range(base: 0 &- page, pages: 2)))
  // A root or a table outside the direct map.
  #expect(refused(tables.range(base: base, pages: 40, root: tables.physicalEnd)))
  #expect(refused(tables.range(base: base, pages: 40, physicalEnd: tables.physicalBase + 2 * page)))
  // A hole in the middle.
  let hole = tables.entry(base + 7 * page, depth: 0)
  let kept = hole.pointee
  hole.pointee = 0
  #expect(refused(tables.range(base: base, pages: 40)))
  hole.pointee = kept
  // A larger leaf above the range is not page leaves.
  let far = encoding.rangeBase + (UInt64(1) << 40)
  let span = page << UInt64(encoding.format.indexBits)
  tables.entry(far, depth: 1).pointee = encoding.largeLeaf(0x2_0000_0000 & ~(span - 1))
  #expect(refused(tables.range(base: far, pages: 4)))
}

@Test func largeRangeIsFoundOnlyOverPageLeaves() {
  rangeIsFoundOnlyOverPageLeaves(aarch64)
  rangeIsFoundOnlyOverPageLeaves(x64)
  rangeIsFoundOnlyOverPageLeaves(rv64)
}

/// Random withdrawals and exposures against a model: the processor
/// translates exactly the pages the model says, a page exposed again is the
/// entry it was, and nothing outside the range changes.
private func changesFollowAModel<Format: KernelLeafFormat>(_ encoding: Encoding<Format>, gated: Bool) {
  let tables = Tables(encoding, tablePages: 16)
  let page = tables.page
  let perTable = 1 << encoding.format.indexBits
  let pages = perTable + 300
  let mapped = encoding.rangeBase + UInt64(perTable - 150) * page
  // A mapped page on either side of the range that is not part of it.
  tables.map(mapped - page, physical: 0x1_0000_0000 - page, pages: pages + 2)
  let original = (0..<(pages + 2)).map { tables.entry(mapped - page + UInt64($0) * page, depth: 0).pointee }
  guard var range = tables.range(base: mapped, pages: pages, gated: gated) else {
    Issue.record("the range was refused")
    return
  }
  var model = [Bool](repeating: true, count: pages)
  var state: UInt64 = 0x2545_f491_4f6c_dd1d
  func next(_ bound: Int) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int(state >> 33) % bound
  }
  var storesExpected = 0
  for _ in 0..<600 {
    let first = next(pages)
    let count = 1 + next(min(pages - first, 400))
    let reachable = next(2) == 0
    let changing = model[first..<(first + count)].filter { $0 != reachable }.count
    let stored = range.change(
      address: mapped + UInt64(first) * page, length: UInt64(count) * page, reachable: reachable)
    #expect(stored == changing)
    storesExpected += changing
    for index in first..<(first + count) { model[index] = reachable }
    for index in 0..<pages {
      let address = mapped + UInt64(index) * page
      let entry = tables.entry(address, depth: 0).pointee
      if model[index] {
        // Exactly the leaf the composition made.
        #expect(entry == original[index + 1])
      } else {
        #expect(!encoding.translates(entry))
        // A withdrawn page is still this range's page.
        #expect(range.isReachable(address) == false)
      }
      #expect(tables.translates(address) == model[index])
    }
    #expect(tables.entry(mapped - page, depth: 0).pointee == original[0])
    #expect(tables.entry(mapped + UInt64(pages) * page, depth: 0).pointee == original[pages + 1])
  }
  if gated { #expect(tables.gatedStores == storesExpected) }
  #expect(range.refusedChanges == 0)
  // A change outside the range, or of part of a page, is refused whole.
  #expect(range.change(address: mapped - page, length: 2 * page, reachable: false) == 0)
  #expect(range.change(address: mapped, length: UInt64(pages + 1) * page, reachable: false) == 0)
  #expect(range.change(address: mapped + 16, length: page, reachable: false) == 0)
  #expect(range.refusedChanges == 3)
  #expect(tables.entry(mapped - page, depth: 0).pointee == original[0])
  #expect(range.isReachable(mapped - page) == nil)
}

@Test func largeRangeChangesMakeExactlyTheAskedPagesTranslate() {
  for gated in [false, true] {
    changesFollowAModel(aarch64, gated: gated)
    changesFollowAModel(x64, gated: gated)
    changesFollowAModel(rv64, gated: gated)
  }
}

/// A store the composition's writer refuses leaves the page as it was and
/// is counted; so is a leaf that is gone.
@Test func largeRangeCountsWhatTheTablesDidNotTake() {
  let tables = Tables(x64, tablePages: 8)
  let base = x64.rangeBase
  tables.map(base, physical: 0x1_0000_0000, pages: 8)
  guard var range = tables.range(base: base, pages: 8, gated: true) else {
    Issue.record("the range was refused")
    return
  }
  tables.refuseStores = true
  #expect(range.change(address: base, length: 3 * 4096, reachable: false) == 0)
  #expect(range.refusedChanges == 3)
  for index in 0..<8 { #expect(tables.translates(base + UInt64(index) * 4096)) }
  tables.refuseStores = false
  tables.entry(base + 4096, depth: 0).pointee = 0
  #expect(range.change(address: base, length: 3 * 4096, reachable: false) == 2)
  #expect(range.refusedChanges == 4)
  #expect(range.isReachable(base + 4096) == nil)
}

/// A withdrawn x64 entry names no frame the machine has (L1TF): its address
/// bits are not the frame's, and lie above any physical memory the frame
/// could be confused with.
@Test func x64WithdrawnEntryDoesNotNameItsFrame() {
  let format = X64KernelLeafFormat(la57: false)
  for frame: UInt64 in [0x1000, 0x1_0000_0000, 0x7f_ffff_f000, 0x3fff_ffff_f000] {
    let leaf = x64.leaf(frame)
    let withdrawn = format.withdrawn(leaf)
    #expect(x64EntryKind(withdrawn, level: 0, la57: false) == .notPresent)
    #expect(format.pageReachable(withdrawn) == false)
    let named = withdrawn & 0x000f_ffff_ffff_f000
    #expect(named != frame)
    #expect(named >= 1 << 46)
    #expect(format.exposed(withdrawn) == leaf)
  }
  #expect(format.pageReachable(0) == nil)
}

/// The formats read each architecture's table entries as the architecture
/// package does, and take nothing else for a table.
@Test func leafFormatsFollowTheArchitecturePackages() {
  let arm = Aarch64KernelLeafFormat()
  #expect(arm.tablePhysical(aarch64.table(0x4000_c000), depth: 1) == 0x4000_c000)
  #expect(arm.tablePhysical(aarch64.largeLeaf(0x4200_0000), depth: 1) == nil)
  #expect(arm.tablePhysical(0, depth: 2) == nil)
  #expect(arm.pageReachable(aarch64.leaf(0x4000_c000)) == true)
  #expect(arm.pageReachable(0) == nil)
  #expect(arm.pageReachable(1) == nil)
  let wide = Aarch64KernelLeafFormat(format: .bits52)
  #expect(wide.tablePhysical(0x4000_c000 | 3 | (2 << 8), depth: 3) == 0x4000_c000 | (2 << 50))
  #expect(wide.rootIndexBits > arm.rootIndexBits)

  for la57 in [false, true] {
    let format = X64KernelLeafFormat(la57: la57)
    #expect(format.tablePhysical(x64.table(0x1234_5000), depth: format.levels - 1) == 0x1234_5000)
    #expect(format.tablePhysical(x64.table(0x1234_5000), depth: format.levels) == nil)
    #expect(format.tablePhysical(x64.largeLeaf(0x4020_0000), depth: 1) == nil)
    #expect(format.tablePhysical(0x1234_5000, depth: 1) == nil)
  }
  for sv57 in [false, true] {
    let format = Rv64KernelLeafFormat(sv57: sv57)
    #expect(format.tablePhysical(rv64.table(0x8123_4000), depth: format.levels - 1) == 0x8123_4000)
    #expect(format.tablePhysical(rv64.table(0x8123_4000), depth: format.levels) == nil)
    #expect(format.tablePhysical(rv64.leaf(0x8020_0000), depth: 1) == nil)
    #expect(format.pageReachable(rv64.leaf(0x8123_4000)) == true)
    #expect(format.pageReachable(rv64.leaf(0x8123_4000) & ~1) == false)
    // A table pointer where a page belongs is not this range's page.
    #expect(format.pageReachable(rv64.table(0x8123_4000)) == nil)
    #expect(format.pageReachable(0) == nil)
  }
}

/// Pages one invalidation request names are run one by one; anything the
/// architecture cannot name that way drops everything, never less.
@Test func kernelRangeShootdownsCoverWhatWasWithdrawn() {
  let base: UInt64 = 0xffff_a000_0000_0000
  for la57 in [false, true] {
    for pages: UInt64 in [1, 2, 64, 4096, 1 << 20] {
      guard let shootdown = x64KernelRangeShootdown(start: base, end: base + pages * 4096, la57: la57)
      else {
        Issue.record("no shootdown for \(pages) pages")
        continue
      }
      #expect(shootdown.addressSpace == nil)
      switch shootdown.invalidation {
      case .pages(let start, let end, let stride, _):
        #expect(start == base && end == base + pages * 4096 && stride == 4096)
        // What the CPU executes reaches global translations page by page.
        #expect(
          x64LocalInvalidation(shootdown, installedPCID: 7, invpcid: true)
            == .pages(start: start, end: end, stride: stride))
      case .everything: break
      default: Issue.record("an invalidation that leaves global translations")
      }
    }
    #expect(x64KernelRangeShootdown(start: 0, end: 0, la57: la57)?.invalidation == .everything)
    // Addresses the instruction cannot name.
    #expect(
      x64KernelRangeShootdown(start: 0x0100_0000_0000_0000, end: 0x0100_0000_0000_1000, la57: la57)?
        .invalidation == .everything)
  }
  // One request can name some pages and not any number of them.
  #expect(x64KernelRangeShootdown(start: base, end: base + 4096, la57: false)?.invalidation != .everything)
  #expect(
    x64KernelRangeShootdown(start: base, end: base + (1 << 32), la57: false)?.invalidation
      == .everything)

  for sv57 in [false, true] {
    for svinval in [false, true] {
      let one = rvKernelRangeShootdown(start: base, end: base + 4096, sv57: sv57, svinval: svinval)
      #expect(one?.invalidation == .page(virtual: base, everyASID: true))
      #expect(one?.addressSpace == nil && one?.svinval == svinval)
      for pages: UInt64 in [0, 2, 513] {
        #expect(
          rvKernelRangeShootdown(start: base, end: base + pages * 4096, sv57: sv57, svinval: svinval)?
            .invalidation == .everything)
      }
      #expect(
        rvKernelRangeShootdown(
          start: 0x0100_0000_0000_0000, end: 0x0100_0000_0000_1000, sv57: sv57, svinval: svinval)?
          .invalidation == .everything)
    }
  }
}

/// The extent a `settle` takes covers every withdrawal noted before it, and
/// a withdrawal is taken once.
@Test func pendingExtentCoversEveryNotedWithdrawal() {
  let pending = KernelRangePending()
  #expect(pending.take() == nil)
  pending.note(first: 40, end: 44)
  pending.note(first: 7, end: 9)
  pending.note(first: 100, end: 101)
  pending.note(first: 5, end: 5)
  let taken = pending.take()
  #expect(taken?.first == 7 && taken?.end == 101)
  #expect(pending.take() == nil)
  pending.note(first: 0, end: 1)
  let low = pending.take()
  #expect(low?.first == 0 && low?.end == 1)
}

private final class PendingBox: @unchecked Sendable {
  let pending = KernelRangePending()
  let done = KernelAtomicUInt32(0)
}

/// Withdrawals noted on two processors while a third settles. One notes
/// pages downwards from the middle and the other upwards, so a noted page
/// is covered only by an extent taken after its note: every page must be
/// inside some taken extent.
@Test func pendingExtentLosesNothingUnderConcurrentSettles() {
  let box = PendingBox()
  let half = 200_000
  let group = DispatchGroup()
  DispatchQueue.global().async(group: group) {
    for step in 0..<half {
      let page = UInt32(half - 1 - step)
      box.pending.note(first: page, end: page + 1)
    }
  }
  DispatchQueue.global().async(group: group) {
    for step in 0..<half {
      let page = UInt32(half + step)
      box.pending.note(first: page, end: page + 1)
    }
  }
  var covered = [Bool](repeating: false, count: 2 * half)
  var takes = 0
  func take() {
    guard let extent = box.pending.take() else { return }
    takes += 1
    for page in Int(extent.first)..<Int(extent.end) { covered[page] = true }
  }
  DispatchQueue.global().async {
    group.wait()
    box.done.storeRelease(1)
  }
  while box.done.loadAcquire() == 0 { take() }
  take()
  #expect(!covered.contains(false))
  #expect(takes > 0)
  #expect(box.pending.take() == nil)
}

/// TarwinMM's large-object allocator over a range's tables: the pages the
/// processor would translate are exactly the live payloads.
private final class HostedRange<Format: KernelLeafFormat> {
  var range: KernelLargeRangeTables<Format>
  /// Address of the host memory standing for the range's frames.
  let memory: UInt
  var settles = 0

  init(_ range: KernelLargeRangeTables<Format>, memory: UInt) {
    self.range = range
    self.memory = memory
  }

  func change(_ address: UInt, _ length: UInt, _ reachable: Bool) {
    _ = range.change(
      address: range.base + UInt64(address - memory), length: UInt64(length), reachable: reachable)
  }
}

private func allocatorDrivesTheTables<Format: KernelLeafFormat>(
  _ encoding: Encoding<Format>, platform: (HostedRange<Format>) -> LargeMappingPlatform
) {
  let tables = Tables(encoding, tablePages: 16)
  let page = Int(tables.page)
  let pages = 600
  let base = encoding.rangeBase
  tables.map(base, physical: 0x1_0000_0000, pages: pages)
  guard let found = tables.range(base: base, pages: pages) else {
    Issue.record("the range was refused")
    return
  }
  let memory = UnsafeMutableRawPointer.allocate(byteCount: pages * page, alignment: page)
  defer { memory.deallocate() }
  let hosted = HostedRange(found, memory: UInt(bitPattern: memory))
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 32)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    guard
      var large = LargeObjectAllocator(
        memory: UnsafeMutableRawBufferPointer(start: memory, count: pages * page), slots: slots,
        pageSize: page, mapping: platform(hosted))
    else {
      Issue.record("the allocator was refused")
      return
    }
    var live: [(pointer: UnsafeMutableRawPointer, size: Int)] = []
    func expected() -> [Bool] {
      var result = [Bool](repeating: false, count: pages)
      for allocation in live {
        let first = (Int(bitPattern: allocation.pointer) - Int(bitPattern: memory)) / page
        for index in first..<(first + (allocation.size + page - 1) / page) { result[index] = true }
      }
      return result
    }
    func translated() -> [Bool] {
      (0..<pages).map { tables.translates(base + UInt64($0 * page)) }
    }
    #expect(!translated().contains(true))
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int(state >> 33) % bound
    }
    var served = 0
    for _ in 0..<300 {
      if live.count < 6, next(3) != 0 {
        let size = 65_537 + next(3 * page)
        if let pointer = large.allocate(size: size, alignment: page, typeID: UInt64(1 + next(3))) {
          served += 1
          live.append((pointer, size))
        }
      } else if !live.isEmpty {
        let freed = large.free(live.remove(at: next(live.count)).pointer)
        #expect(freed)
      }
      #expect(translated() == expected())
      if next(16) == 0, let batch = large.beginQuarantine() {
        let completed = large.completeQuarantine(batch)
        #expect(completed)
      }
    }
    #expect(served > 20)
    #expect(hosted.range.refusedChanges == 0)
  }
}

@Test func largeAllocatorKeepsOnlyLivePayloadsTranslated() {
  // A C function cannot be generic, so each architecture has its own.
  allocatorDrivesTheTables(aarch64) { hosted in
    LargeMappingPlatform(
      context: UnsafeRawPointer(Unmanaged.passUnretained(hosted).toOpaque()),
      expose: { context, address, length in
        Unmanaged<HostedRange<Aarch64KernelLeafFormat>>.fromOpaque(context!).takeUnretainedValue()
          .change(address, length, true)
      },
      withdraw: { context, address, length in
        Unmanaged<HostedRange<Aarch64KernelLeafFormat>>.fromOpaque(context!).takeUnretainedValue()
          .change(address, length, false)
      },
      settle: { _ in })
  }
  allocatorDrivesTheTables(x64) { hosted in
    LargeMappingPlatform(
      context: UnsafeRawPointer(Unmanaged.passUnretained(hosted).toOpaque()),
      expose: { context, address, length in
        Unmanaged<HostedRange<X64KernelLeafFormat>>.fromOpaque(context!).takeUnretainedValue()
          .change(address, length, true)
      },
      withdraw: { context, address, length in
        Unmanaged<HostedRange<X64KernelLeafFormat>>.fromOpaque(context!).takeUnretainedValue()
          .change(address, length, false)
      },
      settle: { _ in })
  }
  allocatorDrivesTheTables(rv64) { hosted in
    LargeMappingPlatform(
      context: UnsafeRawPointer(Unmanaged.passUnretained(hosted).toOpaque()),
      expose: { context, address, length in
        Unmanaged<HostedRange<Rv64KernelLeafFormat>>.fromOpaque(context!).takeUnretainedValue()
          .change(address, length, true)
      },
      withdraw: { context, address, length in
        Unmanaged<HostedRange<Rv64KernelLeafFormat>>.fromOpaque(context!).takeUnretainedValue()
          .change(address, length, false)
      },
      settle: { _ in })
  }
}

/// The cost of a change is the pages it changes and one walk per leaf
/// table, wherever it is in a range of a million pages.
@Test func largeRangeChangeCostDoesNotGrowWithTheRange() {
  let pages = 1 << 20
  let tables = Tables(x64, tablePages: pages / 512 + 8)
  let base = x64.rangeBase
  tables.map(base, physical: 0x1_0000_0000, pages: pages)
  let clock = ContinuousClock()
  let construction = clock.now
  guard var range = tables.range(base: base, pages: pages, gated: true) else {
    Issue.record("the range was refused")
    return
  }
  let found = clock.now - construction
  func cycle(at page: Int, rounds: Int) -> Duration {
    let address = base + UInt64(page) * 4096
    let start = clock.now
    for _ in 0..<rounds {
      _ = range.change(address: address, length: 17 * 4096, reachable: false)
      _ = range.change(address: address, length: 17 * 4096, reachable: true)
    }
    return clock.now - start
  }
  let rounds = 20_000
  _ = cycle(at: 0, rounds: 1_000)
  let before = tables.gatedStores
  let early = cycle(at: 3, rounds: rounds)
  // Stores are the pages changed, nothing more.
  #expect(tables.gatedStores - before == 2 * 17 * rounds)
  let late = cycle(at: pages - 40, rounds: rounds)
  #expect(tables.gatedStores - before == 4 * 17 * rounds)
  print(
    "large range of \(pages) pages: found in \(found); 17-page withdraw+expose \(early / rounds) at the start, \(late / rounds) at the end"
  )
  #expect(late < early * 8 && early < late * 8)
  #expect(range.refusedChanges == 0)
}
