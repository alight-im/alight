import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// IGMPv3/MLDv2 host behavior (RFC 3376, RFC 3810) and its compatibility
/// with older queriers, observed through the packets the host emits.
final class GroupMembershipTests: XCTestCase {
  private typealias Wire = MembershipWire
  private let group4: [UInt8] = [239, 1, 2, 3]
  private let other4: [UInt8] = [239, 5, 5, 5]
  private let group6: [UInt8] = [0xff, 0x05] + Array(repeating: 0, count: 13) + [7]
  private let host4: [UInt8] = [192, 0, 2, 2]
  private let host6: [UInt8] = [0xfe, 0x80] + Array(repeating: 0, count: 13) + [2]
  private let second: UInt64 = 1_000_000_000
  private func v4() -> GroupMembership { GroupMembership(family: .v4, source: host4)! }
  private func v6() -> GroupMembership { GroupMembership(family: .v6, source: host6)! }
  private func soonest(_ bound: UInt64) -> UInt64 { 0 }
  private func latest(_ bound: UInt64) -> UInt64 { bound - 1 }
  private func sent(_ messages: [GroupMembership.Message]) -> [Wire.Sent] {
    messages.compactMap {
      switch $0 {
      case .report(_, let packet), .leave(_, let packet): return Wire.read(packet)
      }
    }
  }
  /// Everything the host transmits from `start` through `end`.
  private func run(
    _ m: inout GroupMembership, from start: UInt64, through end: UInt64
  ) -> [Wire.Sent] {
    var out: [Wire.Sent] = []
    var now = start
    while let next = m.nextDeadline, next <= end {
      now = max(now, next)
      out += sent(m.timer(at: now))
    }
    return out
  }

  func testJoinWithoutAQuerierReportsAChangeToExcludeNothing() {
    var m = v4()
    let out = sent(m.join(group4, at: 0, random: latest))
    XCTAssertEqual(out.count, 1)
    guard let report = out.first else { return }
    XCTAssertEqual(report.records, [Wire.Record(type: 4, group: group4)])
    XCTAssertEqual(report.destination, [224, 0, 0, 22])
    XCTAssertEqual(report.source, host4)
    XCTAssertEqual(report.hops, 1)
    XCTAssertTrue(report.routerAlert)
    XCTAssertTrue(report.checksumsValid)
    // A repeated join, a unicast address and a wrong-width address say nothing.
    XCTAssertTrue(m.join(group4, at: 1, random: latest).isEmpty)
    XCTAssertTrue(m.join([192, 0, 2, 9], at: 1, random: latest).isEmpty)
    XCTAssertTrue(m.join(group6, at: 1, random: latest).isEmpty)
    XCTAssertEqual(m.membership, [group4])

    var m6 = v6()
    let out6 = sent(m6.join(group6, at: 0, random: latest))
    XCTAssertEqual(out6.count, 1)
    guard let report6 = out6.first else { return }
    XCTAssertEqual(report6.records, [Wire.Record(type: 4, group: group6)])
    XCTAssertEqual(report6.destination, [0xff, 0x02] + Array(repeating: 0, count: 13) + [0x16])
    XCTAssertEqual(report6.source, host6)
    XCTAssertEqual(report6.hops, 1)
    XCTAssertTrue(report6.routerAlert)
    XCTAssertTrue(report6.checksumsValid)
  }

  func testAStateChangeIsTransmittedAsOftenAsTheQueriersRobustness() {
    var m = v4()
    _ = m.join(group4, at: 0, random: latest)
    // Default robustness: one repeat, within the unsolicited report interval.
    let repeats = run(&m, from: 1, through: 10 * second)
    XCTAssertEqual(repeats.map(\.records), [[Wire.Record(type: 4, group: group4)]])
    XCTAssertNil(m.nextDeadline)

    // A querier announcing robustness 4 makes later changes go out 4 times.
    _ = m.input(Wire.igmpQuery(version: 3, code: 0, robustness: 4), at: 20 * second, random: soonest)
    _ = run(&m, from: 20 * second, through: 21 * second)
    var all = sent(m.join(other4, at: 30 * second, random: latest))
    all += run(&m, from: 30 * second, through: 40 * second)
    XCTAssertEqual(all.count, 4)
    XCTAssertTrue(all.allSatisfy { $0.records == [Wire.Record(type: 4, group: other4)] })
    var left = sent(m.leave(other4, at: 50 * second, random: soonest))
    left += run(&m, from: 50 * second, through: 60 * second)
    XCTAssertEqual(left.count, 4)
    XCTAssertTrue(left.allSatisfy { $0.records == [Wire.Record(type: 3, group: other4)] })
  }

