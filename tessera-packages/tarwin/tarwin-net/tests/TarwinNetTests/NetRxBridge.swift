import TarwinNetIPv6
import TarwinDevice
import TarwinIPC
@testable import TarwinNet
import TarwinNetWire
import XCTest

final class NetRxBridgeTests: XCTestCase {
  func testLanesAreOwnerStorageSharedByEveryView() {
    let queueCount = 2, slotsPerQueue = 1
    guard let laneBytesCount = NetRxLanes.storageBytes(queueCount: queueCount),
      let pinWordCount = NetRxLanes.pinStorageWords(
        queueCount: queueCount, slotsPerQueue: slotsPerQueue)
    else { return XCTFail("no lane shape") }
    let laneBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: laneBytesCount, alignment: NetRxLanes.laneAlignment)
    let slots = UnsafeMutableBufferPointer<RxSlot>.allocate(capacity: queueCount * slotsPerQueue)
    slots.initialize(repeating: RxSlot())
    let pinWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: pinWordCount)
    pinWords.initialize(repeating: 0)
    defer {
      pinWords.deinitialize()
      pinWords.deallocate()
      slots.deinitialize()
      slots.deallocate()
      laneBytes.deallocate()
    }
    guard let lanes = NetRxLanes(
      formatting: laneBytes, slots: slots, pinWords: pinWords,
      queueCount: queueCount, slotsPerQueue: slotsPerQueue, maximumFrameBytes: 1514)
    else { return XCTFail("no lanes") }
    defer { lanes.deinitialize() }
    let sameLanes = lanes

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }

    XCTAssertEqual(
      sameLanes.post(queue: 0, pin: 61, iova: 61 * 4096, ring: &producer),
      .transferred(notifyPeer: false))
    // The copied view is the same owner storage: the bridge-wide pin
    // exclusion and the queue's slot state are visible through either one.
    XCTAssertEqual(lanes.post(queue: 1, pin: 61, iova: 61 * 4096, ring: &producer), .wait)
    var record = RingRecord()
    XCTAssertEqual(consumer.pop(into: &record), .transferred(notifyPeer: false))
    let frame = NetFrame(record: record)!
    let done = NetFrameDone(
      direction: .receive, queue: 0, id: frame.id, epoch: frame.epoch, bytes: 700)!.record()
    XCTAssertEqual(lanes.receive(done)?.id, frame.id)
    var delivered = false
    XCTAssertTrue(
      sameLanes.deliver(queue: 0, id: frame.id, sync: { $0 == 61 }) { pin, _, bytes, _, _ in
        delivered = pin == 61 && bytes == 700
      })
    XCTAssertTrue(delivered)
  }

  func testCompletionsAndDeliveriesStayOnTheirHardwareQueue() {
    let raw0 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    let raw1 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer {
      raw0.deallocate()
      raw1.deallocate()
    }
    guard let mapping0 = IoRingMapping(initializing: raw0, count: 64, stride: 64),
      let mapping1 = IoRingMapping(initializing: raw1, count: 64, stride: 64),
      var producer0 = mapping0.endpoint(completion: false, producer: true),
      var consumer0 = mapping0.endpoint(completion: false, producer: false),
      var producer1 = mapping1.endpoint(completion: false, producer: true),
      var consumer1 = mapping1.endpoint(completion: false, producer: false)
    else { return XCTFail("no rings") }

    let bridge = NetRxBridge(queueCount: 2, slotsPerQueue: 1, maximumFrameBytes: 1514)!
    XCTAssertEqual(
      bridge.post(queue: 0, pin: 31, iova: 31 * 4096, ring: &producer0),
      .transferred(notifyPeer: false))
    // One writable DMA pin cannot be live on two hardware queues at once.
    XCTAssertEqual(
      bridge.post(queue: 1, pin: 31, iova: 31 * 4096, ring: &producer1), .wait)
    XCTAssertEqual(
      bridge.post(queue: 1, pin: 32, iova: 32 * 4096, ring: &producer1),
      .transferred(notifyPeer: false))
    XCTAssertNil(bridge.post(queue: 2, pin: 33, iova: 33 * 4096, ring: &producer0))

    var record0 = RingRecord(), record1 = RingRecord()
    XCTAssertEqual(consumer0.pop(into: &record0), .transferred(notifyPeer: false))
    XCTAssertEqual(consumer1.pop(into: &record1), .transferred(notifyPeer: false))
    let frame0 = NetFrame(record: record0)!
    let frame1 = NetFrame(record: record1)!

    // A completion beyond the named queue's posted capacity cannot retire
    // its pin. Queue-local frame ids may numerically collide; the queue
    // number is part of completion identity, not a disambiguating secret.
    let wrong = NetFrameDone(
      direction: .receive, queue: 1, id: frame1.id, epoch: frame1.epoch, bytes: 1515)!.record()
    XCTAssertNil(bridge.receive(wrong))
    let done0 = NetFrameDone(
      direction: .receive, queue: 0, id: frame0.id, epoch: frame0.epoch, bytes: 900)!.record()
    let done1 = NetFrameDone(
      direction: .receive, queue: 1, id: frame1.id, epoch: frame1.epoch, bytes: 901)!.record()
    XCTAssertEqual(bridge.receive(done0)?.queue, 0)
    XCTAssertEqual(bridge.receive(done1)?.queue, 1)

    var delivered: [(Int, UInt64, UInt64, UInt32)] = []
    XCTAssertTrue(
      bridge.deliver(queue: 0, id: frame0.id, sync: { $0 == 31 }) { pin, iova, bytes, _, _ in
        delivered.append((0, pin, iova, bytes))
      })
    XCTAssertTrue(
      bridge.deliver(queue: 1, id: frame1.id, sync: { $0 == 32 }) { pin, iova, bytes, _, _ in
        delivered.append((1, pin, iova, bytes))
      })
    XCTAssertEqual(delivered.count, 2)
    XCTAssertEqual(delivered[0].0, 0)
    XCTAssertEqual(delivered[0].1, 31)
    XCTAssertEqual(delivered[0].2, 31 * 4096)
    XCTAssertEqual(delivered[0].3, 900)
    XCTAssertEqual(delivered[1].0, 1)
    XCTAssertEqual(delivered[1].1, 32)
    XCTAssertEqual(delivered[1].2, 32 * 4096)
    XCTAssertEqual(delivered[1].3, 901)
    // Delivery releases ownership, so the same pin may be posted again for
    // refill with the original IOVA rather than a remembered foreign fact.
    XCTAssertEqual(
      bridge.post(queue: 0, pin: 31, iova: 31 * 4096, ring: &producer0),
      .transferred(notifyPeer: false))
  }

  func testRecoveryReclaimsAllQueuesAfterOneDomainDrain() {
    let raw0 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    let raw1 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer {
      raw0.deallocate()
      raw1.deallocate()
    }
    guard let mapping0 = IoRingMapping(initializing: raw0, count: 64, stride: 64),
      let mapping1 = IoRingMapping(initializing: raw1, count: 64, stride: 64),
      var producer0 = mapping0.endpoint(completion: false, producer: true),
      var producer1 = mapping1.endpoint(completion: false, producer: true)
    else { return XCTFail("no rings") }

    let bridge = NetRxBridge(queueCount: 2, slotsPerQueue: 1, maximumFrameBytes: 1514)!
    _ = bridge.post(queue: 0, pin: 41, iova: 41 * 4096, ring: &producer0)
    _ = bridge.post(queue: 1, pin: 42, iova: 42 * 4096, ring: &producer1)
    bridge.stop()
    var drains = 0
    var reclaimed: [(Int, UInt64)] = []
    XCTAssertFalse(
      bridge.recover(removed: false, drainOldDomain: { false }) { _, _ in XCTFail() })
    XCTAssertTrue(
      bridge.recover(removed: false, drainOldDomain: {
        drains += 1
        return true
      }) { reclaimed.append(($0, $1)) })
    XCTAssertEqual(drains, 1)
    XCTAssertEqual(reclaimed.count, 2)
    XCTAssertEqual(reclaimed[0].0, 0)
    XCTAssertEqual(reclaimed[0].1, 41)
    XCTAssertEqual(reclaimed[1].0, 1)
    XCTAssertEqual(reclaimed[1].1, 42)
  }

  func testReceiveOffloadReportReachesConsumer() {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }
    let bridge = NetRxBridge(queueCount: 1, slotsPerQueue: 2, maximumFrameBytes: 9216)!
    XCTAssertEqual(
      bridge.post(queue: 0, pin: 31, iova: 31 * 4096, ring: &producer),
      .transferred(notifyPeer: false))
    XCTAssertEqual(
      bridge.post(queue: 0, pin: 32, iova: 32 * 4096, ring: &producer),
      .transferred(notifyPeer: false))
    var r0 = RingRecord(), r1 = RingRecord()
    XCTAssertEqual(consumer.pop(into: &r0), .transferred(notifyPeer: false))
    XCTAssertEqual(consumer.pop(into: &r1), .transferred(notifyPeer: false))
    let frame0 = NetFrame(record: r0)!
    let frame1 = NetFrame(record: r1)!
    // A coalesced UDP train completion reports both flags and the segment
    // size the driver used; an ordinary frame reports zero metadata.
    let train = NetFrameDone(
      direction: .receive, queue: 0, id: frame0.id, epoch: frame0.epoch, bytes: 4900,
      offloads: 12, segmentSize: 1200)!.record()
    XCTAssertEqual(bridge.receive(train)?.queue, 0)
    let plain = NetFrameDone(
      direction: .receive, queue: 0, id: frame1.id, epoch: frame1.epoch, bytes: 900)!.record()
    XCTAssertEqual(bridge.receive(plain)?.queue, 0)
    var report: (UInt32, UInt32, UInt32)?
    XCTAssertTrue(
      bridge.deliver(queue: 0, id: frame0.id, sync: { $0 == 31 }) { _, _, bytes, offloads, size in
        report = (bytes, offloads, size)
      })
    XCTAssertEqual(report?.0, 4900)
    XCTAssertEqual(report?.1, 12)
    XCTAssertEqual(report?.2, 1200)
    var zeros: (UInt32, UInt32)?
    XCTAssertTrue(
      bridge.deliver(queue: 0, id: frame1.id, sync: { $0 == 32 }) { _, _, _, offloads, size in
        zeros = (offloads, size)
      })
    XCTAssertEqual(zeros?.0, 0)
    XCTAssertEqual(zeros?.1, 0)
  }
}
