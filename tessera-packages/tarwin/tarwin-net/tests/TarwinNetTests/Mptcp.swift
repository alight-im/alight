import TarwinNetIPv6
import XCTest

@testable import TarwinNet

private func referenceSha256(_ bytes: [UInt8]) -> [UInt8] {
  var h = Sha256ref()
  for b in bytes { h.add(b) }
  var out: [UInt8] = []
  let digest = h.finish()
  for i in 0..<32 { out.append(digest[i]) }
  return out
}

final class MptcpTests: XCTestCase {
  func testTokenAndIdsnDerivationMatchesSha256Truncation() {
    // Reference digest of key 0x0123456789abcdef in network byte order:
    // 55c53f5d490297900cefa825d0c8e8e9532ee8a118abe7d8570762cd38be9818
    let key: UInt64 = 0x0123_4567_89ab_cdef
    XCTAssertEqual(mptcpToken(key, sha256: referenceSha256), 0x55c5_3f5d)
    XCTAssertEqual(mptcpIdsn(key, sha256: referenceSha256), 0x5707_62cd_38be_9818)
  }

  func testCapableSynEncodeIsFourOctetHeader() {
    let c = MpCapable(
      version: 1, flags: MpCapable.flagChecksum | MpCapable.flagHmacSha256,
      senderKey: nil, receiverKey: nil, dataLevelLength: nil)
    let body = c.encode(role: .syn, checksum: false)
    XCTAssertEqual(body, [0x01, 0x81])
  }

  func testCapableRoundTripsAcrossRoles() {
    let c = MpCapable(
      version: 1, flags: MpCapable.flagChecksum | MpCapable.flagHmacSha256,
      senderKey: 0x1111_2222_3333_4444, receiverKey: 0xaaaa_bbbb_cccc_dddd,
      dataLevelLength: 1000, dataChecksum: 0x4a5b)
    let synAck = MpCapable.decode(c.encode(role: .synAck, checksum: false)[...])
    XCTAssertEqual(synAck?.senderKey, 0x1111_2222_3333_4444)
    XCTAssertNil(synAck?.receiverKey)
    let ack = MpCapable.decode(c.encode(role: .ack, checksum: false)[...])
    XCTAssertEqual(ack?.senderKey, 0x1111_2222_3333_4444)
    XCTAssertEqual(ack?.receiverKey, 0xaaaa_bbbb_cccc_dddd)
    let withData = MpCapable.decode(c.encode(role: .ackWithData, checksum: true)[...])
    XCTAssertEqual(withData?.dataLevelLength, 1000)
    XCTAssertEqual(withData?.dataChecksum, 0x4a5b)
  }

  func testCapableDecodeRejectsWireViolations() {
    // B=1 extensibility must be silently ignored → nil.
    XCTAssertNil(MpCapable.decode([0x01, 0x41]))
    // No crypto algorithm (D–H all zero) is invalid.
    XCTAssertNil(MpCapable.decode([0x01, 0x80]))
    // Odd lengths never parse.
    XCTAssertNil(MpCapable.decode([0x01, 0x81, 0x00]))
    XCTAssertNil(MpCapable.decode(Array(repeating: UInt8(0), count: 12)[...]))
  }

  func testNegotiationChecksumUnionAndCryptoChoice() {
    let sha = MpCapable.flagHmacSha256
    // Either side demanding checksums means checksums.
    XCTAssertEqual(
      MpCapableNegotiation.ackFlags(syn: MpCapable.flagChecksum | sha, synAck: sha),
      MpCapable.flagChecksum | sha)
    XCTAssertEqual(
      MpCapableNegotiation.ackFlags(syn: sha, synAck: MpCapable.flagChecksum | sha),
      MpCapable.flagChecksum | sha)
    XCTAssertEqual(MpCapableNegotiation.ackFlags(syn: sha, synAck: sha), sha)
    // Responder must pick exactly one bit the initiator proposed.
    XCTAssertNil(MpCapableNegotiation.ackFlags(syn: sha, synAck: 0))
    XCTAssertNil(MpCapableNegotiation.ackFlags(syn: sha, synAck: sha | 0x02))
  }

