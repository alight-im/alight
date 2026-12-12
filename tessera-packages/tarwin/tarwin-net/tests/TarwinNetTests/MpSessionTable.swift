import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The allocation-free session (decision NET-056) over words the test
/// owns. `MpSessionTests` covers the protocol rules through the growing
/// form; these cover what bounded storage adds.
final class MpSessionTableTests: XCTestCase {
  private final class Fixture {
    var core = MpSessionTable(role: .initiator, localKey: 11, peerKey: 22, entropy: 33)
    let words: UnsafeMutableBufferPointer<UInt64>
    init(records: Int) {
      words = .allocate(capacity: MpSessionTable.storageWords(records: records))
      words.initialize(repeating: 0)
    }
    deinit { words.deallocate() }
    func attach(_ n: UInt32, remoteId: UInt8? = nil, remote: UInt32? = nil, port: UInt16 = 443) -> Bool {
      core.attach(
        MpSubflowTuple(
          local: NetAddress(v4: 0x0a00_0001), remote: NetAddress(v4: remote ?? 0xc000_0200 + n),
          localPort: UInt16(1000 + n), remotePort: port, localAddressId: nil,
          remoteAddressId: remoteId, active: true), words)
    }
    var subflows: [MpSubflowTuple] {
      var all: [MpSubflowTuple] = []
      core.forEachSubflow(words) { all.append($0) }
      return all
    }
  }
  private func v4(_ n: UInt32) -> NetAddress { NetAddress(v4: 0xc000_0200 + n) }

  func testSubflowsBeyondTheWordsAreRefusedAndDetachMakesRoom() {
    let f = Fixture(records: 3)
    XCTAssertTrue(f.attach(1))
    XCTAssertTrue(f.attach(2))
    XCTAssertFalse(f.attach(2))  // The same tuple.
    XCTAssertTrue(f.attach(3))
    XCTAssertFalse(f.attach(4))
    XCTAssertEqual(f.core.subflowCount, 3)
    XCTAssertTrue(
      f.core.detach(
        local: NetAddress(v4: 0x0a00_0001), remote: v4(2), localPort: 1002, remotePort: 443,
        f.words))
    XCTAssertTrue(f.attach(4))
    XCTAssertEqual(f.subflows.map(\.remote), [v4(1), v4(3), v4(4)])
  }

  func testASubflowIsRefusedWholeWhenItsPeerAddressDoesNotFit() {
    let f = Fixture(records: 4)
    XCTAssertTrue(f.attach(1))
    XCTAssertTrue(f.attach(2))
    // Needs the subflow, its target and the observed address.
    XCTAssertFalse(f.attach(3, remoteId: 5))
    XCTAssertEqual(f.core.subflowCount, 2)
    var observed = 0
    f.core.forEachObservedPeerAddress(for: 5, f.words) { _ in observed += 1 }
    XCTAssertEqual(observed, 0)
    XCTAssertFalse(f.core.withdrawPeerAddress(id: 5, f.words))
  }

  func testAnIdentifierSeenFromManyAddressesKeepsAttachingInFullWords() {
    let f = Fixture(records: 5)
    XCTAssertTrue(f.attach(0))
    for n in 1...UInt32(50) {
      XCTAssertTrue(f.attach(n, remoteId: 3))
      XCTAssertTrue(
        f.core.detach(
          local: NetAddress(v4: 0x0a00_0001), remote: v4(n), localPort: UInt16(1000 + n),
          remotePort: 443, f.words))
    }
    var observed: [NetAddress] = []
    f.core.forEachObservedPeerAddress(for: 3, f.words) { observed.append($0) }
    XCTAssertEqual(observed.last, v4(50))
    XCTAssertFalse(observed.contains(v4(1)))
    XCTAssertEqual(f.subflows.map(\.remote), [v4(0)])
    // Targets were dropped for room, so a withdrawal cannot name every
    // address it withdraws: a join then needs a port the session knows.
    XCTAssertTrue(f.core.permitsPeerJoin(address: v4(1), port: 443, f.words))
    XCTAssertTrue(f.core.withdrawPeerAddress(id: 3, f.words))
    XCTAssertFalse(f.core.permitsPeerJoin(address: v4(1), port: 443, f.words))
    XCTAssertFalse(f.core.permitsPeerJoin(address: v4(77), port: 443, f.words))
  }

