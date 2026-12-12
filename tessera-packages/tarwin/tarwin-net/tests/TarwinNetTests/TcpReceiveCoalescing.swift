import TarwinNetIPv6
import XCTest

@testable import TarwinNet
import TarwinNetWire

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private let coalescingHost: [UInt8] = [192, 0, 2, 2]
private let coalescingPeer: [UInt8] = [192, 0, 2, 1]
/// Checksum validated | TCP segmentation | receive coalescing.
private let trainReport: UInt32 = 1 | 2 | 8

/// One server-side stream on a worker whose interface negotiated the given
/// offloads: endpoint 2, accepted from a listener on port 80.
private struct CoalescingStream {
  let worker: NetWorker
  let path: TcpPath
  /// The peer's next sequence number and the acknowledgment it sends.
  var sequence: UInt32 = 501
  let ack: UInt32

  init?(offloads: InterfaceOffloads, v6: Bool = false) {
    let host = v6 ? [0xfd] + [UInt8](repeating: 0, count: 14) + [2] : coalescingHost
    let peer = v6 ? [0xfd] + [UInt8](repeating: 0, count: 14) + [1] : coalescingPeer
    worker = NetWorker(
      capacity: 16, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) },
      interfaceOffloads: offloads)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: v6 ? .v6 : .v4, bytes: host, prefixLength: v6 ? 64 : 24)!
    ])
    guard worker.createEndpoint(koid: 1, family: v6 ? 1 : 0),
      worker.listenEndpoint(
        1, local: host, port: 80, backlog: 4, receiveBytes: 60_000,
        entitlements: NetWorker.networkServer) == nil,
      case .listener(let listener)? = worker.binding(of: 1),
      let path = TcpPath(local: peer, remote: host, localPort: 4000, remotePort: 80, mtu: 1500)
    else { return nil }
    self.path = path
    worker.deliver(path.encode(500, 0, 2, 60_000, [], []))
    worker.runPass(at: 1)
    guard let synAck = worker.drainDriver().compactMap({ tcpSegment($0.bytes, checksumValidated: true) }).first
    else { return nil }
    ack = synAck.sequence &+ 1
    worker.deliver(path.encode(501, ack, 16, 60_000, [], []))
    worker.runPass(at: 2)
    _ = worker.drainDriver()
    guard let connection = worker.takePromotion(forListener: listener),
      worker.createEndpoint(koid: 2, family: v6 ? 1 : 0)
    else { return nil }
    worker.rebindStream(2, connection: connection, inheritingFrom: 1)
  }

  /// One ordinary segment carrying `payload` at the peer's next sequence.
  mutating func segment(_ payload: [UInt8], flags: UInt8 = 16) -> [UInt8] {
    defer { sequence &+= UInt32(payload.count) }
    return path.encode(sequence, ack, flags, 60_000, [], payload)
  }

  /// One coalesced frame for `payload`: the first segment's headers (its
  /// length fields describe that one segment) over the merged payload.
  mutating func train(_ payload: [UInt8], segmentSize: Int, flags: UInt8 = 16) -> [UInt8] {
    let first = Array(payload.prefix(segmentSize))
    defer { sequence &+= UInt32(payload.count) }
    return path.encode(sequence, ack, flags, 60_000, [], first) + payload.dropFirst(segmentSize)
  }

  /// The highest acknowledgment the stream has put on the wire.
  func acknowledged() -> UInt32? {
    worker.drainDriver().compactMap { tcpSegment($0.bytes, checksumValidated: true) }.map(\.ack).last
  }
}

private func pattern(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
}

/// §21.4 receive coalescing for TCP: a driver's merged in-order run reaches
/// the stream as the bytes its segments carried, once.
final class TcpReceiveCoalescingTests: XCTestCase {
  func testATrainDeliversWhatItsSegmentsWouldHave() {
    for v6 in [false, true] {
      let payload = pattern(4_700)
      guard var merged = CoalescingStream(offloads: [.checksum, .receiveCoalescing], v6: v6),
        var single = CoalescingStream(offloads: [.checksum, .receiveCoalescing], v6: v6)
      else { return XCTFail("no stream") }
      XCTAssertTrue(
        merged.worker.deliver(
          merged.train(payload, segmentSize: 1_000), offloads: trainReport, segmentSize: 1_000))
      merged.worker.runPass(at: 3)
      var offset = 0
      while offset < payload.count {
        let slice = Array(payload[offset..<min(offset + 1_000, payload.count)])
        XCTAssertTrue(single.worker.deliver(single.segment(slice), offloads: 1))
        offset += slice.count
      }
      single.worker.runPass(at: 3)
      XCTAssertEqual(merged.worker.readStream(2, upTo: 10_000, at: 3), payload, "v6 \(v6)")
      XCTAssertEqual(single.worker.readStream(2, upTo: 10_000, at: 3), payload, "v6 \(v6)")
      XCTAssertEqual(merged.acknowledged(), 501 &+ UInt32(payload.count))
      XCTAssertEqual(single.acknowledged(), 501 &+ UInt32(payload.count))
    }
  }