  func testDssRoundTrip32Bit() {
    let dss = DssOption(
      dataAck: 1000, dataSequence: 5000, subflowSequence: 100, dataLevelLength: 500,
      checksum: 0xbeef, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: false)
    // flags: A + M set, widths 4/4.
    XCTAssertEqual(body[0], 0x20)
    XCTAssertEqual(body[1], DssOption.flagAckPresent | DssOption.flagMappingPresent)
    XCTAssertEqual(body.count, 2 + 4 + 4 + 4 + 2 + 2)
    let back = DssOption.decode(body[...], checksumNegotiated: true)
    XCTAssertEqual(back, dss)
  }

  func testDssRoundTrip64BitWithFin() {
    let dss = DssOption(
      dataAck: 0x1_0000_0001, dataSequence: 0x2_0000_0002, subflowSequence: 7,
      dataLevelLength: 60, checksum: nil, dataFin: true)
    let body = dss.encode(ack64: true, dsn64: true)
    XCTAssertEqual(
      body[1],
      DssOption.flagAckPresent | DssOption.flagAck64 | DssOption.flagMappingPresent
        | DssOption.flagDsn64 | DssOption.flagDataFin)
    let back = DssOption.decode(body[...], checksumNegotiated: false)
    XCTAssertEqual(back, dss)
    XCTAssertTrue(back?.dataFin ?? false)
  }

  func testDssDecodeRejectsTruncationAndTrailing() {
    let dss = DssOption(
      dataAck: 1, dataSequence: 2, subflowSequence: 3, dataLevelLength: 4,
      checksum: 5, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: false)
    // Truncated by one.
    XCTAssertNil(DssOption.decode(body.dropLast()[...], checksumNegotiated: true))
    // One octet of trailing garbage.
    XCTAssertNil(DssOption.decode((body + [0])[...], checksumNegotiated: true))
    // Without negotiated checksum the trailing two octets are garbage.
    XCTAssertNil(DssOption.decode(body[...], checksumNegotiated: false))
    // Reserved bits set.
    var bad = body
    bad[1] |= 0x80
    XCTAssertNil(DssOption.decode(bad[...], checksumNegotiated: true))
  }

  func testDssAckOnlyMappingAbsent() {
    let dss = DssOption(
      dataAck: 42, dataSequence: nil, subflowSequence: nil, dataLevelLength: nil,
      checksum: nil, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: false)
    XCTAssertEqual(body.count, 2 + 4)
    let back = DssOption.decode(body[...], checksumNegotiated: true)
    XCTAssertEqual(back?.dataAck, 42)
    XCTAssertNil(back?.dataSequence)
  }
  // MARK: - MP_JOIN

  func testJoinSynRoundTripAndWireShape() {
    let j = MpJoin(
      backup: true, addressId: 7, receiverToken: 0xdead_beef, senderNonce: 0x1234_5678,
      truncatedHmac: [])!
    let body = j.encode(role: .syn)
    XCTAssertEqual(body.count, 10)
    XCTAssertEqual(body[0], 0x11)  // subtype 1, backup set
    XCTAssertEqual(body[1], 7)
    XCTAssertEqual(Array(body[2..<6]), [0xde, 0xad, 0xbe, 0xef])
    XCTAssertEqual(Array(body[6..<10]), [0x12, 0x34, 0x56, 0x78])
    let back = MpJoin.decode(body[...])
    XCTAssertEqual(back?.backup, true)
    XCTAssertEqual(back?.addressId, 7)
    XCTAssertEqual(back?.receiverToken, 0xdead_beef)
    XCTAssertEqual(back?.senderNonce, 0x1234_5678)
    XCTAssertEqual(back?.truncatedHmac, [])
  }

  func testJoinSynAckRoundTrip() {
    let hmac: [UInt8] = [0x47, 0xea, 0x31, 0x4b, 0x62, 0x43, 0xdc, 0xfb]
    let j = MpJoin(
      backup: false, addressId: 3, receiverToken: nil, senderNonce: 0x2222_2222,
      truncatedHmac: hmac)!
    let body = j.encode(role: .synAck)
    XCTAssertEqual(body.count, 14)
    XCTAssertEqual(body[0], 0x10)
    XCTAssertEqual(Array(body[2..<10]), hmac)
    let back = MpJoin.decode(body[...])
    XCTAssertEqual(back?.senderNonce, 0x2222_2222)
    XCTAssertEqual(back?.truncatedHmac, hmac)
    XCTAssertNil(back?.receiverToken)
  }

