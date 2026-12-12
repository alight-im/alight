import TarwinNetIPv6
import XCTest
@testable import TarwinNet

final class RawEndpointTests: XCTestCase {
  func testRawOutputBuildsChecksummedV4Packet() {
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 99, hops: 64, mtu: 1500)
    guard case .packet(let packet) = rawOutput(route, [1, 2, 3]) else {
      return XCTFail("raw output rejected valid packet")
    }
    XCTAssertEqual(packet.count, 23)
    XCTAssertEqual(packet[0], 0x45)
    XCTAssertEqual(packet[9], 99)
    XCTAssertEqual(Array(packet[12..<16]), [192, 0, 2, 1])
    XCTAssertEqual(Array(packet[16..<20]), [192, 0, 2, 2])
    XCTAssertEqual(Array(packet[20...]), [1, 2, 3])
    XCTAssertEqual(sumBytes(packet, 0, 20, 0), 0xffff)
  }

  func testIcmpOutputOwnsChecksumAndRawViewParsesIt() {
    let route = RawRoute(
      family: .v4, source: [127, 0, 0, 1], destination: [127, 0, 0, 1],
      transportProtocol: 1, hops: 64, mtu: 1500)
    // Type 8 echo request, code 0, checksum bytes deliberately garbage:
    // they are kernel-owned at this endpoint layer.
    guard case .packet(let packet) = icmpOutput(route, [8, 0, 0xaa, 0xbb, 0, 1, 0, 2]) else {
      return XCTFail("icmp output rejected valid message")
    }
    guard let view = ipPayloadView(packet) else { return XCTFail("raw packet did not parse") }
    XCTAssertEqual(view.transportProtocol, 1)
    XCTAssertEqual(view.header, 20)
    XCTAssertEqual(view.end, packet.count)
    let message = packet[view.header..<view.end]
    XCTAssertTrue(icmpChecksumValid(message, v6: false, source: view.source, destination: view.destination))
    XCTAssertEqual(Array(message.prefix(2)), [8, 0])
  }

  func testRawMailboxBudgetAndReceiveCounters() {
    guard let mailbox = RawMailbox(
      koid: 1, process: 2, kind: .raw, family: .v4, local: [127, 0, 0, 1],
      protocolNumber: 99, interface: 1, epoch: 1, packets: 1, bytes: 3)
    else { return XCTFail("mailbox init") }
    XCTAssertTrue(mailbox.enqueue([1, 2, 3], source: [127, 0, 0, 1], sourcePort: 99, at: 10))
    XCTAssertFalse(mailbox.enqueue([4], source: [127, 0, 0, 1], sourcePort: 99, at: 11))
    XCTAssertEqual(mailbox.count, 1)
    XCTAssertEqual(mailbox.bytesQueued, 3)
    mailbox.dequeue(deliveredBytes: 2)
    XCTAssertEqual(mailbox.bytesReceived, 2)
    XCTAssertEqual(mailbox.count, 0)
    XCTAssertEqual(mailbox.bytesQueued, 0)
  }

  func testRawMailboxBudgetMovesInsideFixedMemory() {
    guard let mailbox = RawMailbox(
      koid: 1, process: 2, kind: .raw, family: .v4, local: [127, 0, 0, 1],
      protocolNumber: 99, interface: 1, epoch: 1, packets: 2, bytes: 4)
    else { return XCTFail("mailbox init") }
    XCTAssertTrue(mailbox.setReceiveBufferBytes(2))
    XCTAssertFalse(mailbox.enqueue([1, 2, 3], source: [127, 0, 0, 1], sourcePort: 99, at: 10))
    XCTAssertTrue(mailbox.enqueue([1, 2], source: [127, 0, 0, 1], sourcePort: 99, at: 11))
    XCTAssertTrue(mailbox.setReceiveBufferBytes(4))
    mailbox.dequeue(deliveredBytes: 2)
    XCTAssertTrue(mailbox.enqueue([3, 4, 5, 6], source: [127, 0, 0, 1], sourcePort: 99, at: 12))
    XCTAssertFalse(mailbox.setReceiveBufferBytes(5))
    XCTAssertFalse(mailbox.enqueue([7], source: [127, 0, 0, 1], sourcePort: 99, at: 13))
    XCTAssertEqual(mailbox.bytesQueued, 4)
  }

  func testRawPreBindBufferSizesFixedMemoryBeforeBinding() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (7, nil) })
    XCTAssertTrue(worker.createEndpoint(koid: 30, family: 0, proto: 2))
    XCTAssertTrue(worker.setRawReceiveBuffer(30, bytes: 8))
    XCTAssertNil(
      worker.bindRawEndpoint(
        30, process: 30, local: [0, 0, 0, 0], port: 17, packets: 2, bytes: 4,
        entitlements: NetWorker.networkRaw))
    guard let mailbox = worker.rawMailbox(30) else { return XCTFail("raw mailbox missing") }
    XCTAssertTrue(mailbox.enqueue([1, 2, 3, 4, 5], source: [127, 0, 0, 1], sourcePort: 17, at: 1))
    XCTAssertFalse(worker.setRawReceiveBuffer(30, bytes: 9))
    XCTAssertEqual(worker.rawReceiveBuffer(30), 8)
  }

  func testRawEndpointDestructionLeavesTransportPortOwnershipUntouched() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (7, nil) })
    XCTAssertTrue(worker.createEndpoint(koid: 30, family: 0, proto: 2))
    XCTAssertNil(
      worker.bindRawEndpoint(
        30, process: 30, local: [192, 0, 2, 2], port: 17, packets: 2, bytes: 128,
        entitlements: NetWorker.networkRaw))
    XCTAssertTrue(worker.createEndpoint(koid: 31, family: 0, proto: 1))
    XCTAssertNil(
      worker.bindEndpoint(
        31, local: [192, 0, 2, 2], port: 17, entitlements: NetWorker.networkServer))

    worker.destroyEndpoint(koid: 30)
    XCTAssertTrue(worker.createEndpoint(koid: 32, family: 0, proto: 1))
    XCTAssertEqual(
      worker.bindEndpoint(
        32, local: [192, 0, 2, 2], port: 17, entitlements: NetWorker.networkServer),
      .addressInUse)
  }

  func testRevokedRawEndpointDestructionStillLeavesTransportOwnershipUntouched() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (7, nil) })
    XCTAssertTrue(worker.createEndpoint(koid: 30, family: 0, proto: 2))
    XCTAssertNil(
      worker.bindRawEndpoint(
        30, process: 30, local: [192, 0, 2, 2], port: 17, packets: 2, bytes: 128,
        entitlements: NetWorker.networkRaw))
    XCTAssertTrue(worker.createEndpoint(koid: 31, family: 0, proto: 1))
    XCTAssertNil(
      worker.bindEndpoint(
        31, local: [192, 0, 2, 2], port: 17, entitlements: NetWorker.networkServer))

    worker.revokeEndpoint(30)
    worker.destroyEndpoint(koid: 30)
    XCTAssertTrue(worker.createEndpoint(koid: 32, family: 0, proto: 1))
    XCTAssertEqual(
      worker.bindEndpoint(
        32, local: [192, 0, 2, 2], port: 17, entitlements: NetWorker.networkServer),
      .addressInUse)
  }

  func testRawIcmpTapKeepsWireChecksumWhileIcmpEndpointOwnsIt() {
    let pump = NetPump(capacity: 4)
    guard
      let raw = RawMailbox(
        koid: 11, process: 21, kind: .raw, family: .v4, local: [192, 0, 2, 2],
        protocolNumber: 1, interface: 5, epoch: 9, packets: 8, bytes: 4096),
      let icmp = RawMailbox(
        koid: 12, process: 22, kind: .icmp, family: .v4, local: [192, 0, 2, 2],
        protocolNumber: 0, interface: 5, epoch: 9, packets: 8, bytes: 4096)
    else { return XCTFail("mailbox init") }
    pump.addRawMailbox(raw)
    pump.addRawMailbox(icmp)
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 1, hops: 64, mtu: 1500)
    guard case .packet(let valid) = icmpOutput(route, [8, 0, 0, 0, 0, 1, 0, 2])
    else { return XCTFail("icmp output") }
    func input(_ packet: [UInt8], at now: UInt64) {
      _ = pump.inputWire(
        packet, interface: 5, epoch: 9, mtu: 1500, at: now,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { _, _ in }, datagramPermit: { _, _, _ in true }, publish: { _ in true })
    }
    input(valid, at: 10)
    XCTAssertEqual(raw.count, 1)
    XCTAssertEqual(icmp.count, 1)
    let wireMessage = Array(valid[20...])
    XCTAssertEqual(raw.message(at: 0).bytes, wireMessage)
    XCTAssertNotEqual(Array(wireMessage[2..<4]), [0, 0])
    XCTAssertEqual(Array(icmp.message(at: 0).bytes[2..<4]), [0, 0])

    var invalid = valid
    invalid[22] ^= 0xff
    input(invalid, at: 11)
    XCTAssertEqual(raw.count, 2, "raw transport payloads are wire-exact even when ICMP rejects them")
    XCTAssertEqual(icmp.count, 1, "ICMP endpoints receive only checksum-valid messages")
    XCTAssertEqual(raw.message(at: 1).bytes, Array(invalid[20...]))
  }

  func testIcmpV6ChecksumUsesPseudoHeader() {
    let source: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]
    let destination: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [2]
    let route = RawRoute(
      family: .v6, source: source, destination: destination,
      transportProtocol: 58, hops: 64, mtu: 1500)
    let message: [UInt8] = [128, 0, 0, 0, 0x12, 0x34, 0, 1, 9, 8, 7]
    guard case .packet(let packet) = icmpOutput(route, message) else {
      return XCTFail("icmp v6 output rejected valid message")
    }
    guard let view = ipPayloadView(packet) else { return XCTFail("v6 packet did not parse") }
    XCTAssertEqual(view.family, .v6)
    XCTAssertEqual(view.transportProtocol, 58)
    XCTAssertEqual(packet.count, 40 + message.count)
    XCTAssertTrue(
      icmpChecksumValid(
        packet[view.header..<view.end], v6: true,
        source: view.source, destination: view.destination))
  }
  func testRawViewSkipsIpv6ExtensionHeaders() {
    let source: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]
    let destination: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [2]
    let route = RawRoute(
      family: .v6, source: source, destination: destination,
      transportProtocol: 58, hops: 64, mtu: 1500)
    let message: [UInt8] = [128, 0, 0, 0, 0x12, 0x34, 0, 1]
    guard case .packet(let base) = icmpOutput(route, message) else {
      return XCTFail("icmp v6 output rejected valid message")
    }
    // Insert an eight-byte Destination Options header containing only Pad1
    // bytes. The transport payload and its pseudo-header checksum remain
    // unchanged, while the payload length grows by the extension.
    var packet = base
    packet[6] = 60
    let payloadLength = Int(word(packet, 4)) + 8
    packet[4] = UInt8(payloadLength >> 8)
    packet[5] = UInt8(payloadLength & 0xff)
    packet.insert(contentsOf: [58, 0, 0, 0, 0, 0, 0, 0], at: 40)
    guard let view = ipPayloadView(packet) else {
      return XCTFail("extension chain did not expose the transport payload")
    }
    XCTAssertEqual(view.transportProtocol, 58)
    XCTAssertEqual(view.header, 48)
    XCTAssertEqual(Array(packet[view.header..<view.end]), Array(base[40...]))
  }

  func testFixedWireRawTapReadsTheCallerMemory() {
    let pump = NetPump(capacity: 4)
    guard let raw = RawMailbox(
      koid: 11, process: 21, kind: .raw, family: .v4, local: [192, 0, 2, 2],
      protocolNumber: 99, interface: 5, epoch: 9, packets: 2, bytes: 4096)
    else { return XCTFail("mailbox init") }
    pump.addRawMailbox(raw)
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 99, hops: 64, mtu: 1500)
    guard case .packet(let packet) = rawOutput(route, [1, 2, 3]) else {
      return XCTFail("raw output rejected valid packet")
    }
    var permitCount = 0
    var filterCount = 0
    let result = packet.withPacketBytes { wire in
      pump.inputWire(
        wire, interface: 5, epoch: 9, mtu: 1500, at: 10,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { _, _ in },
        datagramPermit: { process, interface, view in
          XCTAssertEqual(process, 21)
          XCTAssertEqual(interface, 5)
          XCTAssertEqual(view.base.baseAddress, wire.base.baseAddress)
          permitCount += 1
          return true
        },
        publish: { _ in true },
        endpointFilter: { delivery, view in
          XCTAssertEqual(delivery, .raw(11))
          XCTAssertEqual(view.base.baseAddress, wire.base.baseAddress)
          filterCount += 1
          return true
        })
    }
    XCTAssertEqual(result, .undeliverable)
    XCTAssertEqual(permitCount, 1)
    XCTAssertEqual(filterCount, 1)
    XCTAssertEqual(raw.count, 1)
    XCTAssertEqual(raw.message(at: 0).bytes, [1, 2, 3])
  }

  func testRawWildcardAndExactTapsMergeInRegistrationOrder() {
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 99, hops: 64, mtu: 1500)
    guard case .packet(let packet) = rawOutput(route, [1, 2, 3]) else {
      return XCTFail("raw output rejected valid packet")
    }
    func mailbox(_ koid: UInt64, _ process: UInt64, _ proto: UInt8) -> RawMailbox {
      guard let mailbox = RawMailbox(
        koid: koid, process: process, kind: .raw, family: .v4,
        local: [0, 0, 0, 0], protocolNumber: proto, interface: 5, epoch: 9,
        packets: 2, bytes: 4096)
      else { fatalError("mailbox init") }
      return mailbox
    }
    func observedOrder(exactFirst: Bool) -> [UInt64] {
      let pump = NetPump(capacity: 4)
      if exactFirst {
        pump.addRawMailbox(mailbox(11, 101, 99))
        pump.addRawMailbox(mailbox(12, 102, 0))
      } else {
        pump.addRawMailbox(mailbox(12, 102, 0))
        pump.addRawMailbox(mailbox(11, 101, 99))
      }
      var order: [UInt64] = []
      _ = pump.inputWire(
        packet, interface: 5, epoch: 9, mtu: 1500, at: 10,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { _, _ in },
        datagramPermit: { process, _, _ in
          order.append(process)
          return false
        },
        publish: { _ in true })
      return order
    }
    XCTAssertEqual(observedOrder(exactFirst: true), [101, 102])
    XCTAssertEqual(observedOrder(exactFirst: false), [102, 101])
  }

  func testRawFourWayCandidatesMergeInRegistrationOrder() {
    let exactLocal: [UInt8] = [192, 0, 2, 2]
    let wildcardLocal: [UInt8] = [0, 0, 0, 0]
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: exactLocal,
      transportProtocol: 99, hops: 64, mtu: 1500)
    guard case .packet(let packet) = rawOutput(route, [1]) else {
      return XCTFail("raw output rejected valid packet")
    }
    func mailbox(
      _ koid: UInt64, _ process: UInt64, _ proto: UInt8, _ local: [UInt8]
    ) -> RawMailbox {
      guard let mailbox = RawMailbox(
        koid: koid, process: process, kind: .raw, family: .v4,
        local: local, protocolNumber: proto, interface: 5, epoch: 9,
        packets: 2, bytes: 4096)
      else { fatalError("mailbox init") }
      return mailbox
    }
    let pump = NetPump(capacity: 4)
    // Deliberately interleave all four exact/wildcard protocol and local
    // bucket combinations. The policy probe order is observable registration
    // order, not bucket grouping order.
    pump.addRawMailbox(mailbox(14, 104, 0, wildcardLocal))
    pump.addRawMailbox(mailbox(12, 102, 99, wildcardLocal))
    pump.addRawMailbox(mailbox(13, 103, 0, exactLocal))
    pump.addRawMailbox(mailbox(11, 101, 99, exactLocal))
    var order: [UInt64] = []
    _ = pump.inputWire(
      packet, interface: 5, epoch: 9, mtu: 1500, at: 10,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in },
      datagramPermit: { process, _, _ in
        order.append(process)
        return false
      },
      publish: { _ in true })
    XCTAssertEqual(order, [104, 102, 103, 101])
  }

  func testRawIndexRemovalAndReplacementRetainOrder() {
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 99, hops: 64, mtu: 1500)
    guard case .packet(let packet) = rawOutput(route, [1]) else {
      return XCTFail("raw output rejected valid packet")
    }
    func mailbox(_ koid: UInt64, _ process: UInt64, _ proto: UInt8) -> RawMailbox {
      guard let mailbox = RawMailbox(
        koid: koid, process: process, kind: .raw, family: .v4,
        local: [0, 0, 0, 0], protocolNumber: proto, interface: 5, epoch: 9,
        packets: 2, bytes: 4096)
      else { fatalError("mailbox init") }
      return mailbox
    }
    let pump = NetPump(capacity: 4)
    pump.addRawMailbox(mailbox(11, 101, 99))
    pump.addRawMailbox(mailbox(12, 102, 0))
    // Replacing the wildcard object with an exact-protocol object retains
    // its original registration position even though it changes index keys.
    pump.addRawMailbox(mailbox(12, 202, 99))
    func observedOrder() -> [UInt64] {
      var order: [UInt64] = []
      _ = pump.inputWire(
        packet, interface: 5, epoch: 9, mtu: 1500, at: 10,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { _, _ in },
        datagramPermit: { process, _, _ in
          order.append(process)
          return false
        },
        publish: { _ in true })
      return order
    }
    XCTAssertEqual(observedOrder(), [101, 202])
    pump.removeRawMailbox(11)
    XCTAssertEqual(observedOrder(), [202])
    pump.removeRawMailbox(12)
    XCTAssertEqual(observedOrder(), [])
  }

}
