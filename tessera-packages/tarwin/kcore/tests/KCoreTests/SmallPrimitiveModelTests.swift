import KCore
import Testing

private struct SplitMix {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    z ^= z >> 31
    return z
  }
}

@Test func contextIDSpaceChurnMatchesLowestFreeFirstReference() {
  // A reference model over a plain boolean array decides what the bounded
  // identity space must hand out under random allocate/release churn: the
  // lowest free identity every time, never a duplicate, and exhaustion
  // exactly when every identity is live. Capacities cross the word boundary
  // in both directions so spare-bit handling is exercised.
  for capacity in [1, 63, 64, 65, 129, 1024] {
    let words = ContextIDSpace.bitWordCount(forCapacity: capacity)
    let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words)
    let summary = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: ContextIDSpace.summaryWordCount(forCapacity: capacity))
    defer {
      storage.deallocate()
      summary.deallocate()
    }
    guard var space = ContextIDSpace(bits: storage, summary: summary, capacity: capacity) else {
      Issue.record("capacity \(capacity) refused")
      continue
    }
    var reference = [Bool](repeating: false, count: capacity)
    var random = SplitMix(state: UInt64(capacity) &* 0x2545_f491_4f6c_dd1d)
    var live: [UInt16] = []
    var steps = 0
    while steps < 4_000 {
      if live.isEmpty || (live.count < capacity && random.next() & 1 == 0) {
        let before = space.activeCount
        guard let id = space.allocate() else {
          #expect(live.count == capacity)
          #expect(before == capacity)
          steps += 1
          continue
        }
        // Lowest free identity is exact: nothing below id may be free.
        var lowestFree = 0
        while lowestFree < capacity, reference[lowestFree] { lowestFree += 1 }
        #expect(Int(id) == lowestFree)
        #expect(!reference[Int(id)])
        reference[Int(id)] = true
        live.append(id)
      } else {
        let index = Int(random.next() % UInt64(live.count))
        let id = live.remove(at: index)
        let released = space.release(id)
        #expect(released)
        #expect(reference[Int(id)])
        reference[Int(id)] = false
        // Releasing twice is refused and changes nothing.
        let repeated = space.release(id)
        #expect(!repeated)
        #expect(!reference[Int(id)])
      }
      steps += 1
    }
    let liveCount = live.count
    let valid = space.validate()
    #expect(space.activeCount == liveCount)
    #expect(valid)
  }
}

@Test func fixedRingMatchesArrayModelAcrossCapacitiesAndWraps() {
  // Every operation sequence is decided by the model first, so the ring's
  // exact FIFO ordering, fullness refusal and wrap behavior are compared
  // rather than reconstructed. Small capacities make head wrap the common
  // case rather than an accident.
  for capacity in 1...8 {
    var raw = [UInt64](repeating: 0, count: capacity)
    raw.withUnsafeMutableBufferPointer { storage in
      var ring = FixedRing(storage: storage)
      var model: [UInt64] = []
      var random = SplitMix(state: UInt64(capacity) &* 0x9e37_79b9_7f4a_7c15)
      var nextValue: UInt64 = 0
      var steps = 0
      var mismatches = 0
      while steps < 2_000 {
        let choice = random.next() % 5
        if choice == 0 {
          let pushed = ring.push(nextValue)
          if model.count < capacity {
            if !pushed { mismatches += 1 }
            model.append(nextValue)
            nextValue &+= 1
          } else if pushed {
            mismatches += 1
          }
        } else if choice == 1 {
          let popped = ring.popFirst()
          if model.isEmpty {
            if popped != nil { mismatches += 1 }
          } else if popped != model.removeFirst() {
            mismatches += 1
          }
        } else if choice == 2 {
          let peeked = ring.peekFirst()
          if peeked != model.first { mismatches += 1 }
        } else if choice == 3 {
          let offered = Int(random.next() % UInt64(capacity + 3))
          let values = (0..<offered).map { nextValue &+ UInt64($0) }
          let accepted = values.withUnsafeBufferPointer { ring.pushBatch($0) }
          let expected = min(offered, capacity - model.count)
          if accepted != expected { mismatches += 1 }
          for index in 0..<min(accepted, offered) { model.append(values[index]) }
          nextValue &+= UInt64(accepted)
        } else {
          let requested = Int(random.next() % UInt64(capacity + 3))
          var output = [UInt64](repeating: .max, count: requested)
          let removed = output.withUnsafeMutableBufferPointer { ring.popBatch(into: $0) }
          let expected = min(requested, model.count)
          if removed != expected { mismatches += 1 }
          for index in 0..<min(removed, requested) {
            if output[index] != model[index] { mismatches += 1 }
          }
          for index in removed..<requested where output[index] != .max {
            mismatches += 1
          }
          if removed <= model.count { model.removeFirst(removed) }
        }
        if ring.count != model.count { mismatches += 1 }
        if ring.isEmpty != model.isEmpty { mismatches += 1 }
        if ring.isFull != (model.count == capacity) { mismatches += 1 }
        steps += 1
      }
      // Drain must yield the model's remainder in exact FIFO order.
      while let expected = model.first {
        let popped = ring.popFirst()
        if popped != expected { mismatches += 1 }
        model.removeFirst()
      }
      if ring.popFirst() != nil { mismatches += 1 }
      #expect(mismatches == 0)
    }
  }
}

@Test func contextIDSpaceWordBoundaryCapacitiesExposeNoSpareBits() {
  // A capacity that is not a multiple of 64 leaves spare bits in the final
  // word. Those bits are not identities: the space must exhaust exactly at
  // capacity and must never hand out or contain an identity above it.
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  let summary = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: ContextIDSpace.summaryWordCount(forCapacity: 65))
  defer {
    storage.deallocate()
    summary.deallocate()
  }
  guard var space = ContextIDSpace(bits: storage, summary: summary, capacity: 65) else {
    Issue.record("init")
    return
  }
  var ids: [UInt16] = []
  while let id = space.allocate() { ids.append(id) }
  #expect(ids.count == 65)
  #expect(ids.last == 64)
  let aboveCapacity = space.contains(65)
  let releaseSpare = space.release(66)
  #expect(!aboveCapacity)
  #expect(!releaseSpare)
  let releasedHigh = space.release(64)
  let refilled = space.allocate()
  #expect(releasedHigh)
  #expect(refilled == 64)
  let exhaustedAgain = space.allocate()
  let validAfterExhaustion = space.validate()
  #expect(exhaustedAgain == nil)
  #expect(validAfterExhaustion)
}
