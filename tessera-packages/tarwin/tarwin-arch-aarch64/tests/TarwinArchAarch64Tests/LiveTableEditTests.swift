import Foundation
import Testing

@testable import TarwinArchAarch64

private let frameA: UInt64 = 0x4000_0000
private let frameB: UInt64 = 0x4000_4000

@Test func descriptorKindFollowsTheLevel() {
  #expect(armStageOneDescriptorKind(0, level: 3) == .invalid)
  #expect(armStageOneDescriptorKind(0xffff_ffff_ffff_fff0, level: 2) == .invalid)
  #expect(armStageOneDescriptorKind(frameA | 3, level: 0) == .table)
  #expect(armStageOneDescriptorKind(frameA | 3, level: 2) == .table)
  #expect(armStageOneDescriptorKind(frameA | 3, level: 3) == .leaf)
  #expect(armStageOneDescriptorKind(frameA | 1, level: 1) == nil)
  #expect(armStageOneDescriptorKind(frameA | 3, level: 1) == .table)
  #expect(armStageOneDescriptorKind(frameA | 1, level: 2) == .leaf)
  #expect(armStageOneDescriptorKind(frameA | 1, level: 0) == nil)
  #expect(armStageOneDescriptorKind(frameA | 1, level: 3) == nil)
  #expect(armStageOneDescriptorKind(frameA | 3, level: 4) == nil)
  #expect(armStageOneEntrySpan(level: 3) == 16384)
  #expect(armStageOneEntrySpan(level: 2) == 32 << 20)
  #expect(armStageOneEntrySpan(level: 1) == 64 << 30)
  #expect(armStageOneEntrySpan(level: 0) == 1 << 47)
  #expect(armStageOneEntrySpan(level: 4) == nil)
}

@Test func liveEditStoresDirectlyOnlyOverAnInvalidEntry() {
  let page = armUserPage(frameA, write: true, execute: false, lpa2: false)
  #expect(page != 0)
  #expect(armStageOneLiveEdit(old: page, new: page, level: 3) == .unchanged)
  #expect(armStageOneLiveEdit(old: 0, new: page, level: 3) == .store)
  #expect(armStageOneLiveEdit(old: 0, new: frameA | 3, level: 2) == .store)
  #expect(armStageOneLiveEdit(old: 0x10, new: 0x20, level: 3) == .store)
  #expect(armStageOneLiveEdit(old: page, new: 0, level: 3) == .storeThenInvalidate(leafOnly: true))
  #expect(
    armStageOneLiveEdit(old: frameA | 3, new: 0, level: 2) == .storeThenInvalidate(leafOnly: false))
  #expect(armStageOneLiveEdit(old: page, new: frameA | 1, level: 3) == nil)
  #expect(armStageOneLiveEdit(old: frameA | 1, new: 0, level: 0) == nil)
}

@Test func liveEditChangesPermissionsInPlace() {
  let writable = armUserPage(frameA, write: true, execute: false, lpa2: false)
  let readOnly = armUserPage(frameA, write: false, execute: false, lpa2: false)
  let executable = armUserPage(frameA, write: false, execute: true, lpa2: false)
  let inPlace = ArmLiveEdit.storeThenInvalidate(leafOnly: true)
  #expect(armStageOneLiveEdit(old: writable, new: readOnly, level: 3) == inPlace)
  #expect(armStageOneLiveEdit(old: readOnly, new: writable, level: 3) == inPlace)
  #expect(armStageOneLiveEdit(old: readOnly, new: executable, level: 3) == inPlace)
  // Access flag, dirty-bit modifier, guarded page, PXN, UXN, software bits
  // and the overlay index change in place.
  for bit in [10, 51, 50, 53, 54, 55, 56, 57, 58, 60, 61, 62] {
    #expect(armStageOneLiveEdit(old: writable, new: writable ^ 1 << UInt64(bit), level: 3) == inPlace)
  }
}

