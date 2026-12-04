import Foundation
import XCTest

@testable import VirtioGuest

final class NetControlTests: XCTestCase {
  // MARK: negotiation and configuration evidence

  private func config(
    pairs: UInt16, features: UInt64, bytes: Int = 64, generation: @escaping () -> UInt32 = { 0 }
  ) -> NetConfiguration? {
    var b = [UInt8](repeating: 0, count: bytes)
    b[0] = 2  // a unicast MAC
    if bytes > 8 { b[8] = UInt8(truncatingIfNeeded: pairs) }
    if bytes > 9 { b[9] = UInt8(truncatingIfNeeded: pairs >> 8) }
    return NetConfiguration.snapshot(
      features: features, configBytes: UInt64(bytes), generation: generation, read: { b[$0] })
  }

  func testRssNegotiationRequiresTheControlQueueButNotAutomaticMq() {
    XCTAssertNotEqual(NetConfiguration.deviceBits & virtioNetRssFeature, 0)
    XCTAssertNotEqual(
      NetConfiguration.deviceBits(offered: virtioNetRssFeature | virtioNetCtrlVqFeature)
        & virtioNetRssFeature, 0)
    XCTAssertNotEqual(
      NetConfiguration.deviceBits(
        offered: virtioNetRssFeature | virtioNetCtrlVqFeature | virtioNetMqFeature)
        & virtioNetRssFeature, 0)
    XCTAssertEqual(
      NetConfiguration.deviceBits(offered: virtioNetRssFeature) & virtioNetRssFeature, 0)
    XCTAssertEqual(NetConfiguration.deviceBits(offered: 0) & virtioNetRssFeature, 0)
  }

  func testRssEvidenceComesOnlyFromAValidNegotiatedSnapshot() {
    func rssConfig(
      pairs: UInt16, key: UInt8 = 40, entries: UInt16 = 128, hashes: UInt32 = 0x1ff,
      features: UInt64 = virtioNetRssFeature | 32
    ) -> NetConfiguration? {
      var b = [UInt8](repeating: 0, count: 64)
      b[0] = 2
      b[8] = UInt8(truncatingIfNeeded: pairs)
      b[9] = UInt8(truncatingIfNeeded: pairs >> 8)
      b[17] = key
      b[18] = UInt8(truncatingIfNeeded: entries)
      b[19] = UInt8(truncatingIfNeeded: entries >> 8)
      for shift in stride(from: 0, through: 24, by: 8) {
        b[20 + shift / 8] = UInt8(truncatingIfNeeded: hashes >> shift)
      }
      return NetConfiguration.snapshot(
        features: features, configBytes: 64, generation: { 0 }, read: { b[$0] })
    }

    let rss = rssConfig(pairs: 4)
    XCTAssertEqual(rss?.queuePairs, 4)
    XCTAssertEqual(rss?.rss, NetRssCapabilities(keyBytes: 40, indirectionEntries: 128, hashTypes: 0x1ff))
    // RSS alone makes max_virtqueue_pairs exist; automatic-steering MQ is not
    // required. The minimum device capacities are architecture, not policy.
    XCTAssertNotNil(rssConfig(pairs: 1, features: virtioNetRssFeature | 32)?.rss)
    XCTAssertNil(rssConfig(pairs: 4, key: 39))
    XCTAssertNil(rssConfig(pairs: 4, entries: 127))
    XCTAssertNil(
      NetConfiguration.snapshot(
        features: virtioNetRssFeature | 32, configBytes: 23, generation: { 0 },
        read: { _ in
          XCTFail()
          return 0
        }))
    // Without RSS the bytes at those positions are never evidence.
    XCTAssertNil(config(pairs: 4, features: virtioNetMqFeature | 32)?.rss)
  }

  func testMultiQueueNegotiationRequiresTheControlQueue() {
    let bits = NetConfiguration.deviceBits
    XCTAssertTrue(bits & virtioNetMqFeature != 0)
    XCTAssertTrue(bits & virtioNetCtrlVqFeature != 0)
    // Multi-queue depends on CTRL_VQ: it survives the mask only when the
    // offer carries the control queue. The mask itself is intersected with
    // the offer at negotiation, so bits the offer lacks need no stripping.
    XCTAssertNotEqual(
      NetConfiguration.deviceBits(offered: virtioNetMqFeature | virtioNetCtrlVqFeature)
        & virtioNetMqFeature, 0)
    XCTAssertEqual(
      NetConfiguration.deviceBits(offered: virtioNetMqFeature) & virtioNetMqFeature, 0)
    XCTAssertEqual(NetConfiguration.deviceBits(offered: 0) & virtioNetMqFeature, 0)
  }

