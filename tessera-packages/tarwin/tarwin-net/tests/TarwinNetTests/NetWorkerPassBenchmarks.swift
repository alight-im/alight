import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A worker pass is the network task's hot loop. Its cost must not grow
/// because unrelated endpoint objects exist.
final class NetWorkerPassBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testPassCostDoesNotScanUnrelatedEndpoints() {
    let worker = NetWorker(capacity: 4, interface: 5, epoch: 1, entropy: { (0x1234_5678, nil) })
    // Readiness rendering is the dangerous edge: without event invalidation
    // every pass would have to walk the endpoint table just in case input or
    // a timer changed one object's bits.
    worker.signalSink = { _, _ in }
    XCTAssertTrue(worker.createEndpoint(koid: 1))

    func populate(from start: UInt64, to end: UInt64) {
      for koid in start..<end { XCTAssertTrue(worker.createEndpoint(koid: koid)) }
    }
    func measure() -> UInt64 {
      let iterations = 20_000
      let start = Self.nanoseconds()
      for tick in 0..<UInt64(iterations) { worker.runPass(at: tick + 1) }
      return Self.nanoseconds() - start
    }

    populate(from: 2, to: 130)
    let sparse = measure()
    populate(from: 130, to: 514)
    let dense = measure()
    let perPass = Double(dense) / 20_000
    print("worker pass with indexed adoption: \(perPass) ns per pass (sparse batch \(sparse), dense batch \(dense))")
    XCTAssertLessThanOrEqual(
      dense, sparse * 3,
      "worker pass grew from \(sparse) to \(dense) ns as unrelated endpoints filled")
    XCTAssertLessThan(perPass, 200_000, "worker pass exceeded the constant-time bound")
  }

  func testStreamReverseIndexIsAccountedInEndpointRecordBytes() {
    let plain = NetWorker.endpointRecordBytes(readShut: false, linger: false, stream: false)
    let stream = NetWorker.endpointRecordBytes(readShut: false, linger: false, stream: true)
    XCTAssertEqual(stream - plain, UInt64(MemoryLayout<UInt64>.stride * 2))

    let server: [UInt8] = [127, 0, 0, 1]
    let worker = NetWorker(
      capacity: 4, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) }, loopback: true)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: server, prefixLength: 8)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    guard case .success = worker.connectEndpoint(
      1, remote: server, remotePort: 80, localPort: 9999, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 0)
    else { return XCTFail("connect refused") }
    var audited: UInt64?
    worker.forEachEndpointRecord { koid, bytes in
      if koid == 1 { audited = bytes }
    }
    XCTAssertEqual(audited, stream)
  }

  /// Plain TCP must not pay for or consume MPTCP key material. The wire
  /// behavior was already fallback; drawing a key was pure side effect.
  func testPlainSynDoesNotDrawMultipathKeys() {
    let server: [UInt8] = [127, 0, 0, 1]
    let client: [UInt8] = [127, 0, 0, 2]
    var draws = 0
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(worker.listenEndpoint(
      1, local: server, port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: NetWorker.networkServer,
      multipathKeys: {
        draws += 1
        return 77
      }))
    let path = TcpPath(
      local: client, remote: server, localPort: 5000, remotePort: 80, mtu: 1500)!
    XCTAssertTrue(worker.deliver(path.encode(100, 0, 2, 4096, [], [])))
    worker.runPass(at: 1)
    XCTAssertFalse(worker.drainDriver().isEmpty, "plain SYN received no SYN/ACK")
    XCTAssertEqual(draws, 0)
  }

  /// Do not query `streamSession` here: that compatibility surface still
  /// performs a lazy adoption check. The pass itself must rebind exactly the
  /// adopted connection reported by the pump.
  func testAutomaticSessionAdoptionIsPumpEventDriven() {
    let server: [UInt8] = [127, 0, 0, 1]
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) }, loopback: true)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: server, prefixLength: 8)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(worker.listenEndpoint(
      1, local: server, port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: NetWorker.networkServer, multipathKeys: { 77 }))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard case .success = worker.connectEndpoint(
      2, remote: server, remotePort: 80, localPort: 9999, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 0)
    else { return XCTFail("connect refused") }

    worker.runPass(at: 1)
    guard case .stream(_, let session)? = worker.binding(of: 2) else {
      return XCTFail("client endpoint is not a stream")
    }
    XCTAssertNotNil(session, "pass did not apply the pump's adoption notification")
  }
}