@Test func liveEditBreaksBeforeMakingWhateverCouldConflict() {
  let page = armUserPage(frameA, write: true, execute: false, lpa2: false)
  let bbm = ArmLiveEdit.breakBeforeMake(leafOnly: true)
  // Another frame, even read-only to read-only.
  #expect(
    armStageOneLiveEdit(
      old: armUserPage(frameA, write: false, execute: false, lpa2: false),
      new: armUserPage(frameB, write: false, execute: false, lpa2: false), level: 3) == bbm)
  // Memory type, shareability, global scope, contiguous hint, security state.
  #expect(
    armStageOneLiveEdit(
      old: page,
      new: armUserPageCached(
        frameA, write: true, execute: false, lpa2: false, cachePolicy: .uncached), level: 3)
      == bbm)
  #expect(
    armStageOneLiveEdit(
      old: page, new: armUserTaggedPage(frameA, write: true, execute: false, lpa2: false),
      level: 3) == bbm)
  for bit in [5, 8, 9, 11, 52] {
    #expect(armStageOneLiveEdit(old: page, new: page ^ 1 << UInt64(bit), level: 3) == bbm)
  }
  // Every output-address bit.
  for bit in 12...49 {
    #expect(armStageOneLiveEdit(old: page, new: page ^ 1 << UInt64(bit), level: 3) == bbm)
  }
  // Splitting a block, collapsing a table, repointing a table.
  let block = armUserBlock32MiB(0x4200_0000, write: true, execute: false, lpa2: false)
  #expect(block != 0)
  #expect(armStageOneLiveEdit(old: block, new: frameA | 3, level: 2) == bbm)
  #expect(
    armStageOneLiveEdit(old: frameA | 3, new: block, level: 2) == .breakBeforeMake(leafOnly: false))
  #expect(
    armStageOneLiveEdit(old: frameA | 3, new: frameB | 3, level: 2)
      == .breakBeforeMake(leafOnly: false))
}

@Test func liveEditInvalidationCoversTheEntrySpanOrTheAddressSpace() {
  let va: UInt64 = 0x1_2345_4000
  #expect(
    armLiveEditInvalidation(
      virtual: va, level: 3, leafOnly: true, global: false, rangeInstructionsAvailable: false)
      == .pages(start: va, end: va + 16384, leafOnly: true))
  // 32 MiB is 2,048 pages: one range instruction, or too many single ones.
  #expect(
    armLiveEditInvalidation(
      virtual: va, level: 2, leafOnly: false, global: false, rangeInstructionsAvailable: true)
      == .pages(start: 0x1_2200_0000, end: 0x1_2400_0000, leafOnly: false))
  #expect(
    armLiveEditInvalidation(
      virtual: va, level: 2, leafOnly: false, global: false, rangeInstructionsAvailable: false)
      == .addressSpace)
  #expect(
    armLiveEditInvalidation(
      virtual: va, level: 1, leafOnly: true, global: false, rangeInstructionsAvailable: true)
      == .pages(start: 0, end: 64 << 30, leafOnly: true))
  #expect(
    armLiveEditInvalidation(
      virtual: va, level: 0, leafOnly: false, global: false, rangeInstructionsAvailable: true)
      == .addressSpace)
  // Kernel half: global entries need the full flush, and the last entry's
  // span ends at the top of the address space.
  let kernel: UInt64 = 0xffff_ffff_ffff_c000
  #expect(
    armLiveEditInvalidation(
      virtual: kernel, level: 2, leafOnly: true, global: true, rangeInstructionsAvailable: false)
      == .everything)
  #expect(
    armLiveEditInvalidation(
      virtual: kernel, level: 3, leafOnly: true, global: true, rangeInstructionsAvailable: false)
      == .pages(start: kernel, end: 0, leafOnly: true))
  #expect(
    armLiveEditInvalidation(
      virtual: 0x0001_0000_0000_0000, level: 3, leafOnly: true, global: false,
      rangeInstructionsAvailable: false) == nil)
  #expect(
    armLiveEditInvalidation(
      virtual: va, level: 4, leafOnly: true, global: false, rangeInstructionsAvailable: false)
      == nil)
}

