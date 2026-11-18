import XCTest

@testable import TarwinNet

final class GroupMembershipTests: XCTestCase {
  private let group4: [UInt8] = [239, 1, 2, 3]
  private let group6: [UInt8] = [0xff, 0x02] + Array(repeating: 0, count: 13) + [7]
  private func v4() -> GroupMembership { GroupMembership(family: .v4, source: [192, 0, 2, 2])! }
  private func v6() -> GroupMembership {
    GroupMembership(family: .v6, source: [0xfe, 0x80] + Array(repeating: 0, count: 13) + [2])!
  }
  private func zeroRandom(_ bound: UInt64) -> UInt64 { 0 }
  private func igmpQuery(_ maxResp: UInt8, group: [UInt8] = [0, 0, 0, 0]) -> [UInt8] {
    var msg = [UInt8(0x11), maxResp, 0, 0] + group
    msg[2] = 0
    msg[3] = 0
    var ip: [UInt8] = [0x45, 0, 0, 28, 0, 0, 0, 0, 1, 2, 0, 0, 224, 0, 0, 1, 224, 0, 0, 1]
    return ip + msg
  }
  func testJoinEmitsUnsolicitedReportOncePerFamily() {
    var v4 = v4()
    let out = v4.join(group4, at: 0)
    XCTAssertEqual(out.count, 1)
    guard case .report(let g, let packet) = out[0] else { return XCTFail() }
    XCTAssertEqual(g, group4)
    // IGMPv2 report: proto 2, TTL 1, type 0x16, destination is the group.
    XCTAssertEqual(packet[9], 2)
    XCTAssertEqual(packet[8], 1)
    XCTAssertEqual(Array(packet[16..<20]), group4)
    XCTAssertEqual(packet[20], 0x16)
    XCTAssertEqual(Array(packet[24..<28]), group4)
    // Checksum validates over the IGMP message.
    var sum: UInt32 = 0
    for i in stride(from: 20, to: 28, by: 2) {
      sum &+= UInt32(packet[i]) << 8 | UInt32(packet[i + 1])
    }
    while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
    XCTAssertEqual(sum, 0xffff)
    // Idempotent rejoin emits nothing.
    XCTAssertTrue(v4.join(group4, at: 1).isEmpty)
    // Unicast and wrong-width groups reject.
    XCTAssertTrue(v4.join([192, 0, 2, 9], at: 1).isEmpty)
    XCTAssertEqual(v4.membership, [group4])
    var v6 = v6()
    let out6 = v6.join(group6, at: 0)
    XCTAssertEqual(out6.count, 1)
    guard case .report(_, let packet6) = out6[0] else { return XCTFail() }
    // MLDv1 report: ICMPv6 next-header, hop limit 1, type 131, to the group.
    XCTAssertEqual(packet6[6], 58)
    XCTAssertEqual(packet6[7], 1)
    XCTAssertEqual(packet6[40], 131)
    XCTAssertEqual(Array(packet6[48..<64]), group6)
    XCTAssertEqual(Array(packet6[24..<40]), group6)
  }
  func testJoinRetransmissionFiresOnce() {
    var m = v4()
    _ = m.join(group4, at: 0)
    XCTAssertTrue(m.timer(at: 500_000_000).isEmpty)
    let out = m.timer(at: 1_000_000_000)
    XCTAssertEqual(out.count, 1)
    guard case .report = out[0] else { return XCTFail() }
    XCTAssertTrue(m.timer(at: 2_000_000_000).isEmpty)
  }
  func testLeaveOnlyWhenLastReporter() {
    var m = v4()
    _ = m.join(group4, at: 0)
    // We sent the join report: leaving owes a leave message to all-routers.
    let out = m.leave(group4)
    XCTAssertEqual(out.count, 1)
    guard case .leave(_, let packet) = out[0] else { return XCTFail() }
    XCTAssertEqual(packet[20], 0x17)
    XCTAssertEqual(Array(packet[16..<20]), [224, 0, 0, 2])
    // Rejoin, then hear a neighbor's report for the same group: suppression
    // means we are not the last reporter, so leaving is silent.
    _ = m.join(group4, at: 1)
    var neighbor = igmpQuery(0)
    neighbor[20] = 0x16
    for i in 0..<4 { neighbor[24 + i] = group4[i] }
    _ = m.input(neighbor, at: 2, random: zeroRandom)
    XCTAssertTrue(m.leave(group4).isEmpty)
    // Leaving never-joined groups is silent and harmless.
    XCTAssertTrue(m.leave(group4).isEmpty)
  }
  func testGeneralQuerySchedulesThenTimerReports() {
    var m = v4()
    _ = m.join(group4, at: 0)
    _ = m.timer(at: 1_000_000_000)
    // General query, max-resp 1 second in tenths. Zero random → deadline now.
    XCTAssertTrue(m.input(igmpQuery(10), at: 5_000_000_000, random: zeroRandom).isEmpty)
    let out = m.timer(at: 5_000_000_000)
    XCTAssertEqual(out.count, 1)
    guard case .report = out[0] else { return XCTFail() }
    // Nothing further: the query was answered.
    XCTAssertTrue(m.timer(at: 6_000_000_000).isEmpty)
  }
  func testQueryResponseSuppressedByNeighbor() {
    var m = v4()
    _ = m.join(group4, at: 0)
    _ = m.timer(at: 1_000_000_000)
    // Random at the top of the range: deadline 5+1 = 6 seconds.
    _ = m.input(igmpQuery(10), at: 5_000_000_000) { $0 - 1 }
    // A neighbor answers first for the same group: our report cancels.
    var neighbor = igmpQuery(0)
    neighbor[20] = 0x16
    for i in 0..<4 { neighbor[24 + i] = group4[i] }
    _ = m.input(neighbor, at: 5_500_000_000, random: zeroRandom)
    XCTAssertTrue(m.timer(at: 6_000_000_000).isEmpty)
  }
  func testGroupSpecificQueryAndMld() {
    var m = v4()
    _ = m.join(group4, at: 0)
    _ = m.join([239, 5, 5, 5], at: 0)
    _ = m.timer(at: 1_000_000_000)
    // Query scoped to the second group answers only it.
    _ = m.input(igmpQuery(10, group: [239, 5, 5, 5]), at: 5_000_000_000, random: zeroRandom)
    let out = m.timer(at: 5_000_000_000)
    XCTAssertEqual(out.count, 1)
    guard case .report(let g, _) = out[0] else { return XCTFail() }
    XCTAssertEqual(g, [239, 5, 5, 5])
    // MLD query: ICMPv6 type 130, multicast address in bytes 48..<64.
    var v6m = v6()
    _ = v6m.join(group6, at: 0)
    _ = v6m.timer(at: 1_000_000_000)
    var q: [UInt8] = [0x60, 0, 0, 0, 0, 24, 58, 1]
    q += [0xfe, 0x80] + Array(repeating: 0, count: 13) + [1]
    q += [0xff, 0x02] + Array(repeating: 0, count: 13) + [1]
    q += [130, 0, 0, 0, 0, 10, 0, 0] + Array(repeating: 0, count: 16)
    _ = v6m.input(q, at: 5_000_000_000, random: zeroRandom)
    let out6 = v6m.timer(at: 5_000_000_000)
    XCTAssertEqual(out6.count, 1)
    guard case .report(let g6, let packet6) = out6[0] else { return XCTFail() }
    XCTAssertEqual(g6, group6)
    XCTAssertEqual(packet6[40], 131)
  }
  func testLeaveClearsPendingReport() {
    var m = v4()
    _ = m.join(group4, at: 0)
    _ = m.timer(at: 1_000_000_000)
    _ = m.input(igmpQuery(10), at: 5_000_000_000, random: zeroRandom)
    _ = m.leave(group4)
    XCTAssertTrue(m.timer(at: 5_000_000_000).isEmpty)
    XCTAssertTrue(m.membership.isEmpty)
  }
}
