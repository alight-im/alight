import TarwinArchRv64
import Testing

private let frameA: UInt64 = 0x8040_0000
private let frameB: UInt64 = 0x8080_0000

private func steps(_ sequence: RvLiveEditSequence) -> [RvLiveEditStep] {
  var sequence = sequence
  var result: [RvLiveEditStep] = []
  while let step = sequence.nextStep() { result.append(step) }
  #expect(sequence.isFinished)
  #expect(sequence.nextStep() == nil)
  #expect(result.count == sequence.stepCount)
  return result
}

@Test func rvLiveEditClassifiesEntriesByLevel() {
  let leaf = rvUserPage(frameA, write: true, execute: false)
  let large = rvUserLargePage(frameA, write: true, execute: false, level: .page2MiB)
  let napot = rvUserNapot64KiBPage(0x8041_0000, write: true, execute: false)
  let table = (frameB >> 12) << 10 | 1
  #expect(rvEntryKind(0, level: 0, sv57: false) == .invalid)
  // Software and permission bits of an invalid entry do not make it valid.
  #expect(rvEntryKind(leaf & ~1, level: 0, sv57: false) == .invalid)
  #expect(rvEntryKind(leaf, level: 0, sv57: false) == .leaf)
  #expect(rvEntryKind(large, level: 1, sv57: false) == .leaf)
  #expect(rvEntryKind(napot, level: 0, sv57: false) == .leaf)
  #expect(rvEntryKind(rvSupervisorShadowStackPage(frameA), level: 0, sv57: false) == .leaf)
  #expect(rvEntryKind(table, level: 1, sv57: false) == .table)
  #expect(rvEntryKind(table, level: 3, sv57: false) == .table)
  // Reserved: a pointer at the last level or carrying accessed, write with
  // execute but no read, a superpage whose frame is not aligned to its size,
  // NAPOT above the last level.
  #expect(rvEntryKind(table, level: 0, sv57: false) == nil)
  #expect(rvEntryKind(table | 0x40, level: 1, sv57: false) == nil)
  #expect(rvEntryKind((leaf & ~0xe) | 0xc, level: 0, sv57: false) == nil)
  #expect(rvEntryKind(leaf | (1 << 10), level: 1, sv57: false) == nil)
  #expect(rvEntryKind(napot, level: 1, sv57: false) == nil)
  // A fifth level exists only in Sv57.
  #expect(rvEntryKind(table, level: 4, sv57: false) == nil)
  #expect(rvEntryKind(table, level: 4, sv57: true) == .table)
  #expect(rvEntrySpan(level: 4, sv57: false) == nil)
  for level in UInt8(1)...4 {
    guard let lower = rvEntrySpan(level: level - 1, sv57: true),
      let upper = rvEntrySpan(level: level, sv57: true)
    else {
      Issue.record("span \(level)")
      continue
    }
    #expect(upper == lower * 512)
  }
}

@Test func rvLiveEditChoosesTheOrderByWhatAHartMayHold() {
  let writable = rvUserPage(frameA, write: true, execute: false)
  let readOnly = rvUserPage(frameA, write: false, execute: false)
  let moved = rvUserPage(frameB, write: true, execute: false)
  let table = (frameB >> 12) << 10 | 1
  let large = rvUserLargePage(frameA, write: true, execute: false, level: .page2MiB)
  func edit(_ old: UInt64, _ new: UInt64, level: UInt8 = 0, svvptc: Bool = false) -> RvLiveEdit? {
    rvLiveEdit(old: old, new: new, level: level, sv57: false, svvptc: svvptc)
  }
  #expect(edit(writable, writable) == .unchanged)
  // A hart may cache that an entry was invalid unless it has Svvptc.
  #expect(edit(0, writable) == .storeThenInvalidate)
  #expect(edit(0, writable, svvptc: true) == .store)
  #expect(edit(0, table, level: 1, svvptc: true) == .store)
  // Invalid to invalid changes nothing a hart can cache.
  #expect(edit(0, writable & ~1) == .store)
  // Rights, accessed and dirty change in place.
  #expect(edit(writable, readOnly) == .storeThenInvalidate)
  #expect(edit(readOnly, writable, svvptc: true) == .storeThenInvalidate)
  #expect(edit(writable, writable | 0xc0) == .storeThenInvalidate)
  #expect(edit(writable, 0) == .storeThenInvalidate)
  #expect(edit(table, 0, level: 1) == .storeThenInvalidate)
  // Another frame, scope or memory type is another translation.
  #expect(edit(writable, moved) == .breakBeforeMake)
  #expect(edit(writable, writable | 0x20) == .breakBeforeMake)
  #expect(edit(writable, writable | (1 << 61)) == .breakBeforeMake)
  #expect(edit(table, large, level: 1) == .breakBeforeMake)
  #expect(edit(large, table, level: 1) == .breakBeforeMake)
  #expect(edit(table, (frameA >> 12) << 10 | 1, level: 1) == .breakBeforeMake)
  // Reserved encodings and levels are refused.
  #expect(edit(table, 0, level: 0) == nil)
  #expect(edit(0, writable, level: 4) == nil)
}

