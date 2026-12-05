import KCore
import TarwinDevice
import TarwinFirmware
import XCTest

final class FirmwarePciInterruptMapTests: XCTestCase {
  private func inventory(_ tree: InterruptTree) -> (InterruptBlob, [FirmwarePlatformNode]) {
    let blob = tree.blob()
    guard let nodes = firmwarePlatformNodes(blob) else {
      XCTFail("interrupt-map inventory rejected")
      return (blob, [])
    }
    return (blob, nodes)
  }

  /// A GICv3 plus a PCI host bridge whose flat interrupt-map covers device 1
  /// INTA and device 2 INTB, terminating directly at the controller.
  private func flatTree(swizzle: Bool = false) -> InterruptTree {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pci@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("interrupt-map-mask", interruptCellsBE(0xf800, 0, 0, 7))
    // Device 1 INTA (pin 1) wires to GIC SPI 3 level low; device 2 INTB to
    // SPI 4. phys.hi carries the device number in bits 15...11.
    tree.prop(
      "interrupt-map",
      interruptCellsBE(
        1 << 11, 0, 0, 1, 17, 0, 3, 4,
        2 << 11, 0, 0, 2, 17, 0, 4, 4))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(40))
    tree.end()
    tree.end()
    return tree
  }

  private func mapSet(
    _ blob: InterruptBlob, _ nodes: [FirmwarePlatformNode]
  ) -> FirmwarePciInterruptMapSet? {
    guard let controllers = firmwareInterruptControllers(blob, nodes) else {
      XCTFail("controller extraction failed")
      return nil
    }
    return FirmwarePciInterruptMapSet(blob, nodes: nodes, controllers: controllers)
  }

  func testFlatMapDecodesDevicePinsThroughMask() {
    let tree = flatTree()
    let (blob, nodes) = inventory(tree)
    guard let bus = nodes.first(where: { $0.interruptMap != nil })?.node,
      let maps = mapSet(blob, nodes)
    else { return XCTFail() }
    switch maps.resolve(device: 1, function: 0, pin: 1, bus: bus) {
    case .decoded(.armGic(let gic)):
      XCTAssertEqual(gic.intid, 3 + 32)
      XCTAssertEqual(gic.trigger, .activeHighLevel)
    default:
      XCTFail("device 1 INTA did not decode")
    }
    // The mask strips function bits 10...8: every function of device 1
    // resolves to the same line.
    switch maps.resolve(device: 1, function: 7, pin: 1, bus: bus) {
    case .decoded(.armGic(let gic)): XCTAssertEqual(gic.intid, 35)
    default: XCTFail("masked function lookup failed")
    }
    switch maps.resolve(device: 2, function: 0, pin: 2, bus: bus) {
    case .decoded(.armGic(let gic)): XCTAssertEqual(gic.intid, 36)
    default: XCTFail("device 2 INTB did not decode")
    }
    if case .none = maps.resolve(device: 3, function: 0, pin: 1, bus: bus) {
    } else {
      XCTFail("unlisted device must not gain a route")
    }
    if case .none = maps.resolve(device: 1, function: 0, pin: 2, bus: bus) {
    } else {
      XCTFail("unlisted pin must not gain a route")
    }
  }

  func testRoutingTableFillsOnlyWiredPins() {
    let tree = flatTree()
    let (blob, nodes) = inventory(tree)
    guard let bus = nodes.first(where: { $0.interruptMap != nil })?.node,
      let maps = mapSet(blob, nodes),
      let routing = MachinePciRouting(deviceTree: maps, bus: bus)
    else { return XCTFail() }
    XCTAssertEqual(routing.interrupt(device: 1, pin: 0)?.number, 35)
    XCTAssertEqual(routing.interrupt(device: 1, pin: 0)?.shared, true)
    XCTAssertEqual(routing.interrupt(device: 2, pin: 1)?.number, 36)
    XCTAssertNil(routing.interrupt(device: 3, pin: 0))
    XCTAssertNil(routing.interrupt(device: 1, pin: 1))
  }

  func testAbsentMaskMatchesWholeCells() {
    var tree = flatTree()
    // Rebuild without the mask property: entries then match exact phys.hi,
    // so function 7 no longer matches a function-0 keyed entry... because the
    // child key's function bits differ. The exact device-1 function-0 entry
    // still resolves.
    tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pci@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("interrupt-map", interruptCellsBE(1 << 11, 0, 0, 1, 17, 0, 3, 4))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let bus = nodes.first(where: { $0.interruptMap != nil })?.node,
      let maps = mapSet(blob, nodes)
    else { return XCTFail() }
    if case .decoded = maps.resolve(device: 1, function: 0, pin: 1, bus: bus) {
    } else {
      XCTFail("exact whole-cell match failed")
    }
    if case .none = maps.resolve(device: 1, function: 1, pin: 1, bus: bus) {
    } else {
      XCTFail("whole-cell matching must not strip function bits")
    }
  }

  func testNexusSubstitutionAscendsWithReplacementPin() {
    var tree = flatTree()
    // Add a bridge node whose devices chain through the host nexus phandle
    // 40: device 5 INTA below the bridge reaches the host map as pin 3. The
    // host map does not cover pin 3 for device 5, so substitution re-matches
    // nothing; add a host entry for device 5 pin 3 instead.
    tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pci@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("interrupt-map-mask", interruptCellsBE(0xf800, 0, 0, 7))
    tree.prop(
      "interrupt-map", interruptCellsBE(0 << 11, 0, 0, 3, 17, 0, 9, 4))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(40))
    tree.end()
    tree.begin("bridge@0")
    tree.prop("compatible", Array("pci-bridge\0".utf8))
    tree.prop("interrupt-map", interruptCellsBE(0 << 11, 0, 0, 1, 40, 3))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let bridge = nodes.first(where: {
      $0.interruptMap != nil && $0.interruptMapMask == nil
    })?.node,
      let maps = mapSet(blob, nodes)
    else { return XCTFail() }
    switch maps.resolve(device: 0, function: 0, pin: 1, bus: bridge) {
    case .decoded(.armGic(let gic)):
      XCTAssertEqual(gic.intid, 9 + 32)
    default:
      XCTFail("nexus substitution did not reach the host entry")
    }
  }

  func testNexusCycleIsMalformedNotUnbounded() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pcia")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(40))
    tree.prop("interrupt-map", interruptCellsBE(0 << 11, 0, 0, 1, 41, 1))
    tree.end()
    tree.begin("pcib")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(41))
    tree.prop("interrupt-map", interruptCellsBE(0 << 11, 0, 0, 1, 40, 1))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let first = nodes.first(where: { $0.interruptMap != nil })?.node,
      let maps = mapSet(blob, nodes)
    else { return XCTFail() }
    if case .malformed = maps.resolve(device: 0, function: 0, pin: 1, bus: first) {
    } else {
      XCTFail("cyclic nexus references must fail closed")
    }
  }

  func testTruncatedEntryRejectsTheParse() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pci@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    // Entry promises a three-cell GIC specifier but the map ends early.
    tree.prop("interrupt-map", interruptCellsBE(1 << 11, 0, 0, 1, 17, 0, 3))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    XCTAssertNil(mapSet(blob, nodes))
  }

  func testPinZeroEntryRejectsTheParse() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pci@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("interrupt-map", interruptCellsBE(1 << 11, 0, 0, 0, 17, 0, 3, 8))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    XCTAssertNil(mapSet(blob, nodes))
  }

  func testAmbiguousOverlappingEntriesFailClosed() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pci@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("interrupt-map-mask", interruptCellsBE(0xf800, 0, 0, 7))
    tree.prop(
      "interrupt-map",
      interruptCellsBE(
        1 << 11, 0, 0, 1, 17, 0, 3, 4,
        1 << 11, 0, 0, 1, 17, 0, 4, 4))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let bus = nodes.first(where: { $0.interruptMap != nil })?.node,
      let maps = mapSet(blob, nodes)
    else { return XCTFail() }
    if case .malformed = maps.resolve(device: 1, function: 0, pin: 1, bus: bus) {
    } else {
      XCTFail("overlapping entries must not choose arbitrarily")
    }
  }

  func testBindingSpecificEndControllerPropagatesUnsupported() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("vendor,exotic-irq\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(2))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pci@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("interrupt-map", interruptCellsBE(1 << 11, 0, 0, 1, 17, 5, 4))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let bus = nodes.first(where: { $0.interruptMap != nil })?.node,
      let maps = mapSet(blob, nodes)
    else { return XCTFail() }
    switch maps.resolve(device: 1, function: 0, pin: 1, bus: bus) {
    case .unsupportedBinding(let controller): XCTAssertEqual(controller, 17)
    default: XCTFail("a binding-specific controller must not be guessed")
    }
  }

  func testMalformedEndSpecifierFailsTheRoutingTable() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pci@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    // Type field 9 is not a GIC interrupt class: decoding fails closed.
    tree.prop("interrupt-map", interruptCellsBE(1 << 11, 0, 0, 1, 17, 9, 3, 8))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let bus = nodes.first(where: { $0.interruptMap != nil })?.node,
      let maps = mapSet(blob, nodes)
    else { return XCTFail() }
    XCTAssertNil(MachinePciRouting(deviceTree: maps, bus: bus))
  }
}
