import KCore
import TarwinDevice
import TarwinFirmware
import XCTest

final class FirmwareInterruptMapTests: XCTestCase {
  private func cellsBE(_ values: [UInt32]) -> [UInt8] {
    values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
  }

  private func addGic(_ tree: inout InterruptTree) {
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#address-cells", interruptCellsBE(0))
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
  }

  private func inventory(
    _ tree: InterruptTree
  ) -> (
    blob: InterruptBlob, nodes: [FirmwarePlatformNode],
    controllers: FirmwareInterruptControllerSet, maps: FirmwareInterruptMapSet
  )? {
    let blob = tree.blob()
    guard let nodes = firmwarePlatformNodes(blob),
      let controllers = firmwareInterruptControllers(blob, nodes),
      let maps = FirmwareInterruptMapSet(blob)
    else { return nil }
    return (blob, nodes, controllers, maps)
  }

  private func routedTree(
    map: [UInt8], mask: [UInt8]? = nil, extended: Bool = false,
    deviceHasRegister: Bool = true, explicitParent: Bool = false,
    deviceAddress: UInt32 = 5, nexusPhandle: Bool = false
  ) -> InterruptTree {
    var tree = InterruptTree()
    tree.root()
    addGic(&tree)
    tree.begin("bus")
    tree.prop("#address-cells", interruptCellsBE(1))
    tree.prop("#size-cells", interruptCellsBE(1))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    if nexusPhandle { tree.prop("phandle", interruptCellsBE(40)) }
    if let mask { tree.prop("interrupt-map-mask", mask) }
    tree.prop("interrupt-map", map)
    tree.begin("device@5")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    if deviceHasRegister { tree.prop("reg", interruptCellsBE(deviceAddress, 0x10)) }
    if explicitParent { tree.prop("interrupt-parent", interruptCellsBE(17)) }
    if extended {
      tree.prop("interrupts-extended", interruptCellsBE(40, 7))
    } else if explicitParent {
      tree.prop("interrupts", interruptCellsBE(0, 42, 4))
    } else {
      tree.prop("interrupts", interruptCellsBE(7))
    }
    tree.end()
    tree.end()
    tree.end()
    return tree
  }

  private func directRow(_ number: UInt32) -> [UInt8] {
    interruptCellsBE(5, 7, 17, 0, number, 4)
  }

