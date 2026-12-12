import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The allocation-free staging itself (decision NET-042); the array form's
/// steering behavior is covered by `RssIngressTests`.
final class RssLanesTests: XCTestCase {
  private func words(_ count: Int) -> UnsafeMutableBufferPointer<UInt64> {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    return words
  }

  private func lanes(queues: Int, capacity: Int) -> (RssLanes, UnsafeMutableBufferPointer<UInt64>) {
    let storage = words(RssLanes.storageWords(capacity: capacity, queueCount: queues)!)
    let key = RssKey((0..<40).map { UInt8($0 * 5 + 3) })
    return (RssLanes(formatting: storage, key: key, queueCount: queues, capacity: capacity)!, storage)
  }

  private func inputLanes(
    queues: Int, capacity: Int, frameBytes: Int
  ) -> (RssInputLanes, UnsafeMutableBufferPointer<UInt64>, UnsafeMutableRawBufferPointer) {
    let storage = words(RssLanes.storageWords(capacity: capacity, queueCount: queues)!)
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: RssInputLanes.byteStorageCount(capacity: capacity, frameBytes: frameBytes)!,
      alignment: 8)
    let key = RssKey((0..<40).map { UInt8($0 * 5 + 3) })
    let lanes = RssInputLanes(
      formatting: storage, bytes: bytes, key: key, queueCount: queues,
      capacity: capacity, frameBytes: frameBytes)!
    return (lanes, storage, bytes)
  }

  /// A frame with no transport tuple stays on the lane it arrived on.
  private func stage(_ lanes: RssLanes, _ queue: Int, tunnel: UInt64? = nil) -> RssStaging {
    [UInt8]([0x00]).withPacketBytes {
      lanes.enqueue($0, arrivalQueue: queue, offloads: 5, segmentSize: 9, tunnel: tunnel)
    }
  }

  func testStorageShorterThanStatedIsRefused() {
    let needed = RssLanes.storageWords(capacity: 8, queueCount: 4)!
    let storage = words(needed)
    defer { storage.deallocate() }
    let key = RssKey((0..<40).map { UInt8($0) })
    let short = UnsafeMutableBufferPointer(rebasing: storage[0..<needed - 1])
    XCTAssertNil(RssLanes(formatting: short, key: key, queueCount: 4, capacity: 8))
    XCTAssertNotNil(RssLanes(formatting: storage, key: key, queueCount: 4, capacity: 8))
    XCTAssertNil(RssLanes.storageWords(capacity: 0, queueCount: 4))
    XCTAssertNil(RssLanes.storageWords(capacity: 8, queueCount: 0))
    XCTAssertNil(RssLanes.storageWords(capacity: 8, queueCount: 3, indirectionCount: 3))
  }

  func testAFullStagingRefusesWithoutChangingAnythingAndFreedSlotsAreReused() {
    let (lanes, storage) = lanes(queues: 2, capacity: 3)
    defer { storage.deallocate() }
    var names = Set<Int>()
    for _ in 0..<3 {
      guard case .staged(let name) = stage(lanes, 1) else { return XCTFail("refused") }
      names.insert(name)
    }
    XCTAssertEqual(names.count, 3)
    XCTAssertEqual(stage(lanes, 1), .full)
    XCTAssertEqual(stage(lanes, 2), .unknownQueue)
    XCTAssertEqual(lanes.pending, 3)
    let first = lanes.dequeue()!
    guard case .staged(let again) = stage(lanes, 0) else { return XCTFail("refused") }
    XCTAssertEqual(again, first.name)
    XCTAssertEqual(lanes.pending, 3)
  }

  func testAFrameComesBackWithWhatItWasStagedWith() {
    let (lanes, storage) = lanes(queues: 4, capacity: 4)
    defer { storage.deallocate() }
    guard case .staged(let a) = stage(lanes, 3, tunnel: 0),
      case .staged(let b) = stage(lanes, 3)
    else { return XCTFail("refused") }
    let first = lanes.dequeue()!, second = lanes.dequeue()!
    XCTAssertEqual(
      first,
      RssStagedFrame(
        name: a, byteCount: 1, arrivalQueue: 3, steeringQueue: 3, offloads: 5, segmentSize: 9,
        tunnel: 0))
    XCTAssertEqual(second.name, b)
    XCTAssertNil(second.tunnel)
    XCTAssertNil(lanes.dequeue())
  }

  func testInputStagingRefusesBadGeometryAndOverlargeFrames() {
    XCTAssertNil(RssInputLanes.byteStorageCount(capacity: 0, frameBytes: 8))
    XCTAssertNil(RssInputLanes.byteStorageCount(capacity: 2, frameBytes: 0))
    let wordCount = RssLanes.storageWords(capacity: 2, queueCount: 1)!
    let storage = words(wordCount)
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 8)
    defer {
      bytes.deallocate()
      storage.deallocate()
    }
    let short = UnsafeMutableRawBufferPointer(rebasing: bytes[0..<15])
    XCTAssertNil(
      RssInputLanes(
        formatting: storage, bytes: short, key: nil, queueCount: 1,
        capacity: 2, frameBytes: 8))
    let lanes = RssInputLanes(
      formatting: storage, bytes: bytes, key: nil, queueCount: 1,
      capacity: 2, frameBytes: 8)!
    let large = [UInt8](repeating: 1, count: 9)
    let staging = large.withPacketBytes { lanes.enqueue($0, arrivalQueue: 0) }
    XCTAssertEqual(staging, .frameTooLarge)
    XCTAssertEqual(lanes.pending, 0)
  }

  func testInputStagingCopiesBytesAndCarriesTheCompletionFacts() {
    let (lanes, storage, bytes) = inputLanes(queues: 2, capacity: 2, frameBytes: 16)
    defer {
      bytes.deallocate()
      storage.deallocate()
    }
    let packet = [UInt8]([0, 1, 2, 3, 4])
    let staging = packet.withPacketBytes {
      lanes.enqueue($0, arrivalQueue: 1, offloads: 5, segmentSize: 9, tunnel: 22)
    }
    guard case .staged = staging else { return XCTFail("refused") }
    var mutated = false
    let seen = lanes.withOldest { input -> Bool in
      input.mutableBytes[0] = 0xaa
      mutated = true
      return input.bytes.count == packet.count && input.bytes[0] == 0xaa
        && input.bytes[1] == 1 && input.bytes[4] == 4
        && input.arrivalQueue == 1 && input.steeringQueue == 1
        && input.offloads == 5 && input.segmentSize == 9 && input.tunnel == 22
    }
    XCTAssertEqual(seen, true)
    XCTAssertTrue(mutated)
    XCTAssertNil(lanes.withOldest { _ in () })
  }

  /// The frame being consumed stays occupied while input synchronously
  /// injects another frame, so the nested delivery cannot reuse its bytes.
  func testInputStagedDuringConsumptionCannotOverwriteTheFrameBeingRead() {
    let (lanes, storage, bytes) = inputLanes(queues: 1, capacity: 2, frameBytes: 8)
    defer {
      bytes.deallocate()
      storage.deallocate()
    }
    let first = [UInt8]([0, 7])
    let second = [UInt8]([0, 9])
    _ = first.withPacketBytes { lanes.enqueue($0, arrivalQueue: 0) }
    var nested = false
    lanes.withOldest { input in
      nested = second.withPacketBytes {
        if case .staged = lanes.enqueue($0, arrivalQueue: 0) { return true }
        return false
      }
      XCTAssertEqual(input.bytes[1], 7)
    }
    XCTAssertTrue(nested)
    let next = lanes.withOldest { input in input.bytes[1] }
    XCTAssertEqual(next, 9)
    XCTAssertNil(lanes.withOldest { _ in () })
  }

  /// Staging and consuming a fixed-size frame cost the same with one frame
  /// waiting as with many frames spread over lanes; only the bytes copied
  /// may cost anything, never the population already staged.
  func testInputStagingAndConsumingCostDoesNotGrowWithWhatWaits() {
    func cost(queues: Int, waiting: Int) -> UInt64 {
      let (lanes, storage, bytes) = inputLanes(queues: queues, capacity: waiting + 8, frameBytes: 64)
      defer {
        bytes.deallocate()
        storage.deallocate()
      }
      let packet = [UInt8](repeating: 3, count: 32)
      for i in 0..<waiting {
        _ = packet.withPacketBytes { lanes.enqueue($0, arrivalQueue: i % queues) }
      }
      let rounds = 100_000
      let start = DispatchTime.now().uptimeNanoseconds
      for i in 0..<rounds {
        _ = packet.withPacketBytes { lanes.enqueue($0, arrivalQueue: i % queues) }
        _ = lanes.withOldest { _ in () }
      }
      return (DispatchTime.now().uptimeNanoseconds - start) / UInt64(rounds)
    }
    let small = cost(queues: 1, waiting: 1)
    let large = cost(queues: 512, waiting: 20_000)
    print("RssInputLanes stage+consume: \(small) ns with 1 waiting, \(large) ns with 20000 on 512 lanes")
    XCTAssertLessThan(large, small * 20 + 2_000)
  }

  /// Against a plain model: per-lane FIFOs taken round-robin from the lane
  /// after the last one served, across more lanes than one bitmap word.
  func testAgreesWithPerLaneFifosTakenRoundRobinThroughChurn() {
    let queues = 256
    let (lanes, storage) = lanes(queues: queues, capacity: 512)
    defer { storage.deallocate() }
    var model = Array(repeating: [Int](), count: queues)
    var next = 0
    var random: UInt64 = 0x9e37_79b9_7f4a_7c15
    func roll() -> Int {
      random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int(random >> 33)
    }
    for step in 0..<20_000 {
      // Fill, then drain, in long alternating runs so lanes empty and refill.
      let filling = (step / 700) % 2 == 0 ? roll() % 4 != 0 : roll() % 4 == 0
      if filling {
        let lane = roll() % 3 == 0 ? roll() % queues : (roll() % 5) * 61
        switch stage(lanes, lane) {
        case .staged(let name): model[lane].append(name)
        case .full: XCTAssertEqual(model.reduce(0) { $0 + $1.count }, 512)
        case .unknownQueue: XCTFail("lane refused")
        }
      } else {
        var expected: (Int, Int)?
        for offset in 0..<queues {
          let lane = (next + offset) % queues
          if let name = model[lane].first {
            expected = (lane, name)
            model[lane].removeFirst()
            next = (lane + 1) % queues
            break
          }
        }
        let got = lanes.dequeue()
        XCTAssertEqual(got?.steeringQueue, expected?.0)
        XCTAssertEqual(got?.name, expected?.1)
      }
    }
    XCTAssertEqual(lanes.pending, model.reduce(0) { $0 + $1.count })
  }

  func testMovingToLargerStorageKeepsNamesLaneOrderAndTheTurn() {
    let (small, smallStorage) = lanes(queues: 4, capacity: 4)
    let (large, largeStorage) = lanes(queues: 4, capacity: 16)
    let (other, otherStorage) = lanes(queues: 8, capacity: 16)
    defer {
      smallStorage.deallocate()
      largeStorage.deallocate()
      otherStorage.deallocate()
    }
    var staged: [Int] = []
    for lane in [2, 0, 2, 3] {
      guard case .staged(let name) = stage(small, lane) else { return XCTFail("refused") }
      staged.append(name)
    }
    XCTAssertEqual(small.dequeue()?.name, staged[1])  // lane 0; the turn passes to lane 1
    XCTAssertFalse(small.move(into: other))
    XCTAssertEqual(small.pending, 3)
    XCTAssertTrue(small.move(into: large))
    XCTAssertEqual(small.pending, 0)
    XCTAssertNil(small.dequeue())
    XCTAssertEqual(large.pending, 3)
    // Room for thirteen more, none under a name still in use.
    var names = Set([staged[0], staged[2], staged[3]])
    for _ in 0..<13 {
      guard case .staged(let name) = stage(large, 1) else { return XCTFail("refused") }
      XCTAssertTrue(names.insert(name).inserted)
    }
    XCTAssertEqual(stage(large, 1), .full)
    XCTAssertEqual(large.dequeue()?.steeringQueue, 1)
    XCTAssertEqual(large.dequeue()?.name, staged[0])
    XCTAssertEqual(large.dequeue()?.name, staged[3])
    XCTAssertEqual(large.dequeue()?.steeringQueue, 1)
    XCTAssertEqual(large.dequeue()?.name, staged[2])
    // The emptied staging is usable again.
    XCTAssertNotEqual(stage(small, 0), .full)
  }

  func testAttachingFindsWhatWasStaged() {
    let (lanes, storage) = lanes(queues: 2, capacity: 4)
    defer { storage.deallocate() }
    guard case .staged(let name) = stage(lanes, 1) else { return XCTFail("refused") }
    let attached = RssLanes(attaching: storage, key: lanes.key)!
    XCTAssertEqual(attached.dequeue()?.name, name)
    XCTAssertEqual(lanes.pending, 0)
    let short = UnsafeMutableBufferPointer(rebasing: storage[0..<storage.count - 1])
    XCTAssertNil(RssLanes(attaching: short, key: lanes.key))
  }

  /// Staging and taking cost the same with one frame waiting on one lane as
  /// with a hundred thousand spread over four thousand.
  func testStagingAndTakingCostDoesNotGrowWithWhatWaits() {
    func cost(queues: Int, waiting: Int) -> UInt64 {
      let (lanes, storage) = lanes(queues: queues, capacity: waiting + 8)
      defer { storage.deallocate() }
      for i in 0..<waiting { _ = stage(lanes, i % queues) }
      let rounds = 200_000
      let start = DispatchTime.now().uptimeNanoseconds
      for i in 0..<rounds {
        _ = stage(lanes, i % queues)
        _ = lanes.dequeue()
      }
      return (DispatchTime.now().uptimeNanoseconds - start) / UInt64(rounds)
    }
    let small = cost(queues: 1, waiting: 1)
    let large = cost(queues: 4096, waiting: 100_000)
    print("RssLanes stage+take: \(small) ns with 1 waiting, \(large) ns with 100000 on 4096 lanes")
    XCTAssertLessThan(large, small * 20 + 2_000)
  }
}