  func testJoinAckRoundTripHasNoAddressIdOrBackup() {
    let hmac: [UInt8] = [
      0x47, 0xea, 0x31, 0x4b, 0x62, 0x43, 0xdc, 0xfb, 0xf0, 0xfb,
      0xbd, 0xde, 0x7c, 0xde, 0x4b, 0x6a, 0x26, 0x81, 0x6d, 0xbd,
    ]
    let j = MpJoin(
      backup: false, addressId: 0, receiverToken: nil, senderNonce: nil, truncatedHmac: hmac)!
    let body = j.encode(role: .ack)
    XCTAssertEqual(body.count, 22)
    XCTAssertEqual(body[0], 0x10)
    XCTAssertEqual(body[1], 0)
    let back = MpJoin.decode(body[...])
    XCTAssertEqual(back?.truncatedHmac, hmac)
    XCTAssertNil(back?.senderNonce)
  }

  func testJoinDecodeRejectsWireViolations() {
    // Wrong lengths for every role.
    for n in [0, 2, 9, 11, 13, 15, 21, 23] {
      XCTAssertNil(MpJoin.decode(Array(repeating: 0x10, count: n)[...]), "length \(n)")
    }
    // Subtype other than 1.
    var syn = MpJoin(
      backup: false, addressId: 1, receiverToken: 1, senderNonce: 1, truncatedHmac: []
    )!.encode(role: .syn)
    syn[0] = 0x20
    XCTAssertNil(MpJoin.decode(syn[...]))
    // Reserved bits in the SYN/SYNACK flags triple.
    syn = MpJoin(
      backup: false, addressId: 1, receiverToken: 1, senderNonce: 1, truncatedHmac: []
    )!.encode(role: .syn)
    syn[0] |= 0x02
    XCTAssertNil(MpJoin.decode(syn[...]))
    // ACK form: reserved second octet and low nibble must be zero.
    var ack = MpJoin(
      backup: false, addressId: 0, receiverToken: nil, senderNonce: nil,
      truncatedHmac: [UInt8](repeating: 0, count: 20)
    )!.encode(role: .ack)
    ack[1] = 1
    XCTAssertNil(MpJoin.decode(ack[...]))
    ack[1] = 0
    ack[0] |= 1
    XCTAssertNil(MpJoin.decode(ack[...]))
  }

  func testJoinHmacMatchesIndependentVectors() {
    // Independently computed with python3 hmac/hashlib per RFC 8684 §3.2:
    // Key-A 0x0123456789abcdef, Key-B 0xfedcba9876543210,
    // R-A 0x11111111, R-B 0x22222222.
    let a = mpJoinHmac(
      ownKey: 0x0123_4567_89ab_cdef, peerKey: 0xfedc_ba98_7654_3210,
      ownNonce: 0x1111_1111, peerNonce: 0x2222_2222, sha256: referenceSha256)
    XCTAssertEqual(
      a.map { String(format: "%02x", $0) }.joined(),
      "47ea314b6243dcfbf0fbbdde7cde4b6a26816dbda3f3e599a15cad3e55e0d2d8")
    let b = mpJoinHmac(
      ownKey: 0xfedc_ba98_7654_3210, peerKey: 0x0123_4567_89ab_cdef,
      ownNonce: 0x2222_2222, peerNonce: 0x1111_1111, sha256: referenceSha256)
    XCTAssertEqual(
      b.map { String(format: "%02x", $0) }.joined(),
      "b127f56db7b4d8d3b2916689013ab5ca858c6f33e5d820f760f4172e12c6e168")
    // Edge keys: zero and all-ones.
    let a2 = mpJoinHmac(
      ownKey: 0, peerKey: 0xffff_ffff_ffff_ffff, ownNonce: 0, peerNonce: 0xdead_beef,
      sha256: referenceSha256)
    XCTAssertEqual(
      a2.map { String(format: "%02x", $0) }.joined(),
      "493e6ebed7e335ac936b29857aa6f64bec4b2fdbb93334a89794380f73e8f960")
  }

  func testJoinHmacTruncationsAreLeftmost() {
    let full = mpJoinHmac(
      ownKey: 0x0123_4567_89ab_cdef, peerKey: 0xfedc_ba98_7654_3210,
      ownNonce: 0x1111_1111, peerNonce: 0x2222_2222, sha256: referenceSha256)
    XCTAssertEqual(full.count, 32)
    // SYN/ACK takes the leftmost 64 bits, the ACK the leftmost 160.
    XCTAssertEqual(Array(full.prefix(8)).map { String(format: "%02x", $0) }.joined(), "47ea314b6243dcfb")
    XCTAssertEqual(Array(full.prefix(20)).map { String(format: "%02x", $0) }.joined(), "47ea314b6243dcfbf0fbbdde7cde4b6a26816dbd")
  }
  // MARK: - MP_TCPRST / MP_PRIO / ADD_ADDR / REMOVE_ADDR

