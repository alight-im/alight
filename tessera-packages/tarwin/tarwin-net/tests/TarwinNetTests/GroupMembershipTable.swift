import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The allocation-free membership state: its storage contract, what it does
/// when its group slots or its source slots run out, moving to larger
/// storage, and its cost at a full table.
final class GroupMembershipTableTests: XCTestCase {
  private typealias Wire = MembershipWire
  private let host = NetAddress(v4: 0xc000_0202)
  private let second: UInt64 = 1_000_000_000
  private func group(_ n: Int) -> NetAddress { NetAddress(v4: 0xef01_0000 + UInt32(n)) }
  private func latest(_ bound: UInt64) -> UInt64 { bound - 1 }

  /// A table in fresh words, and a packet buffer for what it emits.
  private func withTable(
    capacity: Int, sources: Int = 16, family: IpFamily = .v4,
    _ body: (GroupMembershipTable, UnsafeMutableRawBufferPointer) -> Void
  ) {
    let needed = GroupMembershipTable.storageWords(capacity: capacity, sources: sources)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    let scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: GroupMembershipTable.packetBytes(family), alignment: 8)
    defer {
      words.deallocate()
      scratch.deallocate()
    }
    let source =
      family == .v4 ? host : NetAddress(v6High: 0xfe80_0000_0000_0000, low: 2)
    body(
      GroupMembershipTable(
        formatting: words, family: family, source: source, capacity: capacity, sources: sources,
        seed: 7)!, scratch)
  }
  private func bytes(_ packet: PacketBytes) -> [UInt8] { (0..<packet.count).map { packet[$0] } }
  private func join(
    _ table: GroupMembershipTable, _ address: NetAddress, at now: UInt64,
    _ scratch: UnsafeMutableRawBufferPointer
  ) -> (GroupJoin, [Wire.Sent]) {
    var out: [Wire.Sent] = []
    let result = table.join(address, at: now, scratch: scratch, random: latest) { _, _, packet in
      if let sent = Wire.read(self.bytes(packet)) { out.append(sent) }
    }
    return (result, out)
  }
  private func leave(
    _ table: GroupMembershipTable, _ address: NetAddress, at now: UInt64,
    _ scratch: UnsafeMutableRawBufferPointer
  ) -> [Wire.Sent] {
    var out: [Wire.Sent] = []
    table.leave(address, at: now, scratch: scratch, random: latest) { _, _, packet in
      if let sent = Wire.read(self.bytes(packet)) { out.append(sent) }
    }
    return out
  }
  /// Everything the table transmits through `end`.
  private func run(
    _ table: GroupMembershipTable, through end: UInt64, _ scratch: UnsafeMutableRawBufferPointer
  ) -> [Wire.Sent] {
    var out: [Wire.Sent] = []
    while let next = table.nextDeadline, next <= end {
      table.timer(at: next, scratch: scratch) { _, _, packet in
        if let sent = Wire.read(self.bytes(packet)) { out.append(sent) }
      }
    }
    return out
  }
  private func records(_ sent: [Wire.Sent]) -> [Wire.Record] { sent.flatMap { $0.records } }
  private func input(_ table: GroupMembershipTable, _ packet: [UInt8], at now: UInt64) {
    packet.withPacketBytes { table.input($0, at: now, random: latest) }
  }
  private func membership(_ table: GroupMembershipTable) -> [NetAddress] {
    var groups: [NetAddress] = []
    table.forEachGroup { groups.append($0) }
    return groups
  }

  func testStorageThatCannotHoldATableIsRefused() {
    XCTAssertNil(GroupMembershipTable.storageWords(capacity: 0, sources: 0))
    XCTAssertNil(
      GroupMembershipTable.storageWords(capacity: GroupMembershipTable.capacityLimit + 1, sources: 0))
    XCTAssertNil(GroupMembershipTable.storageWords(capacity: 4, sources: -1))
    let needed = GroupMembershipTable.storageWords(capacity: 4, sources: 4)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    // Words nothing formatted are not a table.
    XCTAssertNil(GroupMembershipTable(attaching: words))
    let short = UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])
    XCTAssertNil(
      GroupMembershipTable(
        formatting: short, family: .v4, source: host, capacity: 4, sources: 4, seed: 1))
    // The source address is of the table's family.
    XCTAssertNil(
      GroupMembershipTable(
        formatting: words, family: .v6, source: host, capacity: 4, sources: 4, seed: 1))
    XCTAssertNotNil(
      GroupMembershipTable(
        formatting: words, family: .v4, source: host, capacity: 4, sources: 4, seed: 1))
    // A formatted table does not fit in fewer words than it was given.
    XCTAssertNil(GroupMembershipTable(attaching: short))
  }

  func testAttachingContinuesTheTableTheWordsHold() {
    let needed = GroupMembershipTable.storageWords(capacity: 4, sources: 4)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 576, alignment: 8)
    defer {
      words.deallocate()
      scratch.deallocate()
    }
    let first = GroupMembershipTable(
      formatting: words, family: .v4, source: host, capacity: 4, sources: 4, seed: 1)!
    XCTAssertEqual(join(first, group(1), at: 0, scratch).0, .joined)
    let again = GroupMembershipTable(attaching: words)!
    XCTAssertEqual(again.family, .v4)
    XCTAssertEqual(again.source, host)
    XCTAssertTrue(again.isJoined(group(1)))
    XCTAssertEqual(join(again, group(1), at: 1, scratch).0, .held)
    // The join's repeated report is still owed.
    XCTAssertEqual(records(run(again, through: 10 * second, scratch)).map(\.group), [[239, 1, 0, 1]])
  }

  func testAFullTableRefusesAJoinAndSaysNothing() {
    withTable(capacity: 4) { table, scratch in
      for n in 0..<4 { XCTAssertEqual(join(table, group(n), at: 0, scratch).0, .joined) }
      let (result, out) = join(table, group(9), at: 1, scratch)
      XCTAssertEqual(result, .full)
      XCTAssertTrue(out.isEmpty)
      XCTAssertFalse(table.isJoined(group(9)))
      XCTAssertEqual(membership(table), (0..<4).map { group($0) })
      XCTAssertEqual(join(table, NetAddress(v4: 0xc000_0209), at: 1, scratch).0, .invalid)
      // What the table held is still reported.
      input(table, Wire.igmpQuery(version: 3), at: 100 * second)
      let groups = Set(records(run(table, through: 200 * second, scratch)).map(\.group))
      XCTAssertEqual(groups, Set((0..<4).map { [239, 1, 0, UInt8($0)] }))
    }
  }

  func testAJoinTakesTheSlotOfTheGroupLeftLongestAgo() {
    withTable(capacity: 2) { table, scratch in
      XCTAssertEqual(join(table, group(0), at: 0, scratch).0, .joined)
      XCTAssertEqual(join(table, group(1), at: 0, scratch).0, .joined)
      _ = run(table, through: 10 * second, scratch)
      // The leave is said once now and repeated later, so the group still
      // holds a slot.
      XCTAssertEqual(records(leave(table, group(0), at: 20 * second, scratch)).map(\.type), [3])
      XCTAssertEqual(table.departingCount, 1)
      XCTAssertNotNil(table.nextDeadline)
      let (result, out) = join(table, group(2), at: 20 * second, scratch)
      XCTAssertEqual(result, .joined)
      XCTAssertEqual(records(out), [Wire.Record(type: 4, group: [239, 1, 0, 2])])
      XCTAssertEqual(table.departingCount, 0)
      XCTAssertEqual(membership(table), [group(1), group(2)])
      // The repeats owed are the new group's only.
      let later = records(run(table, through: 40 * second, scratch))
      XCTAssertFalse(later.isEmpty)
      XCTAssertTrue(later.allSatisfy { $0.group == [239, 1, 0, 2] })
    }
  }

  func testAnAnswerWhoseSourcesDoNotFitCoversTheWholeGroup() {
    let asked: [[UInt8]] = [[198, 51, 100, 1], [198, 51, 100, 2], [198, 51, 100, 3]]
    for slots in [0, 2, 3] {
      withTable(capacity: 4, sources: slots) { table, scratch in
        XCTAssertEqual(join(table, group(0), at: 0, scratch).0, .joined)
        _ = run(table, through: 10 * second, scratch)
        input(
          table, Wire.igmpQuery(version: 3, group: [239, 1, 0, 0], sources: asked),
          at: 20 * second)
        let answer = records(run(table, through: 40 * second, scratch))
        if slots >= asked.count {
          XCTAssertEqual(answer, [Wire.Record(type: 1, group: [239, 1, 0, 0], sources: asked)])
        } else {
          XCTAssertEqual(answer, [Wire.Record(type: 2, group: [239, 1, 0, 0])])
        }
        // Answered, the sources are held no longer.
        XCTAssertEqual(table.sourcesHeld, 0)
      }
    }
  }

  /// A table moved into larger words transmits what the one left alone does.
  func testAMovedTableOwesWhatTheOldOneOwed() {
    let asked: [[UInt8]] = [[198, 51, 100, 1], [198, 51, 100, 2]]
    func prepare(_ table: GroupMembershipTable, _ scratch: UnsafeMutableRawBufferPointer) {
      for n in 0..<6 { XCTAssertEqual(join(table, group(n), at: 0, scratch).0, .joined) }
      _ = run(table, through: 10 * second, scratch)
      input(table, Wire.igmpQuery(version: 3, robustness: 3), at: 20 * second)
      input(
        table, Wire.igmpQuery(version: 3, group: [239, 1, 0, 1], sources: asked, robustness: 3),
        at: 20 * second)
      input(table, Wire.igmpQuery(version: 3, group: [239, 1, 0, 4], robustness: 3), at: 20 * second)
      _ = leave(table, group(2), at: 20 * second, scratch)
      XCTAssertEqual(join(table, group(7), at: 20 * second, scratch).0, .joined)
    }
    func shape(_ sent: [Wire.Sent]) -> [[Wire.Record]] { sent.map(\.records) }
    var expected: [[Wire.Record]] = []
    withTable(capacity: 8) { table, scratch in
      prepare(table, scratch)
      expected = shape(run(table, through: 200 * second, scratch))
    }
    XCTAssertFalse(expected.isEmpty)
    withTable(capacity: 8) { table, scratch in
      prepare(table, scratch)
      // Words too small for what the table holds take nothing.
      withTable(capacity: 4) { small, _ in
        XCTAssertFalse(table.move(into: small))
        XCTAssertTrue(small.isEmpty)
      }
      withTable(capacity: 32, sources: 64) { larger, _ in
        XCTAssertTrue(table.move(into: larger))
        XCTAssertTrue(table.isEmpty)
        XCTAssertNil(table.nextDeadline)
        XCTAssertEqual(larger.robustness, 3)
        XCTAssertEqual(membership(larger), [0, 1, 3, 4, 5, 7].map { group($0) })
        XCTAssertEqual(shape(run(larger, through: 200 * second, scratch)), expected)
      }
    }
  }

  func testAnMldTableReportsThroughTheSameContract() {
    withTable(capacity: 4, family: .v6) { table, scratch in
      let address = NetAddress(v6High: 0xff05_0000_0000_0000, low: 7)
      let (result, out) = join(table, address, at: 0, scratch)
      XCTAssertEqual(result, .joined)
      XCTAssertEqual(out.count, 1)
      XCTAssertEqual(out.first?.checksumsValid, true)
      XCTAssertEqual(out.first?.routerAlert, true)
      XCTAssertEqual(join(table, group(1), at: 0, scratch).0, .invalid)
    }
  }

  /// A join, a leave, a group query and the timer pass that answers it cost
  /// the same whatever the table holds.
  func testOperationCostDoesNotGrowWithJoinedGroups() {
    func measure(groups: Int) -> Duration {
      var best = Duration.seconds(1)
      withTable(capacity: groups + 8, sources: 64) { table, scratch in
        var now: UInt64 = 0
        for n in 0..<groups {
          table.join(group(n), at: now, scratch: scratch, random: latest) { _, _, _ in }
        }
        // Let every join's repeats go out.
        while let next = table.nextDeadline {
          now = max(now, next)
          table.timer(at: now, scratch: scratch) { _, _, _ in }
        }
        let target: [UInt8] = [239, 1, 0, 5]
        let query = Wire.igmpQuery(
          version: 3, group: target, sources: [[198, 51, 100, 1], [198, 51, 100, 2]])
        let extra = group(groups + 1)
        for _ in 0..<10 {
          let start = ContinuousClock.now
          for _ in 0..<200 {
            now += 100 * second
            table.join(extra, at: now, scratch: scratch, random: latest) { _, _, _ in }
            query.withPacketBytes { table.input($0, at: now, random: latest) }
            table.leave(extra, at: now, scratch: scratch, random: latest) { _, _, _ in }
            while let next = table.nextDeadline {
              now = max(now, next)
              table.timer(at: now, scratch: scratch) { _, _, _ in }
            }
          }
          best = min(best, ContinuousClock.now - start)
        }
        XCTAssertEqual(table.count, groups)
        XCTAssertEqual(table.departingCount, 0)
      }
      return best
    }
    let few = measure(groups: 64)
    let many = measure(groups: 200_000)
    print("group membership table: 200 rounds \(few) at 64 groups, \(many) at 200000")
    XCTAssertLessThanOrEqual(many, few * 4 + .milliseconds(2))
  }
}


