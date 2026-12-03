@testable import TarwinMM
import Testing

@Test func treePathReturnsWhatWasPushedLastFirstUpToItsCapacity() {
  var path = TreePath()
  #expect(path.isEmpty)
  #expect(path.pop() == nil)
  for value in 0..<TreePath.capacity { path.push(value &* 7 &- 3) }
  #expect(path.count == TreePath.capacity)
  for value in (0..<TreePath.capacity).reversed() { #expect(path.pop() == value &* 7 &- 3) }
  #expect(path.isEmpty)
  #expect(path.pop() == nil)
}

/// The ordered indexes keep their way down a tree in a `TreePath` instead of
/// recursing. Whatever order records arrive and leave in, the index answers
/// exactly what a plain model answers, and a lookup stays logarithmic: the
/// tree was rebalanced on the way back up the path.
@Test func orderedIndexStaysExactAndBalancedThroughSortedAndScatteredChurn() {
  let count = 4096
  let size = UInt64(2 * 1024 * 1024)
  let origin = UInt64(1) << 40
  // An AVL tree of `count` records is at most 1.45 log2(count + 2) deep.
  let depthBound = 18
  var storage = [LargePageTranslationSlot](repeating: LargePageTranslationSlot(), count: count)
  storage.withUnsafeMutableBufferPointer { slots in
    var tracker = LargePageTranslationTracker(slots: slots)
    var present = [Bool](repeating: false, count: count)
    func proof(_ ordinal: Int) -> LargePagePromotionProof {
      LargePagePromotionProof(
        base: origin + UInt64(ordinal) * size, kind: .x64Page2MiB, size: size)
    }
    func agrees(_ tracker: inout LargePageTranslationTracker, _ present: [Bool]) -> Bool {
      var live = 0
      for ordinal in 0..<count {
        let found = tracker.translation(at: origin + UInt64(ordinal) * size + 4096)
        guard tracker.lastLookupProbes <= depthBound else { return false }
        if present[ordinal] {
          live += 1
          guard let found, found.base == origin + UInt64(ordinal) * size else { return false }
        } else if found != nil {
          return false
        }
      }
      return tracker.liveCount() == live
    }

    // Ascending arrival is the order that rotates at every level.
    for ordinal in 0..<count {
      let promoted = tracker.promote(proof(ordinal), architecture: .x64)
      #expect(promoted)
      present[ordinal] = true
    }
    #expect(agrees(&tracker, present))

    // Leave and come back in a scattered order, several times over.
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    for _ in 0..<(count * 6) {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      let ordinal = Int((state >> 33) % UInt64(count))
      if present[ordinal] {
        var seen = 0
        let split = tracker.splitIntersecting(
          base: origin + UInt64(ordinal) * size, length: size
        ) { base, _, _ in
          if base == origin + UInt64(ordinal) * size { seen += 1 }
        }
        #expect(split == 1 && seen == 1)
        present[ordinal] = false
      } else {
        let promoted = tracker.promote(proof(ordinal), architecture: .x64)
        #expect(promoted)
        present[ordinal] = true
      }
    }
    #expect(agrees(&tracker, present))

    // Descending departure empties the index.
    for ordinal in (0..<count).reversed() where present[ordinal] {
      tracker.splitIntersecting(base: origin + UInt64(ordinal) * size, length: size) { _, _, _ in }
      present[ordinal] = false
    }
    #expect(agrees(&tracker, present))
    #expect(tracker.liveCount() == 0)
  }
}