  func testTcpRstCodecRoundTripAndValidation() {
    for transient in [true, false] {
      for reason: UInt8 in [0, 1, 6, 0xff] {
        let r = MpTcpRst(transient: transient, reason: reason)
        XCTAssertEqual(MpTcpRst.decode(r.encode()[...]), r)
      }
    }
    let t = MpTcpRst(transient: true, reason: 3).encode()
    XCTAssertEqual(t, [0x81, 3])
    // Wrong length, wrong subtype rejected; reserved flags ignored.
    XCTAssertNil(MpTcpRst.decode([0x81][...]))
    XCTAssertNil(MpTcpRst.decode([0x20, 0][...]))
    var reserved = MpTcpRst(transient: false, reason: 2).encode()
    reserved[0] |= 0x0e
    XCTAssertEqual(MpTcpRst.decode(reserved[...]), MpTcpRst(transient: false, reason: 2))
  }

  func testPrioCodecRoundTripAndValidation() {
    XCTAssertEqual(MpPrio(backup: true).encode(), [0x51])
    XCTAssertEqual(MpPrio(backup: false).encode(), [0x50])
    XCTAssertEqual(MpPrio.decode([0x51][...])?.backup, true)
    XCTAssertEqual(MpPrio.decode([0x50][...])?.backup, false)
    XCTAssertNil(MpPrio.decode([0x51, 0][...]))
    XCTAssertNil(MpPrio.decode([0x52][...]))
    XCTAssertNil(MpPrio.decode([][...]))
  }

  func testRemoveAddrRoundTripAndValidation() {
    let r = MpRemoveAddr(addressIds: [3, 7, 9])!
    XCTAssertEqual(r.encode(), [0x40, 3, 7, 9])
    XCTAssertEqual(MpRemoveAddr.decode(r.encode()[...])?.addressIds, [3, 7, 9])
    // At least one ID is mandatory; reserved low nibble must be zero.
    XCTAssertNil(MpRemoveAddr.decode([0x40][...]))
    XCTAssertNil(MpRemoveAddr.decode([0x41, 3][...]))
    XCTAssertNil(MpRemoveAddr.decode([0x30, 3][...]))
  }

  func testAddAddrShapesRoundTrip() {
    for address in [[192, 0, 2, 77], [UInt8](repeating: 0, count: 15) + [1]] {
      for port in [nil, UInt16(8080)] as [UInt16?] {
        for echoing in [true, false] {
          let hmac: [UInt8] = echoing ? [] : [UInt8](repeating: 0xab, count: 8)
          let a = MpAddAddr(
            echoing: echoing, addressId: 5, address: address, port: port,
            truncatedHmac: hmac)!
          let back = MpAddAddr.decode(a.encode()[...])
          XCTAssertEqual(back?.echoing, echoing)
          XCTAssertEqual(back?.addressId, 5)
          XCTAssertEqual(back?.address, address)
          XCTAssertEqual(back?.port, port)
          XCTAssertEqual(back?.truncatedHmac ?? [], hmac)
        }
      }
    }
  }

  func testAddAddrRejectsBrokenShapes() {
    // Truncated anywhere, lengths that fit no combination, bad subtype,
    // reserved bits.
    let good = MpAddAddr(
      echoing: false, addressId: 5, address: [192, 0, 2, 77], port: 8080,
      truncatedHmac: [UInt8](repeating: 0xab, count: 8)
    )!.encode()
    XCTAssertEqual(good.count, 2 + 4 + 2 + 8)
    for n in 0..<good.count {
      // Length-driven parsing is genuinely ambiguous where a prefix is
      // itself a valid shape: 14 octets with E=0 is a complete v4
      // no-port option. Everything else must reject.
      if n == 14 { continue }
      XCTAssertNil(MpAddAddr.decode(Array(good[..<n])[...]), "prefix \(n)")
    }
    var bad = good
    bad[0] = 0x40
    XCTAssertNil(MpAddAddr.decode(bad[...]))
    // RFC 8684 §3.4.1: the unassigned flag bits MUST be ignored by the
    // receiver — a nonzero reserved bit is not a broken shape.
    var reserved = good
    reserved[0] |= 0x0e
    XCTAssertNotNil(MpAddAddr.decode(reserved[...]))
  }