  func testSixteenByteAndFourByteAddressesAreKeptApart() {
    let f = Fixture(records: 8)
    let mapped = NetAddress(v6High: 0xc000_0201_0000_0000, low: 0)
    XCTAssertTrue(f.core.setInitialLocalAddress(v4(1), f.words))
    XCTAssertFalse(f.core.setInitialLocalAddress(mapped, f.words))
    XCTAssertTrue(f.core.reserveLocalAddress(mapped, id: 4, f.words))
    XCTAssertEqual(f.core.joinParameters(localAddress: mapped, f.words)?.addressId, 4)
    XCTAssertEqual(f.core.joinParameters(localAddress: v4(1), f.words)?.addressId, 0)
    XCTAssertEqual(f.core.joinParameters(localAddress: v4(2), f.words)?.addressId, 1)
  }

  func testLocalIdentifiersRunOutWithTheWords() {
    let f = Fixture(records: 3)
    XCTAssertNil(f.core.joinParameters(localAddress: v4(1), f.words))  // No initial address.
    XCTAssertTrue(f.core.setInitialLocalAddress(v4(0), f.words))
    let a = f.core.joinParameters(localAddress: v4(1), f.words)
    let b = f.core.joinParameters(localAddress: v4(2), f.words)
    XCTAssertNotNil(a)
    XCTAssertNotNil(b)
    XCTAssertNotEqual(a?.addressId, b?.addressId)
    XCTAssertNotEqual(a?.nonce, b?.nonce)
    XCTAssertNil(f.core.joinParameters(localAddress: v4(3), f.words))
    // A known address still joins, with its identifier.
    XCTAssertEqual(f.core.joinParameters(localAddress: v4(1), f.words)?.addressId, a?.addressId)
  }

  func testAWithdrawnAddressJoinsOnlyThroughALiveIdentifiersPort() {
    let f = Fixture(records: 16)
    XCTAssertTrue(f.attach(1, remoteId: 1, remote: 0xc633_6401, port: 5000))
    XCTAssertTrue(f.attach(2, remoteId: 2, remote: 0xc633_6401, port: 6000))
    let shared = NetAddress(v4: 0xc633_6401)
    XCTAssertTrue(f.core.permitsPeerJoin(address: shared, port: 7000, f.words))
    XCTAssertTrue(f.core.withdrawPeerAddress(id: 1, f.words))
    XCTAssertFalse(f.core.withdrawPeerAddress(id: 1, f.words))
    XCTAssertFalse(f.core.permitsPeerJoin(address: shared, port: 7000, f.words))
    XCTAssertFalse(f.core.permitsPeerJoin(address: shared, port: 5000, f.words))
    XCTAssertTrue(f.core.permitsPeerJoin(address: shared, port: 6000, f.words))
    // Another address was never withdrawn.
    XCTAssertTrue(f.core.permitsPeerJoin(address: v4(9), port: 7000, f.words))
    // An advertisement brings the identifier back with its own port.
    XCTAssertTrue(
      f.core.recordPeerAdvertisement(id: 1, address: shared, port: 8000, sourcePort: 1, f.words))
    XCTAssertTrue(f.core.permitsPeerJoin(address: shared, port: 8000, f.words))
    XCTAssertFalse(f.core.permitsPeerJoin(address: shared, port: 5000, f.words))
    XCTAssertFalse(
      f.core.recordPeerAdvertisement(id: 1, address: v4(9), port: 8000, sourcePort: 1, f.words))
  }