/// The page span a range plan is asked for must be one it can encode.
@Test func liveEditPageSpansAreValidInvalidationPlans() {
  for level in UInt8(1)...3 {
    guard
      case .pages(let start, let end, let leafOnly)? = armLiveEditInvalidation(
        virtual: 0x40_0000_0000, level: level, leafOnly: true, global: false,
        rangeInstructionsAvailable: true),
      var plan = ArmTlbiInvalidationPlan(
        startVA: start, endVA: end, asid: 7, asidBits: 16, leafOnly: leafOnly,
        rangeInstructionsAvailable: true)
    else {
      Issue.record("level \(level) has no page plan")
      continue
    }
    var steps: UInt64 = 0
    while plan.nextStep() != nil { steps += 1 }
    #expect(plan.isFinished)
    #expect(steps <= armLiveEditMaximumInvalidations)
  }
}

@Test func liveEditSequenceOrdersBreakInvalidateMake() {
  let va: UInt64 = 0x1_2345_4000
  let old = armUserPage(frameA, write: true, execute: false, lpa2: false)
  let new = armUserPage(frameB, write: true, execute: false, lpa2: false)
  let pages = ArmLiveEditInvalidation.pages(start: va, end: va + 16384, leafOnly: true)
  func steps(_ old: UInt64, _ new: UInt64) -> [ArmLiveEditStep]? {
    guard
      var sequence = ArmLiveEditSequence(
        old: old, new: new, virtual: va, level: 3, global: false,
        rangeInstructionsAvailable: false)
    else { return nil }
    var result: [ArmLiveEditStep] = []
    while let step = sequence.nextStep() { result.append(step) }
    #expect(sequence.isFinished)
    #expect(result.count == sequence.stepCount)
    #expect(sequence.nextStep() == nil)
    return result
  }
  #expect(steps(old, new) == [.store(0), .invalidate(pages), .store(new)])
  #expect(steps(old, old | 1 << 7) == [.store(old | 1 << 7), .invalidate(pages)])
  #expect(steps(old, 0) == [.store(0), .invalidate(pages)])
  #expect(steps(0, new) == [.store(new)])
  #expect(steps(old, old) == [])
  #expect(steps(old, frameA | 1) == nil)
}

/// Model a TLB that may cache any valid value the entry has held since the
/// last completed invalidation. After every step of every sequence over
/// random descriptors, two cached values never differ in a field that
/// conflicts, and after the last step only the new value is cached.
@Test func liveEditNeverLeavesConflictingTranslationsCached() {
  var state: UInt64 = 0x243f_6a88_85a3_08d3
  func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
  func descriptor() -> UInt64 {
    switch next() % 4 {
    case 0: return 0
    case 1: return (next() & 0x0000_ffff_ffff_c000) | 3  // table
    default:
      var leaf = armUserPage(next() % 2 == 0 ? frameA : frameB, write: true, execute: false, lpa2: false)
      leaf = (leaf & ~3) | 1  // level-two block
      for bit in [5, 7, 8, 10, 11, 51, 52, 53, 54, 55] where next() % 4 == 0 {
        leaf ^= 1 << UInt64(bit)
      }
      return leaf
    }
  }
  let conflict: UInt64 = 0x0013_ffff_ffff_fb3c
  let clock = ContinuousClock()
  let rounds = 200_000
  let elapsed = clock.measure {
    for _ in 0..<rounds {
      let old = descriptor()
      let new = descriptor()
      guard
        var sequence = ArmLiveEditSequence(
          old: old, new: new, virtual: 0x4000_0000, level: 2, global: false,
          rangeInstructionsAvailable: true)
      else {
        Issue.record("no sequence for \(old) -> \(new)")
        return
      }
      var cached: [UInt64] = old & 1 == 1 ? [old] : []
      var current = old
      while let step = sequence.nextStep() {
        switch step {
        case .store(let value):
          current = value
          if value & 1 == 1 {
            for other in cached where other != value {
              let bothLeaves = other & 3 == 1 && value & 3 == 1
              if !bothLeaves || (other ^ value) & conflict != 0 {
                Issue.record("conflict: \(other) cached while storing \(value)")
                return
              }
            }
            cached.append(value)
          }
        case .invalidate:
          cached = current & 1 == 1 ? [current] : []
        }
      }
      if current != new || cached.contains(where: { $0 != new }) {
        Issue.record("stale translation after \(old) -> \(new)")
        return
      }
    }
  }
  print("live table edit: \(rounds) sequences in \(elapsed)")
  #expect(elapsed < .seconds(20))
}