  func testAddAddrHmacMatchesIndependentVectors() {
    // Independently computed with python3 hmac/hashlib: Key-A
    // 0x0123456789abcdef first, Key-B 0xfedcba9876543210 second;
    // message is the wire content with the port zero-filled when absent;
    // the wire truncation takes the RIGHTMOST 64 bits.
    let v4port = mpAddAddrHmac(
      ownKey: 0x0123_4567_89ab_cdef, peerKey: 0xfedc_ba98_7654_3210,
      addressId: 5, address: [192, 0, 2, 77], port: 8080, sha256: referenceSha256)
    XCTAssertEqual(
      v4port.map { String(format: "%02x", $0) }.joined(), "d209e4c81c8acf8f")
    let v4noport = mpAddAddrHmac(
      ownKey: 0x0123_4567_89ab_cdef, peerKey: 0xfedc_ba98_7654_3210,
      addressId: 5, address: [192, 0, 2, 77], port: nil, sha256: referenceSha256)
    XCTAssertEqual(
      v4noport.map { String(format: "%02x", $0) }.joined(), "5eb993e4490355ce")
    let v6 = mpAddAddrHmac(
      ownKey: 0x0123_4567_89ab_cdef, peerKey: 0xfedc_ba98_7654_3210,
      addressId: 9, address: [UInt8](repeating: 0, count: 15) + [1], port: nil,
      sha256: referenceSha256)
    XCTAssertEqual(
      v6.map { String(format: "%02x", $0) }.joined(), "4136ae394c1ccabe")
  }

  // MARK: - MP_FAIL / MP_FASTCLOSE / fallback integrity

  func testFailCodecRoundTripAndValidation() {
    let f = MpFail(dataSequence: 0x0102_0304_0506_0708)
    let body = f.encode()
    XCTAssertEqual(body.count, 10)
    XCTAssertEqual(body[0], 0x60)
    XCTAssertEqual(body[1], 0)
    XCTAssertEqual(Array(body[2..<10]), [1, 2, 3, 4, 5, 6, 7, 8])
    XCTAssertEqual(MpFail.decode(body[...]), f)
    // The DSN is always full width — no 32-bit form exists.
    XCTAssertNil(MpFail.decode(Array(body[..<6])[...]))
    var reserved = body
    reserved[1] = 1
    XCTAssertNil(MpFail.decode(reserved[...]))
    reserved = body
    reserved[0] = 0x61
    XCTAssertNil(MpFail.decode(reserved[...]))
  }

  func testFastCloseCodecRoundTripAndValidation() {
    let c = MpFastClose(receiverKey: 0xfedc_ba98_7654_3210)
    let body = c.encode()
    XCTAssertEqual(body.count, 10)
    XCTAssertEqual(body[0], 0x70)
    XCTAssertEqual(MpFastClose.decode(body[...]), c)
    XCTAssertNil(MpFastClose.decode(Array(body[..<9])[...]))
    var reserved = body
    reserved[0] = 0x71
    XCTAssertNil(MpFastClose.decode(reserved[...]))
  }