  func testWithdrawalsTheWordsCannotRememberMakeEveryJoinNeedAKnownPort() {
    // Room for the two subflows and what they show, and nothing more.
    let f = Fixture(records: 6)
    XCTAssertTrue(f.attach(1, remoteId: 1, port: 5000))
    XCTAssertTrue(f.attach(2, remoteId: 2, port: 6000))
    XCTAssertTrue(f.core.permitsPeerJoin(address: v4(7), port: 1, f.words))
    XCTAssertTrue(f.core.withdrawPeerAddress(id: 1, f.words))
    // The withdrawn address is refused, and so is any other the session
    // cannot vouch for; the live identifier's own address and port joins.
    XCTAssertFalse(f.core.permitsPeerJoin(address: v4(1), port: 5000, f.words))
    XCTAssertFalse(f.core.permitsPeerJoin(address: v4(7), port: 1, f.words))
    XCTAssertTrue(f.core.permitsPeerJoin(address: v4(2), port: 6000, f.words))
  }

  func testNoncesNeverRepeatAndTheTokenNamesTheKeys() {
    var session = MpSessionTable(role: .responder, localKey: 5, peerKey: 6, entropy: 7)
    var seen: Set<UInt32> = []
    for _ in 0..<20_000 { XCTAssertTrue(seen.insert(session.drawNonce()!).inserted) }
    XCTAssertEqual(session.keys(forToken: session.receiverToken)?.peerKey, 6)
    XCTAssertNil(session.keys(forToken: session.receiverToken &+ 1))
    XCTAssertEqual(session.receiverToken, mptcpToken(5))
    XCTAssertEqual(session.peerToken, mptcpToken(6))
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
  }

  /// Benchmark: a nonce costs the same however many were drawn before,
  /// and nothing is kept for it.
  func testNonceCostDoesNotGrowWithTheNoncesDrawn() {
    var session = MpSessionTable(role: .initiator, localKey: 1, peerKey: 2, entropy: 3)
    func measure(_ count: Int) -> Double {
      let start = Self.nanoseconds()
      for _ in 0..<count { XCTAssertNotNil(session.drawNonce()) }
      return Double(Self.nanoseconds() - start) / Double(count)
    }
    let size = MemoryLayout<MpSessionTable>.size
    let early = measure(2_000)
    _ = measure(60_000)
    let late = measure(2_000)
    XCTAssertEqual(MemoryLayout.size(ofValue: session), size)
    print("mptcp session nonce: \(early) ns for the first draws, \(late) ns after 62000")
    XCTAssertLessThan(late, early * 5 + 2_000)
  }

  /// Benchmark: attaching, asking about a join and detaching a subflow in
  /// a full session costs in proportion to the records, which the words
  /// bound; a session at the bound stays far below a packet's budget.
  func testSubflowChurnInAFullSessionStaysCheap() {
    let records = 64
    let f = Fixture(records: records)
    var n: UInt32 = 0
    while f.core.recordCount + 3 < records {
      XCTAssertTrue(f.attach(n))
      n += 1
    }
    let iterations = 20_000
    var permitted = 0
    let start = Self.nanoseconds()
    for i in 0..<iterations {
      let remote = UInt32(1000 + i % 4)
      XCTAssertTrue(f.attach(remote, remoteId: 9))
      if f.core.permitsPeerJoin(address: v4(remote), port: 443, f.words) { permitted += 1 }
      XCTAssertTrue(
        f.core.detach(
          local: NetAddress(v4: 0x0a00_0001), remote: v4(remote),
          localPort: UInt16(1000 + remote), remotePort: 443, f.words))
    }
    let each = Double(Self.nanoseconds() - start) / Double(iterations)
    XCTAssertGreaterThan(permitted, 0)
    print("mptcp session attach + join check + detach at \(records) records: \(each) ns")
    XCTAssertLessThan(each, 200_000)
  }
}
