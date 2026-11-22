import TarwinFirmware
import TarwinDevice
import XCTest

/// Section 19.1: the wired-interrupt routing of PCI functions on a machine
/// described by ACPI (`_PRT`).
final class AcpiRoutingTests: XCTestCase {
  private func machine(_ model: AcpiInterruptModel? = .apic) -> TestAcpi {
    var acpi = acpiLoaded(acpiRoutingTable)
    _ = acpi.initialize()
    if let model, case .failure = acpi.selectInterruptModel(model) { XCTFail("_PIC") }
    return acpi
  }

  private func routing(_ acpi: inout TestAcpi, _ path: String) throws -> AcpiPciRouting? {
    let node = try XCTUnwrap(acpi.lookup(acpiText(path)))
    return try acpi.interruptRouting(of: node).get()
  }

  private func wired(_ number: UInt32) -> AcpiInterruptResource {
    AcpiInterruptResource(
      number: number, levelTriggered: true, activeLow: true, shared: true, wakeCapable: false)
  }

  func testRootRoutingNamesTheInterruptOfEveryDescribedPin() throws {
    var acpi = machine()
    let root = try XCTUnwrap(routing(&acpi, "\\_SB.PCI0"))
    // Hardwired entries are PCI's level-triggered, active-low, shared lines.
    XCTAssertEqual(root.route(device: 1, pin: 0)?.interrupt, wired(0x10))
    XCTAssertEqual(root.route(device: 1, pin: 1)?.interrupt, wired(0x11))
    XCTAssertEqual(root.route(device: 31, pin: 3)?.interrupt, wired(0x2f))
    // Through a link device the interrupt and its signalling are the
    // link's current setting, selected by the entry's index.
    XCTAssertEqual(root.route(device: 2, pin: 0)?.interrupt, wired(11))
    XCTAssertEqual(
      root.route(device: 2, pin: 3)?.interrupt,
      AcpiInterruptResource(
        number: 0x30, levelTriggered: true, activeLow: false, shared: true, wakeCapable: false))
    XCTAssertEqual(root.route(device: 4, pin: 2)?.interrupt, wired(0x32), "named before declared")
    // A disabled link is a described pin that delivers nothing.
    let dead = try XCTUnwrap(root.route(device: 3, pin: 0))
    XCTAssertNil(dead.interrupt)
    // A pin firmware does not describe has no route, and neither does
    // anything outside a bus.
    XCTAssertNil(root.route(device: 1, pin: 2))
    XCTAssertNil(root.route(device: 6, pin: 0))
    XCTAssertNil(root.route(device: 32, pin: 0))
    XCTAssertNil(root.route(device: 1, pin: 4))
    // Each described pin is listed once, ordered by device and pin; the
    // repeated entry did not replace the first.
    let routes = root.routes
    XCTAssertEqual(routes.count, root.count)
    XCTAssertEqual(
      routes.map { [$0.device, $0.pin] },
      [[1, 0], [1, 1], [2, 0], [2, 3], [3, 0], [4, 2], [5, 0], [5, 1], [31, 3]])
    for route in routes { XCTAssertEqual(root.route(device: route.device, pin: route.pin), route) }
  }

  func testRoutingFollowsTheInterruptModelFirmwareWasTold() throws {
    var legacy = machine(nil)
    let before = try XCTUnwrap(routing(&legacy, "\\_SB.PCI0"))
    XCTAssertEqual(before.routes, [AcpiPciRoute(device: 1, pin: 0, interrupt: wired(11))])
    XCTAssertTrue((try? legacy.selectInterruptModel(.apic).get()) != nil)
    let after = try XCTUnwrap(routing(&legacy, "\\_SB.PCI0"))
    XCTAssertEqual(after.route(device: 1, pin: 0)?.interrupt, wired(0x10))
    XCTAssertTrue((try? legacy.selectInterruptModel(.pic).get()) != nil)
    XCTAssertEqual(try routing(&legacy, "\\_SB.PCI0"), before)

    // A machine with one interrupt model has no \_PIC: selecting is not an
    // error there.
    var single = acpiLoaded(acpiMachineTable)
    XCTAssertTrue((try? single.selectInterruptModel(.apic).get()) != nil)
    let root = try XCTUnwrap(routing(&single, "\\_SB.PCI0"))
    XCTAssertEqual(root.route(device: 1, pin: 1)?.interrupt, wired(0x11))
  }

