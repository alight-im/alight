import TarwinNetIPv6
import TarwinDevice
import TarwinIPC
@testable import TarwinNet
import TarwinNetWire
import XCTest

final class NetRxDriverTests: XCTestCase {
  private let clientBits: UInt64 = 1 << 1

  private func udpFrame(_ payload: [UInt8]) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
      sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let encoded) = udpOutput(route, payload) else {
      XCTFail("no datagram")
      return []
    }
    return encoded
  }

  private func worker() -> NetWorker {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    _ = worker.createEndpoint(koid: 50)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        50, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))
    return worker
  }

  func testCompletionReachesWorkerAndBufferReposts() {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }
    let driver = NetRxDriver(queueCount: 1, slotsPerQueue: 2, frameBytes: 2048) {
      UInt64($0 + 1) * 4096
    }!
    let worker = worker()

    XCTAssertEqual(driver.fill(queue: 0, ring: &producer), 2)
    XCTAssertEqual(driver.fill(queue: 0, ring: &producer), 0)

    // Device side: pop the first posted request, write frame bytes into
    // the pool slot it names (pin token − 1), complete it.
    var request = RingRecord(), secondPost = RingRecord()
    guard case .transferred = consumer.pop(into: &request) else { return XCTFail() }
    // Drain the second initial post as well: the repost assertion must not
    // mistake it for a refill.
    guard case .transferred = consumer.pop(into: &secondPost) else { return XCTFail() }
    let posted = NetFrame(record: request)!
    let wire = udpFrame([7, 7, 7])
    let slot = 0  // first posted buffer of queue 0
    wire.withUnsafeBytes { src in
      UnsafeMutableRawBufferPointer(rebasing: driver.pool[slot * 2048..<slot * 2048 + wire.count])
        .copyMemory(from: src)
    }
    let done = NetFrameDone(
      direction: .receive, queue: 0, id: posted.id, epoch: posted.epoch,
      bytes: UInt32(wire.count))!.record()
    XCTAssertEqual(
      driver.complete(queue: 0, record: done, worker: worker, sync: { _ in true }, ring: &producer),
      .delivered(bytes: wire.count))
    worker.runPass(at: 1)
    var received: [[UInt8]] = []
    while let message = worker.readMailboxMessage(50) { received.append(message.bytes) }
    XCTAssertEqual(received, [[7, 7, 7]])

    // The consumed buffer went back: exactly one new posting appeared.
    var reposted = RingRecord()
    guard case .transferred = consumer.pop(into: &reposted) else {
      return XCTFail("buffer not reposted")
    }
    XCTAssertEqual(NetFrame(record: reposted)?.iova, 4096)

    // A stale or foreign completion is rejected without touching anything.
    XCTAssertEqual(
      driver.complete(queue: 0, record: done, worker: worker, sync: { _ in true }, ring: &producer),
      .rejected)

    // Sync failure keeps the completion owned: not consumed, not reposted.
  }

  func testSyncFailureRetainsCompletion() {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }
    let driver = NetRxDriver(queueCount: 1, slotsPerQueue: 1, frameBytes: 2048) {
      UInt64($0 + 1) * 4096
    }!
    let worker = worker()
    XCTAssertEqual(driver.fill(queue: 0, ring: &producer), 1)
    var request = RingRecord()
    guard case .transferred = consumer.pop(into: &request) else { return XCTFail() }
    let posted = NetFrame(record: request)!
    let wire = udpFrame([9])
    wire.withUnsafeBytes { src in
      UnsafeMutableRawBufferPointer(rebasing: driver.pool[0..<wire.count]).copyMemory(from: src)
    }
    let done = NetFrameDone(
      direction: .receive, queue: 0, id: posted.id, epoch: posted.epoch,
      bytes: UInt32(wire.count))!.record()
    XCTAssertEqual(
      driver.complete(queue: 0, record: done, worker: worker, sync: { _ in false }, ring: &producer),
      .syncFailed)
    // Nothing reposted, nothing delivered.
    var extra = RingRecord()
    XCTAssertEqual(consumer.pop(into: &extra), .wait)
    // Retry with working sync succeeds — the completion was retained.
    XCTAssertEqual(
      driver.complete(queue: 0, record: done, worker: worker, sync: { _ in true }, ring: &producer),
      .delivered(bytes: wire.count))
    worker.runPass(at: 1)
    XCTAssertNotNil(worker.readMailboxMessage(50))
  }

  func testOutOfOrderSyncFailuresAllRemainRetryable() {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }
    let driver = NetRxDriver(queueCount: 1, slotsPerQueue: 2, frameBytes: 2048) {
      UInt64($0 + 1) * 4096
    }!
    let worker = worker()
    XCTAssertEqual(driver.fill(queue: 0, ring: &producer), 2)

    var firstPost = RingRecord(), secondPost = RingRecord()
    guard case .transferred = consumer.pop(into: &firstPost),
      case .transferred = consumer.pop(into: &secondPost),
      let first = NetFrame(record: firstPost), let second = NetFrame(record: secondPost)
    else { return XCTFail("posts missing") }
    let firstWire = udpFrame([3])
    let secondWire = udpFrame([4])
    for (posted, wire) in [(first, firstWire), (second, secondWire)] {
      let slot = Int(posted.iova / 4096 - 1)
      wire.withUnsafeBytes { src in
        UnsafeMutableRawBufferPointer(
          rebasing: driver.pool[slot * 2048..<slot * 2048 + wire.count]
        ).copyMemory(from: src)
      }
    }
    let firstDone = NetFrameDone(
      direction: .receive, queue: 0, id: first.id, epoch: first.epoch,
      bytes: UInt32(firstWire.count))!.record()
    let secondDone = NetFrameDone(
      direction: .receive, queue: 0, id: second.id, epoch: second.epoch,
      bytes: UInt32(secondWire.count))!.record()

    // Completion order need not be posting order. Both validated frames
    // remain owned when synchronization refuses them.
    XCTAssertEqual(
      driver.complete(
        queue: 0, record: secondDone, worker: worker, sync: { _ in false }, ring: &producer),
      .syncFailed)
    XCTAssertEqual(
      driver.complete(
        queue: 0, record: firstDone, worker: worker, sync: { _ in false }, ring: &producer),
      .syncFailed)
    var extra = RingRecord()
    XCTAssertEqual(consumer.pop(into: &extra), .wait)

    XCTAssertEqual(
      driver.complete(
        queue: 0, record: firstDone, worker: worker, sync: { _ in true }, ring: &producer),
      .delivered(bytes: firstWire.count))
    XCTAssertEqual(
      driver.complete(
        queue: 0, record: secondDone, worker: worker, sync: { _ in true }, ring: &producer),
      .delivered(bytes: secondWire.count))
    worker.runPass(at: 1)
    var received: [[UInt8]] = []
    while let message = worker.readMailboxMessage(50) { received.append(message.bytes) }
    XCTAssertEqual(received.sorted { $0.lexicographicallyPrecedes($1) }, [[3], [4]])
  }

}
