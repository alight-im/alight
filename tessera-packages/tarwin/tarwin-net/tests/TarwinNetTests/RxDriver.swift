import TarwinNetIPv6
import TarwinDevice
import TarwinIPC
@testable import TarwinNet
import TarwinNetWire
import XCTest

final class RxDriverTests: XCTestCase {
  private func withDriver(
    queueCount: Int = 1,
    slotsPerQueue: Int = 2,
    frameBytes: Int = 2048,
    _ body: (RxDriver, UnsafeMutableRawBufferPointer) -> Void
  ) {
    guard let laneByteCount = NetRxLanes.storageBytes(queueCount: queueCount),
      let pinWordCount = NetRxLanes.pinStorageWords(
        queueCount: queueCount, slotsPerQueue: slotsPerQueue),
      let retryWordCount = RxCompletionRetries.storageWords(
        queues: queueCount, slotsPerQueue: slotsPerQueue)
    else { return XCTFail("no receive driver shape") }
    let laneBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: laneByteCount, alignment: NetRxLanes.laneAlignment)
    let slots = UnsafeMutableBufferPointer<RxSlot>.allocate(
      capacity: queueCount * slotsPerQueue)
    slots.initialize(repeating: RxSlot())
    let pinWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: pinWordCount)
    pinWords.initialize(repeating: 0)
    let pool = UnsafeMutableRawBufferPointer.allocate(
      byteCount: queueCount * slotsPerQueue * frameBytes, alignment: 4096)
    var retryWords = [UInt64](repeating: 0, count: retryWordCount)
    defer {
      pool.deallocate()
      pinWords.deinitialize()
      pinWords.deallocate()
      slots.deinitialize()
      slots.deallocate()
      laneBytes.deallocate()
    }
    retryWords.withUnsafeMutableBufferPointer { retryStorage in
      guard
        let driver = RxDriver(
          formattingLaneBytes: laneBytes, slots: slots, pinWords: pinWords,
          retryWords: retryStorage, pool: pool, queueCount: queueCount,
          slotsPerQueue: slotsPerQueue, frameBytes: frameBytes)
      else { return XCTFail("no receive driver") }
      defer { driver.deinitialize() }
      body(driver, pool)
    }
  }

  private func write(_ bytes: [UInt8], slot: Int, frameBytes: Int, pool: UnsafeMutableRawBufferPointer) {
    bytes.withUnsafeBytes { source in
      UnsafeMutableRawBufferPointer(
        rebasing: pool[slot * frameBytes..<slot * frameBytes + bytes.count]
      ).copyMemory(from: source)
    }
  }

  func testCompletionConsumesExactPoolBytesAndRepostsTheSlot() {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }

    withDriver { driver, pool in
      XCTAssertEqual(driver.fill(queue: 0, ring: &producer) { UInt64($0 + 1) * 4096 }, 2)
      var firstPost = RingRecord(), secondPost = RingRecord()
      XCTAssertEqual(consumer.pop(into: &firstPost), .transferred(notifyPeer: false))
      XCTAssertEqual(consumer.pop(into: &secondPost), .transferred(notifyPeer: false))
      guard let posted = NetFrame(record: firstPost) else { return XCTFail("no post") }

      let wire = [UInt8](repeating: 7, count: 61)
      write(wire, slot: 0, frameBytes: 2048, pool: pool)
      let done = NetFrameDone(
        direction: .receive, queue: 0, id: posted.id, epoch: posted.epoch,
        bytes: UInt32(wire.count))!.record()
      var received: [UInt8]?
      XCTAssertEqual(
        driver.complete(
          queue: 0, record: done, sync: { _ in true }, ring: &producer,
          iovaForSlot: { UInt64($0 + 1) * 4096 },
          consume: { bytes, offloads, segmentSize, tag in
            received = Array(bytes)
            return offloads == 0 && segmentSize == 0 && tag == 0
          }),
        .delivered(bytes: wire.count))
      XCTAssertEqual(received, wire)

      var reposted = RingRecord()
      XCTAssertEqual(consumer.pop(into: &reposted), .transferred(notifyPeer: false))
      XCTAssertEqual(NetFrame(record: reposted)?.iova, 4096)
      XCTAssertEqual(
        driver.complete(
          queue: 0, record: done, sync: { _ in true }, ring: &producer,
          iovaForSlot: { UInt64($0 + 1) * 4096 },
          consume: { _, _, _, _ in true }),
        .rejected)

      // Consumer refusal is loss, never a stall: the second buffer is
      // reposted even though its frame is dropped.
      guard let second = NetFrame(record: secondPost) else { return XCTFail("no second post") }
      write([UInt8](repeating: 8, count: 14), slot: 1, frameBytes: 2048, pool: pool)
      let secondDone = NetFrameDone(
        direction: .receive, queue: 0, id: second.id, epoch: second.epoch, bytes: 14)!.record()
      XCTAssertEqual(
        driver.complete(
          queue: 0, record: secondDone, sync: { _ in true }, ring: &producer,
          iovaForSlot: { UInt64($0 + 1) * 4096 },
          consume: { _, _, _, _ in false }),
        .dropped)
      var secondRepost = RingRecord()
      XCTAssertEqual(consumer.pop(into: &secondRepost), .transferred(notifyPeer: false))
      XCTAssertEqual(NetFrame(record: secondRepost)?.iova, 8192)
    }
  }

  func testSynchronizationRetryDoesNotValidateTheSameCompletionTwice() {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }

    withDriver(slotsPerQueue: 1) { driver, pool in
      XCTAssertEqual(driver.fill(queue: 0, ring: &producer) { UInt64($0 + 1) * 4096 }, 1)
      var request = RingRecord()
      XCTAssertEqual(consumer.pop(into: &request), .transferred(notifyPeer: false))
      guard let posted = NetFrame(record: request) else { return XCTFail("no post") }
      write([UInt8](repeating: 9, count: 14), slot: 0, frameBytes: 2048, pool: pool)
      let done = NetFrameDone(
        direction: .receive, queue: 0, id: posted.id, epoch: posted.epoch, bytes: 14)!.record()
      XCTAssertEqual(
        driver.complete(
          queue: 0, record: done, sync: { _ in false }, ring: &producer,
          iovaForSlot: { UInt64($0 + 1) * 4096 },
          consume: { _, _, _, _ in true }),
        .syncFailed)
      var extra = RingRecord()
      XCTAssertEqual(consumer.pop(into: &extra), .wait)

      var received: [UInt8]?
      XCTAssertEqual(
        driver.complete(
          queue: 0, record: done, sync: { _ in true }, ring: &producer,
          iovaForSlot: { UInt64($0 + 1) * 4096 },
          consume: { bytes, _, _, _ in
            received = Array(bytes)
            return true
          }),
        .delivered(bytes: 14))
      XCTAssertEqual(received, [UInt8](repeating: 9, count: 14))
    }
  }

  func testRecoveryForgetsOldEpochSynchronizationRetries() {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }

    withDriver(slotsPerQueue: 1) { driver, pool in
      let iova: (Int) -> UInt64 = { UInt64($0 + 1) * 4096 }
      XCTAssertEqual(driver.fill(queue: 0, ring: &producer, iovaForSlot: iova), 1)
      var firstPost = RingRecord()
      XCTAssertEqual(consumer.pop(into: &firstPost), .transferred(notifyPeer: false))
      guard let oldPost = NetFrame(record: firstPost) else { return XCTFail("no old post") }
      write([UInt8](repeating: 5, count: 14), slot: 0, frameBytes: 2048, pool: pool)
      let oldDone = NetFrameDone(
        direction: .receive, queue: 0, id: oldPost.id, epoch: oldPost.epoch, bytes: 14)!.record()
      XCTAssertEqual(
        driver.complete(
          queue: 0, record: oldDone, sync: { _ in false }, ring: &producer,
          iovaForSlot: iova, consume: { _, _, _, _ in true }),
        .syncFailed)

      driver.stop()
      var reclaimed: [(Int, UInt64)] = []
      XCTAssertTrue(
        driver.recover(removed: false, drainOldDomain: { true }) {
          reclaimed.append(($0, $1))
        })
      XCTAssertEqual(reclaimed.count, 1)
      XCTAssertEqual(reclaimed[0].0, 0)

      XCTAssertEqual(driver.fill(queue: 0, ring: &producer, iovaForSlot: iova), 1)
      var newPostRecord = RingRecord()
      XCTAssertEqual(consumer.pop(into: &newPostRecord), .transferred(notifyPeer: false))
      guard let newPost = NetFrame(record: newPostRecord) else { return XCTFail("no new post") }
      XCTAssertNotEqual(newPost.epoch, oldPost.epoch)

      // The old completion cannot masquerade as a remembered retry after
      // its epoch and slot were reclaimed.
      XCTAssertEqual(
        driver.complete(
          queue: 0, record: oldDone, sync: { _ in true }, ring: &producer,
          iovaForSlot: iova, consume: { _, _, _, _ in true }),
        .rejected)

      write([UInt8](repeating: 6, count: 14), slot: 0, frameBytes: 2048, pool: pool)
      let newDone = NetFrameDone(
        direction: .receive, queue: 0, id: newPost.id, epoch: newPost.epoch, bytes: 14)!.record()
      var received: [UInt8]?
      XCTAssertEqual(
        driver.complete(
          queue: 0, record: newDone, sync: { _ in true }, ring: &producer,
          iovaForSlot: iova,
          consume: { bytes, _, _, _ in
            received = Array(bytes)
            return true
          }),
        .delivered(bytes: 14))
      XCTAssertEqual(received, [UInt8](repeating: 6, count: 14))
    }
  }
}
