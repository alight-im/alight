import TarwinNetIPv6
import XCTest

@testable import TarwinNet

private func segmentationPathV4(mtu: UInt32 = 1500) -> IpPath {
  IpPath(
    source: NetAddress(v4: 0xc000_0201), destination: NetAddress(v4: 0xc633_6402),
    hops: 64, mtu: mtu)
}

private func segmentationPayload(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 41 &+ 7) }
}

private func writeSegmented(
  payload: [UInt8], path: IpPath, segmentSize: Int, scratchBytes: Int
) -> (UdpSegmentationWrite, [[UInt8]], [UInt8]) {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes, alignment: 8)
  defer { scratch.deallocate() }
  var segments: [[UInt8]] = []
  let outcome = payload.withUnsafeBytes { payloadBytes in
    UdpSegmentation.write(
      path: path, sourcePort: 5000, destinationPort: 6000,
      payload: PacketBytes(payloadBytes), segmentSize: segmentSize, storage: scratch
    ) { segment in
      segments.append(Array(segment.base))
    }
  }
  let finalScratch = Array(
    UnsafeRawBufferPointer(start: scratch.baseAddress, count: segments.last?.count ?? 0))
  return (outcome, segments, finalScratch)
}

final class UdpSegmentationTests: XCTestCase {
  func testFixedScratchStreamsExactlyTheSegmentTrain() throws {
    let payload = segmentationPayload(3000)
    let (outcome, segments, finalScratch) = writeSegmented(
      payload: payload, path: segmentationPathV4(), segmentSize: 1000, scratchBytes: 1028)
    // Three segments of 1000 bytes: interior ones exactly full, every one
    // re-headed as its own valid wire packet of 20 + 8 + slice bytes.
    XCTAssertEqual(outcome, .written(segments: 3, finalBytes: 1028))
    XCTAssertEqual(segments.map(\.count), [1028, 1028, 1028])
    XCTAssertEqual(finalScratch, segments.last ?? [])
    for (index, segment) in segments.enumerated() {
      guard case .accepted(let udp) = decodeUdp(segment) else {
        return XCTFail("segment \(index) does not decode")
      }
      XCTAssertEqual(
        Array(segment[udp.payload..<udp.payload + udp.length]),
        Array(payload[(index * 1000)..<(index * 1000 + 1000)]))
      XCTAssertEqual(udp.length, 1000)
    }
  }

  func testShortFinalSegmentIsTheOnlyShortSegment() throws {
    let payload = segmentationPayload(2500)
    let (outcome, segments, finalScratch) = writeSegmented(
      payload: payload, path: segmentationPathV4(), segmentSize: 1000, scratchBytes: 1028)
    XCTAssertEqual(outcome, .written(segments: 3, finalBytes: 528))
    XCTAssertEqual(segments.map(\.count), [1028, 1028, 528])
    XCTAssertEqual(finalScratch, segments.last ?? [])
    for (index, segment) in segments.enumerated() {
      guard case .accepted(let udp) = decodeUdp(segment) else {
        return XCTFail("segment \(index) does not decode")
      }
      let start = index * 1000
      XCTAssertEqual(
        Array(segment[udp.payload..<udp.payload + udp.length]),
        Array(payload[start..<min(start + 1000, payload.count)]))
    }
  }

