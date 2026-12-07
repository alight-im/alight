import TarwinDeviceKit
import Usb4
import UsbHost
import XCTest
@testable import Usb4Simulation

/// Behavioral and parity tests of native router operations, DROM byte
/// access, DROM validation and the identity reaching PCIe tunnel approval.
final class DromTests: XCTestCase {
  struct Machine {
    let memory = SimulatedMemory()
    let network = SimulatedNetwork()
    let nhi: SimulatedNhi
    let channel: Usb4ControlChannel
    let delay: PumpDelay

    init() throws {
      nhi = SimulatedNhi(memory: memory, network: network)
      delay = PumpDelay(nhi)
      channel = try XCTUnwrap(Usb4ControlChannel(registers: nhi, memory: memory))
      try channel.start()
    }
  }

  /// Bitwise CRC32C for fixture construction. The production checksum is
  /// table-driven; using the definition directly here keeps a transcription
  /// mistake in one implementation from being hidden by the other.
  private func referenceCRC32C(_ bytes: [UInt8]) -> UInt32 {
    var crc: UInt32 = 0xffff_ffff
    for byte in bytes {
      crc ^= UInt32(byte)
      for _ in 0..<8 {
        crc = crc & 1 != 0 ? crc >> 1 ^ 0x82f6_3b78 : crc >> 1
      }
    }
    return ~crc
  }

  private func referenceCRC8(_ bytes: [UInt8]) -> UInt8 {
    var crc: UInt8 = 0
    for byte in bytes {
      crc ^= byte
      for _ in 0..<8 {
        crc = crc & 0x80 != 0 ? (crc << 1) ^ 0x07 : crc << 1
      }
    }
    return crc
  }

  private func entry(index: UInt8, payload: [UInt8], port: Bool = false) -> [UInt8] {
    [UInt8(payload.count + 2), (port ? 0x80 : 0) | index] + payload
  }

  /// Builds a byte-exact revision-3 USB4 DROM fixture and then fills in its
  /// two checksums. Layout field positions follow the public Linux parser's
  /// packed structure; the checksums are computed with the bitwise reference
  /// above rather than the implementation under test.
  private func makeDrom(
    uid: UInt64 = 0x0123_4567_89ab_cdef,
    vendorName: String = "Tessera Systems",
    deviceName: String = "Arc Dock",
    extraBytes: Int = 0
  ) -> [UInt8] {
    var entries: [UInt8] = []
    entries.append(contentsOf: entry(index: 1, payload: Array(vendorName.utf8)))
    entries.append(contentsOf: entry(index: 2, payload: Array(deviceName.utf8)))
    var product: [UInt8] = []
    func append16(_ value: UInt16) {
      product.append(UInt8(truncatingIfNeeded: value))
      product.append(UInt8(truncatingIfNeeded: value >> 8))
    }
    append16(0x0200)
    append16(0x24d7)
    append16(0x4001)
    append16(0x0117)
    product.append(contentsOf: [0x78, 0x56, 0x34, 0x12, 3])
    entries.append(contentsOf: entry(index: 9, payload: product))
    entries.append(contentsOf: entry(
      index: 1,
      payload: [0x90, 2, 0, 0, 0, 0],
      port: true))
    if extraBytes != 0 {
      entries.append(contentsOf: entry(index: 42, payload: [UInt8](repeating: 0xa5, count: extraBytes)))
    }

    var bytes: [UInt8] = [0]
    for shift in stride(from: 0, to: 64, by: 8) {
      bytes.append(UInt8(truncatingIfNeeded: uid >> shift))
    }
    bytes.append(contentsOf: [0, 0, 0, 0, 3, 0, 0])
    bytes.append(contentsOf: entries)
    let dataLength = bytes.count - 13
    bytes[14] = UInt8(truncatingIfNeeded: dataLength)
    bytes[15] = UInt8(truncatingIfNeeded: dataLength >> 8) & 0x0f
    let dataCRC = referenceCRC32C(Array(bytes[13...]))
    for index in 0..<4 {
      bytes[9 + index] = UInt8(truncatingIfNeeded: dataCRC >> (index * 8))
    }
    bytes[0] = referenceCRC8(Array(bytes[1..<9]))
    return bytes
  }

