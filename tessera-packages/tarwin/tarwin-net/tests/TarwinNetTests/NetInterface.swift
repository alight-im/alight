import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class NetInterfaceTests: XCTestCase {
  private let mac: [UInt8] = [0x02, 0, 0, 0, 0, 1]

  func testHardwareShapeValidation() {
    XCTAssertNotNil(
      NetInterface(
        index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000, queueCount: 4))
    let named = NetInterface(
      index: 1, name: Array("uplink0".utf8), kind: .hardware, hardwareAddress: mac,
      mtuRange: 68...9000, queueCount: 4)
    XCTAssertEqual(named?.name, Array("uplink0".utf8))
    XCTAssertNil(
      NetInterface(
        index: 1, name: [0xff], kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000,
        queueCount: 4))
    // No hardware address, no queues, bad MTU floor all rejected.
    XCTAssertNil(
      NetInterface(index: 1, kind: .hardware, hardwareAddress: [], mtuRange: 68...9000,
        queueCount: 4))
    XCTAssertNil(
      NetInterface(index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000,
        queueCount: 0))
    XCTAssertNil(
      NetInterface(index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 20...9000,
        queueCount: 4))
  }

  func testLoopbackShapeAndLink() {
    let lo = NetInterface(index: 0, kind: .loopback, mtuRange: 68...65535, queueCount: 0)
    XCTAssertNotNil(lo)
    XCTAssertEqual(lo?.link, .up)  // loopback link is always up
    XCTAssertEqual(lo?.hardwareAddress, [])
    // Loopback must not carry a hardware address or rings.
    XCTAssertNil(
      NetInterface(index: 0, kind: .loopback, hardwareAddress: mac, mtuRange: 68...65535,
        queueCount: 0))
    XCTAssertNil(
      NetInterface(index: 0, kind: .loopback, mtuRange: 68...65535, queueCount: 1))
    // Driverless loopback cannot honestly carry device offload capabilities;
    // its bytes are software-validated by the stack itself.
    XCTAssertNil(
      NetInterface(
        index: 0, kind: .loopback, mtuRange: 68...65535, queueCount: 0,
        offloads: [.checksum, .udpSegmentation]))
  }

  func testLoopbackLinkCannotBeForcedDown() {
    var lo = NetInterface(index: 0, kind: .loopback, mtuRange: 68...65535, queueCount: 0)!
    lo.setLink(.down, speed: 0)
    XCTAssertEqual(lo.link, .up)
  }

  func testHardwareLinkAndSpeed() {
    var n = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000, queueCount: 2)!
    XCTAssertEqual(n.link, .down)
    n.setLink(.up, speed: 100_000_000_000)
    XCTAssertEqual(n.link, .up)
    XCTAssertEqual(n.speed, 100_000_000_000)
  }

  func testEpochBumpPreservesStats() {
    var n = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000, queueCount: 1)!
    XCTAssertEqual(n.epoch, 1)
    n.transmitted(bytes: 100)
    n.received(bytes: 200)
    n.restart()
    XCTAssertEqual(n.epoch, 2)
    XCTAssertEqual(n.stats.txBytes, 100)
    XCTAssertEqual(n.stats.rxPackets, 1)
  }

  func testAddressValidation() {
    XCTAssertNotNil(InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24))
    XCTAssertNil(InterfaceAddress(family: .v4, bytes: [10, 0, 0], prefixLength: 24))
    XCTAssertNil(InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 33))
    // Preferred may not outlive valid.
    XCTAssertNil(
      InterfaceAddress(
        family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24, validUntil: 100,
        preferredUntil: 200))
  }

  func testAssignRefreshExpiryAndLimit() {
    var n = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000, queueCount: 1,
      addressLimit: 2)!
    let a = InterfaceAddress(
      family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24, validUntil: 1000)!
    XCTAssertTrue(n.assign(a, at: 0))
    // Refresh same address does not consume a slot.
    let a2 = InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!
    XCTAssertTrue(n.assign(a2, at: 1))
    XCTAssertEqual(n.addresses.count, 1)
    XCTAssertNil(n.addresses[0].validUntil)  // refreshed lifetimes replaced
    let b = InterfaceAddress(family: .v4, bytes: [10, 0, 0, 2], prefixLength: 24)!
    XCTAssertTrue(n.assign(b, at: 1))
    // Limit enforced.
    let c = InterfaceAddress(family: .v4, bytes: [10, 0, 0, 3], prefixLength: 24)!
    XCTAssertFalse(n.assign(c, at: 1))
    // Expiry reclaims lazily: the infinite-lifetime refresh of `a` stays, the
    // unexpired b stays, nothing expired here — but a short-lived one does.
    var m = NetInterface(
      index: 2, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000, queueCount: 1,
      addressLimit: 1)!
    let short = InterfaceAddress(
      family: .v4, bytes: [10, 0, 0, 9], prefixLength: 24, validUntil: 10)!
    XCTAssertTrue(m.assign(short, at: 0))
    // At time 20 the expired entry is reclaimed before the limit check.
    XCTAssertTrue(m.assign(c, at: 20))
    XCTAssertEqual(m.addresses.count, 1)
    XCTAssertEqual(m.addresses[0].bytes, [10, 0, 0, 3])
  }

  func testSourceAddressPrefersValidPreferred() {
    var n = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000, queueCount: 1)!
    let deprecated = InterfaceAddress(
      family: .v4, bytes: [10, 0, 0, 5], prefixLength: 24, validUntil: 1000, preferredUntil: 5)!
    let current = InterfaceAddress(family: .v4, bytes: [10, 0, 0, 6], prefixLength: 24)!
    XCTAssertTrue(n.assign(deprecated, at: 0))
    XCTAssertTrue(n.assign(current, at: 0))
    XCTAssertEqual(n.sourceAddress(family: .v4, at: 10), [10, 0, 0, 6])
    XCTAssertNil(n.sourceAddress(family: .v6, at: 0))
  }

  func testUnassign() {
    var n = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000, queueCount: 1)!
    _ = n.assign(InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!, at: 0)
    n.unassign(family: .v4, bytes: [10, 0, 0, 1])
    XCTAssertTrue(n.addresses.isEmpty)
  }

  func testRssRegistrationBuildsInputSteering() {
    let key = RssKey((0..<40).map { UInt8($0) })!
    let multi = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000,
      queueCount: 2, rssKey: key)!
    XCTAssertEqual(multi.rssKey, key)
    XCTAssertEqual(multi.rssIngress()?.queueCount, 2)
    // A single-queue interface needs no key; multi-queue without one cannot
    // reproduce RSS steering, and loopback never carries a key.
    let single = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000,
      queueCount: 1)!
    XCTAssertEqual(single.rssIngress()?.queueCount, 1)
    let unkeyed = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000,
      queueCount: 2)!
    XCTAssertNil(unkeyed.rssIngress())
    let threeQueue = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: mac, mtuRange: 68...9000,
      queueCount: 3, rssKey: key, rssIndirection: [0, 1, 2, 0])!
    XCTAssertEqual(threeQueue.rssIngress()?.queueCount, 3)
    XCTAssertNil(
      NetInterface(
        index: 0, kind: .loopback, mtuRange: 68...65535, queueCount: 0, rssKey: key))
    XCTAssertNil(
      NetInterface(
        index: 0, kind: .loopback, mtuRange: 68...65535, queueCount: 0,
        rssIndirection: [0]))
  }

  func testOffloadBits() {
    let o: InterfaceOffloads = [.checksum, .udpSegmentation]
    XCTAssertTrue(o.contains(.checksum))
    XCTAssertTrue(o.contains(.udpSegmentation))
    XCTAssertFalse(o.contains(.tcpSegmentation))
    XCTAssertEqual(InterfaceOffloads.vlan.rawValue, 16)
  }

  func testWorkerRegistrationCompositionCarriesMtuKindAndOffloads() {
    var registration = NetInterface(
      index: 7, name: Array("en7".utf8), kind: .hardware, hardwareAddress: mac,
      mtuRange: 1280...9000, queueCount: 1,
      offloads: [.checksum, .udpSegmentation], link: .up)!
    XCTAssertTrue(
      registration.assign(
        InterfaceAddress(family: .v4, bytes: [10, 0, 0, 7], prefixLength: 24)!, at: 0))
    let worker = NetWorker(
      capacity: 4, registration: registration, linkMtu: 1280, entropy: { (9, nil) })
    XCTAssertNotNil(worker)
    XCTAssertEqual(worker?.interface, 7)
    XCTAssertEqual(worker?.epoch, registration.epoch)
    XCTAssertEqual(worker?.interfaceName, InterfaceName(Array("en7".utf8)))
    // Fixed registration composition carries the assigned address inventory
    // without passing through the legacy array spelling of that inventory.
    XCTAssertEqual(worker?.sourceAddress(forRemote: [10, 0, 0, 42], at: 0), [10, 0, 0, 7])
    XCTAssertEqual(
      worker?.sourceAddress(forRemote: NetAddress(v4: 0x0a00_002a), at: 0),
      NetAddress(v4: 0x0a00_0007))
    XCTAssertEqual(worker?.linkMtu, 1280)
    XCTAssertFalse(worker?.loopback ?? true)
    XCTAssertTrue(worker?.pump.tcpChecksumOffload ?? false)
    XCTAssertTrue(worker?.pump.udpChecksumOffload ?? false)
    XCTAssertTrue(worker?.pump.udpSegmentationOffload ?? false)
    XCTAssertNil(
      NetWorker(
        capacity: 4, registration: registration, linkMtu: 1279, entropy: { (9, nil) }))
    XCTAssertNil(
      NetWorker(
        capacity: 4, registration: registration, linkMtu: 9001, entropy: { (9, nil) }))

    // Even inside the driver range, a link MTU beyond the non-jumbogram IP
    // packet representation cannot become a route fact in this stack.
    let hugeMtu = NetInterface(
      index: 9, kind: .hardware, hardwareAddress: mac, mtuRange: 1280...70_000,
      queueCount: 1)!
    XCTAssertNil(
      NetWorker(
        capacity: 4, registration: hugeMtu, linkMtu: 65_536, entropy: { (9, nil) }))

    // Multi-queue hardware without its programmed RSS key cannot reproduce
    // flow steering; composition must refuse it rather than collapse lanes.
    let unkeyedMulti = NetInterface(
      index: 8, kind: .hardware, hardwareAddress: mac, mtuRange: 1280...9000,
      queueCount: 2)!
    XCTAssertNil(
      NetWorker(
        capacity: 4, registration: unkeyedMulti, linkMtu: 1500, entropy: { (9, nil) }))

    let loopRegistration = NetInterface(
      index: 0, kind: .loopback, mtuRange: 1280...65535, queueCount: 0)!
    let loopWorker = NetWorker(
      capacity: 4, registration: loopRegistration, linkMtu: 65535, entropy: { (9, nil) })
    XCTAssertEqual(loopWorker?.loopback, true)
    XCTAssertEqual(loopWorker?.linkMtu, 65535)
    // Loopback has no rings, but §21.5 still applies: registration
    // composition must carry a bounded fair/paced transmit queue rather
    // than selecting an unqueued reinjection fast path.
    XCTAssertNotNil(loopWorker?.bridge)

    // The legacy direct constructor cannot reject contradictory composition
    // bits because it is non-failable, so it must ignore them: loopback bytes
    // are never hardware-checksummed or hardware-segmented.
    let contradictory = NetWorker(
      capacity: 4, interface: 0, epoch: 1, entropy: { (9, nil) }, loopback: true,
      interfaceOffloads: [.checksum, .udpSegmentation])
    XCTAssertFalse(contradictory.pump.tcpChecksumOffload)
    XCTAssertFalse(contradictory.pump.udpChecksumOffload)
    XCTAssertFalse(contradictory.pump.udpSegmentationOffload)
  }
}
