import Testing

@testable import TarwinHV

private func withRing(
  pages: UInt64 = 1024, words: Int = 128,
  _ body: (inout DirtyRing, UnsafeMutableBufferPointer<UInt64>) -> Void
) {
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words)
  storage.initialize(repeating: .max)
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var ring = DirtyRing(storage: storage, pages: pages) else {
    Issue.record("valid ring rejected")
    return
  }
  body(&ring, storage)
}

@Test func dirtyRingRejectsBadShapeAndRangeWithoutPublishing() {
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 256)
  storage.initialize(repeating: 0)
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  #expect(DirtyRing(storage: storage, pages: 0) == nil)
  #expect(DirtyRing(storage: .init(rebasing: storage[..<126]), pages: 1) == nil)
  #expect(DirtyRing(storage: .init(rebasing: storage[..<192]), pages: 1) == nil)  // 96, not a power of two
  withRing { ring, memory in
    #expect(memory.allSatisfy { $0 == 0 })
    let zero = ring.publish(firstPage: 0, count: 0)
    let beyond = ring.publish(firstPage: 1023, count: 2)
    let outside = ring.publish(firstPage: 1024, count: 1)
    #expect(!zero && !beyond && !outside)
    #expect(ring.empty && ring.used == 0)
  }
}

@Test func dirtyRingPreflightsCapacityAndNeverOverwritesUnconsumedPages() {
  withRing { ring, memory in
    let first = ring.publish(firstPage: 10, count: 40)
    let second = ring.publish(firstPage: 100, count: 24)
    #expect(first && second && ring.used == 64)
    let full = ring.publish(firstPage: 200, count: 1)
    #expect(!full && ring.used == 64)
    #expect(memory[0] == 10 && memory[1] == 1 && memory[126] == 123 && memory[127] == 64)
    var emitted: [(UInt64, UInt64)] = []
    var failAt: UInt64 = .max
    func drain(_ limit: UInt64) -> Bool {
      ring.drain(limit: limit) { page, sequence in
        guard sequence != failAt else { return false }
        emitted.append((page, sequence))
        return true
      }
    }
    failAt = 1
    let refused = drain(1)
    #expect(!refused && emitted.isEmpty && ring.used == 64)
    failAt = .max
    let one = drain(1)
    #expect(one && emitted.count == 1 && emitted[0] == (10, 1) && ring.used == 63)
    let wrapped = ring.publish(firstPage: 200, count: 1)
    #expect(wrapped && ring.used == 64)
    let rest = drain(64)
    #expect(rest && emitted.count == 65 && ring.empty)
    #expect(emitted[1] == (11, 2) && emitted[62] == (122, 63))
    #expect(emitted[63] == (123, 64) && emitted[64] == (200, 65))
  }
}

@Test func dirtyRingAcknowledgementUsesCopiedFrontierAndCannotMoveBackward() {
  withRing { ring, _ in
    let published = ring.publish(firstPage: 40, count: 3)
    #expect(published)
    let backwards = ring.acknowledge(copiedFrontier: .max)
    #expect(!backwards && ring.used == 3)
    let halfway = ring.acknowledge(copiedFrontier: 2)
    #expect(halfway && ring.used == 1)
    let backward = ring.acknowledge(copiedFrontier: 1)
    #expect(!backward && ring.used == 1)
    var seen: [UInt64] = []
    let drained = ring.drain(limit: 2) { page, sequence in
      seen.append(page)
      return sequence == 3
    }
    #expect(drained && seen == [42] && ring.empty)
  }
}

@Test func dirtyRingCorruptionSealsProducerAndConsumer() {
  withRing { ring, memory in
    let published = ring.publish(firstPage: 5, count: 2)
    #expect(published)
    memory[1] = 99  // first entry's sequence no longer matches the frontier
    var emitted = false
    let drained = ring.drain(limit: 1) { _, _ in
      emitted = true
      return true
    }
    #expect(!drained && !emitted && !ring.valid)
    let emptyDrain = ring.drain(limit: 0) { _, _ in true }
    let publish = ring.publish(firstPage: 7, count: 1)
    #expect(!emptyDrain && !publish && ring.used == 2)
  }
}
