import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// TCP input that misses the connection table must not scan every live
/// connection merely in case a later MP_CAPABLE SYN needs token-uniqueness
/// evidence. This benchmark keeps one nonmatching listener registered so the
/// listener path itself is exercised; with lazy token inventory, population
/// of unrelated connections does not enter the cost.
final class NetPumpBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func connection(port: UInt16) -> TcpConnection {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: port,
      mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 1)!
  }

  func testListenerRemovalPreservesRegistrationOrder() {
    let pump = NetPump(capacity: 4)
    func listener() -> TcpListener {
      TcpListener(
        serverEntitled: true, local: [192, 0, 2, 2], port: 0x8144, interface: 1, epoch: 1,
        backlog: 4, receiveBytes: 4096)!
    }
    let first = pump.addListener(listener())
    let second = pump.addListener(listener())
    guard let segment = tcpSegment(wire(70, [], flags: 2, ack: 0, window: 64)),
      let path = TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
        mtu: 1500)
    else { return XCTFail("segment fixture construction failed") }
    var published: [NetEgress] = []
    func offer() {
      _ = pump.inputListening(
        segment, path: path, interface: 1, epoch: 1, at: 0,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { false },
        accept: { _, _ in }, publish: { packet in
          published.append(packet)
          return true
        })
    }
    offer()
    XCTAssertEqual(published.first?.connection, first)
    pump.removeListener(first)
    offer()
    XCTAssertEqual(published.last?.connection, second)
  }

  /// A segment for no connection is offered to the listeners on its own
  /// destination port only: the listeners on other ports cost it nothing.
  func testListenerDemuxCostDoesNotGrowWithListenersOnOtherPorts() {
    let pump = NetPump(capacity: 4, listenerCapacity: 20_001)
    func listener(_ port: UInt16) -> TcpListener {
      TcpListener(
        serverEntitled: true, local: [192, 0, 2, 2], port: port, interface: 1, epoch: 1,
        backlog: 4, receiveBytes: 4096)!
    }
    let target = pump.addListener(listener(0x8144))
    guard let segment = tcpSegment(wire(70, [], flags: 2, ack: 0, window: 64)),
      let path = TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
        mtu: 1500)
    else { return XCTFail("segment fixture construction failed") }
    var failures = 0
    // The same SYN again is a retransmission to the half-open entry: the
    // listener takes it every time, and nothing is published (the reply is
    // refused), so every round does the same work.
    func measure() -> UInt64 {
      let start = Self.nanoseconds()
      for _ in 0..<5_000 {
        let taken = pump.inputListening(
          segment, path: path, interface: 1, epoch: 1, at: 0,
          permit: { _ in true }, initial: { (77, nil) }, canPromote: { false },
          accept: { _, _ in }, publish: { $0.connection != target })
        if !taken { failures += 1 }
      }
      return Self.nanoseconds() - start
    }
    _ = measure()
    let alone = measure()
    for index in 0..<20_000 { _ = pump.addListener(listener(UInt16(1 + index))) }
    let crowded = measure()
    XCTAssertEqual(failures, 0)
    print("listener demux: \(alone / 5_000) ns per segment alone, \(crowded / 5_000) ns among 20000 listeners")
    XCTAssertLessThanOrEqual(
      crowded, alone * 4 + 5_000_000,
      "listener demux grew from \(alone) to \(crowded) ns as other ports gained listeners")
  }

  func testListenerMissCostDoesNotScanLiveConnections() {
    let capacity = 512
    let pump = NetPump(capacity: capacity)
    var failures = 0

    func populate(from startIndex: Int, to endIndex: Int) {
      for index in startIndex..<endIndex {
        if pump.add(connection(port: UInt16(20_000 + index))) == nil { failures += 1 }
      }
    }

    guard
      let listener = TcpListener(
        serverEntitled: true, local: [192, 0, 2, 2], port: 999, interface: 1, epoch: 1,
        backlog: 4, receiveBytes: 4096)
    else { return XCTFail("listener construction failed") }
    _ = pump.addListener(listener)

    guard let segment = tcpSegment(wire(70, [], flags: 2, ack: 0, window: 64)),
      let path = TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
        mtu: 1500)
    else { return XCTFail("segment fixture construction failed") }

    let iterations = 20_000
    func measure() -> UInt64 {
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        if pump.inputListening(
          segment, path: path, interface: 1, epoch: 1, at: 0,
          permit: { _ in true }, initial: { (1, nil) }, canPromote: { false },
          accept: { _, _ in failures += 1 }, publish: { _ in false })
        { failures += 1 }
      }
      return Self.nanoseconds() - start
    }

    populate(from: 0, to: 128)
    let sparse = measure()
    populate(from: 128, to: 512)
    let dense = measure()
    XCTAssertEqual(failures, 0)
    let perInput = Double(dense) / Double(iterations)
    print(
      "listener-miss input: \(perInput) ns per input "
        + "(sparse batch \(sparse), dense batch \(dense))")
    XCTAssertLessThanOrEqual(
      dense, sparse * 3,
      "listener-miss input grew from \(sparse) to \(dense) ns as unrelated connections filled")
    XCTAssertLessThan(perInput, 200_000, "listener-miss input exceeded the constant-time bound")
  }

  /// Loopback reinjection drains in arrival order. Its fixed-memory queue
  /// mechanics must cost the frames drained, not the square of a burst: a
  /// service burst is already bounded by transport backpressure and must not
  /// amplify it here. The pump memory is sized explicitly for the burst.
  func testLoopbackDrainCostScalesWithFramesDrained() {
    let pump = NetPump(
      capacity: 4, loopbackPackets: 16_384, loopbackBytes: 16_384 * 20)
    let frame = [UInt8](repeating: 0, count: 20)
    func measure(_ frames: Int) -> UInt64 {
      var best = UInt64.max
      for _ in 0..<5 {
        for _ in 0..<frames { XCTAssertTrue(pump.publishLoopback(frame)) }
        let start = Self.nanoseconds()
        _ = pump.drainLoopback(
          interface: 0, epoch: 1, mtu: 1500, at: 0,
          permit: { _ in true }, initial: { (1, nil) }, canPromote: { true },
          accept: { _, _ in }, datagramPermit: { _, _, _ in true },
          publish: { _ in true }, inputFilter: { _ in false })
        best = min(best, Self.nanoseconds() - start)
        XCTAssertFalse(pump.loopbackPending)
      }
      return best
    }
    let sparse = measure(1_024)
    let dense = measure(16_384)
    print("loopback drain: sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 24 + 250_000,
      "loopback drain grew from \(sparse) to \(dense) ns for sixteen times the frames")
  }

  /// The packet-view drain `runPass` uses must scale the same way: reinjection
  /// cost is the frames drained, never the square of a burst. The input chain
  /// consumes each frame where the fixed ring holds it, so the drain performs
  /// no per-frame array rendering of its own.
  func testPacketViewLoopbackDrainCostScalesWithFramesDrained() {
    let pump = NetPump(
      capacity: 4, loopbackPackets: 16_384, loopbackBytes: 16_384 * 20)
    let frame = [UInt8](repeating: 0, count: 20)
    func measure(_ frames: Int) -> UInt64 {
      var best = UInt64.max
      for _ in 0..<5 {
        for _ in 0..<frames { XCTAssertTrue(pump.publishLoopback(frame)) }
        let start = Self.nanoseconds()
        _ = pump.drainLoopbackPacketViews(
          interface: 0, epoch: 1, mtu: 1500, at: 0,
          permit: { _ in true }, initial: { (1, nil) }, canPromote: { true },
          accept: { _, _ in }, datagramPermit: { _, _, _ in true },
          publish: { _ in true }, inputFilter: { _ in false })
        best = min(best, Self.nanoseconds() - start)
        XCTAssertFalse(pump.loopbackPending)
      }
      return best
    }
    let sparse = measure(1_024)
    let dense = measure(16_384)
    print("packet-view loopback drain: sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 24 + 250_000,
      "packet-view loopback drain grew from \(sparse) to \(dense) ns for sixteen times the frames")
  }
}
