import XCTest
@testable import TarwinLoader

private func sharingCacheKey(
  _ value: UInt32, year: UInt8 = 26, month: UInt8 = 11, week: UInt8 = 1
) -> ImageSharingKey {
  let train = LoaderTrainVersion(year: year, month: month, week: week)!
  return ImageSharingKey(
    buildID: BlakeCv(
      w0: value, w1: 0x1111_1111, w2: 0x2222_2222, w3: 0x3333_3333,
      w4: 0x4444_4444, w5: 0x5555_5555, w6: 0x6666_6666, w7: 0x7777_7777),
    runningTrain: train)
}

private func insertedIndex(_ outcome: ImageSharingCacheAcquire) -> Int? {
  switch outcome {
  case .existing(let index), .inserted(let index): return index
  case .full, .invalid: return nil
  }
}

final class ImageSharingCacheTests: XCTestCase {
  func testSameTrainAndImageReuseOneBackingWhileTrainOrImageDoesNot() {
    var nodes = [ImageSharingCacheNode](repeating: ImageSharingCacheNode(), count: 4)
    nodes.withUnsafeMutableBufferPointer { storage in
      var cache = ImageSharingCache(nodes: storage)
      let key = sharingCacheKey(10)
      var closureCalls = 0

      let first = cache.acquireVerifiedReady(key) {
        closureCalls += 1
        return 77
      }
      XCTAssertEqual(first, .inserted(0))
      XCTAssertEqual(cache.count, 1)
      XCTAssertEqual(cache.references(at: 0), 1)
      XCTAssertEqual(cache.backingToken(at: 0), 77)

      let second = cache.acquireVerifiedReady(key) {
        closureCalls += 1
        return 88
      }
      XCTAssertEqual(second, .existing(0))
      XCTAssertEqual(cache.references(at: 0), 2)
      XCTAssertEqual(cache.backingToken(at: 0), 77)
      XCTAssertEqual(closureCalls, 1, "reuse must not produce duplicate backing")

      let otherTrain = cache.acquireVerifiedReady(sharingCacheKey(10, week: 2)) { 99 }
      XCTAssertNotEqual(insertedIndex(otherTrain), 0)
      let otherImage = cache.acquireVerifiedReady(sharingCacheKey(11)) { 111 }
      XCTAssertNotEqual(insertedIndex(otherImage), 0)
      XCTAssertEqual(cache.count, 3)
      XCTAssertTrue(cache.validate())
    }
  }

  func testFullAndInvalidBackingDoNotConsumeNodesOrInvokeBackingUnnecessarily() {
    var nodes = [ImageSharingCacheNode](repeating: ImageSharingCacheNode(), count: 1)
    nodes.withUnsafeMutableBufferPointer { storage in
      var cache = ImageSharingCache(nodes: storage)
      XCTAssertEqual(cache.acquireVerifiedReady(sharingCacheKey(1)) { 0 }, .invalid)
      XCTAssertEqual(cache.count, 0)
      XCTAssertTrue(cache.validate())

      XCTAssertEqual(cache.acquireVerifiedReady(sharingCacheKey(1)) { 5 }, .inserted(0))
      var invoked = false
      XCTAssertEqual(cache.acquireVerifiedReady(sharingCacheKey(2)) {
        invoked = true
        return 6
      }, .full)
      XCTAssertFalse(invoked, "a full cache must not create backing it cannot retain")
      XCTAssertEqual(cache.count, 1)
      XCTAssertTrue(cache.validate())
    }
  }

  func testReleaseAndEvictionKeepBackingUntilUnreferencedThenReuseNode() {
    var nodes = [ImageSharingCacheNode](repeating: ImageSharingCacheNode(), count: 3)
    nodes.withUnsafeMutableBufferPointer { storage in
      var cache = ImageSharingCache(nodes: storage)
      let key = sharingCacheKey(7)
      XCTAssertEqual(cache.acquireVerifiedReady(key) { 42 }, .inserted(0))
      XCTAssertEqual(cache.acquireVerifiedReady(key) { 43 }, .existing(0))
      XCTAssertFalse(cache.evictUnreferenced(at: 0))
      XCTAssertTrue(cache.release(at: 0))
      XCTAssertFalse(cache.evictUnreferenced(at: 0), "one mapping reference remains")
      XCTAssertTrue(cache.release(at: 0))
      XCTAssertFalse(cache.release(at: 0), "cannot release a reference twice")
      XCTAssertTrue(cache.evictUnreferenced(at: 0))
      XCTAssertNil(cache.find(key))
      XCTAssertNil(cache.backingToken(at: 0))
      XCTAssertEqual(cache.count, 0)
      XCTAssertTrue(cache.validate())

      XCTAssertEqual(cache.acquireVerifiedReady(key) { 52 }, .inserted(0))
      XCTAssertEqual(cache.backingToken(at: 0), 52)
      XCTAssertTrue(cache.validate())
    }
  }