  func testIPv6TrainCarriesFortyByteHeaders() throws {
    let path = IpPath(
      source: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1),
      destination: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 2),
      hops: 64, mtu: 1500)
    let (outcome, segments, _) = writeSegmented(
      payload: segmentationPayload(2000), path: path, segmentSize: 1000, scratchBytes: 1048)
    XCTAssertEqual(outcome, .written(segments: 2, finalBytes: 1048))
    XCTAssertEqual(segments.map(\.count), [1048, 1048])
    for segment in segments {
      XCTAssertEqual(segment[0] >> 4, 6)
      XCTAssertEqual(segment[6], 17)
      guard case .accepted = decodeUdp(segment) else {
        return XCTFail("IPv6 segment does not decode")
      }
    }
  }

  func testSingleShortTrainNeedsOnlyItsOwnWireExtent() throws {
    // A payload smaller than one interior segment never instantiates the
    // full-segment worst case. Exact memory is header plus that payload.
    let payload = segmentationPayload(600)
    let (outcome, segments, finalScratch) = writeSegmented(
      payload: payload, path: segmentationPathV4(), segmentSize: 1000, scratchBytes: 628)
    XCTAssertEqual(outcome, .written(segments: 1, finalBytes: 628))
    XCTAssertEqual(segments.map(\.count), [628])
    XCTAssertEqual(finalScratch, segments.last ?? [])
    guard case .accepted(let udp) = decodeUdp(segments[0]) else {
      return XCTFail("single short segment does not decode")
    }
    XCTAssertEqual(udp.length, payload.count)
    XCTAssertEqual(Array(segments[0][udp.payload..<udp.payload + udp.length]), payload)
  }

  func testShortScratchPublishesNoPartialTrain() {
    // One byte under the worst wire extent is an encoder refusal before
    // publication, never a partial train.
    let short = writeSegmented(
      payload: segmentationPayload(3000), path: segmentationPathV4(),
      segmentSize: 1000, scratchBytes: 1027)
    XCTAssertEqual(short.0, .noRoom)
    XCTAssertTrue(short.1.isEmpty)
  }

  func testInvalidShapesPublishNothing() {
    // A segment that cannot fit the path MTU, a zero segment size, an empty
    // payload and an oversize payload are all invalid rather than traffic.
    let mtu = writeSegmented(
      payload: segmentationPayload(100), path: segmentationPathV4(),
      segmentSize: 1480, scratchBytes: 2048)
    XCTAssertEqual(mtu.0, .invalid)
    XCTAssertTrue(mtu.1.isEmpty)

    let zero = writeSegmented(
      payload: segmentationPayload(100), path: segmentationPathV4(),
      segmentSize: 0, scratchBytes: 2048)
    XCTAssertEqual(zero.0, .invalid)

    let empty = writeSegmented(
      payload: [], path: segmentationPathV4(), segmentSize: 1000, scratchBytes: 2048)
    XCTAssertEqual(empty.0, .invalid)

    let oversize = writeSegmented(
      payload: segmentationPayload(65528), path: segmentationPathV4(mtu: 65535),
      segmentSize: 1400, scratchBytes: 2048)
    XCTAssertEqual(oversize.0, .invalid)
  }

  func testPumpPublishesSuccessiveSegmentsFromFixedScratch() throws {
    let local: [UInt8] = [192, 0, 2, 1]
    let peer: [UInt8] = [198, 51, 100, 2]
    let pump = NetPump(capacity: 4)
    let route = UdpRoute(
      family: .v4, source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
      hops: 64, mtu: 1500)
    var published: [[UInt8]] = []
    let result = pump.sendDatagramTrain(
      route, segmentationPayload(3000), segmentSize: 1000, at: 50
    ) { egress in
      published.append(egress.bytes)
      return true
    }
    guard case .packet(let finalSegment) = result else {
      return XCTFail("pump segmentation refused a valid train")
    }
    XCTAssertEqual(published.count, 3)
    XCTAssertEqual(finalSegment, published.last ?? [])
    for segment in published {
      guard case .accepted = decodeUdp(segment) else {
        return XCTFail("pump segment does not decode")
      }
    }
  }

  func testPumpHonorsASmallerExplicitSegmentationBound() {
    let local: [UInt8] = [192, 0, 2, 1]
    let peer: [UInt8] = [198, 51, 100, 2]
    // Scratch of exactly the worst extent admits the train; one byte less
    // is an honest refusal that publishes nothing.
    let exact = NetPump(capacity: 4, udpSegmentationBytes: 1028)
    let route = UdpRoute(
      family: .v4, source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
      hops: 64, mtu: 1500)
    var exactCount = 0
    guard case .packet = exact.sendDatagramTrain(
      route, segmentationPayload(2000), segmentSize: 1000, at: 0,
      publish: { _ in exactCount += 1; return true })
    else { return XCTFail("exact scratch refused a train it can encode") }
    XCTAssertEqual(exactCount, 2)

    let short = NetPump(capacity: 4, udpSegmentationBytes: 1027)
    var shortCount = 0
    let result = short.sendDatagramTrain(
      route, segmentationPayload(2000), segmentSize: 1000, at: 0,
      publish: { _ in shortCount += 1; return true })
    XCTAssertEqual(result, .tooLarge)
    XCTAssertEqual(shortCount, 0)
  }
}
