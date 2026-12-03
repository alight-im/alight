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

  /// IGMP type bytes of the IPv4 packets handed to the driver, and MLD type
  /// bytes of the IPv6 ones.
  private func drain(_ worker: NetWorker, at now: UInt64) -> (igmp: [[UInt8]], mld: [[UInt8]]) {
    worker.runPass(at: now)
    var igmp: [[UInt8]] = [], mld: [[UInt8]] = []
    for egress in worker.drainDriver() {
      let bytes = egress.bytes
      if bytes.count >= 28, bytes[0] >> 4 == 4, bytes[9] == 2 { igmp.append(bytes) }
      if bytes.count >= 64, bytes[0] >> 4 == 6, bytes[6] == 58, (130...132).contains(bytes[40]) {
        mld.append(bytes)
      }
    }
    return (igmp, mld)
  }

  /// Run passes until a report shows up or `limit` is reached.
  private func reports(
    _ worker: NetWorker, from start: UInt64, until limit: UInt64, step: UInt64
  ) -> (igmp: [[UInt8]], mld: [[UInt8]], at: UInt64) {
    var now = start
    var igmp: [[UInt8]] = [], mld: [[UInt8]] = []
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
    XCTAssertEqual(first.igmp.count, 1)
    guard let report = first.igmp.first else { return }
    XCTAssertEqual(report[20], 0x16)
    XCTAssertEqual(Array(report[12..<16]), address)
    XCTAssertEqual(Array(report[16..<20]), group)

    // A second endpoint joining, or the first joining again, tells the
    // link nothing new.
    XCTAssertTrue(worker.joinGroup(2, group))
    XCTAssertTrue(worker.joinGroup(1, group))
    let second = drain(worker, at: first.at + 1)
    XCTAssertTrue(second.igmp.isEmpty)

    // One endpoint leaving keeps the interface a member.
    XCTAssertTrue(worker.leaveGroup(1, group))
    var now = first.at + 2
    var leaves = 0
    while now < first.at + 3_000_000_000 {
      leaves += drain(worker, at: now).igmp.filter { $0[20] == 0x17 }.count
      now += 250_000_000
    }
    XCTAssertEqual(leaves, 0)

    // The last endpoint going away leaves the group on the wire.
    worker.destroyEndpoint(koid: 2)
    let last = reports(worker, from: now, until: now + 100_000_000, step: 1_000_000)
    XCTAssertEqual(last.igmp.filter { $0[20] == 0x17 }.count, 1)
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
    var query: [UInt8] = [0x45, 0, 0, 28, 0, 0, 0, 0, 1, 2, 0, 0, 192, 0, 2, 1, 224, 0, 0, 1]
    var sum: UInt32 = 0
    for i in stride(from: 0, to: 20, by: 2) { sum &+= UInt32(query[i]) << 8 | UInt32(query[i + 1]) }
    while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
    query[10] = UInt8(~sum >> 8 & 0xff)
    query[11] = UInt8(~sum & 0xff)
    query += [0x11, 10, 0xee, 0xf5, 0, 0, 0, 0]
    XCTAssertTrue(worker.pump.publishLoopback(query))
    worker.runPass(at: now)
    _ = worker.drainDriver()
    // The worker asks to be woken for the answer.
    guard let wake = worker.nextDeadline() else { return XCTFail("no wake for the owed report") }
    XCTAssertLessThanOrEqual(wake, now + 1_000_000_000)
    let answer = reports(worker, from: wake, until: now + 1_100_000_000, step: 10_000_000)
    XCTAssertEqual(answer.igmp.filter { $0[20] == 0x16 }.count, 1)
  }

  func testBothFamiliesReportOnOneInterface() {
    let worker = makeWorker()
    datagram(worker, 1, port: 5000)
    datagram(worker, 2, port: 5000, v6: true)
    XCTAssertTrue(worker.joinGroup(1, group))
    XCTAssertTrue(worker.joinGroup(2, group6))
    var igmp = 0
    var mld: [[UInt8]] = []
    var now: UInt64 = 1
    while now < 200_000_000 {
      let out = drain(worker, at: now)
      igmp += out.igmp.count
      mld += out.mld
      now += 1_000_000
    }
    XCTAssertEqual(igmp, 1)
    XCTAssertEqual(mld.count, 1)
    guard let report = mld.first else { return }
    XCTAssertEqual(report[40], 131)
    XCTAssertEqual(Array(report[8..<24]), linkLocal)
    XCTAssertEqual(Array(report[48..<64]), group6)
  }

  func testQueryDelayIsBoundedWhateverTheRandomSourceReturns() {
    var membership = GroupMembership(family: .v4, source: address)!
    _ = membership.join(group, at: 0)
    _ = membership.timer(at: 1_000_000_000)
    let query: [UInt8] =
      [0x45, 0, 0, 28, 0, 0, 0, 0, 1, 2, 0, 0, 192, 0, 2, 1, 224, 0, 0, 1, 0x11, 10, 0, 0, 0, 0, 0, 0]
    // An out-of-range draw is clamped to the query's response time.
    _ = membership.input(query, at: 5_000_000_000) { _ in .max }
    XCTAssertEqual(membership.timer(at: 6_000_000_000).count, 1)
    // A query at the end of the clock does not overflow it.
    _ = membership.input(query, at: .max - 5) { $0 - 1 }
    XCTAssertEqual(membership.timer(at: .max).count, 1)
  }

  /// A pass with nothing owed costs the same however many groups the
  /// interface has joined; joining one more group, and sending its one
  /// repeat when it comes due, do not read the others.
  func testIdleTimerAndJoinCostDoNotGrowWithJoinedGroups() {
    func populated(_ count: Int) -> GroupMembership {
      var membership = GroupMembership(family: .v6, source: linkLocal)!
      for i in 0..<count {
        var g = group6
        g[12] = UInt8(i >> 16 & 0xff)
        g[13] = UInt8(i >> 8 & 0xff)
        g[14] = UInt8(i & 0xff)
        _ = membership.join(g, at: 0)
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
        _ = membership.join(g, at: base)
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