  func testBridgeRoutesItsOwnBusOrLeavesItToTheBridgeAbove() throws {
    var acpi = machine()
    let own = try XCTUnwrap(routing(&acpi, "\\_SB.PCI0.BRG0"))
    XCTAssertEqual(own.route(device: 0, pin: 0)?.interrupt, wired(0x18))
    XCTAssertEqual(own.route(device: 0, pin: 1)?.interrupt, wired(0x19))
    XCTAssertEqual(own.count, 2)
    // No table: not an error, and distinct from an empty one.
    XCTAssertNil(try routing(&acpi, "\\_SB.PCI0.BRG1"))
    XCTAssertNil(try routing(&acpi, "\\_SB.LNKA"))

    // Without a table the pin is the one the bridge presents upstream:
    // device 0 passes pins through, each next device rotates by one, and
    // the pattern repeats every four devices.
    for pin in UInt8(0)..<4 {
      XCTAssertEqual(pciBridgePin(device: 0, pin: pin), pin)
      for device in UInt8(0)..<32 {
        let upstream = pciBridgePin(device: device, pin: pin)
        XCTAssertLessThan(upstream, 4)
        XCTAssertEqual(pciBridgePin(device: device &+ 4, pin: pin), upstream)
        if device < 31 {
          XCTAssertEqual(pciBridgePin(device: device + 1, pin: pin), (upstream + 1) % 4)
        }
      }
    }
    // The four functions' pins of one device stay distinct upstream.
    XCTAssertEqual(Set((UInt8(0)..<4).map { pciBridgePin(device: 7, pin: $0) }).count, 4)
  }

  func testMalformedTableRoutesNothingAndLeavesNothingBehind() throws {
    var acpi = machine()
    let nodes = acpi.nodeCount
    // Pin out of range, short entry, link index past the link's
    // interrupts, a method that fails, a source that is not a link.
    for name in ["BAD0", "BAD1", "BAD2", "BAD3", "BAD4"] {
      let node = try XCTUnwrap(acpi.lookup(acpiText("\\_SB." + name)))
      guard case .failure = acpi.interruptRouting(of: node) else {
        XCTFail("\(name) was routed")
        continue
      }
    }
    XCTAssertEqual(acpi.nodeCount, nodes)
    // The interpreter still routes a good bridge afterwards.
    XCTAssertNotNil(try routing(&acpi, "\\_SB.PCI0"))

    // An identity from another namespace generation names nothing.
    var other = acpiLoaded(acpiMachineTable)
    let foreign = try XCTUnwrap(other.lookup(acpiText("\\_SB.BAD0")))
    var empty = TestAcpi(host: AcpiTestHost())
    guard case .failure = empty.interruptRouting(of: foreign) else { return XCTFail("stale node") }
  }

  func testLinkIsReadOncePerTable() throws {
    var acpi = machine()
    let calls = try XCTUnwrap(acpi.lookup(acpiText("\\_SB.LNKC.CALL")))
    func count(_ acpi: inout TestAcpi) -> UInt64 {
      guard case .success(.integer(let value)) = acpi.evaluate(calls) else { return .max }
      return value
    }
    let before = count(&acpi)
    let root = try XCTUnwrap(routing(&acpi, "\\_SB.PCI0"))
    // Three entries go through the link.
    XCTAssertEqual(root.route(device: 5, pin: 0)?.interrupt?.number, 0x30)
    XCTAssertEqual(root.route(device: 5, pin: 1)?.interrupt?.number, 0x30)
    XCTAssertEqual(count(&acpi), before + 1)
  }

  /// Looking a pin up does not depend on how many pins the table routes,
  /// and reading a table costs the same however often it was read before.
  func testLookupAndRereadStayFlat() throws {
    var acpi = machine()
    func time(_ body: () throws -> Void) rethrows -> UInt64 {
      let start = DispatchTime.now().uptimeNanoseconds
      try body()
      return DispatchTime.now().uptimeNanoseconds - start
    }
    let small = try XCTUnwrap(routing(&acpi, "\\_SB.PCI0.BRG0"))
    let large = try XCTUnwrap(routing(&acpi, "\\_SB.PCI0"))
    var found = 0
    func lookups(_ table: AcpiPciRouting) -> UInt64 {
      time {
        for i in 0..<2_000_000 {
          if table.route(device: UInt8(i & 31), pin: UInt8(i >> 5 & 3)) != nil { found += 1 }
        }
      }
    }
    let few = min(lookups(small), lookups(small))
    let many = min(lookups(large), lookups(large))
    XCTAssertGreaterThan(found, 0)
    func reads() throws -> UInt64 {
      try time { for _ in 0..<300 { _ = try routing(&acpi, "\\_SB.PCI0") } }
    }
    let first = try reads()
    for _ in 0..<10 { _ = try reads() }
    let later = try min(reads(), reads())
    print(
      "acpi routing benchmark: 2M lookups \(few) ns with 2 routes, \(many) ns with \(large.count);"
        + " 300 table reads \(first) ns first, \(later) ns after 3000 more")
    XCTAssertLessThan(many, few * 4 + 50_000_000)
    XCTAssertLessThan(later, first * 3 + 50_000_000)
  }
}
