import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A listener's unsent join rejections in storage of its owner's (decision
/// NET-073).
final class TcpJoinResetTableTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }
  private let local: [UInt8] = [192, 0, 2, 2]

  private func peer(_ index: Int) -> [UInt8] {
    [198, UInt8(18 + (index >> 16) & 1), UInt8((index >> 8) & 0xff), UInt8(index & 0xff)]
  }
  private func path(_ index: Int, port: UInt16 = 4000, local: [UInt8]? = nil) -> TcpPath {
    TcpPath(
      local: local ?? self.local, remote: peer(index), localPort: 443, remotePort: port, mtu: 1500)!
  }
  /// A rejection for peer `index`, told from the others by its sequence
  /// number.
  private func reset(_ index: Int, port: UInt16 = 4000, local: [UInt8]? = nil, mark: Int? = nil)
    -> TcpJoinReset
  {
    TcpJoinReset(
      path: path(index, port: port, local: local), sequence: UInt32(mark ?? index),
      acknowledgment: 11, flags: 0x14, reason: 1, expires: 60)
  }
  private func withTable(
    capacity: Int, key: (UInt64, UInt64) = (1, 2), _ body: (TcpJoinResetTable) -> Void
  ) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpJoinResetTable.storageWords(capacity: capacity)!)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    defer { words.deallocate() }
    body(TcpJoinResetTable(formatting: words, capacity: capacity, key: key)!)
  }
  private func order(_ table: TcpJoinResetTable) -> [Int] {
    var order: [Int] = []
    var name = table.oldest
    while let i = name {
      order.append(Int(table.entry(i)!.sequence))
      name = table.newer(than: i)
    }
    return order
  }

  /// The table copies a rejection as bytes into its owner's words.
  func testARejectionIsPlainBytes() {
    XCTAssertTrue(_isPOD(TcpJoinReset.self))
    XCTAssertLessThanOrEqual(MemoryLayout<TcpJoinReset>.alignment, MemoryLayout<UInt64>.alignment)
  }

  /// The reset written at a cursor is the segment the array encoder makes
  /// with an MP_TCPRST option, over both address families.
  func testTheResetIsWrittenAsTheEncoderMakesIt() {
    let v6Local = [UInt8](repeating: 0x20, count: 16), v6Peer = [UInt8](repeating: 0x31, count: 16)
    let paths = [
      path(3),
      TcpPath(local: v6Local, remote: v6Peer, localPort: 443, remotePort: 9, mtu: 1500)!,
    ]
    for path in paths {
      for reason in [UInt8(1), 2, 6] {
        let reset = TcpJoinReset(
          path: path, sequence: 0x0102_0304, acknowledgment: 0x0a0b_0c0d, flags: 0x14,
          reason: reason, expires: 5)
        XCTAssertEqual(
          reset.frame(),
          path.encode(0x0102_0304, 0x0a0b_0c0d, 0x14, 0, [30, 4, 0x80, reason], []))
        // Too little room writes nothing.
        var bytes = [UInt8](repeating: 0xee, count: reset.frame().count - 1)
        bytes.withUnsafeMutableBytes {
          var writer = PacketWriter($0)
          XCTAssertFalse(reset.write(to: &writer))
          XCTAssertEqual(writer.count, 0)
        }
      }
    }
  }

  func testARejectionIsFoundByItsTupleAndHeldUntilRetired() {
    withTable(capacity: 4) { table in
      let first = table.insert(reset(1))
      let otherPort = table.insert(reset(1, port: 4001))
      let otherLocal = table.insert(reset(1, local: [192, 0, 2, 9]))
      XCTAssertNotNil(first)
      XCTAssertNotNil(otherPort)
      XCTAssertNotNil(otherLocal)
      XCTAssertEqual(Set([first, otherPort, otherLocal]).count, 3)
      XCTAssertEqual(table.find(path(1)), first)
      XCTAssertEqual(table.find(path(1, port: 4001)), otherPort)
      XCTAssertEqual(table.find(path(1, local: [192, 0, 2, 9])), otherLocal)
      XCTAssertNil(table.find(path(2)))
      XCTAssertNotNil(table.insert(reset(2)))
      // Full: a rejection of a new tuple is refused and what is held stays.
      XCTAssertNil(table.insert(reset(5)))
      XCTAssertEqual(order(table), [1, 1, 1, 2])
      // One of a held tuple takes the held one's place, as the newest.
      let replaced = table.insert(reset(1, mark: 9))
      XCTAssertNotNil(replaced)
      XCTAssertEqual(table.count, 4)
      XCTAssertEqual(order(table), [1, 1, 2, 9])
      XCTAssertEqual(table.find(path(1)), replaced)
      XCTAssertEqual(table.remove(replaced!)?.sequence, 9)
      XCTAssertNil(table.remove(replaced!))
      XCTAssertNil(table.entry(replaced!))
      XCTAssertNil(table.find(path(1)))
      XCTAssertEqual(table.find(path(1, port: 4001)), otherPort)
      XCTAssertNotNil(table.insert(reset(5)))
      XCTAssertEqual(order(table), [1, 1, 2, 5])
      for name in [0, -1, 5, Int.max] {
        XCTAssertNil(table.entry(name))
        XCTAssertNil(table.remove(name))
        XCTAssertNil(table.newer(than: name))
      }
      table.removeAll()
      XCTAssertEqual(table.count, 0)
      XCTAssertNil(table.oldest)
      XCTAssertNil(table.find(path(2)))
      for index in 0..<4 { XCTAssertNotNil(table.insert(reset(index))) }
      XCTAssertEqual(order(table), [0, 1, 2, 3])
    }
  }

  func testStorageThatHoldsNoTableIsRefused() {
    let needed = TcpJoinResetTable.storageWords(capacity: 8)!
    XCTAssertNil(TcpJoinResetTable.storageWords(capacity: 0))
    XCTAssertNil(TcpJoinResetTable.storageWords(capacity: TcpJoinResetTable.capacityLimit + 1))
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    defer { words.deallocate() }
    words.initialize(repeating: 0)
    XCTAssertNil(TcpJoinResetTable(attaching: words))
    let short = UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])
    XCTAssertNil(TcpJoinResetTable(formatting: short, capacity: 8, key: (1, 2)))
    let table = TcpJoinResetTable(formatting: words, capacity: 8, key: (1, 2))!
    let held = table.insert(reset(1))!
    XCTAssertNil(TcpJoinResetTable(attaching: short))
    // Attached again, it is the same table.
    let again = TcpJoinResetTable(attaching: words)!
    XCTAssertEqual(again.find(path(1)), held)
    XCTAssertEqual(again.capacity, 8)
    // A header that names entries the storage does not hold is refused.
    for word in [0, 1, 2, 3, 4, 5, 8] {
      let saved = words[word]
      words[word] = 1 << 40
      XCTAssertNil(TcpJoinResetTable(attaching: words), "word \(word)")
      words[word] = saved
    }
    XCTAssertNotNil(TcpJoinResetTable(attaching: words))
  }

  /// Random admissions, replacements and retirements, through moves into
  /// larger storage, against an array of what is held in admission order.
  func testItAgreesWithAModelThroughGrowth() {
    var generator = SystemRandomNumberGenerator()
    var capacity = 2
    var words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpJoinResetTable.storageWords(capacity: capacity)!)
    defer { words.deallocate() }
    var table = TcpJoinResetTable(formatting: words, capacity: capacity, key: (7, 9))!
    // Each held rejection: its peer, its mark and its name.
    var model: [(peer: Int, mark: Int, name: Int)] = []
    for step in 0..<6000 {
      let peer = Int.random(in: 0..<300, using: &generator)
      let held = model.firstIndex { $0.peer == peer }
      if Int.random(in: 0..<3, using: &generator) > 0 {
        if held == nil, table.count == table.capacity {
          XCTAssertNil(table.insert(reset(peer, mark: step)))
          capacity *= 2
          let larger = UnsafeMutableBufferPointer<UInt64>.allocate(
            capacity: TcpJoinResetTable.storageWords(capacity: capacity)!)
          larger.initialize(repeating: 0x5555_5555_5555_5555)
          let grown = TcpJoinResetTable(
            formatting: larger, capacity: capacity, key: (UInt64(step), 3))!
          XCTAssertTrue(table.move(into: grown))
          XCTAssertEqual(table.count, 0)
          words.deallocate()
          words = larger
          table = grown
        }
        guard let name = table.insert(reset(peer, mark: step)) else { return XCTFail("step \(step)") }
        if let held { model.remove(at: held) }
        XCTAssertFalse(model.contains { $0.name == name })
        model.append((peer, step, name))
      } else if let held {
        XCTAssertEqual(table.remove(model[held].name)?.sequence, UInt32(model[held].mark))
        model.remove(at: held)
      } else {
        XCTAssertNil(table.find(path(peer)))
      }
      XCTAssertEqual(table.count, model.count)
      if step % 64 == 0 || step > 5990 {
        XCTAssertEqual(order(table), model.map(\.mark))
        for item in model {
          XCTAssertEqual(table.find(path(item.peer)), item.name)
          XCTAssertEqual(table.entry(item.name)?.path, path(item.peer))
        }
      }
    }
    XCTAssertGreaterThan(capacity, 2)
  }

  /// Admitting, finding and retiring one rejection reads its own entry:
  /// it costs the same beside sixteen others and beside sixty-five
  /// thousand.
  func testARejectionCostsTheSameHoweverManyOthersAreHeld() {
    func cost(others: Int) -> Double {
      var result = 0.0
      withTable(capacity: others + 1) { table in
        for index in 0..<others { XCTAssertNotNil(table.insert(reset(index + 1))) }
        let rounds = 20_000
        var best = UInt64.max
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<rounds {
            guard let name = table.insert(reset(0, port: UInt16(5000 + round % 1000))),
              table.find(path(0, port: UInt16(5000 + round % 1000))) == name,
              table.remove(name) != nil
            else { return XCTFail("round \(round)") }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(table.count, others)
        result = Double(best) / Double(rounds)
      }
      return result
    }
    let few = cost(others: 16), many = cost(others: 1 << 16)
    print("join reset: \(few) ns among 16 others, \(many) ns among 65536")
    XCTAssertLessThanOrEqual(many, few * 4 + 500)
  }

  // MARK: The listener

  private final class Wire {
    var open = false
    var sent: [(path: TcpPath, bytes: [UInt8])] = []
  }
  private func joinSyn(_ index: Int) -> (TcpPath, [UInt8]) {
    let body = MpJoin(
      backup: false, addressId: 7, receiverToken: 0xdead_beef, senderNonce: 1, truncatedHmac: []
    )!.encode(role: .syn)
    let back = TcpPath(local: peer(index), remote: local, localPort: 4000, remotePort: 443, mtu: 1500)!
    return (path(index), back.encode(UInt32(100 + index), 0, 2, 4096, [30, UInt8(2 + body.count)] + body, []))
  }
  private func offer(
    _ listener: inout TcpListener, _ index: Int, bytes: [UInt8]? = nil, at now: UInt64, _ wire: Wire
  ) {
    let (out, syn) = joinSyn(index)
    let result = listener.input(
      tcpSegment(bytes ?? syn)!, path: out, interface: 7, epoch: 9, at: now, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { path, frame in
        guard wire.open else { return false }
        wire.sent.append((path, frame))
        return true
      })
    guard case .pending = result else { return XCTFail("peer \(index)") }
  }

  /// Rejections the transmit path refuses wait, in the order they were
  /// made and more than the first storage holds, until the path takes
  /// them, a segment of their tuple asks again, the peer resets, or they
  /// expire.
  func testTheListenerKeepsRejectionsItCouldNotSend() {
    var listener = TcpListener(
      serverEntitled: true, local: local, port: 443, interface: 7, epoch: 9, backlog: 64,
      receiveBytes: 4096,
      multipathJoin: (lookup: { _ in nil }, nonce: { 5 }, addressId: 3))!
    let wire = Wire()
    for index in 0..<40 { offer(&listener, index, at: 1, wire) }
    XCTAssertEqual(listener.pending, 40)
    XCTAssertEqual(wire.sent.count, 0)
    XCTAssertNotNil(listener.nextDeadline)

    // A segment of a waiting tuple has its rejection offered again.
    wire.open = true
    offer(&listener, 7, at: 2, wire)
    XCTAssertEqual(wire.sent.count, 1)
    XCTAssertEqual(wire.sent[0].path, path(7))
    XCTAssertEqual(listener.pending, 39)
    // The peer's reset retires one without an answer.
    let back = TcpPath(local: peer(9), remote: local, localPort: 4000, remotePort: 443, mtu: 1500)!
    offer(&listener, 9, bytes: back.encode(200, 0, 4, 0, [], []), at: 2, wire)
    XCTAssertEqual(wire.sent.count, 1)
    XCTAssertEqual(listener.pending, 38)

    // The pump sends the rest in the order they were made, each the reset
    // of its own SYN.
    wire.sent = []
    listener.pump(at: 3) { path, frame in
      guard wire.sent.count < 30 else { return false }
      wire.sent.append((path, frame))
      return true
    }
    let expected = (0..<40).filter { $0 != 7 && $0 != 9 }
    XCTAssertEqual(wire.sent.map(\.path), expected.prefix(30).map { path($0) })
    for (sent, index) in zip(wire.sent, expected) {
      guard let reset = tcpSegment(sent.bytes),
        let option = reset.options.multipath.first(where: { $0.subtype == 8 })
      else { return XCTFail("peer \(index)") }
      XCTAssertEqual(reset.flags & 0x14, 0x14)
      XCTAssertEqual(reset.ack, UInt32(100 + index) &+ 1)
      XCTAssertNotNil(MpTcpRst.decode(option.body))
    }
    XCTAssertEqual(listener.pending, 8)

    // What is still unsent long after it was made is given up.
    wire.sent = []
    listener.pump(at: 86_400_000_000_000) { path, frame in
      wire.sent.append((path, frame))
      return true
    }
    XCTAssertEqual(wire.sent.count, 0)
    XCTAssertEqual(listener.pending, 0)
    XCTAssertNil(listener.nextDeadline)
  }
}
