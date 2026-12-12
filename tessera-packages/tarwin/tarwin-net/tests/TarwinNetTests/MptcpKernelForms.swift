import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The allocation-free forms of the MPTCP wire mathematics against the
/// array forms the rest of the module still calls: both must put the same
/// octets on the wire and derive the same keys.
final class MptcpKernelFormsTests: XCTestCase {
  private struct Generator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 11 ^ state << 23
    }
    mutating func bytes(_ count: Int) -> [UInt8] {
      (0..<count).map { _ in UInt8(truncatingIfNeeded: next()) }
    }
  }
  /// RFC 2104 written out over the injected hash, as the array forms do.
  private let reference: ([UInt8]) -> [UInt8] = { sha256($0) }

  func testTokenAndSequenceDerivationsAgreeWithTheHashOfTheKey() {
    var random = Generator(state: 11)
    for _ in 0..<200 {
      let key = random.next()
      XCTAssertEqual(mptcpToken(key), mptcpToken(key, sha256: reference))
      XCTAssertEqual(mptcpIdsn(key), mptcpIdsn(key, sha256: reference))
    }
  }

  func testJoinAndAddressMacsAgreeWithTheHmacWrittenOut() {
    var random = Generator(state: 12)
    for round in 0..<200 {
      let own = random.next()
      let peer = random.next()
      let ownNonce = UInt32(truncatingIfNeeded: random.next())
      let peerNonce = UInt32(truncatingIfNeeded: random.next())
      let full = mpJoinHmac(
        ownKey: own, peerKey: peer, ownNonce: ownNonce, peerNonce: peerNonce, sha256: reference)
      let digest = mpJoinHmac(ownKey: own, peerKey: peer, ownNonce: ownNonce, peerNonce: peerNonce)
      XCTAssertEqual(digest.bytes, full)
      for width in [8, 20] {
        let mac = MpTruncatedMac(leading: width, of: digest)
        XCTAssertEqual((0..<mac.count).map { mac[$0] }, Array(full[0..<width]))
      }
      let address = random.bytes(round % 2 == 0 ? 4 : 16)
      let port: UInt16? = round % 3 == 0 ? nil : UInt16(truncatingIfNeeded: random.next())
      let id = UInt8(truncatingIfNeeded: random.next())
      let expect = mpAddAddrHmac(
        ownKey: own, peerKey: peer, addressId: id, address: address, port: port, sha256: reference)
      let mac = mpAddAddrHmac(
        ownKey: own, peerKey: peer, addressId: id,
        address: address.withPacketBytes { NetAddress($0)! }, port: port)
      XCTAssertEqual((0..<mac.count).map { mac[$0] }, expect)
    }
  }

  func testATruncatedMacOfAnyWidthReadsBackAsItWasWritten() {
    var random = Generator(state: 13)
    for width in 0...20 {
      let octets = random.bytes(width)
      let mac = octets.withPacketBytes { MpTruncatedMac($0) }
      XCTAssertEqual(mac.map { m in (0..<m.count).map { m[$0] } }, octets)
      var room = [UInt8](repeating: 0xee, count: 24)
      let written = room.withUnsafeMutableBytes { raw -> Int in
        var writer = PacketWriter(raw)
        return mac!.write(to: &writer) ? writer.written.count : -1
      }
      XCTAssertEqual(Array(room[0..<max(0, written)]), octets)
    }
    XCTAssertNil(random.bytes(21).withPacketBytes { MpTruncatedMac($0) })
  }

  /// The data-level checksum against the one's-complement sum written
  /// out over the pseudo-header and payload, odd lengths included.
  func testDataChecksumAgreesWithThePlainSumOverPseudoHeaderAndPayload() {
    var random = Generator(state: 14)
    for length in [0, 1, 2, 3, 7, 64, 1459, 1460, 65_535] {
      let dsn = random.next()
      let ssn = UInt32(truncatingIfNeeded: random.next())
      let payload = random.bytes(length)
      var bytes: [UInt8] = (0..<8).map { UInt8(truncatingIfNeeded: dsn >> UInt64(56 - 8 * $0)) }
      bytes += (0..<4).map { UInt8(truncatingIfNeeded: ssn >> UInt32(24 - 8 * $0)) }
      bytes += [UInt8(length >> 8), UInt8(truncatingIfNeeded: length), 0, 0]
      bytes += payload
      var sum: UInt64 = 0
      for i in stride(from: 0, to: bytes.count - bytes.count % 2, by: 2) {
        sum += UInt64(bytes[i]) << 8 | UInt64(bytes[i + 1])
      }
      if bytes.count % 2 != 0 { sum += UInt64(bytes[bytes.count - 1]) << 8 }
      while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
      XCTAssertEqual(
        mpDssChecksum(
          dsn: dsn, subflowSequence: ssn, dataLevelLength: UInt16(length), payload: payload),
        UInt16(~sum & 0xffff), "length \(length)")
    }
  }

  /// A writer one octet short refuses every option rather than writing a
  /// truncated one.
  func testAnOptionThatDoesNotFitIsRefused() {
    let capable = MpCapable(
      version: 1, flags: 0x81, senderKey: 1, receiverKey: 2, dataLevelLength: 9, dataChecksum: 7)
    let dss = DssOption(
      dataAck: 1, dataSequence: 2, subflowSequence: 3, dataLevelLength: 4, checksum: 5,
      dataFin: false)
    var remove = MpRemoveAddr()
    for id in 0..<UInt8(MpRemoveAddr.capacity) { XCTAssertTrue(remove.append(id)) }
    XCTAssertFalse(remove.append(0xff))
    let writers: [(String, Int, (inout PacketWriter) -> Bool)] = [
      ("capable", capable.encode(role: .ackWithData, checksum: true).count,
        { capable.write(role: .ackWithData, checksum: true, to: &$0) }),
      ("dss", dss.encode(ack64: true, dsn64: true).count,
        { dss.write(ack64: true, dsn64: true, to: &$0) }),
      ("remove", remove.encode().count, { remove.write(to: &$0) }),
      ("fail", 10, { MpFail(dataSequence: 9).write(to: &$0) }),
      ("fastclose", 10, { MpFastClose(receiverKey: 9).write(to: &$0) }),
    ]
    for (name, length, write) in writers {
      for capacity in [length - 1, length] {
        var room = [UInt8](repeating: 0, count: capacity)
        let fitted = room.withUnsafeMutableBytes { raw -> Bool in
          var writer = PacketWriter(raw)
          return write(&writer) && writer.written.count == length
        }
        XCTAssertEqual(fitted, capacity == length, name)
      }
    }
    XCTAssertEqual(MpRemoveAddr.decode(remove.encode()[...]), remove)
  }

  /// Writing and reading an option costs no more per call with a long
  /// run behind it: nothing is retained between calls.
  func testOptionCodecCostStaysFlatOverAMillionOptions() {
    func run(_ count: Int) -> UInt64 {
      var room = [UInt8](repeating: 0, count: 40)
      var checksum: UInt64 = 0
      let start = DispatchTime.now().uptimeNanoseconds
      room.withUnsafeMutableBytes { raw in
        for i in 0..<count {
          let option = DssOption(
            dataAck: UInt64(i), dataSequence: UInt64(i) &* 3, subflowSequence: UInt32(i),
            dataLevelLength: 1460, checksum: nil, dataFin: false)
          var writer = PacketWriter(raw)
          guard option.write(ack64: true, dsn64: true, to: &writer),
            let back = DssOption.decode(writer.written, checksumNegotiated: false)
          else { continue }
          checksum &+= back.dataSequence ?? 0
        }
      }
      XCTAssertNotEqual(checksum, 0)
      return (DispatchTime.now().uptimeNanoseconds - start) / UInt64(count)
    }
    let short = run(10_000)
    let long = run(1_000_000)
    print("MPTCP DSS write+read: \(short) ns/option over 10k, \(long) ns over 1M")
    XCTAssertLessThanOrEqual(long, short * 4 + 2_000)
  }
}
