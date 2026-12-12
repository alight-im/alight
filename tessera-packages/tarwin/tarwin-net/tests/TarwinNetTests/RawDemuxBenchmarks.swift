import TarwinNetIPv6
import XCTest
@testable import TarwinNet

/// Raw endpoint input is a copy-tap pass in the network fast path. Its cost
/// must depend on the wildcard and exact tuple endpoints that can match
/// the packet, never on unrelated raw endpoints bound to other protocols or
/// local addresses.
final class RawDemuxBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  private func mailbox(
    _ koid: UInt64, _ proto: UInt8, local: [UInt8] = [0, 0, 0, 0]
  ) -> RawMailbox {
    guard let mailbox = RawMailbox(
      koid: koid, process: koid, kind: .raw, family: .v4,
      local: local, protocolNumber: proto, interface: 5, epoch: 9,
      packets: 1, bytes: 4096)
    else { fatalError("mailbox init") }
    return mailbox
  }

  func testInputCostDoesNotScanUnrelatedRawEndpoints() {
    let pump = NetPump(capacity: 4)
    // One exact endpoint makes candidate lookup and the policy probe real;
    // all other endpoints select different protocols and must not be visited.
    pump.addRawMailbox(mailbox(1, 99, local: [192, 0, 2, 2]))
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 99, hops: 64, mtu: 1500)
    guard case .packet(let packet) = rawOutput(route, [1, 2, 3, 4]) else {
      return XCTFail("raw output")
    }

    func populate(from start: UInt64, to end: UInt64) {
      for koid in start..<end {
        // Same protocol and interface, but a distinct unicast local: these
        // endpoints are unrelated to the input destination even though a
        // protocol-only index would visit and reject every one of them.
        let local: [UInt8] = [10, UInt8((koid >> 8) & 0xff), UInt8(koid & 0xff), 1]
        pump.addRawMailbox(mailbox(koid, 99, local: local))
      }
    }
    func measure() -> UInt64 {
      let iterations = 20_000
      let start = Self.nanoseconds()
      for tick in 0..<UInt64(iterations) {
        _ = pump.inputWire(
          packet, interface: 5, epoch: 9, mtu: 1500, at: tick + 1,
          permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
          accept: { _, _ in }, datagramPermit: { _, _, _ in false },
          publish: { _ in true })
      }
      return Self.nanoseconds() - start
    }

    populate(from: 2, to: 130)
    let sparse = measure()
    populate(from: 130, to: 514)
    let dense = measure()
    let perInput = dense / 20_000
    print(
      "raw-input sparse=\(sparse)ns dense=\(dense)ns per-input=\(perInput)ns"
    )
    XCTAssertLessThanOrEqual(
      dense, sparse * 3,
      "raw input grew from \(sparse) to \(dense) ns as unrelated endpoints filled")
    XCTAssertLessThan(perInput, 200_000, "raw input exceeded the constant-time bound")
  }
}