  func testQueuePairEvidenceComesOnlyFromANegotiatedSnapshot() {
    let mq = virtioNetMqFeature | 32
    XCTAssertEqual(config(pairs: 4, features: mq)?.queuePairs, 4)
    XCTAssertEqual(config(pairs: 1, features: mq)?.queuePairs, 1)
    XCTAssertEqual(config(pairs: 0x8000, features: mq)?.queuePairs, 0x8000)
    // Outside the architected 1...0x8000 window the device is malformed.
    XCTAssertNil(config(pairs: 0, features: mq))
    XCTAssertNil(config(pairs: 0x8001, features: mq))
    // Without the feature the bytes at that position are never read.
    XCTAssertEqual(config(pairs: 8, features: 32)?.queuePairs, 1)
    // The field must be inside the window; too short is refused before any read.
    XCTAssertNil(config(pairs: 4, features: mq, bytes: 9))
    XCTAssertNil(
      NetConfiguration.snapshot(
        features: virtioNetMqFeature | 32, configBytes: 9, generation: { 0 },
        read: { _ in
          XCTFail()
          return 0
        }))
  }

  func testQueuePairFieldIsInsideTheConsistentGeneration() {
    var b = [UInt8](repeating: 0, count: 12)
    b[0] = 2
    b[8] = 6
    var generation: UInt32 = 0
    XCTAssertNil(
      NetConfiguration.snapshot(
        features: virtioNetMqFeature | 32, configBytes: 12,
        generation: {
          defer { generation += 1 }
          return generation
        }, read: { b[$0] }))
  }

  // MARK: command publication

  private func controlQueue() -> SplitQueue {
    var q = SplitQueue()
    _ = q.initialize(4)
    return q
  }

  func testPairsSetPublishesTheExactThreePartCommand() {
    var q = controlQueue()
    var headerBytes: [UInt8] = []
    var dataBytes: [UInt8] = []
    var chain: [(UInt64, UInt32, UInt16)] = []
    let ok = submitNetControlPairsSet(
      &q, 77, pairs: 4, maxPairs: 8, header: 0x1000, data: 0x2000, ack: 0x3000,
      { _, bytes in headerBytes = bytes },
      { _, bytes in dataBytes = bytes },
      { _, address, length, flags, _ in chain.append((address, length, flags)) },
      { _, _ in }, { _ in })
    XCTAssertTrue(ok)
    XCTAssertEqual(headerBytes, [4, 0])  // VIRTIO_NET_CTRL_MQ, VQ_PAIRS_SET
    XCTAssertEqual(dataBytes, [4, 0])  // 4 pairs, little-endian
    // The acknowledgement byte is the only device-writable part, and last.
    XCTAssertEqual(chain.count, 3)
    XCTAssertEqual(chain[0].0, 0x1000); XCTAssertEqual(chain[0].1, 2); XCTAssertEqual(chain[0].2, 1)
    XCTAssertEqual(chain[1].0, 0x2000); XCTAssertEqual(chain[1].1, 2); XCTAssertEqual(chain[1].2, 1)
    XCTAssertEqual(chain[2].0, 0x3000); XCTAssertEqual(chain[2].1, 1); XCTAssertEqual(chain[2].2, 2)
  }

  func testPairsSetRefusesWhatTheDriverMayNeverSend() {
    func attempt(pairs: UInt32, maxPairs: UInt32 = 8, header: UInt64 = 0x1000, data: UInt64 = 0x2000, ack: UInt64 = 0x3000) -> Bool {
      var q = controlQueue()
      var wrote = false
      let published = submitNetControlPairsSet(
        &q, 1, pairs: pairs, maxPairs: maxPairs, header: header, data: data, ack: ack,
        { _, _ in wrote = true }, { _, _ in wrote = true },
        { _, _, _, _, _ in }, { _, _ in }, { _ in })
      // A refused command never begins writing the device-visible bytes.
      if !published { XCTAssertFalse(wrote) }
      return published
    }
    XCTAssertFalse(attempt(pairs: 0))  // forbidden by the specification outright
    XCTAssertFalse(attempt(pairs: 9))  // above the device's validated maximum
    XCTAssertFalse(attempt(pairs: 2, maxPairs: 0))
    XCTAssertFalse(attempt(pairs: 2, maxPairs: 0x8001))
    // The areas must be distinct spans.
    XCTAssertFalse(attempt(pairs: 2, header: 0x1000, data: 0x1001))
    XCTAssertFalse(attempt(pairs: 2, header: 0x1000, ack: 0x1000))
    XCTAssertFalse(attempt(pairs: 2, data: 0x2000, ack: 0x2001))
    // One pair is the legal multiqueue-disable command, not a refusal.
    XCTAssertTrue(attempt(pairs: 1))
    XCTAssertTrue(attempt(pairs: 8))
  }


