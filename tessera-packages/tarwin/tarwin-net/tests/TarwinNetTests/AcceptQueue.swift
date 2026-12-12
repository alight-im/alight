import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The accept queue (WORKER.md §3): streams whose handshake completed and
/// that no accept has taken yet.
final class AcceptQueueTests: XCTestCase {
  func testEachListenerDrainsItsOwnStreamsInArrivalOrder() {
    var queue = AcceptQueue()
    queue.append(connection: 10, listener: 1)
    queue.append(connection: 20, listener: 2)
    queue.append(connection: 11, listener: 1)
    queue.append(connection: 21, listener: 2)
    XCTAssertEqual(queue.take(listener: 2), 20)
    XCTAssertEqual(queue.take(listener: 1), 10)
    XCTAssertEqual(queue.take(listener: 2), 21)
    XCTAssertNil(queue.take(listener: 2))
    XCTAssertEqual(queue.take(listener: 1), 11)
    XCTAssertEqual(queue.count, 0)
  }

  func testGlobalTakeFollowsArrivalAcrossListeners() {
    var queue = AcceptQueue()
    queue.append(connection: 10, listener: 1)
    queue.append(connection: 20, listener: 2)
    queue.append(connection: 11, listener: 1)
    XCTAssertEqual(queue.take(listener: 1), 10)
    XCTAssertEqual(queue.take()?.connection, 20)
    XCTAssertEqual(queue.take()?.connection, 11)
    XCTAssertNil(queue.take())
  }

  func testRemovingOneStreamKeepsTheOthersInOrder() {
    var queue = AcceptQueue()
    for connection in UInt64(1)...5 { queue.append(connection: connection, listener: 7) }
    XCTAssertTrue(queue.remove(connection: 3))
    XCTAssertFalse(queue.remove(connection: 3))
    XCTAssertNil(queue.listener(of: 3))
    XCTAssertEqual(queue.listener(of: 4), 7)
    XCTAssertEqual(queue.ordered.map(\.connection), [1, 2, 4, 5])
    XCTAssertEqual(queue.count(listener: 7), queue.count)
  }

  func testTakingAllOfOneListenerLeavesTheOthers() {
    var queue = AcceptQueue()
    queue.append(connection: 1, listener: 1)
    queue.append(connection: 2, listener: 2)
    queue.append(connection: 3, listener: 1)
    queue.append(connection: 4, listener: 2)
    XCTAssertEqual(queue.takeAll(listener: 1), [1, 3])
    XCTAssertEqual(queue.count(listener: 1), 0)
    XCTAssertEqual(queue.ordered.map(\.connection), [2, 4])
    XCTAssertEqual(queue.takeAll(listener: 1), [])
  }

  /// Agreement with the plain array the queue replaces, over a mixed
  /// sequence of arrivals, accepts, removals and listener closes.
  func testAgreesWithAnOrderedArrayModel() {
    var queue = AcceptQueue()
    var model: [(connection: UInt64, listener: UInt64)] = []
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func draw() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
    var next: UInt64 = 1
    for _ in 0..<4000 {
      let listener = draw() % 5
      switch draw() % 8 {
      case 0...3:
        queue.append(connection: next, listener: listener)
        model.append((connection: next, listener: listener))
        next += 1
      case 4, 5:
        let index = model.firstIndex(where: { $0.listener == listener })
        XCTAssertEqual(queue.take(listener: listener), index.map { model[$0].connection })
        if let index { model.remove(at: index) }
      case 6:
        guard !model.isEmpty else { continue }
        let victim = model[Int(draw() % UInt64(model.count))].connection
        XCTAssertTrue(queue.remove(connection: victim))
        model.removeAll(where: { $0.connection == victim })
      default:
        if draw() % 16 == 0 {
          XCTAssertEqual(
            queue.takeAll(listener: listener),
            model.filter { $0.listener == listener }.map(\.connection))
          model.removeAll(where: { $0.listener == listener })
        } else {
          XCTAssertEqual(queue.take()?.connection, model.first?.connection)
          if !model.isEmpty { model.removeFirst() }
        }
      }
      XCTAssertEqual(queue.count, model.count)
    }
    XCTAssertEqual(queue.ordered.map(\.connection), model.map(\.connection))
    XCTAssertEqual(queue.ordered.map(\.listener), model.map(\.listener))
  }