  func testDssChecksumMatchesIndependentComputation() {
    // Independently computed with python3 struct over the Figure 10
    // pseudo-header plus payload.
    XCTAssertEqual(
      mpDssChecksum(
        dsn: 1000, subflowSequence: 0, dataLevelLength: 10,
        payload: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
      0xe7f4)
    XCTAssertEqual(
      mpDssChecksum(
        dsn: 0xffff_ffff_ffff_ffff, subflowSequence: 4_000_000_000, dataLevelLength: 1,
        payload: [0xff]),
      0xea91)
    // Length zero — the infinite mapping — checksums the pseudo-header alone.
    XCTAssertEqual(
      mpDssChecksum(dsn: 1000, subflowSequence: 0, dataLevelLength: 0, payload: []),
      0xfc17)
  }

  func testIntegrityHandshakeConfirmationLiftsDssMandate() {
    var integrity = MpSubflowIntegrity(role: .initial)
    XCTAssertTrue(integrity.dssMandatory)
    // Handshake-only acks never confirm.
    XCTAssertEqual(integrity.acknowledgment(hasDataAck: false, forData: false), .none)
    XCTAssertTrue(integrity.dssMandatory)
    XCTAssertEqual(integrity.acknowledgment(hasDataAck: true, forData: true), .dssConfirmed)
    XCTAssertFalse(integrity.dssMandatory)
    // After confirmation, missing DSS is no longer evidence.
    XCTAssertEqual(integrity.acknowledgment(hasDataAck: false, forData: true), .none)
  }

  func testIntegrityMiddleboxStripDecisions() {
    var initial = MpSubflowIntegrity(role: .initial)
    // Data acked but no DSS data ack before confirmation: the initial
    // subflow falls back to regular TCP behind an infinite mapping.
    XCTAssertEqual(
      initial.acknowledgment(hasDataAck: false, forData: true), .infiniteMappingFallback)
    var joined = MpSubflowIntegrity(role: .joined)
    // The same evidence on a joined subflow kills it with MP_TCPRST.
    XCTAssertEqual(
      joined.acknowledgment(hasDataAck: false, forData: true), .resetMiddleboxInterference)
    // After either decision the machine is closed: no double decisions.
    XCTAssertEqual(initial.acknowledgment(hasDataAck: false, forData: true), .none)
    XCTAssertEqual(joined.unmappedDataExhausted(), .none)
  }

  func testIntegrityChecksumFailurePaths() {
    var multi = MpSubflowIntegrity(role: .joined)
    XCTAssertEqual(
      multi.checksumFailure(at: 5000, singleSubflowContiguous: false),
      .sendFail(dataSequence: 5000))
    var single = MpSubflowIntegrity(role: .initial)
    // Single subflow, contiguous in flight: infinite mapping fallback.
    XCTAssertEqual(
      single.checksumFailure(at: 5000, singleSubflowContiguous: true),
      .infiniteMappingFallback)
    var singleNonContiguous = MpSubflowIntegrity(role: .initial)
    XCTAssertEqual(
      singleNonContiguous.checksumFailure(at: 5000, singleSubflowContiguous: false),
      .sendFail(dataSequence: 5000))
  }

  func testIntegrityUnmappedExhaustionResets() {
    var integrity = MpSubflowIntegrity(role: .initial)
    XCTAssertEqual(integrity.unmappedDataExhausted(), .resetMiddleboxInterference)
  }

}

// Minimal non-allocating SHA-256 (FIPS 180-4) for the payload digest.
struct Sha256ref {
  private var h: InlineArray<8, UInt32> = [
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
    0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
  ]
  private var block = InlineArray<64, UInt8>(repeating: 0)
  private var fill = 0
  private var total: UInt64 = 0

  mutating func add(_ byte: UInt8) {
    block[fill] = byte
    fill += 1
    total &+= 1
    if fill == 64 {
      compress()
      fill = 0
    }
  }

  mutating func finish() -> InlineArray<32, UInt8> {
    let bits = total &* 8
    add(0x80)
    while fill != 56 { add(0) }
    for i in 0..<8 { add(UInt8(truncatingIfNeeded: bits >> UInt64(56 - 8 * i))) }
    var out = InlineArray<32, UInt8>(repeating: 0)
    for i in 0..<32 { out[i] = UInt8(truncatingIfNeeded: h[i / 4] >> UInt32(24 - 8 * (i % 4))) }
    return out
  }

  private mutating func compress() {
    let k: InlineArray<64, UInt32> = [
      0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4,
      0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe,
      0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f,
      0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da, 0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
      0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc,
      0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
      0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070, 0x19a4_c116,
      0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
      0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7,
      0xc671_78f2,
    ]
    var w = InlineArray<64, UInt32>(repeating: 0)
    for i in 0..<16 {
      w[i] =
        UInt32(block[4 * i]) << 24 | UInt32(block[4 * i + 1]) << 16 | UInt32(block[4 * i + 2]) << 8
        | UInt32(block[4 * i + 3])
    }
    for i in 16..<64 {
      let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
      let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
      w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
    for i in 0..<64 {
      let t1 = hh &+ (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) &+ ((e & f) ^ (~e & g)) &+ k[i] &+ w[i]
      let t2 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) &+ ((a & b) ^ (a & c) ^ (b & c))
      hh = g
      g = f
      f = e
      e = d &+ t1
      d = c
      c = b
      b = a
      a = t1 &+ t2
    }
    h[0] &+= a
    h[1] &+= b
    h[2] &+= c
    h[3] &+= d
    h[4] &+= e
    h[5] &+= f
    h[6] &+= g
    h[7] &+= hh
  }

  private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

}
