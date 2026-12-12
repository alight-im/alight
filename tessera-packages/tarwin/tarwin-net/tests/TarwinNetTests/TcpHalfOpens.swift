import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A listener's half-open handshakes in storage of its owner's (decision
/// NET-072).
final class TcpHalfOpenTableTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }
  private let local: [UInt8] = [192, 0, 2, 2]

  private func peer(_ index: Int) -> [UInt8] {
    [198, UInt8(18 + (index >> 16) & 1), UInt8((index >> 8) & 0xff), UInt8(index & 0xff)]
  }
  private func path(_ index: Int, port: UInt16 = 4000) -> TcpPath {
    TcpPath(local: local, remote: peer(index), localPort: 443, remotePort: port, mtu: 1500)!
  }
  /// A handshake of peer `index`, told from the others by its sequence
  /// number; `token` is the MP_CAPABLE token it reserves.
  private func halfOpen(_ index: Int, port: UInt16 = 4000, token: UInt32? = nil) -> TcpHalfOpen {
    let back = TcpPath(local: peer(index), remote: local, localPort: port, remotePort: 443, mtu: 1500)!
    let syn = TcpPeerSyn(tcpSegment(back.encode(10, 0, 2, 4, [], []))!)
    var entry = TcpHalfOpen(
      path: path(index, port: port), peer: syn, sequence: UInt32(index), offset: nil,
      expires: 60, retryAt: 0)
    if let token {
      entry.mpTokenReserved = true
      entry.mpToken = token
    }
    return entry
  }
  private func withTable(
    capacity: Int, key: (UInt64, UInt64) = (1, 2), _ body: (TcpHalfOpenTable) -> Void
  ) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpHalfOpenTable.storageWords(capacity: capacity)!)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    defer { words.deallocate() }
    body(TcpHalfOpenTable(formatting: words, capacity: capacity, key: key)!)
  }
  private func expiryOrder(_ table: TcpHalfOpenTable) -> [Int] {
    var order: [Int] = []
    var name = table.oldest
    while let i = name {
      order.append(Int(table.entry(i)!.sequence))
      name = table.newer(than: i)
    }
    return order
  }
  private func retryOrder(_ table: TcpHalfOpenTable, level: Int) -> [Int] {
    var order: [Int] = []
    var name = table.firstRetry(level: level)
    while let i = name {
      order.append(Int(table.entry(i)!.sequence))
      name = table.laterRetry(than: i)
    }
    return order
  }

  /// The table copies a handshake as bytes into its owner's words.
  func testAHandshakeIsPlainBytes() {
    XCTAssertTrue(_isPOD(TcpHalfOpen.self))
    XCTAssertLessThanOrEqual(MemoryLayout<TcpHalfOpen>.alignment, MemoryLayout<UInt64>.alignment)
  }

  func testAHandshakeIsFoundByItsPeerAndHeldUntilRetired() {
    withTable(capacity: 4) { table in
      let first = table.insert(halfOpen(1))
      let samePeerOtherPort = table.insert(halfOpen(1, port: 4001))
      XCTAssertNotNil(first)
      XCTAssertNotNil(samePeerOtherPort)
      XCTAssertNotEqual(first, samePeerOtherPort)
      // One handshake a peer: a second is refused and changes nothing.
      XCTAssertNil(table.insert(halfOpen(1)))
      XCTAssertEqual(table.count, 2)
      XCTAssertEqual(table.find(path(1).remoteAddress, 4000), first)
      XCTAssertEqual(table.find(path(1).remoteAddress, 4001), samePeerOtherPort)
      XCTAssertNil(table.find(path(2).remoteAddress, 4000))
      XCTAssertNotNil(table.insert(halfOpen(2)))
      XCTAssertNotNil(table.insert(halfOpen(3)))
      // Full: the next is refused, and what is held stays.
      XCTAssertNil(table.insert(halfOpen(4)))
      XCTAssertEqual(expiryOrder(table), [1, 1, 2, 3])
      XCTAssertEqual(table.update(first!) { $0.sent = true }.map { 1 }, 1)
      XCTAssertEqual(table.entry(first!)?.sent, true)
      XCTAssertEqual(table.entry(samePeerOtherPort!)?.sent, false)
      XCTAssertEqual(table.remove(first!)?.path, path(1))
      XCTAssertNil(table.remove(first!))
      XCTAssertNil(table.entry(first!))
      XCTAssertNil(table.update(first!) { $0.sent = false })
      XCTAssertFalse(table.enterRetry(first!, level: 1))
      XCTAssertNil(table.find(path(1).remoteAddress, 4000))
      XCTAssertEqual(table.find(path(1).remoteAddress, 4001), samePeerOtherPort)
      XCTAssertNotNil(table.insert(halfOpen(4)))
      XCTAssertEqual(expiryOrder(table), [1, 2, 3, 4])
      for name in [0, -1, 5, Int.max] {
        XCTAssertNil(table.entry(name))
        XCTAssertNil(table.remove(name))
      }
    }
  }

  func testATokenIsReservedWhileAHandshakeHoldsIt() {
    withTable(capacity: 4) { table in
      let a = table.insert(halfOpen(1, token: 77))!
      let b = table.insert(halfOpen(2, token: 77))!
      let c = table.insert(halfOpen(3, token: 78))!
      _ = table.insert(halfOpen(4))
      XCTAssertTrue(table.reserves(77))
      XCTAssertTrue(table.reserves(78))
      XCTAssertFalse(table.reserves(0))
      _ = table.remove(a)
      XCTAssertTrue(table.reserves(77))
      _ = table.remove(b)
      XCTAssertFalse(table.reserves(77))
      XCTAssertNotNil(table.entry(c))
      table.removeAll()
      XCTAssertFalse(table.reserves(78))
      XCTAssertEqual(table.count, 0)
      XCTAssertNil(table.oldest)
      XCTAssertNil(table.find(path(3).remoteAddress, 4000))
      XCTAssertNotNil(table.insert(halfOpen(3, token: 78)))
      XCTAssertTrue(table.reserves(78))
    }
  }

  func testStorageThatHoldsNoTableIsRefused() {
    let needed = TcpHalfOpenTable.storageWords(capacity: 8)!
    XCTAssertNil(TcpHalfOpenTable.storageWords(capacity: 0))
    XCTAssertNil(TcpHalfOpenTable.storageWords(capacity: TcpHalfOpenTable.capacityLimit + 1))
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    defer { words.deallocate() }
    words.initialize(repeating: 0)
    XCTAssertNil(TcpHalfOpenTable(attaching: words))
    let short = UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])
    XCTAssertNil(TcpHalfOpenTable(formatting: short, capacity: 8, key: (1, 2)))
    let table = TcpHalfOpenTable(formatting: words, capacity: 8, key: (1, 2))!
    let held = table.insert(halfOpen(1))!
    XCTAssertNil(TcpHalfOpenTable(attaching: short))
    // Attached again, it is the same table.
    let again = TcpHalfOpenTable(attaching: words)!
    XCTAssertEqual(again.find(path(1).remoteAddress, 4000), held)
    XCTAssertEqual(again.capacity, 8)
    // A header that names entries the storage does not hold is refused.
    for word in [0, 1, 2, 3, 4, 5, 8, 19, 20] {
      let saved = words[word]
      words[word] = 1 << 40
      XCTAssertNil(TcpHalfOpenTable(attaching: words), "word \(word)")
      words[word] = saved
    }
    XCTAssertNotNil(TcpHalfOpenTable(attaching: words))
  }

  /// Random admissions, retirements and retries, through moves into larger
  /// storage, against a model that keeps the same orders in arrays.
  func testItAgreesWithAModelThroughGrowth() {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func random(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
    var capacity = 4
    var words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpHalfOpenTable.storageWords(capacity: capacity)!)
    var table = TcpHalfOpenTable(formatting: words, capacity: capacity, key: (3, 4))!
    defer { words.deallocate() }
    var expiry: [Int] = []
    var levels = [[Int]](repeating: [], count: TcpHalfOpenTable.retryLevels)
    var names: [Int: Int] = [:]
    var tokens: [UInt32: Int] = [:]
    func token(_ index: Int) -> UInt32? { index % 3 == 0 ? nil : UInt32(index % 7) }
    for step in 0..<6000 {
      let index = random(400)
      if let name = names[index] {
        if random(3) == 0 {
          XCTAssertEqual(table.remove(name)?.sequence, UInt32(index))
          names[index] = nil
          expiry.removeAll { $0 == index }
          for level in levels.indices { levels[level].removeAll { $0 == index } }
          if let held = token(index) { tokens[held] = tokens[held]! > 1 ? tokens[held]! - 1 : nil }
        } else {
          let level = random(TcpHalfOpenTable.retryLevels)
          XCTAssertTrue(table.enterRetry(name, level: level))
          for other in levels.indices { levels[other].removeAll { $0 == index } }
          levels[level].append(index)
          XCTAssertEqual(table.level(of: name), level)
        }
      } else {
        if table.count == capacity {
          XCTAssertNil(table.insert(halfOpen(index, token: token(index))))
          capacity *= 2
          let larger = UnsafeMutableBufferPointer<UInt64>.allocate(
            capacity: TcpHalfOpenTable.storageWords(capacity: capacity)!)
          let next = TcpHalfOpenTable(formatting: larger, capacity: capacity, key: (5, UInt64(step)))!
          XCTAssertTrue(table.move(into: next))
          XCTAssertEqual(table.count, 0)
          XCTAssertNil(table.oldest)
          words.deallocate()
          words = larger
          table = next
        }
        let name = table.insert(halfOpen(index, token: token(index)))
        XCTAssertNotNil(name)
        XCTAssertFalse(names.values.contains(name!))
        names[index] = name
        expiry.append(index)
        levels[0].append(index)
        if let held = token(index) { tokens[held, default: 0] += 1 }
      }
      if step % 97 == 0 || step == 5999 {
        XCTAssertEqual(table.count, names.count)
        XCTAssertEqual(expiryOrder(table), expiry)
        for level in levels.indices { XCTAssertEqual(retryOrder(table, level: level), levels[level]) }
        for candidate in 0..<400 {
          XCTAssertEqual(table.find(path(candidate).remoteAddress, 4000), names[candidate])
        }
        for candidate in UInt32(0)..<7 { XCTAssertEqual(table.reserves(candidate), tokens[candidate] != nil) }
      }
    }
    XCTAssertGreaterThan(capacity, 4)
  }

  /// What one segment of a handshake costs (finding it, changing it, moving
  /// it to another retry level, then retiring and admitting it again) with
  /// `others` handshakes of other peers held.
  private func handshakeCost(others: Int) -> Double {
    var cost = Double.infinity
    withTable(capacity: others + 1) { table in
      for index in 1...others { XCTAssertNotNil(table.insert(halfOpen(index))) }
      let mine = halfOpen(0)
      XCTAssertNotNil(table.insert(mine))
      let address = mine.path.remoteAddress
      let rounds = 200_000
      var misses = 0
      for _ in 0..<3 {
        let start = Self.nanoseconds()
        for round in 0..<rounds {
          guard let name = table.find(address, 4000) else {
            misses += 1
            continue
          }
          _ = table.update(name) { $0.retryAt &+= 1 }
          _ = table.enterRetry(name, level: round % TcpHalfOpenTable.retryLevels)
          if table.remove(name) == nil || table.insert(mine) == nil { misses += 1 }
        }
        cost = min(cost, Double(Self.nanoseconds() - start) / Double(rounds))
      }
      XCTAssertEqual(misses, 0)
      XCTAssertEqual(table.count, others + 1)
    }
    return cost
  }

  func testAHandshakeCostsTheSameHoweverManyOthersAreHeld() {
    _ = handshakeCost(others: 16)
    let few = handshakeCost(others: 16)
    let many = handshakeCost(others: 1 << 16)
    print("half-open: \(few) ns among 16 others, \(many) ns among 65536")
    XCTAssertLessThanOrEqual(
      many, few * 4 + 500, "a handshake's segment grew from \(few) to \(many) ns as the table filled")
  }

  /// A SYN with a valid Fast Open cookie that reaches a listener unable to
  /// hand the connection on is answered as an ordinary SYN: its data is not
  /// acknowledged and the handshake completes without it.
  func testFastOpenDataIsNotHeldWhenTheConnectionCannotBeHandedOn() {
    let authority = TcpFastOpenCookieAuthority(lifetime: 1_000) { ((1...32).map(UInt8.init), nil) }!
    var listener = TcpListener(
      serverEntitled: true, local: local, port: 443, interface: 5, epoch: 1, backlog: 2,
      receiveBytes: 64, fastOpen: authority)!
    let out = path(1)
    let back = TcpPath(local: peer(1), remote: local, localPort: 4000, remotePort: 443, mtu: 1500)!
    let cookie = authority.issue(client: out.remote, at: 100)!
    var room = true
    var sent: [TcpSegment] = []
    func offer(_ segment: TcpSegment, at now: UInt64) -> TcpListenInput {
      listener.input(
        segment, path: out, interface: 5, epoch: 1, at: now, permit: { _ in true },
        initial: { (77, nil) }, canPromote: { room },
        emit: { _, bytes in
          sent.append(tcpSegment(bytes)!)
          return true
        })
    }
    let syn = tcpSegment(back.encode(500, 0, 2, 64, [34, 18] + cookie + [0, 0], [1, 2, 3]))!
    room = false
    guard case .pending = offer(syn, at: 100) else { return XCTFail("the SYN was not held") }
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?.ack, 501)
    XCTAssertEqual(listener.pending, 1)
    // The client sends the data again with its acknowledgment.
    room = true
    guard case .established(var connection) = offer(
      tcpSegment(back.encode(501, 78, 16, 64, [], [1, 2, 3]))!, at: 101)
    else { return XCTFail("the handshake did not complete") }
    var bytes: [UInt8] = []
    XCTAssertEqual(
      connection.read(upTo: 10) {
        bytes += $0
        return true
      }, 3)
    XCTAssertEqual(bytes, [1, 2, 3])
    XCTAssertEqual(listener.pending, 0)
  }
}
