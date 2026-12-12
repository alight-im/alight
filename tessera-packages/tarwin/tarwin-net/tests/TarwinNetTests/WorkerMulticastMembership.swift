import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Tarwin §21.1 multicast: an endpoint's group membership is reported on
/// the interface it joined through (IGMP for IPv4, MLD for IPv6).
final class WorkerMulticastMembershipTests: XCTestCase {
  private let address: [UInt8] = [192, 0, 2, 2]
  private let linkLocal: [UInt8] = [0xfe, 0x80] + Array(repeating: 0, count: 13) + [2]
  private let group: [UInt8] = [239, 1, 2, 3]
  private let group6: [UInt8] = [0xff, 0x02] + Array(repeating: 0, count: 13) + [0x7b]
  private let all = NetWorker.networkClient | NetWorker.networkServer | NetWorker.networkLocal

  private func makeWorker() -> NetWorker {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: address, prefixLength: 24)!,
      InterfaceAddress(family: .v6, bytes: linkLocal, prefixLength: 64)!,
    ])
    return worker
  }

  private func datagram(_ worker: NetWorker, _ koid: UInt64, port: UInt16, v6: Bool = false) {
    XCTAssertTrue(worker.createEndpoint(koid: koid, family: v6 ? 1 : 0, proto: 1))
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        koid, process: 1, local: [UInt8](repeating: 0, count: v6 ? 16 : 4), port: port,
        packets: 8, bytes: 4096, entitlements: all))
  }

  private typealias Wire = MembershipWire
  private func joined(_ group: [UInt8]) -> [Wire.Record] { [Wire.Record(type: 4, group: group)] }
  private func left(_ group: [UInt8]) -> [Wire.Record] { [Wire.Record(type: 3, group: group)] }

  /// The IGMP packets handed to the driver, and the MLD ones.
  private func drain(_ worker: NetWorker, at now: UInt64) -> (igmp: [Wire.Sent], mld: [Wire.Sent]) {
    worker.runPass(at: now)
    var igmp: [Wire.Sent] = [], mld: [Wire.Sent] = []
    for egress in worker.drainDriver() {
      guard let sent = Wire.read(egress.bytes) else { continue }
      if sent.source.count == 4 { igmp.append(sent) } else { mld.append(sent) }
    }
    return (igmp, mld)
  }

  /// Run passes until a report shows up or `limit` is reached.
  private func reports(
    _ worker: NetWorker, from start: UInt64, until limit: UInt64, step: UInt64
  ) -> (igmp: [Wire.Sent], mld: [Wire.Sent], at: UInt64) {
    var now = start
    var igmp: [Wire.Sent] = [], mld: [Wire.Sent] = []
    while now <= limit {
      let out = drain(worker, at: now)
      igmp += out.igmp
      mld += out.mld
      if !igmp.isEmpty || !mld.isEmpty { return (igmp, mld, now) }
      now += step
    }
    return (igmp, mld, now)
  }

  func testInterfaceReportsAGroupOnceAndLeavesWithItsLastEndpoint() {
    let worker = makeWorker()
    datagram(worker, 1, port: 5000)
    datagram(worker, 2, port: 5001)
    worker.runPass(at: 1)
    _ = worker.drainDriver()

    XCTAssertTrue(worker.joinGroup(1, group))
    let first = reports(worker, from: 2, until: 100_000_000, step: 1_000_000)
    // The change report, and whichever of its repeats have come due.
    XCTAssertTrue(first.igmp.allSatisfy { $0.records == joined(group) })
    guard let report = first.igmp.first else { return XCTFail("no report of the join") }
    XCTAssertEqual(report.records, joined(group))
    XCTAssertEqual(report.source, address)
    XCTAssertTrue(report.checksumsValid)

    // A second endpoint joining, or the first joining again, tells the
    // link nothing new.
    XCTAssertTrue(worker.joinGroup(2, group))
    XCTAssertTrue(worker.joinGroup(1, group))
    let second = drain(worker, at: first.at + 1)
    XCTAssertTrue(second.igmp.isEmpty)
    // Let the repeats of the join report go.
    var settle = first.at + 2
    while settle < first.at + 3_000_000_000 {
      XCTAssertTrue(drain(worker, at: settle).igmp.allSatisfy { $0.records == joined(group) })
      settle += 250_000_000
    }

    // One endpoint leaving keeps the interface a member.
    XCTAssertTrue(worker.leaveGroup(1, group))
    var now = settle
    var said = 0
    while now < settle + 3_000_000_000 {
      said += drain(worker, at: now).igmp.count
      now += 250_000_000
    }
    XCTAssertEqual(said, 0)

    // The last endpoint going away leaves the group on the wire.
    worker.destroyEndpoint(koid: 2)
    let last = reports(worker, from: now, until: now + 100_000_000, step: 1_000_000)
    XCTAssertFalse(last.igmp.isEmpty)
    XCTAssertTrue(last.igmp.allSatisfy { $0.records == left(group) })
    XCTAssertEqual(worker.pump.groupHolderCount(group, interface: 1), 0)
  }

  func testQueryFromTheLinkIsAnsweredWithinItsResponseTime() {
    let worker = makeWorker()
    datagram(worker, 1, port: 5000)
    XCTAssertTrue(worker.joinGroup(1, group))
    // Let the join report and its repeat go.
    var now: UInt64 = 1
    while now < 3_000_000_000 {
      _ = drain(worker, at: now)
      now += 250_000_000
    }
    XCTAssertNil(worker.pump.nextMembershipDeadline())

    // General query, maximum response time 1 second.
    let query = Wire.igmpQuery(version: 3, code: 10)
    XCTAssertTrue(worker.pump.publishLoopback(query))
    worker.runPass(at: now)
    _ = worker.drainDriver()
    // The worker asks to be woken for the answer.
    guard let wake = worker.nextDeadline() else { return XCTFail("no wake for the owed report") }
    XCTAssertLessThanOrEqual(wake, now + 1_000_000_000)
    let answer = reports(worker, from: wake, until: now + 1_100_000_000, step: 10_000_000)
    XCTAssertEqual(answer.igmp.map(\.records), [[Wire.Record(type: 2, group: group)]])
  }

  func testBothFamiliesReportOnOneInterface() {
    let worker = makeWorker()
    datagram(worker, 1, port: 5000)
    datagram(worker, 2, port: 5000, v6: true)
    XCTAssertTrue(worker.joinGroup(1, group))
    XCTAssertTrue(worker.joinGroup(2, group6))
    var igmp = 0
    var mld: [Wire.Sent] = []
    var now: UInt64 = 1
    while now < 3_000_000_000 {
      let out = drain(worker, at: now)
      igmp += out.igmp.count
      mld += out.mld
      now += 50_000_000
    }
    // Each family reports its own join, as often as the robustness asks.
    XCTAssertEqual(igmp, 2)
    XCTAssertEqual(mld.count, 2)
    XCTAssertEqual(mld.map(\.records), [joined(group6), joined(group6)])
    guard let report = mld.first else { return }
    XCTAssertEqual(report.records, joined(group6))
    XCTAssertEqual(report.source, linkLocal)
    XCTAssertTrue(report.checksumsValid)
    XCTAssertTrue(report.routerAlert)
  }

  /// A router's MLD query carries a Hop-by-Hop Router Alert header; it has
  /// to reach the host state through the worker's ordinary input.
  func testMldQueryBehindItsRouterAlertHeaderIsAnswered() {
    let worker = makeWorker()
    datagram(worker, 2, port: 5000, v6: true)
    XCTAssertTrue(worker.joinGroup(2, group6))
    var now: UInt64 = 1
    while now < 3_000_000_000 {
      _ = drain(worker, at: now)
      now += 250_000_000
    }
    XCTAssertNil(worker.pump.nextMembershipDeadline())
    XCTAssertTrue(worker.pump.publishLoopback(Wire.mldQuery(version: 2, code: 1000)))
    worker.runPass(at: now)
    _ = worker.drainDriver()
    guard let wake = worker.nextDeadline() else { return XCTFail("no wake for the owed report") }
    XCTAssertLessThanOrEqual(wake, now + 1_000_000_000)
    let answer = reports(worker, from: wake, until: now + 1_100_000_000, step: 10_000_000)
    XCTAssertEqual(answer.mld.map(\.records), [[Wire.Record(type: 2, group: group6)]])
  }

  /// The querier's version is learned before anything is joined, so the
  /// first report is one that querier understands.
  func testAnOlderQuerierHeardBeforeTheFirstJoinGetsItsOwnVersion() {
    let worker = makeWorker()
    XCTAssertTrue(worker.pump.publishLoopback(Wire.igmpQuery(version: 2, code: 100)))
    _ = drain(worker, at: 1)
    datagram(worker, 1, port: 5000)
    XCTAssertTrue(worker.joinGroup(1, group))
    let first = drain(worker, at: 2)
    XCTAssertEqual(first.igmp.map(\.type), [0x16])
    XCTAssertEqual(first.igmp.first?.source, address)
    XCTAssertEqual(first.igmp.first?.group, group)
  }

  /// Answering a query about one group costs the same however many groups
  /// the interface has joined.
  func testGroupQueryCostDoesNotGrowWithJoinedGroups() {
    func populated(_ count: Int) -> GroupMembership {
      var membership = GroupMembership(family: .v6, source: linkLocal)!
      for i in 0..<count {
        var g = group6
        g[1] = 0x05
        g[12] = UInt8(i >> 16 & 0xff)
        g[13] = UInt8(i >> 8 & 0xff)
        g[14] = UInt8(i & 0xff)
        _ = membership.join(g, at: 0) { $0 - 1 }
      }
      _ = membership.timer(at: 2_000_000_000)
      return membership
    }
    var asked = group6
    asked[1] = 0x05
    let query = Wire.mldQuery(version: 2, code: 1000, group: asked)
    func measure(_ membership: inout GroupMembership) -> Duration {
      var best = Duration.seconds(1)
      for round in 0..<20 {
        let base = 3_000_000_000 + UInt64(round) * 2_000_000_000
        let start = ContinuousClock.now
        for i in 0..<100 {
          let now = base + UInt64(i) * 1_000
          _ = membership.input(query, at: now) { _ in 0 }
          XCTAssertEqual(membership.timer(at: now).count, 1)
        }
        best = min(best, ContinuousClock.now - start)
      }
      return best
    }
    var small = populated(64)
    var large = populated(50_000)
    let few = measure(&small)
    let many = measure(&large)
    print("membership: 100 group queries answered \(few) with 64 groups, \(many) with 50k")
    XCTAssertLessThanOrEqual(many, few * 4 + .microseconds(200))
  }

  func testQueryDelayIsBoundedWhateverTheRandomSourceReturns() {
    var membership = GroupMembership(family: .v4, source: address)!
    _ = membership.join(group, at: 0) { _ in 0 }
    _ = membership.timer(at: 1_000_000_000)
    let query = Wire.igmpQuery(version: 3, code: 10)
    // An out-of-range draw is clamped to the query's response time.
    _ = membership.input(query, at: 5_000_000_000) { _ in .max }
    XCTAssertEqual(membership.timer(at: 6_000_000_000).count, 1)
    // A query at the end of the clock does not overflow it.
    _ = membership.input(query, at: .max - 5) { $0 - 1 }
    XCTAssertEqual(membership.timer(at: .max).count, 1)
  }

  /// A pass with nothing owed costs the same however many groups the
  /// interface has joined; joining one more group, and sending its
  /// repeat when it comes due, do not read the others.
  func testIdleTimerAndJoinCostDoNotGrowWithJoinedGroups() {
    func populated(_ count: Int) -> GroupMembership {
      var membership = GroupMembership(family: .v6, source: linkLocal)!
      for i in 0..<count {
        var g = group6
        g[12] = UInt8(i >> 16 & 0xff)
        g[13] = UInt8(i >> 8 & 0xff)
        g[14] = UInt8(i & 0xff)
        _ = membership.join(g, at: 0) { $0 - 1 }
      }
      // Let every join repeat fire so nothing is owed.
      _ = membership.timer(at: 2_000_000_000)
      return membership
    }
    func measure(_ membership: inout GroupMembership) -> (idle: Duration, join: Duration) {
      var idle = Duration.seconds(1), join = Duration.seconds(1)
      for round in 0..<20 {
        var start = ContinuousClock.now
        for tick in 0..<1_000 { _ = membership.timer(at: 2_500_000_000 + UInt64(tick)) }
        idle = min(idle, ContinuousClock.now - start)
        var g = group6
        g[2] = 0xaa
        g[15] = UInt8(round)
        start = ContinuousClock.now
        let base = 3_000_000_000 + UInt64(round) * 2_000_000_000
        _ = membership.join(g, at: base) { $0 - 1 }
        // The repeat of this one join comes due among all the others.
        let repeated = membership.timer(at: base + 1_000_000_000)
        join = min(join, ContinuousClock.now - start)
        XCTAssertEqual(repeated.count, 1)
        membership.forget(g)
      }
      return (idle, join)
    }
    var small = populated(64)
    var large = populated(50_000)
    let few = measure(&small)
    let many = measure(&large)
    print(
      "membership: 1000 idle timer calls \(few.idle) with 64 groups, \(many.idle) with 50k;"
        + " join and repeat \(few.join) with 64 groups, \(many.join) with 50k")
    XCTAssertLessThanOrEqual(many.idle, few.idle * 4 + .microseconds(200))
    XCTAssertLessThanOrEqual(many.join, few.join * 4 + .microseconds(200))
  }
}
