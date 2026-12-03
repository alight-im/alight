import TarwinArchX64
import Testing

private let frameA: UInt64 = 0x40_0000
private let frameB: UInt64 = 0x80_0000

private func page(_ frame: UInt64, write: Bool) -> UInt64 {
  x64UserPage(frame, paBits: 48, write: write, execute: false)
}

private func steps(_ sequence: X64LiveEditSequence) -> [X64LiveEditStep] {
  var sequence = sequence
  var result: [X64LiveEditStep] = []
  while let step = sequence.nextStep() { result.append(step) }
  #expect(sequence.isFinished)
  #expect(sequence.nextStep() == nil)
  #expect(result.count == sequence.stepCount)
  return result
}

@Test func x64LiveEditClassifiesEntriesByLevel() {
  let leaf = page(frameA, write: true)
  let large = x64UserLargePage(frameA, paBits: 48, write: true, execute: false, level: .page2MiB)
  let table = frameB | 7
  #expect(x64EntryKind(0, level: 0, la57: false) == .notPresent)
  // Software bits of a not-present entry do not make it present.
  #expect(x64EntryKind(leaf & ~1, level: 0, la57: false) == .notPresent)
  #expect(x64EntryKind(leaf, level: 0, la57: false) == .leaf)
  #expect(x64EntryKind(large, level: 1, la57: false) == .leaf)
  #expect(x64EntryKind(table, level: 1, la57: false) == .table)
  #expect(x64EntryKind(table, level: 3, la57: false) == .table)
  // The page-size bit is reserved above the 1 GiB level.
  #expect(x64EntryKind(large, level: 3, la57: false) == nil)
  // A fifth level exists only with LA57.
  #expect(x64EntryKind(table, level: 4, la57: false) == nil)
  #expect(x64EntryKind(table, level: 4, la57: true) == .table)
  #expect(x64EntrySpan(level: 4, la57: false) == nil)
  // Each level translates 512 times what the level below does.
  for level in UInt8(1)...4 {
    guard let lower = x64EntrySpan(level: level - 1, la57: true),
      let upper = x64EntrySpan(level: level, la57: true)
    else {
      Issue.record("span \(level)")
      continue
    }
    #expect(upper == lower * 512)
  }
}

@Test func x64LiveEditChoosesTheOrderByWhatTheWalkerMayHold() {
  let writable = page(frameA, write: true)
  let readOnly = page(frameA, write: false)
  let moved = page(frameB, write: true)
  let table = frameB | 7
  func edit(_ old: UInt64, _ new: UInt64, level: UInt8 = 0) -> X64LiveEdit? {
    x64LiveEdit(old: old, new: new, level: level, la57: false)
  }
  #expect(edit(writable, writable) == .unchanged)
  // Nothing caches a not-present entry.
  #expect(edit(0, writable) == .store)
  #expect(edit(0, table, level: 1) == .store)
  // Rights, accessed and dirty change in place.
  #expect(edit(writable, readOnly) == .storeThenInvalidate(leafOnly: true))
  #expect(edit(readOnly, writable) == .storeThenInvalidate(leafOnly: true))
  #expect(edit(writable, writable | 0x60) == .storeThenInvalidate(leafOnly: true))
  #expect(edit(writable, 0) == .storeThenInvalidate(leafOnly: true))
  // Another frame, scope or cache type is another translation.
  #expect(edit(writable, moved) == .breakBeforeMake(leafOnly: true))
  #expect(edit(writable, writable | 0x100) == .breakBeforeMake(leafOnly: true))
  #expect(edit(writable, writable | 0x10) == .breakBeforeMake(leafOnly: true))
  // Tables: removal invalidates everything beneath, replacement breaks first.
  #expect(edit(table, 0, level: 1) == .storeThenInvalidate(leafOnly: false))
  let large = x64UserLargePage(frameA, paBits: 48, write: true, execute: false, level: .page2MiB)
  #expect(edit(table, large, level: 1) == .breakBeforeMake(leafOnly: false))
  #expect(edit(table, frameA | 7, level: 1) == .breakBeforeMake(leafOnly: false))
  #expect(edit(large, table, level: 1) == .breakBeforeMake(leafOnly: true))
  // Reserved encodings and levels are refused.
  #expect(edit(large, 0, level: 3) == nil)
  #expect(edit(0, writable, level: 4) == nil)
}

@Test func x64LiveEditSequenceOrdersStoresAroundInvalidation() {
  let va: UInt64 = 0x1_0000_3000
  let writable = page(frameA, write: true)
  let readOnly = page(frameA, write: false)
  let moved = page(frameB, write: true)
  func sequence(_ old: UInt64, _ new: UInt64) -> X64LiveEditSequence? {
    X64LiveEditSequence(old: old, new: new, virtual: va + 0x123, level: 0, global: false, la57: false)
  }
  guard let same = sequence(writable, writable), let map = sequence(0, writable),
    let downgrade = sequence(writable, readOnly), let move = sequence(writable, moved)
  else {
    Issue.record("sequence")
    return
  }
  let onePage = X64LiveEditInvalidation.pages(
    start: va, end: va + 4096, stride: 4096, leafOnly: true)
  #expect(steps(same).isEmpty)
  #expect(steps(map) == [.store(writable)])
  #expect(steps(downgrade) == [.store(readOnly), .invalidate(onePage)])
  // The new frame is never stored while the old one may still be cached.
  #expect(steps(move) == [.store(0), .invalidate(onePage), .store(moved)])
  // Not a canonical address.
  #expect(
    X64LiveEditSequence(
      old: writable, new: 0, virtual: 0x0000_8000_0000_0000, level: 0, global: false,
      la57: false) == nil)
}

@Test func x64LiveEditInvalidationCoversWhatTheEntryTranslated() {
  let kernel: UInt64 = 0xffff_9000_4020_0000
  // A leaf is one translation whatever its size.
  #expect(
    x64LiveEditInvalidation(
      virtual: kernel + 0x1234, level: 1, leafOnly: true, global: true, la57: false)
      == .pages(start: kernel, end: kernel + (2 << 20), stride: 2 << 20, leafOnly: true))
  // A page table is every 4 KiB page beneath it.
  #expect(
    x64LiveEditInvalidation(
      virtual: kernel + 0x1234, level: 1, leafOnly: false, global: true, la57: false)
      == .pages(start: kernel, end: kernel + (2 << 20), stride: 4096, leafOnly: false))
  // Anything larger is cheaper to flush whole, and a global translation
  // survives a flush of one address space.
  #expect(
    x64LiveEditInvalidation(
      virtual: kernel, level: 2, leafOnly: false, global: true, la57: false) == .everything)
  #expect(
    x64LiveEditInvalidation(
      virtual: 0x1_0000_0000, level: 2, leafOnly: false, global: false, la57: false)
      == .addressSpace)
  // The last entry's span ends at 2^64, which wraps to zero.
  #expect(
    x64LiveEditInvalidation(
      virtual: UInt64.max - 4095, level: 0, leafOnly: true, global: true, la57: false)
      == .pages(start: UInt64.max - 4095, end: 0, stride: 4096, leafOnly: true))
  // Every page count the plan names stays within the stated maximum.
  for level in UInt8(0)...3 {
    for leafOnly in [true, false] {
      guard
        case .pages(let start, let end, let stride, _)? = x64LiveEditInvalidation(
          virtual: kernel, level: level, leafOnly: leafOnly, global: true, la57: false)
      else { continue }
      #expect((end &- start) / stride <= x64LiveEditMaximumInvalidations)
    }
  }
}