  func testLeaveReportsAChangeToIncludeNothingAndRejoinStopsItsRepeats() {
    var m = v6()
    _ = m.join(group6, at: 0, random: latest)
    _ = run(&m, from: 0, through: 5 * second)
    let out = m.leave(group6, at: 6 * second, random: latest)
    guard case .leave(let group, let packet)? = out.first else { return XCTFail() }
    XCTAssertEqual(group, group6)
    XCTAssertEqual(Wire.read(packet)?.records, [Wire.Record(type: 3, group: group6)])
    XCTAssertTrue(m.isEmpty)
    XCTAssertFalse(m.isIdle(at: 6 * second))
    // Joining again before the repeat: only the join is repeated from then on.
    _ = m.join(group6, at: 6 * second + 1, random: latest)
    let later = run(&m, from: 6 * second + 1, through: 20 * second)
    XCTAssertEqual(later.flatMap(\.records), [Wire.Record(type: 4, group: group6)])
    // A leave whose repeats have gone leaves nothing behind.
    _ = m.leave(group6, at: 30 * second, random: latest)
    XCTAssertEqual(run(&m, from: 30 * second, through: 40 * second).count, 1)
    XCTAssertTrue(m.isIdle(at: 40 * second))
    // Leaving a group never joined is silent.
    XCTAssertTrue(m.leave(group6, at: 41 * second, random: latest).isEmpty)
  }

  func testForgetSaysNothing() {
    var m = v4()
    _ = m.join(group4, at: 0, random: latest)
    m.forget(group4)
    XCTAssertTrue(run(&m, from: 0, through: 10 * second).isEmpty)
    XCTAssertTrue(m.membership.isEmpty)
  }

  func testGeneralQueryIsAnsweredWithTheStateOfEveryGroupInReportsThatFitAnyLink() {
    for family in [IpFamily.v4, .v6] {
      var m = family == .v4 ? v4() : v6()
      var joined: [[UInt8]] = []
      for i in 0..<300 {
        var g = family == .v4 ? group4 : group6
        g[g.count - 2] = UInt8(i >> 8)
        g[g.count - 1] = UInt8(i & 255)
        joined.append(g)
        _ = m.join(g, at: 0, random: soonest)
      }
      _ = run(&m, from: 0, through: 5 * second)
      let query =
        family == .v4 ? Wire.igmpQuery(version: 3, code: 10) : Wire.mldQuery(version: 2, code: 1000)
      XCTAssertTrue(m.input(query, at: 10 * second, random: latest).isEmpty)
      // Nothing before the drawn delay, everything at it.
      XCTAssertTrue(sent(m.timer(at: 11 * second - 2)).isEmpty)
      let answer = sent(m.timer(at: 11 * second))
      XCTAssertGreaterThan(answer.count, 1)
      XCTAssertTrue(answer.allSatisfy { $0.checksumsValid && $0.routerAlert })
      XCTAssertTrue(answer.allSatisfy { $0.size <= (family == .v4 ? 576 : 1280) })
      let records = answer.flatMap(\.records)
      XCTAssertTrue(records.allSatisfy { $0.type == 2 && $0.sources.isEmpty })
      XCTAssertEqual(records.map(\.group), joined)
      XCTAssertNil(m.nextDeadline)
    }
  }

  func testGroupQueryAnswersThatGroupOnly() {
    var m = v4()
    _ = m.join(group4, at: 0, random: soonest)
    _ = m.join(other4, at: 0, random: soonest)
    _ = run(&m, from: 0, through: 5 * second)
    _ = m.input(Wire.igmpQuery(version: 3, group: other4), at: 10 * second, random: soonest)
    XCTAssertEqual(
      sent(m.timer(at: 10 * second)).flatMap(\.records), [Wire.Record(type: 2, group: other4)])
    // A query for a group the host has not joined is not answered.
    _ = m.input(Wire.igmpQuery(version: 3, group: [239, 9, 9, 9]), at: 11 * second, random: soonest)
    XCTAssertNil(m.nextDeadline)
  }