  func testATrainIsAcknowledgedAsTheRunOfSegmentsItIs() {
    guard var merged = CoalescingStream(offloads: [.checksum, .receiveCoalescing]),
      var lone = CoalescingStream(offloads: [.checksum, .receiveCoalescing])
    else { return XCTFail("no stream") }
    // A lone segment may wait for the delayed acknowledgment…
    XCTAssertTrue(lone.worker.deliver(lone.segment(pattern(1_000)), offloads: 1))
    lone.worker.runPass(at: 3)
    XCTAssertNil(lone.acknowledged())
    // …but two segments may not, and a train of two is two segments.
    XCTAssertTrue(
      merged.worker.deliver(
        merged.train(pattern(2_000), segmentSize: 1_000), offloads: trainReport,
        segmentSize: 1_000))
    merged.worker.runPass(at: 3)
    XCTAssertEqual(merged.acknowledged(), 501 &+ 2_000)
  }

  func testTrainsAndOrdinarySegmentsInterleaveInOrder() {
    guard var stream = CoalescingStream(offloads: [.checksum, .receiveCoalescing])
    else { return XCTFail("no stream") }
    let payload = pattern(5_300)
    XCTAssertTrue(stream.worker.deliver(stream.segment(Array(payload[0..<300])), offloads: 1))
    XCTAssertTrue(
      stream.worker.deliver(
        stream.train(Array(payload[300..<3_300]), segmentSize: 1_000), offloads: trainReport,
        segmentSize: 1_000))
    XCTAssertTrue(
      stream.worker.deliver(
        stream.train(Array(payload[3_300..<5_300]), segmentSize: 1_400), offloads: trainReport,
        segmentSize: 1_400))
    stream.worker.runPass(at: 3)
    XCTAssertEqual(stream.worker.readStream(2, upTo: 10_000, at: 3), payload)
  }

  func testARetransmittedTrainAddsNothing() {
    guard var stream = CoalescingStream(offloads: [.checksum, .receiveCoalescing])
    else { return XCTFail("no stream") }
    let payload = pattern(3_000)
    let frame = stream.train(payload, segmentSize: 1_000)
    for now in [UInt64(3), 4] {
      XCTAssertTrue(stream.worker.deliver(frame, offloads: trainReport, segmentSize: 1_000))
      stream.worker.runPass(at: now)
    }
    XCTAssertEqual(stream.worker.readStream(2, upTo: 10_000, at: 5), payload)
    XCTAssertEqual(stream.acknowledged(), 501 &+ 3_000)
  }

  func testATrainWithoutTheChecksumReportIsDropped() {
    guard var stream = CoalescingStream(offloads: [.checksum, .receiveCoalescing])
    else { return XCTFail("no stream") }
    XCTAssertTrue(
      stream.worker.deliver(
        stream.train(pattern(3_000), segmentSize: 1_000), offloads: 2 | 8, segmentSize: 1_000))
    stream.worker.runPass(at: 3)
    XCTAssertEqual(stream.worker.streamReadable(2), 0)
    XCTAssertNil(stream.acknowledged())
  }

  func testATrainOnAnInterfaceThatNeverNegotiatedCoalescingIsDropped() {
    for offloads: InterfaceOffloads in [[.checksum], [.receiveCoalescing], [.checksum, .tcpSegmentation]] {
      guard var stream = CoalescingStream(offloads: offloads) else { return XCTFail("no stream") }
      XCTAssertTrue(
        stream.worker.deliver(
          stream.train(pattern(3_000), segmentSize: 1_000), offloads: trainReport,
          segmentSize: 1_000))
      stream.worker.runPass(at: 3)
      XCTAssertEqual(stream.worker.streamReadable(2), 0)
      XCTAssertNil(stream.acknowledged())
    }
  }

  func testACoalescingReportThatNamesNoProtocolIsDropped() {
    guard var stream = CoalescingStream(offloads: [.checksum, .receiveCoalescing])
    else { return XCTFail("no stream") }
    // Not even the first segment's worth lands: the frame is not a packet.
    XCTAssertTrue(
      stream.worker.deliver(stream.train(pattern(3_000), segmentSize: 1_000), offloads: 1 | 8))
    stream.worker.runPass(at: 3)
    XCTAssertEqual(stream.worker.streamReadable(2), 0)
    XCTAssertNil(stream.acknowledged())
    // The ring refuses to carry such a report at all.
    XCTAssertNil(
      NetFrameDone(direction: .receive, queue: 0, id: 1, epoch: 1, bytes: 3_040, offloads: 1 | 8))
    XCTAssertNotNil(
      NetFrameDone(
        direction: .receive, queue: 0, id: 1, epoch: 1, bytes: 3_040, offloads: trainReport,
        segmentSize: 1_000))
  }