/// The fixed per-interface membership registry: exact interface keys,
/// slot exhaustion and release, formatting persistence and measured storage.
final class GroupMembershipSetTests: XCTestCase {
  private let host = NetAddress(v4: 0xc000_0202)
  private func group(_ n: Int) -> NetAddress { NetAddress(v4: 0xef01_0000 + UInt32(n)) }

  private func withSet(
    interfaces: Int = 2, groups: Int = 2,
    _ body: (GroupMembershipSet, UnsafeMutableRawBufferPointer) -> Void
  ) {
    let needed = GroupMembershipSet.storageWords(interfaces: interfaces, groups: groups, sources: 4)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    let scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: GroupMembershipTable.packetBytes(.v4), alignment: 8)
    defer {
      words.deallocate()
      scratch.deallocate()
    }
    body(
      GroupMembershipSet(
        formatting: words, family: .v4, interfaces: interfaces, groups: groups, sources: 4,
        seed: 19)!, scratch)
  }

  func testInterfaceSlotsAreExactAndReusable() {
    withSet { set, scratch in
      let first = set.ensure(interface: 7, source: host)
      XCTAssertNotNil(first)
      XCTAssertEqual(
        first?.join(group(1), at: 0, scratch: scratch, random: { $0 }, emit: { _, _, _ in }),
        .joined)
      XCTAssertNotNil(set.ensure(interface: 8, source: host))
      XCTAssertNil(set.ensure(interface: 9, source: host))
      XCTAssertEqual(set.count, 2)
      XCTAssertTrue(set.release(interface: 7))
      XCTAssertNil(set.table(for: 7))
      XCTAssertNotNil(set.ensure(interface: 9, source: host))
      XCTAssertEqual(set.count, 2)
    }
  }

  func testAttachPreservesInterfaceMembershipState() {
    let needed = GroupMembershipSet.storageWords(interfaces: 2, groups: 2, sources: 4)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    let scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: GroupMembershipTable.packetBytes(.v4), alignment: 8)
    defer {
      words.deallocate()
      scratch.deallocate()
    }
    let set = GroupMembershipSet(
      formatting: words, family: .v4, interfaces: 2, groups: 2, sources: 4, seed: 19)!
    let table = set.ensure(interface: 7, source: host)
    XCTAssertEqual(
      table?.join(group(1), at: 0, scratch: scratch, random: { $0 }, emit: { _, _, _ in }),
      .joined)
    let attached = GroupMembershipSet(attaching: words)
    XCTAssertEqual(attached?.count, 1)
    XCTAssertEqual(attached?.table(for: 7)?.isJoined(group(1)), true)
    XCTAssertNil(attached?.table(for: 8))
  }

  func testWrongFamilySourceDoesNotConsumeAnInterfaceSlot() {
    withSet { set, _ in
      XCTAssertNil(set.ensure(interface: 7, source: NetAddress(v6High: 0xfe80, low: 1)))
      XCTAssertEqual(set.count, 0)
      XCTAssertNotNil(set.ensure(interface: 7, source: host))
    }
  }
}