  func testGroupAndSourceQueriesAreAnsweredWithTheSourcesAsked() {
    var m = v6()
    _ = m.join(group6, at: 0, random: soonest)
    _ = run(&m, from: 0, through: 5 * second)
    func source(_ n: UInt8) -> [UInt8] { [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 11) + [n] }
    // Two queries naming sources before the answer goes: one answer for all.
    _ = m.input(
      Wire.mldQuery(version: 2, group: group6, sources: [source(1), source(2)]), at: 10 * second,
      random: latest)
    _ = m.input(
      Wire.mldQuery(version: 2, group: group6, sources: [source(2), source(3)]), at: 10 * second + 5,
      random: latest)
    let answer = run(&m, from: 10 * second, through: 12 * second)
    XCTAssertEqual(
      answer.flatMap(\.records),
      [Wire.Record(type: 1, group: group6, sources: [source(1), source(2), source(3)])])
    // A group query arriving while a source answer is pending widens it to
    // the whole group.
    _ = m.input(
      Wire.mldQuery(version: 2, group: group6, sources: [source(1)]), at: 20 * second, random: latest)
    _ = m.input(Wire.mldQuery(version: 2, group: group6), at: 20 * second + 5, random: latest)
    XCTAssertEqual(
      run(&m, from: 20 * second, through: 22 * second).flatMap(\.records),
      [Wire.Record(type: 2, group: group6)])
  }

  func testAGeneralAnswerOwedSoonerCoversLaterQueries() {
    var m = v4()
    _ = m.join(group4, at: 0, random: soonest)
    _ = run(&m, from: 0, through: 5 * second)
    _ = m.input(Wire.igmpQuery(version: 3, code: 10), at: 10 * second) { _ in 1000 }
    _ = m.input(Wire.igmpQuery(version: 3, code: 100, group: group4), at: 10 * second, random: latest)
    let answer = run(&m, from: 10 * second, through: 30 * second)
    XCTAssertEqual(answer.flatMap(\.records), [Wire.Record(type: 2, group: group4)])
  }

  func testLongResponseTimesUseTheExponentialCode() {
    var m = v4()
    _ = m.join(group4, at: 0, random: soonest)
    _ = run(&m, from: 0, through: 5 * second)
    // Code 0x9f: mantissa 15, exponent 1 → (15 | 16) << 4 = 496 tenths.
    _ = m.input(Wire.igmpQuery(version: 3, code: 0x9f), at: 100 * second, random: latest)
    let bound = 100 * second + 496 * (second / 10)
    XCTAssertEqual(m.nextDeadline, bound - 1)
    var m6 = v6()
    _ = m6.join(group6, at: 0, random: soonest)
    _ = run(&m6, from: 0, through: 5 * second)
    // Code 0x9001: mantissa 1, exponent 1 → (1 | 4096) << 4 = 65552 ms.
    _ = m6.input(Wire.mldQuery(version: 2, code: 0x9001), at: 100 * second, random: latest)
    XCTAssertEqual(m6.nextDeadline, 100 * second + 65552 * 1_000_000 - 1)
  }

  func testAnIgmpV2QuerierMakesTheHostSpeakVersion2UntilItGoesQuiet() {
    var m = v4()
    _ = m.join(group4, at: 0, random: soonest)
    _ = m.input(Wire.igmpQuery(version: 2, code: 10), at: 10 * second, random: soonest)
    XCTAssertEqual(m.version(at: 10 * second), .v2)
    // The pending version 3 repeat is void; the query is answered with a
    // version 2 report addressed to the group.
    let answer = run(&m, from: 10 * second, through: 12 * second)
    XCTAssertEqual(answer.count, 1)
    XCTAssertEqual(answer.first?.type, 0x16)
    XCTAssertEqual(answer.first?.group, group4)
    XCTAssertEqual(answer.first?.destination, group4)
    XCTAssertEqual(answer.first?.routerAlert, true)
    XCTAssertEqual(answer.first?.checksumsValid, true)
    // Joins report in version 2 and repeat once.
    var joined = sent(m.join(other4, at: 20 * second, random: soonest))
    joined += run(&m, from: 20 * second, through: 25 * second)
    XCTAssertEqual(joined.map(\.type), [0x16, 0x16])
    // We reported last: leaving tells all routers.
    let left = sent(m.leave(other4, at: 30 * second, random: soonest))
    XCTAssertEqual(left.map(\.type), [0x17])
    XCTAssertEqual(left.first?.destination, [224, 0, 0, 2])
    XCTAssertEqual(left.first?.group, other4)
    XCTAssertNil(m.nextDeadline)
    // A version 3 query does not end the older querier's presence: it is
    // answered as a version 2 query.
    _ = m.input(Wire.igmpQuery(version: 3, code: 10), at: 40 * second, random: soonest)
    XCTAssertEqual(run(&m, from: 40 * second, through: 41 * second).map(\.type), [0x16])
    // Robustness × query interval + response time after its last query the
    // older querier is gone and the host speaks version 3 again.
    XCTAssertEqual(m.version(at: 10 * second + 250 * second), .v2)
    XCTAssertEqual(m.version(at: 10 * second + 252 * second), .v3)
    let again = sent(m.leave(group4, at: 300 * second, random: soonest))
    XCTAssertEqual(again.flatMap(\.records), [Wire.Record(type: 3, group: group4)])
  }