  func testAFixedQueueRefusesBeyondCapacityWithoutLosingOrder() {
    var queue = AcceptQueue(capacity: 2, grows: false)
    XCTAssertTrue(queue.append(connection: 10, listener: 1))
    XCTAssertTrue(queue.append(connection: 20, listener: 2))
    XCTAssertFalse(queue.append(connection: 30, listener: 1))
    XCTAssertEqual(queue.ordered.map(\.connection), [10, 20])
    XCTAssertEqual(queue.take(listener: 1), 10)
    XCTAssertTrue(queue.append(connection: 30, listener: 1))
    XCTAssertEqual(queue.ordered.map(\.connection), [20, 30])
  }
}

/// The worker's use of the queue: bounded per listener, emptied when the
/// listener goes away.
final class NetWorkerAcceptQueueTests: XCTestCase {
  private let server: [UInt8] = [127, 0, 0, 1]

  private func path(_ clientPort: UInt16, to port: UInt16 = 80) -> TcpPath {
    TcpPath(local: server, remote: server, localPort: clientPort, remotePort: port, mtu: 1500)!
  }

  /// SYN, then the ACK of whatever SYN/ACK came back. Returns the SYN/ACK.
  @discardableResult
  private func handshake(
    _ worker: NetWorker, clientPort: UInt16, to port: UInt16 = 80, at now: UInt64
  ) -> TcpSegment? {
    let path = path(clientPort, to: port)
    worker.deliver(path.encode(500, 0, 2, 4096, [], []))
    worker.runPass(at: now)
    guard let synAck = worker.drainDriver().compactMap({ tcpSegment($0.bytes) }).first
    else { return nil }
    worker.deliver(path.encode(501, synAck.sequence &+ 1, 16, 4096, [], []))
    worker.runPass(at: now + 1)
    _ = worker.drainDriver()
    return synAck
  }

  private func listening(backlog: UInt32 = 4, port: UInt16 = 80, koid: UInt64 = 1, _ worker: NetWorker)
    -> UInt64?
  {
    XCTAssertTrue(worker.createEndpoint(koid: koid))
    XCTAssertNil(
      worker.listenEndpoint(
        koid, local: server, port: port, backlog: Int(backlog), receiveBytes: 4096,
        entitlements: NetWorker.networkServer))
    guard case .listener(let id)? = worker.binding(of: koid) else { return nil }
    return id
  }

  func testStreamsBeyondTheBacklogWaitUntilAnAcceptMakesRoom() {
    let worker = NetWorker(capacity: 64, interface: 1, epoch: 1, entropy: { (77, nil) })
    let backlog = 2
    guard let listener = listening(backlog: UInt32(backlog), worker) else {
      return XCTFail("not listening")
    }
    // More clients than the listener agreed to hold complete their side.
    var answers: [TcpSegment?] = []
    for client in 0...backlog {
      answers.append(
        handshake(worker, clientPort: 0x9000 + UInt16(client), at: UInt64(client) * 2 + 1))
    }
    XCTAssertEqual(worker.pendingPromotions(forListener: listener), backlog)
    XCTAssertEqual(
      worker.pump.connectionCount, backlog, "an unqueued handshake holds no connection")

    // An accept makes room; the waiting client's repeated ACK is then
    // promoted — its handshake was held, not refused.
    XCTAssertNotNil(worker.takePromotion(forListener: listener))
    XCTAssertEqual(worker.pendingPromotions(forListener: listener), backlog - 1)
    guard let held = answers[backlog] else { return XCTFail("the held client got no SYN/ACK") }
    worker.deliver(
      path(0x9000 + UInt16(backlog)).encode(501, held.sequence &+ 1, 16, 4096, [], []))
    worker.runPass(at: 100)
    XCTAssertEqual(worker.pendingPromotions(forListener: listener), backlog)
    XCTAssertEqual(worker.pump.connectionCount, backlog + 1)
  }

