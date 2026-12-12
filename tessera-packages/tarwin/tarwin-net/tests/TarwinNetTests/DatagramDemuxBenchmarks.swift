import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// UDP input is a kernel fast path. Its candidate lookup must depend on the
/// destination family+port, not on how many unrelated endpoints exist.
final class DatagramDemuxBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private let local: [UInt8] = [192, 0, 2, 2]
  private let peer: [UInt8] = [192, 0, 2, 9]

  private func mailbox(koid: UInt64, port: UInt16, local: [UInt8]? = nil) -> UdpMailbox {
    var binding = UdpEndpoint(process: UInt64(koid + 100), family: .v4, port: port, limit: 1)
    binding.local = local ?? self.local
    return UdpMailbox(koid: koid, binding: binding, interface: 5, epoch: 1, packets: 1, bytes: 128)!
  }

  private func packet(to port: UInt16, destination: [UInt8]? = nil) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: peer, destination: destination ?? local,
      sourcePort: 5000, destinationPort: port, hops: 64, mtu: 1500)
    guard case .packet(let bytes) = udpOutput(route, [1, 2, 3]) else {
      XCTFail("UDP fixture did not encode")
      return []
    }
    return bytes
  }

  private func input(_ pump: NetPump, _ bytes: [UInt8]) -> DatagramAdmission {
    pump.inputDatagram(bytes, interface: 5, epoch: 1, at: 1) { _, _, _ in false }
  }

  func testInputCostDoesNotScanUnrelatedMailboxes() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox(koid: 1, port: 9))
    let bytes = packet(to: 9)
    XCTAssertEqual(input(pump, bytes), .denied)

    func populate(from start: Int, to end: Int) {
      for index in start..<end {
        pump.addMailbox(mailbox(koid: UInt64(index + 10), port: UInt16(20_000 + index)))
      }
    }
    var failures = 0
    func measure() -> UInt64 {
      let iterations = 20_000
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        if input(pump, bytes) != .denied { failures += 1 }
      }
      return Self.nanoseconds() - start
    }

    populate(from: 0, to: 128)
    let sparse = measure()
    populate(from: 128, to: 512)
    let dense = measure()
    XCTAssertEqual(failures, 0)
    let perInput = Double(dense) / 20_000
    print("UDP indexed demux: \(perInput) ns per input (sparse batch \(sparse), dense batch \(dense))")
    XCTAssertLessThanOrEqual(
      dense, sparse * 3,
      "UDP input grew from \(sparse) to \(dense) ns as unrelated mailboxes filled")
    XCTAssertLessThan(perInput, 200_000, "UDP input exceeded the constant-time bound")
  }

  func testIcmpErrorCostDoesNotScanUnrelatedMailboxes() {
    let pump = NetPump(capacity: 4)
    var wildcard = UdpEndpoint(process: 101, family: .v4, port: 4000, limit: 1)
    wildcard.local = [0, 0, 0, 0]
    pump.addMailbox(UdpMailbox(koid: 1, binding: wildcard, interface: 5, epoch: 1, packets: 1, bytes: 128)!)
    let error = IcmpError(
      family: .v4, kind: .portUnreachable, originalFamily: .v4, originalProtocol: 17,
      originalSource: local, originalDestination: peer, sourcePort: 4000, destinationPort: 5000)

    func populate(from start: Int, to end: Int) {
      for index in start..<end {
        pump.addMailbox(mailbox(koid: UInt64(index + 10), port: UInt16(20_000 + index)))
      }
    }
    var failures = 0
    func measure() -> UInt64 {
      let iterations = 20_000
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        if pump.inputIcmpError(error, at: 1) != .udpNotified { failures += 1 }
      }
      return Self.nanoseconds() - start
    }

    populate(from: 0, to: 128)
    let sparse = measure()
    populate(from: 128, to: 512)
    let dense = measure()
    XCTAssertEqual(failures, 0)
    let perInput = Double(dense) / 20_000
    print("UDP ICMP demux: \(perInput) ns per error (sparse batch \(sparse), dense batch \(dense))")
    XCTAssertLessThanOrEqual(
      dense, sparse * 3,
      "UDP ICMP error input grew from \(sparse) to \(dense) ns as unrelated mailboxes filled")
    XCTAssertLessThan(perInput, 200_000, "UDP ICMP error input exceeded the constant-time bound")
  }

  func testUnicastOverlapsKeepRegistrationOrder() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox(koid: 1, port: 9))
    var wildcard = UdpEndpoint(process: 200, family: .v4, port: 9, limit: 1)
    wildcard.local = [0, 0, 0, 0]
    pump.addMailbox(UdpMailbox(koid: 2, binding: wildcard, interface: 5, epoch: 1, packets: 1, bytes: 128)!)
    var permits: [UInt64] = []
    let result = pump.inputDatagram(packet(to: 9), interface: 5, epoch: 1, at: 1) { process, _, _ in
      permits.append(process)
      return false
    }
    XCTAssertEqual(result, .denied)
    XCTAssertEqual(permits, [101])  // first registration wins; the overlapping wildcard is not reached
  }

  func testMulticastReplicationReachesEverySamePortJoin() {
    let pump = NetPump(capacity: 4)
    let group: [UInt8] = [224, 0, 2, 77]
    for koid: UInt64 in 1...2 {
      var binding = UdpEndpoint(process: koid + 100, family: .v4, port: 9, limit: 1)
      binding.local = [0, 0, 0, 0]
      let box = UdpMailbox(koid: koid, binding: binding, interface: 5, epoch: 1, packets: 1, bytes: 128)!
      XCTAssertTrue(box.joinGroup(group))
      pump.addMailbox(box)
    }
    let result = pump.inputDatagram(packet(to: 9, destination: group), interface: 5, epoch: 1, at: 1) {
      _, _, _ in true
    }
    XCTAssertEqual(result, .queued)
    XCTAssertEqual(pump.mailbox(1)?.count, 1)
    XCTAssertEqual(pump.mailbox(2)?.count, 1)
  }

  func testReplacementAndRemovalRetireDemuxIndexEntries() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox(koid: 1, port: 100))
    pump.addMailbox(mailbox(koid: 2, port: 100))
    pump.addMailbox(mailbox(koid: 1, port: 100))
    var permits: [UInt64] = []
    _ = pump.inputDatagram(packet(to: 100), interface: 5, epoch: 1, at: 1) { process, _, _ in
      permits.append(process)
      return false
    }
    XCTAssertEqual(permits, [101])  // same-key replacement keeps the first registration position

    pump.addMailbox(mailbox(koid: 1, port: 101))
    XCTAssertEqual(input(pump, packet(to: 100)), .denied)  // koid 2 remains
    pump.removeMailbox(2)
    XCTAssertEqual(input(pump, packet(to: 100)), .ignored)
    XCTAssertEqual(input(pump, packet(to: 101)), .denied)
    pump.removeMailbox(1)
    XCTAssertEqual(input(pump, packet(to: 101)), .ignored)
  }

  func testIcmpErrorUsesOriginalFamilyAndWildcardLocalMatching() {
    let pump = NetPump(capacity: 4)
    var wildcard = UdpEndpoint(process: 200, family: .v4, port: 4000, limit: 1)
    wildcard.local = [0, 0, 0, 0]
    pump.addMailbox(UdpMailbox(koid: 1, binding: wildcard, interface: 5, epoch: 1, packets: 1, bytes: 128)!)
    var ipv6 = UdpEndpoint(process: 201, family: .v6, port: 4000, limit: 1)
    ipv6.local = Array(repeating: 0, count: 16)
    pump.addMailbox(UdpMailbox(koid: 2, binding: ipv6, interface: 5, epoch: 1, packets: 1, bytes: 128)!)
    let error = IcmpError(
      family: .v4, kind: .portUnreachable, originalFamily: .v4, originalProtocol: 17,
      originalSource: local, originalDestination: peer, sourcePort: 4000, destinationPort: 5000)
    XCTAssertEqual(pump.inputIcmpError(error, at: 1), .udpNotified)
    XCTAssertEqual(pump.mailbox(1)?.takeIcmpError(), .portUnreachable)
    XCTAssertNil(pump.mailbox(2)?.takeIcmpError())
  }

  func testDualStackInputCostDoesNotScanUnrelatedMailboxes() {
    let pump = NetPump(capacity: 4)
    var binding = UdpEndpoint(process: 101, family: .v6, port: 9, limit: 1)
    binding.local = Array(repeating: 0, count: 16)
    binding.dualStack = true
    pump.addMailbox(UdpMailbox(koid: 1, binding: binding, interface: 5, epoch: 1, packets: 1, bytes: 128)!)
    let bytes = packet(to: 9)
    XCTAssertEqual(input(pump, bytes), .denied)

    for index in 0..<512 {
      pump.addMailbox(mailbox(koid: UInt64(index + 10), port: UInt16(20_000 + index)))
    }
    var failures = 0
    let iterations = 20_000
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      if input(pump, bytes) != .denied { failures += 1 }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(failures, 0)
    print("UDP dual-stack demux: \(Double(elapsed) / Double(iterations)) ns per input")
    XCTAssertLessThan(Double(elapsed) / Double(iterations), 200_000)
  }

}