  func testANeighborsReportSuppressesOursUnderAnOlderQuerier() {
    var m = v4()
    _ = m.input(Wire.igmpQuery(version: 2, code: 10), at: 0, random: soonest)
    _ = m.join(group4, at: 1, random: soonest)
    _ = run(&m, from: 1, through: 5 * second)
    _ = m.input(Wire.igmpQuery(version: 2, code: 10), at: 10 * second, random: latest)
    XCTAssertNotNil(m.nextDeadline)
    _ = m.input(Wire.igmpReport(group4), at: 10 * second + 5, random: soonest)
    XCTAssertTrue(run(&m, from: 10 * second, through: 20 * second).isEmpty)
    // The neighbor reported last, so our leave is silent.
    XCTAssertTrue(m.leave(group4, at: 21 * second, random: soonest).isEmpty)

    // Version 3 has no suppression: the answer still goes.
    var current = v4()
    _ = current.join(group4, at: 0, random: soonest)
    _ = run(&current, from: 0, through: 5 * second)
    _ = current.input(Wire.igmpQuery(version: 3, code: 10), at: 10 * second, random: latest)
    _ = current.input(Wire.igmpReport(group4), at: 10 * second + 5, random: soonest)
    XCTAssertEqual(run(&current, from: 10 * second, through: 20 * second).count, 1)
  }

  func testAnIgmpV1QuerierGetsVersion1ReportsAndNoLeave() {
    var m = v4()
    _ = m.input(Wire.igmpQuery(version: 1), at: 0, random: soonest)
    XCTAssertEqual(m.version(at: 1), .v1)
    let joined = sent(m.join(group4, at: 1, random: soonest))
    XCTAssertEqual(joined.map(\.type), [0x12])
    XCTAssertEqual(joined.first?.destination, group4)
    _ = run(&m, from: 1, through: 5 * second)
    // A version 1 query is answered within ten seconds.
    _ = m.input(Wire.igmpQuery(version: 1), at: 20 * second, random: latest)
    XCTAssertEqual(m.nextDeadline, 30 * second - 1)
    XCTAssertEqual(run(&m, from: 20 * second, through: 30 * second).map(\.type), [0x12])
    XCTAssertTrue(m.leave(group4, at: 40 * second, random: soonest).isEmpty)
  }

  func testAnMldV1QuerierGetsVersion1ReportsAndDone() {
    var m = v6()
    _ = m.join(group6, at: 0, random: soonest)
    _ = m.input(Wire.mldQuery(version: 1, code: 1000), at: 1, random: latest)
    let answer = run(&m, from: 1, through: 2 * second)
    XCTAssertEqual(answer.map(\.type), [131])
    XCTAssertEqual(answer.first?.group, group6)
    XCTAssertEqual(answer.first?.destination, group6)
    XCTAssertEqual(answer.first?.routerAlert, true)
    XCTAssertEqual(answer.first?.checksumsValid, true)
    // A neighbor's report suppresses a pending answer.
    _ = m.input(Wire.mldQuery(version: 1, code: 1000, group: group6), at: 5 * second, random: latest)
    _ = m.input(Wire.mldReport(group6), at: 5 * second + 1, random: soonest)
    XCTAssertTrue(run(&m, from: 5 * second, through: 7 * second).isEmpty)
    XCTAssertTrue(m.leave(group6, at: 8 * second, random: soonest).isEmpty)
    // Having reported last, the host says Done to all routers.
    _ = m.join(group6, at: 9 * second, random: soonest)
    let done = sent(m.leave(group6, at: 9 * second + 1, random: soonest))
    XCTAssertEqual(done.map(\.type), [132])
    XCTAssertEqual(done.first?.destination, [0xff, 0x02] + Array(repeating: 0, count: 13) + [2])
  }