  func testOneListenersFullQueueDoesNotHoldBackAnother() {
    let worker = NetWorker(capacity: 64, interface: 1, epoch: 1, entropy: { (77, nil) })
    guard let busy = listening(backlog: 1, port: 80, koid: 1, worker),
      let idle = listening(backlog: 1, port: 443, koid: 2, worker)
    else { return XCTFail("not listening") }
    handshake(worker, clientPort: 0x9000, to: 80, at: 1)
    handshake(worker, clientPort: 0x9001, to: 80, at: 3)
    XCTAssertEqual(worker.pendingPromotions(forListener: busy), 1)
    handshake(worker, clientPort: 0x9002, to: 443, at: 5)
    XCTAssertEqual(worker.pendingPromotions(forListener: idle), 1)
  }

  func testClosingAListenerResetsTheStreamsNobodyAccepted() {
    let worker = NetWorker(capacity: 64, interface: 1, epoch: 1, entropy: { (77, nil) })
    guard let listener = listening(worker), let other = listening(port: 443, koid: 2, worker)
    else { return XCTFail("not listening") }
    handshake(worker, clientPort: 0x9000, at: 1)
    handshake(worker, clientPort: 0x9001, at: 3)
    handshake(worker, clientPort: 0x9002, to: 443, at: 5)
    // One stream is accepted before the close and must survive it.
    guard let accepted = worker.takePromotion(forListener: listener) else {
      return XCTFail("nothing to accept")
    }
    let before = worker.pump.connectionCount

    worker.destroyEndpoint(koid: 1)
    worker.runPass(at: 10)
    let resets = worker.drainDriver().compactMap { tcpSegment($0.bytes) }
      .filter { $0.flags & 4 != 0 }
    XCTAssertEqual(resets.count, 1, "the unaccepted stream's peer is told")
    XCTAssertEqual(resets.first?.destinationPort, 0x9001)
    XCTAssertEqual(worker.pump.connectionCount, before - 1)
    XCTAssertEqual(worker.pump.state(of: accepted), .established)
    XCTAssertEqual(worker.pendingPromotions(forListener: listener), 0)
    // The other listener's waiting stream is untouched.
    XCTAssertEqual(worker.pendingPromotions(forListener: other), 1)
    XCTAssertNotNil(worker.takePromotion(forListener: other))
  }
}

/// Accept cost must not depend on how many streams wait on other
/// listeners: the queue is indexed by listener, never scanned.
final class AcceptQueueBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testAcceptCostDoesNotGrowWithOtherListenersWaitingStreams() {
    func measure(strangers: UInt64) -> UInt64 {
      var queue = AcceptQueue()
      var next: UInt64 = 1
      // Streams of other listeners arrive first, so a scan for listener 0
      // would walk past every one of them.
      for index in 0..<strangers {
        queue.append(connection: next, listener: 1 + index % 1024)
        next += 1
      }
      let rounds = 200_000
      var best = UInt64.max
      for _ in 0..<5 {
        let start = Self.nanoseconds()
        for _ in 0..<rounds {
          queue.append(connection: next, listener: 0)
          next += 1
          _ = queue.count(listener: 0)
          _ = queue.take(listener: 0)
        }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertEqual(queue.count, Int(strangers))
      return best
    }
    let sparse = measure(strangers: 1_000)
    let dense = measure(strangers: 1_000_000)
    print(
      "accept-queue sparse=\(sparse)ns dense=\(dense)ns per-accept=\(dense / 200_000)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 4,
      "accept grew from \(sparse) to \(dense) ns as other listeners' queues filled")
  }

  func testClosingAListenerCostsItsOwnStreamsOnly() {
    func measure(strangers: UInt64) -> UInt64 {
      var queue = AcceptQueue()
      var next: UInt64 = 1
      for index in 0..<strangers {
        queue.append(connection: next, listener: 1 + index % 1024)
        next += 1
      }
      var best = UInt64.max
      for _ in 0..<5 {
        for _ in 0..<1000 {
          queue.append(connection: next, listener: 0)
          next += 1
        }
        let start = Self.nanoseconds()
        let taken = queue.takeAll(listener: 0)
        best = min(best, Self.nanoseconds() - start)
        XCTAssertEqual(taken.count, 1000)
      }
      return best
    }
    let sparse = measure(strangers: 1_000)
    let dense = measure(strangers: 1_000_000)
    print("accept-queue close sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 6 + 200_000,
      "listener close grew from \(sparse) to \(dense) ns with other listeners' streams")
  }
}