  func testATrainNeverCarriesConnectionControl() {
    // A driver merges data segments only; a frame claiming to merge a FIN
    // or a reset is outside the contract and changes nothing.
    for flags: UInt8 in [16 | 1, 16 | 4, 2] {
      guard var stream = CoalescingStream(offloads: [.checksum, .receiveCoalescing])
      else { return XCTFail("no stream") }
      XCTAssertTrue(
        stream.worker.deliver(
          stream.train(pattern(2_000), segmentSize: 1_000, flags: flags), offloads: trainReport,
          segmentSize: 1_000))
      stream.worker.runPass(at: 3)
      XCTAssertEqual(stream.worker.streamReadable(2), 0)
      // The stream is still open: ordinary data at the same position lands.
      stream.sequence = 501
      XCTAssertTrue(stream.worker.deliver(stream.segment([7, 8, 9]), offloads: 1))
      stream.worker.runPass(at: 4)
      XCTAssertEqual(stream.worker.readStream(2, upTo: 10, at: 4), [7, 8, 9])
    }
  }

  func testTrainPacketRestatesTheLengthOverTheWholeFrame() {
    for v6 in [false, true] {
      let payload = pattern(2_500)
      let head = wire(900, Array(payload.prefix(1_000)), v6: v6)
      let frame = head + payload.dropFirst(1_000)
      // As delivered, the headers describe the first segment only.
      XCTAssertEqual(tcpSegment(frame, checksumValidated: true)?.payload.count, 1_000)
      guard let packet = tcpTrainPacket(frame, segmentSize: 1_000),
        let segment = tcpSegment(packet, checksumValidated: true)
      else { return XCTFail("no packet") }
      XCTAssertEqual(Array(segment.payload), payload)
      XCTAssertEqual(segment.sequence, 900)
    }
  }

  func testTrainPacketRefusesWhatIsNotATcpTrain() {
    let frame = wire(900, pattern(1_000)) + pattern(500)
    XCTAssertNotNil(tcpTrainPacket(frame, segmentSize: 1_000))
    XCTAssertNil(tcpTrainPacket(frame, segmentSize: 0))
    XCTAssertNil(tcpTrainPacket([], segmentSize: 1_000))
    // No payload at all is an acknowledgment, never a merged run.
    XCTAssertNil(tcpTrainPacket(wire(900, []), segmentSize: 1_000))
    // Another protocol.
    var udp = frame
    udp[9] = 17
    XCTAssertNil(tcpTrainPacket(udp, segmentSize: 1_000))
    // A fragment.
    var fragment = frame
    fragment[6] = 0x20
    XCTAssertNil(tcpTrainPacket(fragment, segmentSize: 1_000))
    // A header that did not arrive intact.
    var damaged = frame
    damaged[8] ^= 0xff
    XCTAssertNil(tcpTrainPacket(damaged, segmentSize: 1_000))
    // More than one IP packet can state.
    XCTAssertNil(tcpTrainPacket(frame + [UInt8](repeating: 0, count: 70_000), segmentSize: 1_000))
  }
}

final class TcpReceiveCoalescingBenchmarkTests: XCTestCase {
  private func now() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
  }

  /// The offload exists to pay demux, parsing and queueing once per run
  /// instead of once per segment: the same bytes must cost less as trains.
  func testATrainCostsLessThanItsSegments() {
    let segments = 32, size = 200, rounds = 300
    let payload = pattern(segments * size)
    func measure(coalesced: Bool) -> UInt64 {
      guard var stream = CoalescingStream(offloads: [.checksum, .receiveCoalescing])
      else { return 0 }
      var frames: [[[UInt8]]] = []
      for _ in 0..<rounds {
        if coalesced {
          frames.append([stream.train(payload, segmentSize: size)])
        } else {
          frames.append(
            (0..<segments).map { stream.segment(Array(payload[$0 * size..<($0 + 1) * size])) })
        }
      }
      var tick: UInt64 = 10
      var received = 0
      let start = now()
      for round in frames {
        for frame in round {
          _ = stream.worker.deliver(
            frame, offloads: coalesced ? trainReport : 1, segmentSize: coalesced ? UInt32(size) : 0)
        }
        tick += 1
        stream.worker.runPass(at: tick)
        received += stream.worker.readStream(2, upTo: payload.count, at: tick).count
        tick += 1
        stream.worker.runPass(at: tick)
        _ = stream.worker.drainDriver()
      }
      let elapsed = now() - start
      XCTAssertEqual(received, rounds * payload.count, "coalesced \(coalesced)")
      return elapsed
    }
    let single = measure(coalesced: false)
    let merged = measure(coalesced: true)
    print(
      "tcp-receive-coalescing segments=\(single)ns trains=\(merged)ns "
        + "per-train=\(merged / UInt64(rounds))ns")
    XCTAssertLessThan(merged, single, "a train cost more than the segments it replaces")
  }
}