  func testQueriesThatFailTheProtocolsChecksAreIgnored() {
    var m6 = v6()
    _ = m6.join(group6, at: 0, random: soonest)
    _ = run(&m6, from: 0, through: 5 * second)
    var global = Wire.querier6
    global[0] = 0x20
    global[1] = 0x01
    var corrupt = Wire.mldQuery(version: 2)
    corrupt[corrupt.count - 1] ^= 1
    let rejected: [[UInt8]] = [
      Wire.mldQuery(version: 2, alert: false),
      Wire.mldQuery(version: 2, hopLimit: 64),
      Wire.mldQuery(version: 2, from: global),
      Wire.mldQuery(version: 1, alert: false),
      corrupt,
      Array(Wire.mldQuery(version: 2).dropLast(3)),
    ]
    for query in rejected {
      _ = m6.input(query, at: 10 * second, random: soonest)
      XCTAssertNil(m6.nextDeadline)
      XCTAssertEqual(m6.version(at: 10 * second), .v3)
    }
    var m4 = v4()
    _ = m4.join(group4, at: 0, random: soonest)
    _ = run(&m4, from: 0, through: 5 * second)
    var bad = Wire.igmpQuery(version: 3)
    bad[bad.count - 1] ^= 1
    var short = Wire.igmpQuery(version: 3, group: group4, sources: [[10, 0, 0, 1]])
    short.removeLast(2)
    // Between the version 2 and version 3 sizes: no version's query.
    let odd = Wire.ipv4([0x11, 10, 0, 0, 0, 0, 0, 0, 0, 0], from: Wire.querier4, to: [224, 0, 0, 1])
    for query in [bad, short, odd] {
      _ = m4.input(query, at: 10 * second, random: soonest)
      XCTAssertNil(m4.nextDeadline)
      XCTAssertEqual(m4.version(at: 10 * second), .v3)
    }
  }

  func testGroupsEveryNodeListensToAreNeverNamedOnTheWire() {
    var m4 = v4()
    XCTAssertTrue(m4.join([224, 0, 0, 1], at: 0, random: soonest).isEmpty)
    XCTAssertEqual(m4.membership, [[224, 0, 0, 1]])
    _ = m4.input(Wire.igmpQuery(version: 3, code: 0), at: 1, random: soonest)
    XCTAssertTrue(run(&m4, from: 0, through: 5 * second).isEmpty)
    XCTAssertTrue(m4.leave([224, 0, 0, 1], at: 6 * second, random: soonest).isEmpty)

    var m6 = v6()
    let interfaceLocal: [UInt8] = [0xff, 0x01] + Array(repeating: 0, count: 13) + [9]
    XCTAssertTrue(m6.join(Wire.allNodes6, at: 0, random: soonest).isEmpty)
    XCTAssertTrue(m6.join(interfaceLocal, at: 0, random: soonest).isEmpty)
    _ = m6.input(Wire.mldQuery(version: 2, code: 0), at: 1, random: soonest)
    _ = m6.input(Wire.mldQuery(version: 1, code: 0), at: 2, random: soonest)
    XCTAssertTrue(run(&m6, from: 0, through: 5 * second).isEmpty)
    XCTAssertTrue(m6.leave(interfaceLocal, at: 6 * second, random: soonest).isEmpty)
  }

  func testLeaveClearsAPendingAnswer() {
    var m = v4()
    _ = m.join(group4, at: 0, random: soonest)
    _ = run(&m, from: 0, through: 5 * second)
    _ = m.input(Wire.igmpQuery(version: 3, group: group4), at: 10 * second, random: latest)
    m.forget(group4)
    XCTAssertTrue(run(&m, from: 10 * second, through: 20 * second).isEmpty)
    XCTAssertTrue(m.membership.isEmpty)
  }
}