  func testSequentialAdversarialOrderStaysBalancedAndEvictionsPreserveExactLookup() {
    let count = 1024
    var nodes = [ImageSharingCacheNode](repeating: ImageSharingCacheNode(), count: count)
    nodes.withUnsafeMutableBufferPointer { storage in
      var cache = ImageSharingCache(nodes: storage)
      var indices: [Int] = []
      indices.reserveCapacity(count)
      for value in 0..<UInt32(count) {
        let outcome = cache.acquireVerifiedReady(sharingCacheKey(value)) { UInt64(value) + 1 }
        guard let index = insertedIndex(outcome) else {
          XCTFail("insertion \(value) failed: \(outcome)")
          return
        }
        indices.append(index)
      }
      XCTAssertEqual(cache.count, count)
      XCTAssertTrue(cache.validate())
      for value in [0, 1, UInt32(count / 2), UInt32(count - 1)] {
        let index = cache.find(sharingCacheKey(value))
        XCTAssertNotNil(index)
        XCTAssertEqual(cache.backingToken(at: index!), UInt64(value) + 1)
      }

      // Evict every third key in an order that exercises both successor and
      // leaf deletion, then prove every remaining exact identity still resolves.
      for value in stride(from: 0, to: UInt32(count), by: 3) {
        let key = sharingCacheKey(value)
        let index = cache.find(key)!
        XCTAssertTrue(cache.release(at: index))
        XCTAssertTrue(cache.evictUnreferenced(at: index))
      }
      XCTAssertTrue(cache.validate())
      for value in 0..<UInt32(count) {
        let found = cache.find(sharingCacheKey(value))
        if value % 3 == 0 {
          XCTAssertNil(found)
        } else {
          XCTAssertNotNil(found)
          XCTAssertEqual(cache.backingToken(at: found!), UInt64(value) + 1)
        }
      }
    }
  }

  func testPseudoRandomInsertionAndEvictionOrderPreservesAVLInvariants() {
    let count = 512
    var nodes = [ImageSharingCacheNode](repeating: ImageSharingCacheNode(), count: count)
    nodes.withUnsafeMutableBufferPointer { storage in
      var cache = ImageSharingCache(nodes: storage)
      // Odd strides are permutations modulo 512. They interleave high and low
      // keys rather than arriving in either sorted order used by the fixed test.
      for rank in 0..<UInt32(count) {
        let value = (rank &* 173 &+ 29) % UInt32(count)
        XCTAssertNotNil(insertedIndex(cache.acquireVerifiedReady(sharingCacheKey(value)) {
          UInt64(value) + 1
        }))
        if rank % 32 == 31 { XCTAssertTrue(cache.validate()) }
      }
      XCTAssertTrue(cache.validate())

      var removed = [Bool](repeating: false, count: count)
      for rank in 0..<UInt32(count) {
        let value = (rank &* 241 &+ 87) % UInt32(count)
        let key = sharingCacheKey(value)
        guard let index = cache.find(key) else {
          XCTFail("missing key \(value) before eviction")
          return
        }
        XCTAssertTrue(cache.release(at: index))
        XCTAssertTrue(cache.evictUnreferenced(at: index))
        removed[Int(value)] = true
        XCTAssertTrue(cache.validate())
        for probe in 0..<UInt32(8) {
          let remaining = (value &+ probe &+ 1) % UInt32(count)
          if !removed[Int(remaining)] {
            XCTAssertNotNil(cache.find(sharingCacheKey(remaining)))
          }
        }
      }
      XCTAssertEqual(cache.count, 0)
      XCTAssertTrue(cache.validate())
    }
  }

  func testKeyOrderingIncludesEveryDigestWord() {
    var nodes = [ImageSharingCacheNode](repeating: ImageSharingCacheNode(), count: 16)
    nodes.withUnsafeMutableBufferPointer { storage in
      var cache = ImageSharingCache(nodes: storage)
      let train = LoaderTrainVersion(year: 26, month: 11, week: 1)!
      var words: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 8]
      for lane in 0..<8 {
        var changed = words
        changed[lane] += 0x100
        let base = ImageSharingKey(
          buildID: BlakeCv(
            w0: words[0], w1: words[1], w2: words[2], w3: words[3],
            w4: words[4], w5: words[5], w6: words[6], w7: words[7]),
          runningTrain: train)
        let other = ImageSharingKey(
          buildID: BlakeCv(
            w0: changed[0], w1: changed[1], w2: changed[2], w3: changed[3],
            w4: changed[4], w5: changed[5], w6: changed[6], w7: changed[7]),
          runningTrain: train)
        if lane == 0 {
          XCTAssertEqual(cache.acquireVerifiedReady(base) { 100 }, .inserted(0))
        }
        if cache.find(base) == nil {
          XCTAssertEqual(cache.acquireVerifiedReady(base) { 100 }, .inserted(0))
        }
        let outcome = cache.acquireVerifiedReady(other) { UInt64(200 + lane) }
        XCTAssertNotNil(insertedIndex(outcome), "digest word \(lane) did not participate in identity")
        words = changed
      }
      XCTAssertTrue(cache.validate())
    }
  }
}
