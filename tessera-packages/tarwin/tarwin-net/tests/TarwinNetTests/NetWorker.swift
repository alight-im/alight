import XCTest

@testable import TarwinNet

final class NetWorkerTests: XCTestCase {
  /// Loopback pair: both ends local. The client connects from
  /// 127.0.0.1:9999 to the listener on 127.0.0.1:80.
  private let server: [UInt8] = [127, 0, 0, 1]

  private func makeWorker() -> NetWorker {
    NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
  }

  /// Loopback routing emulation: frames the pass published are reinjected —
  /// the loopback interface's transmit IS input reinjection (WORKER.md §4).
  private func route(_ worker: NetWorker) {
    for egress in worker.drainDriver() {
      XCTAssertTrue(worker.pump.publishLoopback(egress.bytes))
    }
  }

  private func pass(_ worker: NetWorker, at now: UInt64) {
    worker.runPass(at: now)
    route(worker)
  }

  func testLoopbackHandshakeAndDataThroughWorkerPasses() {
    let worker = makeWorker()
    // listener on 127.0.0.1:80
    _ = worker.pump.addListener(
      TcpListener(
        serverEntitled: true, local: server, port: 80, interface: 1, epoch: 1, backlog: 4,
        receiveBytes: 4096)!)
    // client connection 127.0.0.1:9999 -> 127.0.0.1:80
    let path = TcpPath(
      local: server, remote: server, localPort: 9999, remotePort: 80, mtu: 1500)!
    let client = worker.pump.add(
      TcpConnection(path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3)!)!
    worker.pump.connect(client, at: 0) { e in
      worker.pump.publishLoopback(e.bytes)
    }
    // drive passes: handshake frames ping-pong through loopback reinjection
    var accepted: UInt64?
    for tick: UInt64 in 1...12 {
      // intercept promotion: runPass uses accept:{_ in} internally, so watch
      // the connection table instead — count connections before/after.
      worker.runPass(at: tick)
      route(worker)
      if accepted == nil, worker.pump.state(of: client) == .established {
        accepted = client
      }
    }
    XCTAssertEqual(worker.pump.state(of: client), .established)
    // the promoted server-side connection exists in the table: exactly one
    // connection beyond the client (client + server-side = 2 total)
    // client writes; server side must become readable after passes
    let payload: [UInt8] = [1, 2, 3, 4, 5]
    _ = worker.pump.write(client, payload[...], at: 20) { e in
      worker.pump.publishLoopback(e.bytes)
    }
    for tick: UInt64 in 21...32 {
      worker.runPass(at: tick)
      route(worker)
    }
    // the server-side connection surfaced through the worker's accept queue
    var serverReadable = 0
    var serverId: UInt64?
    while let promoted = worker.nextPromotion() { serverId = promoted }
    guard let serverId else { return XCTFail("no promoted connection") }
    _ = worker.pump.withConnectionAccess(serverId) { c in
      c.read(upTo: 64) { slice in
        serverReadable += slice.count
        return true
      }
    }
    XCTAssertEqual(serverReadable, payload.count)
  }

  func testUnboundEndpointLifecycle() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 42))
    XCTAssertNotNil(worker.binding(of: 42))
    XCTAssertFalse(worker.createEndpoint(koid: 42))
    worker.destroyEndpoint(koid: 42)
    XCTAssertNil(worker.binding(of: 42))
  }

  func testOperationPolledUntilComplete() {
    let worker = makeWorker()
    var polls = 0
    worker.submit(NetWorker.Operation(poll: { _ in
      polls += 1
      return polls >= 3
    }))
    worker.runPass(at: 1)
    worker.runPass(at: 2)
    XCTAssertEqual(polls, 2)
    worker.runPass(at: 3)
    worker.runPass(at: 4)
    XCTAssertEqual(polls, 3)  // dropped after completion — no fourth poll
  }
}