  func testInterruptMapTranslatesUnitAddressAndSpecifierToController() throws {
    let tree = routedTree(map: directRow(42))
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    XCTAssertEqual(device.interruptUnitAddress, [5])
    // The implicit device-tree parent needs no phandle: this nexus carries
    // none, yet remains the interrupt-domain root for plain `interrupts`.
    XCTAssertNil(maps.interruptParent(for: device))
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts, [
        .armGic(
          FirmwareGicInterrupt(
            interruptClass: .spi, number: 42, intid: 74, trigger: .activeHighLevel))
      ])
    default:
      XCTFail("the nexus row did not translate to the GIC")
    }
  }

  func testMaskAppliesToChildUnitAddressBeforeLookup() throws {
    // The row is for unit addresses 0x50...0x5f. The device's first reg
    // address 0x55 therefore matches after the mask, with no change to the
    // interrupt specifier half of the key.
    let tree = routedTree(
      map: interruptCellsBE(0x50, 7, 17, 0, 43, 4),
      mask: interruptCellsBE(0xf0, 0xff), deviceAddress: 0x55)
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts.count, 1)
      if case .armGic(let gic) = interrupts.first {
        XCTAssertEqual(gic.intid, 75)
      } else {
        XCTFail("the masked row did not decode")
      }
    default:
      XCTFail("the masked key did not match")
    }
  }

  func testFirstRowWithOneMaskedKeyWins() throws {
    let map = interruptCellsBE(
      5, 7, 17, 0, 42, 4,
      5, 7, 17, 0, 43, 4)
    let tree = routedTree(map: map)
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts.count, 1)
      if case .armGic(let gic) = interrupts.first {
        XCTAssertEqual(gic.intid, 74)
      } else {
        XCTFail("the first row did not decode")
      }
    default:
      XCTFail("duplicate masked keys must use firmware order")
    }
  }

  func testCascadeCarriesParentUnitAddressIntoNextNexus() throws {
    var tree = InterruptTree()
    tree.root()
    addGic(&tree)
    tree.begin("upper-nexus")
    tree.prop("#address-cells", interruptCellsBE(2))
    tree.prop("#size-cells", interruptCellsBE(0))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(41))
    tree.prop("interrupt-map", interruptCellsBE(0, 9, 3, 17, 0, 42, 4))
    tree.end()
    tree.begin("bus")
    tree.prop("#address-cells", interruptCellsBE(1))
    tree.prop("#size-cells", interruptCellsBE(1))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(40))
    // Lower child <5, 7> becomes upper child <0, 9>, specifier 3. The two
    // cell parent unit address is what rows variable-width parsing must keep.
    tree.prop("interrupt-map", interruptCellsBE(5, 7, 41, 0, 9, 3))
    tree.begin("device@5")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("reg", interruptCellsBE(5, 0x10))
    tree.prop("interrupts", interruptCellsBE(7))
    tree.end()
    tree.end()
    tree.end()
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts.count, 1)
      if case .armGic(let gic) = interrupts.first {
        XCTAssertEqual(gic.intid, 74)
      } else {
        XCTFail("the cascaded row did not reach the GIC")
      }
    default:
      XCTFail("the cascade did not translate")
    }
  }

  func testInterruptsExtendedUsesNexusWidthThenTranslates() throws {
    let tree = routedTree(map: directRow(44), extended: true, nexusPhandle: true)
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interruptsExtended != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts.count, 1)
      if case .armGic(let gic) = interrupts.first {
        XCTAssertEqual(gic.intid, 76)
      } else {
        XCTFail("the extended interrupt did not decode")
      }
    default:
      XCTFail("the extended interrupt did not translate")
    }
  }

  func testExplicitInterruptParentWinsOverDeviceTreeNexusParent() throws {
    let tree = routedTree(map: directRow(44), explicitParent: true)
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts.count, 1)
      if case .armGic(let gic) = interrupts.first {
        XCTAssertEqual(gic.intid, 74)
      } else {
        XCTFail("the direct controller interrupt did not decode")
      }
    default:
      XCTFail("an explicit parent must bypass nexus translation")
    }
  }

  func testNoMatchingRowProducesNoInterruptResource() throws {
    let tree = routedTree(map: interruptCellsBE(6, 7, 17, 0, 42, 4))
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertTrue(interrupts.isEmpty)
    default:
      XCTFail("an unrouted specifier must not use its child-domain number")
    }
  }

  func testMissingChildUnitAddressProducesNoInterruptResource() throws {
    let tree = routedTree(map: directRow(42), deviceHasRegister: false)
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertTrue(interrupts.isEmpty)
    default:
      XCTFail("a missing child unit address must not match a zero address")
    }
  }

  func testTruncatedVariableWidthRowProducesNoInterruptResource() throws {
    // The GIC's three-cell parent specifier is truncated by one cell.
    let tree = routedTree(map: interruptCellsBE(5, 7, 17, 0, 42))
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertTrue(interrupts.isEmpty)
    default:
      XCTFail("a truncated row must not be partly decoded")
    }
  }

  func testWrongMaskShapeProducesNoInterruptResource() throws {
    let tree = routedTree(map: directRow(42), mask: interruptCellsBE(0xff))
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertTrue(interrupts.isEmpty)
    default:
      XCTFail("a mask of the wrong width must not be applied")
    }
  }

  func testNexusCycleProducesNoInterruptResourceRatherThanUnboundedWork() throws {
    var tree = InterruptTree()
    tree.root()
    addGic(&tree)
    tree.begin("upper")
    tree.prop("#address-cells", interruptCellsBE(1))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(41))
    tree.prop("interrupt-map", interruptCellsBE(9, 3, 40, 5, 7))
    tree.end()
    tree.begin("bus")
    tree.prop("#address-cells", interruptCellsBE(1))
    tree.prop("#size-cells", interruptCellsBE(1))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(40))
    tree.prop("interrupt-map", interruptCellsBE(5, 7, 41, 9, 3))
    tree.begin("device@5")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("reg", interruptCellsBE(5, 0x10))
    tree.prop("interrupts", interruptCellsBE(7))
    tree.end()
    tree.end()
    tree.end()
    let (blob, nodes, controllers, maps) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.interrupts != nil })
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: controllers, interruptMaps: maps)
    {
    case .decoded(let interrupts):
      XCTAssertTrue(interrupts.isEmpty)
    default:
      XCTFail("a nexus cycle must not loop forever or produce a route")
    }
  }

  /// Enumeration-scale shape: translating one specifier probes the nexus's
  /// sorted key index. It must not scan unrelated rows in the same map.
  func testInterruptMapLookupDoesNotScanUnrelatedRows() throws {
    func denseNexus(_ count: Int) throws -> FirmwareInterruptMapNexus {
      var cells: [UInt32] = []
      for address in UInt32(0)..<UInt32(count) {
        cells += [address, 7, 17, 0, 10, 4]
      }
      var tree = InterruptTree()
      tree.root()
      addGic(&tree)
      tree.begin("bus")
      tree.prop("#address-cells", interruptCellsBE(1))
      tree.prop("#size-cells", interruptCellsBE(1))
      tree.prop("#interrupt-cells", interruptCellsBE(1))
      tree.prop("phandle", interruptCellsBE(40))
      tree.prop("interrupt-map", cellsBE(cells))
      tree.end()
      tree.end()
      let blob = tree.blob()
      let maps = try XCTUnwrap(FirmwareInterruptMapSet(blob))
      return try XCTUnwrap(maps.nexuses.first)
    }
    func measure(_ count: Int) throws -> UInt64 {
      let nexus = try denseNexus(count)
      let address = [UInt32(count - 1)]
      var best = UInt64.max
      for _ in 0..<5 {
        var time = timespec()
        clock_gettime(CLOCK_MONOTONIC, &time)
        let start = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
        for _ in 0..<20_000 {
          precondition(nexus.row(childAddress: address, childSpecifier: [7]) != nil)
        }
        clock_gettime(CLOCK_MONOTONIC, &time)
        let end = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
        best = min(best, end - start)
      }
      return best
    }
    let small = try measure(16)
    let large = try measure(2048)
    print(
      "interrupt-map lookup benchmark: \(small) ns at 16 rows, \(large) ns at 2,048 rows")
    XCTAssertLessThanOrEqual(
      large, small * 8 + 1_000_000, "interrupt-map lookup grew with unrelated rows")
  }
}