  private func fabric(withDrom image: [UInt8]?) throws -> (Machine, Usb4Route) {
    let machine = try Machine()
    let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
    host.ports[1]?.type = .lane
    host.ports[3]?.type = .pcieDown
    machine.network.add(host)
    let route = Usb4Route.host.down(1)
    let device = SimulatedRouter(route: route, portCount: 3, depth: 1, upstreamPort: 0)
    device.ports[1]?.type = .pcieUp
    device.dromBytes = image
    machine.network.add(device)
    machine.network.plug((.host, 1), (route, 0))
    return (machine, route)
  }

  func testCRC8MatchesThePublishedSMBusCheckVector() {
    XCTAssertEqual(0xf4, usb4DromCRC8(Array("123456789".utf8)))
  }

  func testDromParserAcceptsAReferenceLayoutAndDecodesItsIdentity() throws {
    let image = makeDrom()
    let parsed = try Usb4DromIdentity.parse(image)
    XCTAssertEqual(parsed.uid, 0x0123_4567_89ab_cdef)
    XCTAssertEqual(parsed.vendorName, "Tessera Systems")
    XCTAssertEqual(parsed.deviceName, "Arc Dock")
    let product = try XCTUnwrap(parsed.product)
    XCTAssertEqual(product.vendorID, 0x24d7)
    XCTAssertEqual(product.productID, 0x4001)
    XCTAssertEqual(product.usbSpecificationBCD, 0x0200)
    XCTAssertEqual(product.firmwareRevisionBCD, 0x0117)
    XCTAssertEqual(product.testID, 0x1234_5678)
    XCTAssertEqual(product.hardwareRevision, 3)
    XCTAssertEqual(parsed.ports.count, 1)
    XCTAssertEqual(parsed.ports.first?.number, 1)
    XCTAssertEqual(parsed.ports.first?.disabled, false)
    XCTAssertEqual(parsed.ports.first?.linkNumber, 1)
    XCTAssertEqual(parsed.ports.first?.dualLinkPort, 2)
  }

  func testDromParserRejectsEverySingleBitFlipInAChecksummedImage() throws {
    let image = makeDrom()
    for position in image.indices {
      var tampered = image
      tampered[position] ^= 1
      XCTAssertThrowsError(try Usb4DromIdentity.parse(tampered), "byte \(position) changed") { error in
        XCTAssertTrue(error is Usb4DromError)
      }
    }
  }

  func testDromParserRejectsMalformedStructureEvenWithValidChecksums() throws {
    var image = makeDrom()
    // Make the vendor-name entry claim one byte beyond the end, then repair
    // length and data checksums so only entry-boundary validation can catch it.
    image[16] = UInt8(image.count - 15)
    let dataLength = image.count - 13
    image[14] = UInt8(truncatingIfNeeded: dataLength)
    image[15] = UInt8(truncatingIfNeeded: dataLength >> 8) & 0x0f
    let dataCRC = referenceCRC32C(Array(image[13...]))
    for index in 0..<4 { image[9 + index] = UInt8(truncatingIfNeeded: dataCRC >> (index * 8)) }
    XCTAssertThrowsError(try Usb4DromIdentity.parse(image)) { error in
      XCTAssertEqual(error as? Usb4DromError, .malformedEntry)
    }

    var text = makeDrom()
    text[18] = 0xff
    let textCRC = referenceCRC32C(Array(text[13...]))
    for index in 0..<4 { text[9 + index] = UInt8(truncatingIfNeeded: textCRC >> (index * 8)) }
    XCTAssertThrowsError(try Usb4DromIdentity.parse(text)) { error in
      XCTAssertEqual(error as? Usb4DromError, .malformedText)
    }
  }

  func testRouterOperationReadsUnalignedDromBytesAcrossChunkBoundaries() throws {
    let machine = try Machine()
    let router = SimulatedRouter(route: .host, portCount: 1, depth: 0)
    router.dromBytes = (0..<180).map { UInt8(truncatingIfNeeded: $0 * 3 &+ 5) }
    machine.network.add(router)
    var now: UInt64 = 0

    switch machine.channel.readDromBytes(
      route: .host, byteOffset: 1, byteCount: 97, delay: machine.delay, now: &now)
    {
    case let .success(bytes):
      XCTAssertEqual(bytes, Array(router.dromBytes![1..<98]))
    case let .failure(error):
      XCTFail("DROM read failed: \(error)")
    }

    // Repeating the same bounded operation costs the same number of fabric
    // accesses however many operations came before: there is no history scan.
    let beforeFirst = machine.network.accesses
    _ = machine.channel.readDromBytes(
      route: .host, byteOffset: 1, byteCount: 97, delay: machine.delay, now: &now)
    let firstCost = machine.network.accesses - beforeFirst
    let beforeSecond = machine.network.accesses
    _ = machine.channel.readDromBytes(
      route: .host, byteOffset: 1, byteCount: 97, delay: machine.delay, now: &now)
    XCTAssertEqual(machine.network.accesses - beforeSecond, firstCost)
  }