@Test func rvLiveEditSequenceOrdersStoresAroundFences() {
  let va: UInt64 = 0x1_0000_3000
  let writable = rvUserPage(frameA, write: true, execute: false)
  let readOnly = rvUserPage(frameA, write: false, execute: false)
  let moved = rvUserPage(frameB, write: true, execute: false)
  func sequence(_ old: UInt64, _ new: UInt64, svvptc: Bool) -> RvLiveEditSequence? {
    RvLiveEditSequence(
      old: old, new: new, virtual: va + 0x123, level: 0, global: false, sv57: false,
      svvptc: svvptc)
  }
  let fence = RvLiveEditStep.invalidate(.page(virtual: va, everyASID: false))
  guard let same = sequence(writable, writable, svvptc: false),
    let map = sequence(0, writable, svvptc: false),
    let mapVisible = sequence(0, writable, svvptc: true),
    let downgrade = sequence(writable, readOnly, svvptc: true),
    let move = sequence(writable, moved, svvptc: false),
    let moveVisible = sequence(writable, moved, svvptc: true)
  else {
    Issue.record("sequence")
    return
  }
  #expect(steps(same).isEmpty)
  #expect(steps(map) == [.store(writable), fence])
  #expect(steps(mapVisible) == [.store(writable)])
  #expect(steps(downgrade) == [.store(readOnly), fence])
  // The new frame is never stored while the old one may still be cached,
  // and without Svvptc the break itself is fenced away after the make.
  #expect(steps(move) == [.store(0), fence, .store(moved), fence])
  #expect(steps(moveVisible) == [.store(0), fence, .store(moved)])
  // Not a canonical address.
  #expect(
    RvLiveEditSequence(
      old: writable, new: 0, virtual: 0x0000_8000_0000_0000, level: 0, global: false,
      sv57: false, svvptc: false) == nil)
}

@Test func rvLiveEditInvalidationCoversWhatTheEntryTranslated() {
  let kernel: UInt64 = 0xffff_9000_4020_0000
  func plan(_ level: UInt8, _ replaced: RvEntryKind, global: Bool) -> RvLiveEditInvalidation? {
    rvLiveEditInvalidation(
      virtual: kernel + 0x1234, level: level, replaced: replaced, global: global, sv57: false)
  }
  // A leaf is one translation whatever its size; a kernel one is global and
  // needs the form that names no address space.
  #expect(plan(1, .leaf, global: true) == .page(virtual: kernel, everyASID: true))
  #expect(plan(0, .leaf, global: false) == .page(virtual: kernel + 0x1000, everyASID: false))
  #expect(plan(0, .invalid, global: false) == .page(virtual: kernel + 0x1000, everyASID: false))
  // A table, or an invalid entry that spanned many pages, is every address.
  #expect(plan(1, .table, global: false) == .addressSpace)
  #expect(plan(1, .table, global: true) == .everything)
  #expect(plan(2, .invalid, global: true) == .everything)
  #expect(plan(4, .leaf, global: true) == nil)
}