  // MARK: RSS command encoding and publication

  private func rssConfiguration(entries: [UInt16] = [0, 1, 1, 0]) -> NetRssConfiguration {
    NetRssConfiguration(
      hashTypes: virtioNetHashTypeTCPv4 | virtioNetHashTypeUDPv4,
      unclassifiedQueue: 0, indirectionTable: entries, maxTransmitQueues: 2,
      hashKey: [1, 2, 3])
  }

  private func rssCapabilities(entries: UInt16 = 128, hashes: UInt32 = 0x1ff) -> NetRssCapabilities {
    NetRssCapabilities(keyBytes: 40, indirectionEntries: entries, hashTypes: hashes)
  }

  func testRssCommandBytesAreTheExactWireStructure() {
    let bytes = netRssCommandBytes(
      rssConfiguration(), capabilities: rssCapabilities(), receiveQueues: 2, maxPairs: 8)
    XCTAssertEqual(
      bytes,
      [
        0x06, 0, 0, 0,  // TCPv4 | UDPv4
        0x03, 0,  // four-entry table mask
        0, 0,  // unclassified receiveq1
        0, 0, 1, 0, 1, 0, 0, 0,  // receiveq1, q2, q2, q1
        2, 0,  // two transmit queues
        3, 1, 2, 3,  // key length and key
      ])
  }

  func testRssCommandRefusesWhatTheDriverMayNeverSend() {
    func bytes(
      hashTypes: UInt32 = 0x06, unclassified: UInt16 = 0, entries: [UInt16] = [0, 1],
      transmit: UInt32 = 2, key: [UInt8] = [1], receiveQueues: UInt32 = 2,
      capabilities: NetRssCapabilities? = nil
    ) -> [UInt8]? {
      netRssCommandBytes(
        NetRssConfiguration(
          hashTypes: hashTypes, unclassifiedQueue: unclassified, indirectionTable: entries,
          maxTransmitQueues: transmit, hashKey: key),
        capabilities: capabilities ?? rssCapabilities(), receiveQueues: receiveQueues,
        maxPairs: 8)
    }
    XCTAssertNotNil(bytes())
    XCTAssertNil(bytes(hashTypes: 0x200))  // outside the defined hash-type mask
    XCTAssertNil(bytes(hashTypes: 0x04, capabilities: rssCapabilities(hashes: 0x02)))
    XCTAssertNil(bytes(entries: []))
    XCTAssertNil(bytes(entries: [0, 1, 0]))  // not a power of two
    XCTAssertNil(bytes(entries: Array(repeating: 0, count: 256)))
    XCTAssertNil(bytes(entries: [0, 2]))  // receiveq3 is not enabled
    XCTAssertNil(bytes(unclassified: 2))
    XCTAssertNil(bytes(transmit: 0))
    XCTAssertNil(bytes(transmit: 9))
    XCTAssertNil(bytes(key: Array(repeating: 0, count: 41)))
    XCTAssertNil(bytes(receiveQueues: 0))
    XCTAssertNil(bytes(receiveQueues: 9))
  }

  func testRssConfigPublishesTheExactThreePartCommand() {
    var q = controlQueue()
    var headerBytes: [UInt8] = []
    var dataBytes: [UInt8] = []
    var chain: [(UInt64, UInt32, UInt16)] = []
    let configuration = rssConfiguration()
    let expected = netRssCommandBytes(
      configuration, capabilities: rssCapabilities(), receiveQueues: 2, maxPairs: 8)
    let ok = submitNetControlRssConfig(
      &q, 78, configuration: configuration, capabilities: rssCapabilities(), receiveQueues: 2,
      maxPairs: 8, header: 0x1000, data: 0x2000, ack: 0x3000,
      { _, bytes in headerBytes = bytes },
      { _, bytes in dataBytes = bytes },
      { _, address, length, flags, _ in chain.append((address, length, flags)) },
      { _, _ in }, { _ in })
    XCTAssertTrue(ok)
    XCTAssertEqual(headerBytes, [4, 1])
    XCTAssertEqual(dataBytes, expected)
    XCTAssertEqual(chain.count, 3)
    XCTAssertEqual(chain[0].0, 0x1000); XCTAssertEqual(chain[0].1, 2); XCTAssertEqual(chain[0].2, 1)
    XCTAssertEqual(chain[1].0, 0x2000)
    XCTAssertEqual(chain[1].1, UInt32(expected?.count ?? 0)); XCTAssertEqual(chain[1].2, 1)
    XCTAssertEqual(chain[2].0, 0x3000); XCTAssertEqual(chain[2].1, 1); XCTAssertEqual(chain[2].2, 2)
  }