  func testEnumerationCarriesDromIdentityIntoPCIeApproval() throws {
    let image = makeDrom()
    let (machine, route) = try fabric(withDrom: image)
    var now: UInt64 = 0
    let topology = machine.enumeratorForTest().enumerate(now: &now)
    let router = try XCTUnwrap(topology.router(at: route))
    XCTAssertNil(router.dromError)
    XCTAssertEqual(router.drom?.vendorName, "Tessera Systems")
    XCTAssertEqual(router.drom?.deviceName, "Arc Dock")
    XCTAssertEqual(router.uid, 0x4d15_ec00_0000_0000 | route.raw)

    let policy = TestPolicy()
    var manager = Usb4TunnelManager(tunneling: machine.tunnelingForTest(), policy: policy)
    XCTAssertEqual(manager.apply(topology: topology, now: &now), [route])
    let identity = try XCTUnwrap(policy.identities.first)
    XCTAssertEqual(identity.vendorName, "Tessera Systems")
    XCTAssertEqual(identity.productName, "Arc Dock")
    XCTAssertEqual(identity.productVendorID, 0x24d7)
    XCTAssertEqual(identity.productID, 0x4001)
    XCTAssertEqual(identity.uid, router.uid)
  }

  func testRouterWithoutDromSuppliesOnlyConfigurationSpaceIdentity() throws {
    let (machine, route) = try fabric(withDrom: nil)
    var now: UInt64 = 0
    let topology = machine.enumeratorForTest().enumerate(now: &now)
    let router = try XCTUnwrap(topology.router(at: route))
    XCTAssertNil(router.drom)
    XCTAssertNil(router.dromError)
    XCTAssertNotNil(router.uid)

    let policy = TestPolicy()
    var manager = Usb4TunnelManager(tunneling: machine.tunnelingForTest(), policy: policy)
    XCTAssertEqual(manager.apply(topology: topology, now: &now), [route])
    let identity = try XCTUnwrap(policy.identities.first)
    XCTAssertNil(identity.drom)
    XCTAssertNil(identity.productVendorID)
    XCTAssertEqual(identity.vendorID, router.vendorID)
    XCTAssertEqual(identity.deviceID, router.deviceID)
  }

  func testCorruptDromIsEvidenceOfAbsenceRatherThanPartialIdentity() throws {
    var image = makeDrom()
    // Corrupt a byte of the device-name payload without repairing the CRC.
    image[45] ^= 0x20
    let (machine, route) = try fabric(withDrom: image)
    var now: UInt64 = 0
    let topology = machine.enumeratorForTest().enumerate(now: &now)
    let router = try XCTUnwrap(topology.router(at: route))
    XCTAssertNil(router.drom)
    XCTAssertEqual(router.dromError, .dataCRCMismatch)

    let policy = TestPolicy()
    var manager = Usb4TunnelManager(tunneling: machine.tunnelingForTest(), policy: policy)
    XCTAssertEqual(manager.apply(topology: topology, now: &now), [route])
    let identity = try XCTUnwrap(policy.identities.first)
    XCTAssertNil(identity.drom)
    XCTAssertNil(identity.vendorName)
  }

  func testARouterOperationThatNeverCompletesIsBounded() throws {
    let machine = try Machine()
    let router = SimulatedRouter(route: .host, portCount: 1, depth: 0)
    router.dromBytes = makeDrom()
    router.operationsNeverComplete = true
    machine.network.add(router)
    var now: UInt64 = 0
    let started = now
    switch machine.channel.performRouterOperation(
      route: .host, opcode: .dromRead, metadata: 1 << 15, rxDwords: 1,
      delay: machine.delay, now: &now)
    {
    case .failure(.timedOut): break
    case let other: XCTFail("expected timeout, got \(other)")
    }
    XCTAssertGreaterThanOrEqual(now - started, 500_000)
    XCTAssertLessThan(now - started, 600_000)
  }
}

private extension DromTests.Machine {
  func enumeratorForTest() -> Usb4Enumerator {
    Usb4Enumerator(channel: channel, delay: delay)
  }

  func tunnelingForTest() -> Usb4Tunneling {
    Usb4Tunneling(channel: channel, delay: delay)
  }
}
