import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The allocation-free link state: its storage and frame contracts, its
/// identifier source against the array form, and its cost at a full table.
final class RouterDiscoveryTableTests: XCTestCase {
  private let routerMac: [UInt8] = [0x52, 0x56, 0, 0, 0, 2]
  private let router: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
  private var link: NeighborLink {
    NeighborLink(
      mac: LinkAddress([0x52, 0x54, 0, 0, 0, 1])!,
      address: NetAddress(v6High: 0xfe80_0000_0000_0000, low: 15))!
  }
  private var secret: AddressSecret { AddressSecret(1, 2, 3, 4) }
  private func identifiers(seed: UInt64 = 9) -> OpaqueAddressIdentifiers {
    OpaqueAddressIdentifiers(
      interface: name("en0"), secret: secret, seed: AddressSecret(seed, 0, 0, 0))
  }
  private func name(_ text: String) -> InterfaceName {
    Array(text.utf8).withPacketBytes { InterfaceName($0)! }
  }
  private func be32(_ v: UInt32) -> [UInt8] {
    [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
  }
  private func be64(_ v: UInt64) -> [UInt8] { be32(UInt32(v >> 32)) + be32(UInt32(truncatingIfNeeded: v)) }
  /// A router advertisement offering each prefix for autoconfiguration.
  private func advertisement(_ offers: [(prefix: UInt64, valid: UInt32, preferred: UInt32)]) -> [UInt8] {
    let allNodes: [UInt8] = [0xff, 2] + [UInt8](repeating: 0, count: 13) + [1]
    var body: [UInt8] = [134, 0, 0, 0, 64, 0, 0x07, 0x08, 0, 0, 0, 0, 0, 0, 0, 0]
    body += [1, 1] + routerMac
    for offer in offers {
      body += [3, 4, 64, 0xc0] + be32(offer.valid) + be32(offer.preferred) + [0, 0, 0, 0]
      body += be64(offer.prefix) + [UInt8](repeating: 0, count: 8)
    }
    var frame: [UInt8] = [0x33, 0x33, 0, 0, 0, 1] + routerMac + [0x86, 0xdd]
    frame += [0x60, 0, 0, 0, UInt8(body.count >> 8), UInt8(body.count & 0xff), 58, 255]
    frame += router + allNodes + body
    putWord(&frame, 56, 65535 ^ ndSum(frame, body.count))
    return frame
  }
  private func withTable(
    capacity: Int = 16, temporary: TemporaryAddressPolicy? = nil,
    _ body: (RouterDiscoveryTable) -> Void
  ) {
    let needed = RouterDiscoveryTable.storageWords(capacity: capacity)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    defer { words.deallocate() }
    body(RouterDiscoveryTable(formatting: words, link: link, capacity: capacity, temporary: temporary)!)
  }
  private func feed<I: AddressIdentifiers>(
    _ frame: [UInt8], _ table: RouterDiscoveryTable, _ now: UInt64, _ identifiers: inout I
  ) -> Bool {
    frame.withPacketBytes {
      table.receiveAdvertisement($0, at: now, identifiers: &identifiers) { _, _ in true }
    }
  }
  private func addresses(_ table: RouterDiscoveryTable, now: UInt64) -> [ConfiguredAddressRecord] {
    (0..<table.addressCount).map { table.address(at: $0, now: now)! }
  }

  func testStorageAndParametersOutOfRangeAreRefused() {
    XCTAssertNil(RouterDiscoveryTable.storageWords(capacity: 0))
    XCTAssertNil(RouterDiscoveryTable.storageWords(capacity: RouterDiscoveryTable.capacityBound + 1))
    let needed = RouterDiscoveryTable.storageWords(capacity: 4)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    let short = UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])
    XCTAssertNil(RouterDiscoveryTable(formatting: short, link: link, capacity: 4))
    XCTAssertNil(RouterDiscoveryTable(formatting: words, link: link, capacity: 4, dadTransmits: 0))
    XCTAssertNil(RouterDiscoveryTable(formatting: words, link: link, capacity: 4, retransmitSeconds: 0))
    let global = NeighborLink(
      mac: link.mac, address: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1))!
    XCTAssertNil(RouterDiscoveryTable(formatting: words, link: global, capacity: 4))
    XCTAssertNotNil(RouterDiscoveryTable(formatting: words, link: link, capacity: 4))
  }

  func testAFullTableKeepsWhatItHoldsAndTakesNoMore() {
    withTable(capacity: 2) { table in
      var source = identifiers()
      let frame = advertisement((1...3).map { (0x2001_0db8_0000_0000 + UInt64($0), 600, 300) })
      XCTAssertTrue(feed(frame, table, 0, &source))
      XCTAssertEqual(table.addressCount, 2)
      XCTAssertEqual(
        addresses(table, now: 0).map { $0.address.high },
        [0x2001_0db8_0000_0001, 0x2001_0db8_0000_0002])
      // When the first prefix expires the third finds room.
      let later = advertisement([(0x2001_0db8_0000_0002, 9000, 300), (0x2001_0db8_0000_0003, 9000, 300)])
      XCTAssertTrue(feed(later, table, 601, &source))
      XCTAssertEqual(
        addresses(table, now: 601).map { $0.address.high },
        [0x2001_0db8_0000_0002, 0x2001_0db8_0000_0003])
    }
  }

  func testAProbeThatDoesNotFitOrIsNotSentLeavesTheAddressDue() {
    withTable { table in
      var source = identifiers()
      XCTAssertTrue(feed(advertisement([(0x2001_0db8_0000_0001, 600, 300)]), table, 0, &source))
      var bytes = [UInt8](repeating: 0, count: RouterDiscoveryTable.frameBytes)
      bytes.withUnsafeMutableBytes { raw in
        var small = PacketWriter(UnsafeMutableRawBufferPointer(rebasing: raw[0..<77]))
        XCTAssertFalse(table.probeTentative(at: 0, identifiers: &source, into: &small) { _ in true })
        XCTAssertEqual(small.count, 0)
        var refused = PacketWriter(raw)
        XCTAssertFalse(table.probeTentative(at: 0, identifiers: &source, into: &refused) { _ in false })
        var writer = PacketWriter(raw)
        var seen = 0
        XCTAssertTrue(
          table.probeTentative(at: 0, identifiers: &source, into: &writer) { frame in
            seen = frame.count
            return ndSum(frame, 24) == 65535 && frame[54] == 135
          })
        XCTAssertEqual(seen, writer.count)
        var again = PacketWriter(raw)
        XCTAssertFalse(
          table.probeTentative(at: 0, identifiers: &source, into: &again) { _ in true },
          "the one probe was sent")
      }
      XCTAssertEqual(addresses(table, now: 0)[0].use, .tentative)
      XCTAssertEqual(addresses(table, now: 1)[0].use, .preferred)
    }
  }

  func testRouterSolicitationNeedsItsWholeFrame() {
    withTable { table in
      var bytes = [UInt8](repeating: 0, count: 70)
      bytes.withUnsafeMutableBytes { raw in
        var small = PacketWriter(UnsafeMutableRawBufferPointer(rebasing: raw[0..<69]))
        XCTAssertFalse(table.writeRouterSolicitation(into: &small))
        XCTAssertEqual(small.count, 0)
        var writer = PacketWriter(raw)
        XCTAssertTrue(table.writeRouterSolicitation(into: &writer))
        XCTAssertEqual(ndSum(writer.written, 16), 65535)
        XCTAssertFalse(table.writeRouterSolicitation(into: &writer), "a used writer is refused")
      }
    }
  }

  /// The kernel's identifiers are the array form's with the real hash.
  func testOpaqueIdentifiersMatchTheArrayForm() {
    let secretBytes = be64(1) + be64(2) + be64(3) + be64(4)
    for (interface, network) in [("en0", ""), ("wlan0", "home"), ("", "x")] {
      var kernel = OpaqueAddressIdentifiers(
        interface: name(interface), network: name(network), secret: secret,
        seed: AddressSecret(0, 0, 0, 0))
      let arrays = AddressGeneration.opaque(
        interface: Array(interface.utf8), network: Array(network.utf8), secret: secretBytes,
        sha256: { sha256($0) })
      for attempt: UInt8 in 0..<4 {
        for prefix: UInt64 in [0x2001_0db8_0000_0001, 0xfd00_0000_0000_0000] {
          XCTAssertEqual(
            be64(kernel.stable(prefix: prefix, attempt: attempt)), arrays.stable(be64(prefix), attempt))
        }
      }
    }
  }

  func testRandomDrawsDifferAndFollowTheSeed() {
    var a = identifiers(seed: 1)
    var b = identifiers(seed: 1)
    var c = identifiers(seed: 2)
    var seen: Set<UInt64> = []
    for _ in 0..<256 {
      let draw = a.random()
      XCTAssertEqual(draw, b.random())
      XCTAssertNotEqual(draw, c.random())
      XCTAssertTrue(seen.insert(draw).inserted)
    }
  }

  func testTemporaryAddressesComeFromTheSourceAndDifferFromTheStableOne() {
    withTable(temporary: TemporaryAddressPolicy()) { table in
      var source = identifiers()
      XCTAssertTrue(feed(advertisement([(0x2001_0db8_0000_0001, 86_400, 14_400)]), table, 0, &source))
      let made = addresses(table, now: 0)
      XCTAssertEqual(made.map { $0.temporary }, [false, true])
      XCTAssertEqual(made[0].address.low, source.stable(prefix: 0x2001_0db8_0000_0001, attempt: 0))
      XCTAssertNotEqual(made[0].address.low, made[1].address.low)
      XCTAssertNotNil(table.nextReview)
    }
    withTable(temporary: TemporaryAddressPolicy()) { table in
      var other = identifiers(seed: 10)
      XCTAssertTrue(feed(advertisement([(0x2001_0db8_0000_0001, 86_400, 14_400)]), table, 0, &other))
      var first = identifiers()
      withTable(temporary: TemporaryAddressPolicy()) { same in
        XCTAssertTrue(feed(advertisement([(0x2001_0db8_0000_0001, 86_400, 14_400)]), same, 0, &first))
        XCTAssertEqual(addresses(same, now: 0)[0], addresses(table, now: 0)[0])
        XCTAssertNotEqual(addresses(same, now: 0)[1].address, addresses(table, now: 0)[1].address)
      }
    }
  }

  /// An advertisement costs what the table holds, not what the link has
  /// advertised over its life.
  func testAdvertisementCostIsBoundedByTheTableNotByHistory() {
    func measure(history: Int) -> Duration {
      var best = Duration.seconds(1)
      withTable(capacity: RouterDiscoveryTable.capacityBound, temporary: TemporaryAddressPolicy()) { table in
        var source = identifiers()
        var now: UInt64 = 0
        // Prefixes come and expire: `history` of them over the link's life.
        for round in 0..<history / 8 {
          let batch = (0..<8).map {
            (prefix: 0x2001_0db8_0000_0000 + UInt64(round * 8 + $0), valid: UInt32(40), preferred: UInt32(40))
          }
          XCTAssertTrue(feed(advertisement(batch), table, now, &source))
          now += 10
        }
        let frame = advertisement(
          (0..<8).map { (0x2001_0db8_ffff_0000 + UInt64($0), 86_400, 14_400) })
        for _ in 0..<10 {
          let start = ContinuousClock.now
          for _ in 0..<200 {
            XCTAssertTrue(feed(frame, table, now, &source))
            now += 1
          }
          best = min(best, ContinuousClock.now - start)
        }
      }
      return best
    }
    let short = measure(history: 64)
    let long = measure(history: 200_000)
    print("router discovery: 200 advertisements \(short) after 64 prefixes, \(long) after 200000")
    XCTAssertLessThanOrEqual(long, short * 4 + .milliseconds(2))
  }
}