  func testRssValidationAndEncodingScaleWithTheIndirectionTable() {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
    }
    func measure(entries: Int, iterations: Int) -> UInt64 {
      let table = (0..<entries).map { UInt16($0 % 8) }
      let configuration = NetRssConfiguration(
        hashTypes: 0x1ff, unclassifiedQueue: 0, indirectionTable: table,
        maxTransmitQueues: 8, hashKey: Array(repeating: 0x5a, count: 40))
      let capabilities = NetRssCapabilities(
        keyBytes: 40, indirectionEntries: UInt16(entries), hashTypes: 0x1ff)
      let start = nanoseconds()
      for _ in 0..<iterations {
        XCTAssertNotNil(
          netRssCommandBytes(
            configuration, capabilities: capabilities, receiveQueues: 8, maxPairs: 8))
      }
      return nanoseconds() - start
    }
    let iterations = 2_000
    let small = measure(entries: 128, iterations: iterations)
    let large = measure(entries: 1024, iterations: iterations)
    print("virtio-net rss encoding benchmark: \(small) ns at 128 entries, \(large) ns at 1024 entries")
    XCTAssertLessThanOrEqual(
      large, small * 8 * 3 + 5_000_000, "RSS encoding grew faster than its indirection table")
  }

  // MARK: completion validation

  func testControlCompletionAdmitsExactlyTheOneAcknowledgementByte() {
    XCTAssertEqual(netControlCompletion(written: 1, ack: 0), .ok)
    XCTAssertEqual(netControlCompletion(written: 1, ack: 1), .refused)
    XCTAssertEqual(netControlCompletion(written: 1, ack: 2), .invalid)
    XCTAssertEqual(netControlCompletion(written: 0, ack: 0), .invalid)
    XCTAssertEqual(netControlCompletion(written: 2, ack: 0), .invalid)
  }

  // MARK: steering decisions

  func testSteeringFollowsTheSpecificationOrdering() {
    var steering = NetQueuePairSteering(maximum: 8)!
    // Before any command only the first transmit queue is open.
    XCTAssertTrue(steering.transmitQueueOpen(0))
    XCTAssertFalse(steering.transmitQueueOpen(1))
    XCTAssertEqual(steering.active, 1)

    // Malformed requests are never placed: zero, above maximum, a no-op, or a
    // second command behind an outstanding one.
    XCTAssertNil(steering.activation(0))
    XCTAssertNil(steering.activation(9))
    XCTAssertNil(steering.activation(1))
    XCTAssertEqual(steering.activation(4), 4)

    // Once the command is placed the transmit limit follows it at once.
    XCTAssertTrue(steering.placed(4))
    XCTAssertTrue(steering.transmitQueueOpen(3))
    XCTAssertFalse(steering.transmitQueueOpen(4))
    XCTAssertFalse(steering.placed(2))

    // A refusal changes nothing but the command being done.
    XCTAssertTrue(steering.complete(4, .refused))
    XCTAssertEqual(steering.active, 1)
    XCTAssertFalse(steering.transmitQueueOpen(1))

    // An accepted command becomes the steering in force.
    XCTAssertTrue(steering.placed(4))
    XCTAssertTrue(steering.complete(4, .ok))
    XCTAssertEqual(steering.active, 4)
    XCTAssertTrue(steering.transmitQueueOpen(3))

    // Disabling multiqueue is the one-pair command while several are in force.
    XCTAssertEqual(steering.activation(1), 1)
    XCTAssertTrue(steering.placed(1))
    XCTAssertFalse(steering.transmitQueueOpen(1))  // the limit follows the command
    XCTAssertTrue(steering.complete(1, .ok))
    XCTAssertEqual(steering.active, 1)
  }

  func testSteeringBreaksClosedOnMalformedEvidence() {
    var steering = NetQueuePairSteering(maximum: 8)!
    XCTAssertNil(NetQueuePairSteering(maximum: 0))
    XCTAssertNil(NetQueuePairSteering(maximum: 0x8001))
    XCTAssertTrue(steering.placed(2))
    // A completion the outstanding command does not match is refused, and a
    // protocol violation ends all use until the device is reset.
    XCTAssertFalse(steering.complete(4, .ok))
    XCTAssertTrue(steering.complete(2, .invalid))
    XCTAssertTrue(steering.broken)
    XCTAssertFalse(steering.transmitQueueOpen(0))
    XCTAssertNil(steering.activation(2))
    XCTAssertFalse(steering.placed(2))
  }
}
