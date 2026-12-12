import TarwinNetIPv6
import XCTest

@testable import TarwinNet

private final class UdpFragmentationTestScratch {
  let datagram: UnsafeMutableRawBufferPointer
  let fragment: UnsafeMutableRawBufferPointer

  init(datagramBytes: Int, fragmentBytes: Int) {
    datagram = .allocate(byteCount: datagramBytes, alignment: 8)
    fragment = .allocate(byteCount: fragmentBytes, alignment: 8)
  }

  deinit {
    fragment.deallocate()
    datagram.deallocate()
  }
}

private func fragmentationPath(mtu: UInt32 = 1500) -> IpPath {
  IpPath(
    source: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1),
    destination: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 2),
    hops: 64, mtu: mtu)
}

private func fragmentationPayload(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 41 &+ 7) }
}

private func writeFragmented(
  payload: [UInt8], path: IpPath, datagramBytes: Int, fragmentBytes: Int
) -> (UdpFragmentationWrite, [[UInt8]], [UInt8]) {
  let scratch = UdpFragmentationTestScratch(
    datagramBytes: datagramBytes, fragmentBytes: fragmentBytes)
  var fragments: [[UInt8]] = []
  let outcome = payload.withUnsafeBytes { payloadBytes in
    UdpFragmentation.write(
      path: path, sourcePort: 5000, destinationPort: 6000,
      payload: PacketBytes(payloadBytes), identification: 0x2468_ace0,
      datagramStorage: scratch.datagram, fragmentStorage: scratch.fragment
    ) { fragment in
      fragments.append(Array(fragment.base))
    }
  }
  let finalScratch = Array(
    UnsafeRawBufferPointer(start: scratch.fragment.baseAddress, count: fragments.last?.count ?? 0))
  return (outcome, fragments, finalScratch)
}

final class UdpFragmentationTests: XCTestCase {
  func testFixedScratchStreamsExactlyTheFragmentTrainAndReassembles() throws {
    let payload = fragmentationPayload(3000)
    let (outcome, fragments, finalScratch) = writeFragmented(
      payload: payload, path: fragmentationPath(), datagramBytes: 3048, fragmentBytes: 1496)
    XCTAssertEqual(outcome, .written(fragments: 3, finalBytes: 160))
    XCTAssertEqual(fragments.map(\.count), [1496, 1496, 160])
    XCTAssertEqual(finalScratch, fragments.last ?? [])

    for fragment in fragments {
      XCTAssertEqual(fragment[6], 44)
      XCTAssertEqual(fragment[40], 17)
      XCTAssertEqual(Array(fragment[44..<48]), [0x24, 0x68, 0xac, 0xe0])
    }
    XCTAssertEqual(Int(fragments[0][48]) << 8 | Int(fragments[0][49]), 5000)
    XCTAssertNotEqual(Int(fragments[0][54]) << 8 | Int(fragments[0][55]), 0)

    var reassembler = try XCTUnwrap(IpReassembler())
    var completed: [UInt8]?
    for fragment in [fragments[2], fragments[0], fragments[1]] {
      switch reassembler.input(fragment, at: 0) {
      case .complete(let datagram): completed = datagram
      case .fragment: break
      case let other: XCTFail("fragment input failed: \(other)")
      }
    }
    let datagram = try XCTUnwrap(completed)
    guard case .accepted(let udp) = decodeUdp(datagram) else {
      return XCTFail("reassembled fragments did not form one valid UDP datagram")
    }
    XCTAssertEqual(Array(datagram[udp.payload..<udp.payload + udp.length]), payload)
  }

  func testUnfragmentedAndNonIPv6TrafficDoNotPublish() {
    let small = writeFragmented(
      payload: fragmentationPayload(64), path: fragmentationPath(),
      datagramBytes: 256, fragmentBytes: 256)
    XCTAssertEqual(small.0, .unfragmented)
    XCTAssertTrue(small.1.isEmpty)

    let v4 = IpPath(
      source: NetAddress(v4: 0xc000_0201), destination: NetAddress(v4: 0xc633_6402),
      hops: 64, mtu: 1500)
    let ipv4 = writeFragmented(
      payload: fragmentationPayload(3000), path: v4,
      datagramBytes: 4096, fragmentBytes: 2048)
    XCTAssertEqual(ipv4.0, .invalid)
    XCTAssertTrue(ipv4.1.isEmpty)
  }

  func testShortScratchPublishesNoPartialTrain() {
    let datagramShort = writeFragmented(
      payload: fragmentationPayload(3000), path: fragmentationPath(),
      datagramBytes: 3047, fragmentBytes: 1496)
    XCTAssertEqual(datagramShort.0, .noRoom)
    XCTAssertTrue(datagramShort.1.isEmpty)

    // Fragment scratch smaller than the train's full-fragment extent is an
    // encoder refusal before publication. Preflighting the worst extent is
    // what keeps that refusal atomic rather than emitting a partial train.
    let fragmentShort = writeFragmented(
      payload: fragmentationPayload(3000), path: fragmentationPath(),
      datagramBytes: 3048, fragmentBytes: 1448)
    XCTAssertEqual(fragmentShort.0, .noRoom)
    XCTAssertTrue(fragmentShort.1.isEmpty)
  }

  func testPumpPublishesSuccessiveFragmentsFromFixedScratch() throws {
    let local: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    let remote: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
    let route = UdpRoute(
      family: .v6, source: local, destination: remote, sourcePort: 5000,
      destinationPort: 6000, hops: 64, mtu: 1500)
    let pump = NetPump(capacity: 1, udpFragmentationBytes: 3048)
    var published: [[UInt8]] = []
    var partialChecksums = 0
    let result = pump.sendDatagram(route, fragmentationPayload(3000), at: 0) { egress in
      published.append(egress.bytes)
      if egress.udpChecksumPartial { partialChecksums += 1 }
      return true
    }
    XCTAssertEqual(published.map(\.count), [1496, 1496, 160])
    XCTAssertEqual(partialChecksums, 0)
    guard case .packet(let final) = result else {
      return XCTFail("fixed fragmentation did not encode: \(result)")
    }
    let last = try XCTUnwrap(published.last)
    XCTAssertEqual(final, last)
  }

  func testPumpUsesExplicitScratchGeometryWithoutPublishingPartialOutput() {
    let local: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    let remote: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
    let route = UdpRoute(
      family: .v6, source: local, destination: remote, sourcePort: 5000,
      destinationPort: 6000, hops: 64, mtu: 1500)
    let pump = NetPump(capacity: 1, udpFragmentationBytes: 1400)
    let result = pump.sendDatagram(route, fragmentationPayload(3000), at: 0) { _ in
      XCTFail("short fragmentation scratch published a fragment")
      return true
    }
    XCTAssertEqual(result, .tooLarge)
  }
}
