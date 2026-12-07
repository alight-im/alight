import TarwinPowerFirmware
import XCTest

private enum GPIOControlledClockDecodeTestError: Error, Equatable {
  case links(DeviceTreeFirmwareLinkFailure)
  case clocks(DeviceTreeGPIOControlledClockFailure)
}

private struct DecodedGPIOControlledClocks {
  var blob: TreeBlob
  var rows: [DeviceTreeGPIOControlledClock]
  var gpioProviderCount: Int
}

private func gpioControllerNode(
  _ name: String = "gpio@0", handle: UInt32 = 99, cells: UInt32 = 2,
  status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("phandle", .cells([handle])),
    ("gpio-controller", .empty),
    ("#gpio-cells", .cells([cells])),
  ]
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func simpleClockNode(
  _ name: String, handle: UInt32, cells: UInt32 = 0
) -> TreeNode {
  TreeNode(
    name,
    [
      ("compatible", .text("fixed-clock")),
      ("phandle", .cells([handle])),
      ("#clock-cells", .cells([cells])),
      ("clock-frequency", .cells([24_000_000])),
    ])
}

private func gateClockNode(
  _ name: String = "gate-clock", handle: UInt32 = 10,
  parentTuple: [UInt32]? = [1], gpioTuple: [UInt32]? = [99, 5, 0],
  status: String? = nil, extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .text("gpio-gate-clock")),
    ("phandle", .cells([handle])),
    ("#clock-cells", .cells([0])),
  ]
  if let parentTuple { properties.append(("clocks", .cells(parentTuple))) }
  if let gpioTuple { properties.append(("enable-gpios", .cells(gpioTuple))) }
  if let status { properties.append(("status", .text(status))) }
  properties += extraProperties
  return TreeNode(name, properties)
}

private func muxClockNode(
  _ name: String = "mux-clock", handle: UInt32 = 11,
  parentTuples: [UInt32]? = [1, 2], gpioTuple: [UInt32]? = [99, 6, 1],
  status: String? = nil, extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .text("gpio-mux-clock")),
    ("phandle", .cells([handle])),
    ("#clock-cells", .cells([0])),
  ]
  if let parentTuples { properties.append(("clocks", .cells(parentTuples))) }
  if let gpioTuple { properties.append(("select-gpios", .cells(gpioTuple))) }
  if let status { properties.append(("status", .text(status))) }
  properties += extraProperties
  return TreeNode(name, properties)
}

private func decodeGPIOControlledClocks(
  _ root: TreeNode,
  providerCapacity: Int = 256,
  referenceCapacity: Int = 512,
  gpioProviderCapacity: Int = 64,
  rowCapacity: Int = 256,
  scratchCapacity: Int = 16
) throws -> DecodedGPIOControlledClocks {
  let blob = flatten(root)
  let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: providerCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: referenceCapacity)
  let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: scratchCapacity)
  let gpioProviders = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: gpioProviderCapacity)
  let rows = UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClock>.allocate(capacity: rowCapacity)
  let clockScratch = UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClockScanFrame>.allocate(capacity: scratchCapacity)
  defer {
    providers.deallocate()
    references.deallocate()
    linkScratch.deallocate()
    gpioProviders.deallocate()
    rows.deallocate()
    clockScratch.deallocate()
  }
  switch deviceTreeClocks(
    blob, providers: providers, references: references, scratchNodes: linkScratch)
  {
  case .failure(let failure): throw GPIOControlledClockDecodeTestError.links(failure)
  case .success(let tables):
    let decoded = deviceTreeGPIOControlledClocks(
      blob,
      clockProviders: UnsafeBufferPointer(
        start: providers.baseAddress, count: tables.providerCount),
      into: rows, gpioProviders: gpioProviders, scratchNodes: clockScratch)
    switch decoded {
    case .failure(let failure): throw GPIOControlledClockDecodeTestError.clocks(failure)
    case .success(let gpioTables):
      return DecodedGPIOControlledClocks(
        blob: blob, rows: Array(rows[0..<gpioTables.clockCount]),
        gpioProviderCount: gpioTables.gpioProviderCount)
    }
  }
}

private func manualGPIOControlledClock(handle: UInt32) -> DeviceTreeGPIOControlledClock {
  DeviceTreeGPIOControlledClock(
    kind: .gate, nodeNameOffset: 0, nodeNameLength: 0, handle: handle, enabled: false,
    gpioProviderNameOffset: 0, gpioProviderNameLength: 0, gpioProviderHandle: 99,
    gpioSpecifierOffset: 0, gpioSpecifierCells: 2,
    control: .gate(parent: nil))
}

final class DeviceTreeGPIOControlledClockTests: XCTestCase {
  func testGateAndMuxDecodeExactParentAndGPIOEvidenceInTreeOrder() throws {
    let tree = TreeNode(
      "", [],
      [
        simpleClockNode("osc-a", handle: 1),
        simpleClockNode("osc-b", handle: 2),
        gpioControllerNode(),
        gateClockNode(),
        muxClockNode(),
      ])
    let decoded = try decodeGPIOControlledClocks(tree)

    XCTAssertEqual(decoded.gpioProviderCount, 1)
    XCTAssertEqual(decoded.rows.count, 2)
    XCTAssertEqual(decoded.rows[0].kind, .gate)
    XCTAssertTrue(decoded.rows[0].nodeIsNamed("gate-clock", in: decoded.blob))
    XCTAssertTrue(decoded.rows[0].gpioProviderIsNamed("gpio@0", in: decoded.blob))
    XCTAssertEqual(decoded.rows[0].gpioSpecifierCell(decoded.blob, at: 0), 5)
    XCTAssertEqual(decoded.rows[0].gpioIsActiveLow(decoded.blob), false)
    guard case .gate(let parent) = decoded.rows[0].control,
      let parent, parent.handle == 1, parent.specifierCells == 0
    else {
      XCTFail("gate row did not preserve its one parent")
      return
    }

    XCTAssertEqual(decoded.rows[1].kind, .mux)
    XCTAssertEqual(decoded.rows[1].gpioSpecifierCell(decoded.blob, at: 0), 6)
    XCTAssertEqual(decoded.rows[1].gpioIsActiveLow(decoded.blob), true)
    guard case .mux(let first, let second) = decoded.rows[1].control else {
      XCTFail("mux row did not preserve two parents")
      return
    }
    XCTAssertEqual(first.handle, 1)
    XCTAssertEqual(second.handle, 2)
  }

  func testGateWithoutParentAndVariableWidthParentsRemainExact() throws {
    let controller = TreeNode(
      "clock-controller",
      [
        ("phandle", .cells([8])), ("#clock-cells", .cells([2])),
      ])
    let tree = TreeNode(
      "", [],
      [
        controller,
        gpioControllerNode(cells: 3),
        gateClockNode(
          "root-gate", handle: 10, parentTuple: nil, gpioTuple: [99, 3, 1, 0]),
        muxClockNode(
          "wide-mux", handle: 11, parentTuples: [8, 41, 42, 8, 43, 44],
          gpioTuple: [99, 7, 0, 1]),
      ])
    let decoded = try decodeGPIOControlledClocks(tree)

    XCTAssertEqual(decoded.rows.count, 2)
    guard case .gate(let missing) = decoded.rows[0].control else {
      XCTFail("root gate did not decode as a gate")
      return
    }
    XCTAssertNil(missing)
    guard case .mux(let first, let second) = decoded.rows[1].control else {
      XCTFail("wide mux did not decode as a mux")
      return
    }
    XCTAssertEqual(first.specifierCell(decoded.blob, at: 0), 41)
    XCTAssertEqual(first.specifierCell(decoded.blob, at: 1), 42)
    XCTAssertNil(first.specifierCell(decoded.blob, at: 2))
    XCTAssertEqual(second.specifierCell(decoded.blob, at: 0), 43)
    XCTAssertEqual(second.specifierCell(decoded.blob, at: 1), 44)
  }

  func testDisabledRowsRemainVisibleButDisabledEndpointsAreMalformed() throws {
    let tree = TreeNode(
      "", [],
      [
        simpleClockNode("osc-a", handle: 1),
        simpleClockNode("osc-b", handle: 2),
        gpioControllerNode(),
        gateClockNode(status: "disabled"),
      ])
    let decoded = try decodeGPIOControlledClocks(tree)
    XCTAssertEqual(decoded.rows.count, 1)
    XCTAssertFalse(decoded.rows[0].enabled)

    let disabledGPIO = TreeNode(
      "", [],
      [
        simpleClockNode("osc-a", handle: 1),
        gpioControllerNode(status: "disabled"),
        gateClockNode(),
      ])
    XCTAssertThrowsError(try decodeGPIOControlledClocks(disabledGPIO)) {
      XCTAssertEqual($0 as? GPIOControlledClockDecodeTestError, .clocks(.malformedClock))
    }
  }

  func testMalformedShapesFailClosed() throws {
    func refuses(_ clock: TreeNode, _ failure: DeviceTreeGPIOControlledClockFailure) {
      let tree = TreeNode(
        "", [],
        [
          simpleClockNode("osc-a", handle: 1),
          simpleClockNode("osc-b", handle: 2),
          gpioControllerNode(),
          clock,
        ])
      XCTAssertThrowsError(try decodeGPIOControlledClocks(tree)) {
        XCTAssertEqual($0 as? GPIOControlledClockDecodeTestError, .clocks(failure))
      }
    }

    refuses(gateClockNode(gpioTuple: nil), .malformedClock)
    refuses(gateClockNode(gpioTuple: [99, 5]), .malformedClock)
    refuses(gateClockNode(parentTuple: [1, 2]), .malformedClock)
    refuses(muxClockNode(parentTuples: [1]), .malformedClock)
    refuses(muxClockNode(parentTuples: nil), .malformedClock)
    refuses(muxClockNode(gpioTuple: nil), .malformedClock)
    refuses(
      muxClockNode(extraProperties: [("clock-output-names", .text("mux"))]),
      .malformedClock)
    refuses(gateClockNode(extraProperties: [("gpio-controller", .empty)]), .malformedClock)
    refuses(muxClockNode(extraProperties: [("#gpio-cells", .cells([2]))]), .malformedClock)
  }

  func testCapacityFailureLeavesRowsUntouched() throws {
    let tree = TreeNode(
      "", [],
      [
        simpleClockNode("osc-a", handle: 1),
        gpioControllerNode(),
        gateClockNode(),
      ])
    let blob = flatten(tree)
    let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 4)
    let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: 4)
    let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 8)
    let gpioProviders = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 2)
    let rows = UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClock>.allocate(capacity: 1)
    let clockScratch = UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClockScanFrame>.allocate(capacity: 8)
    defer {
      providers.deallocate()
      references.deallocate()
      linkScratch.deallocate()
      gpioProviders.deallocate()
      rows.deallocate()
      clockScratch.deallocate()
    }
    let sentinel = manualGPIOControlledClock(handle: 77)
    rows.initializeElement(at: 0, to: sentinel)
    guard case .success(let tables) = deviceTreeClocks(
      blob, providers: providers, references: references, scratchNodes: linkScratch)
    else {
      XCTFail("valid generic clock links refused")
      return
    }
    let decoded = deviceTreeGPIOControlledClocks(
      blob,
      clockProviders: UnsafeBufferPointer(start: providers.baseAddress, count: tables.providerCount),
      into: UnsafeMutableBufferPointer(start: rows.baseAddress, count: 0),
      gpioProviders: gpioProviders, scratchNodes: clockScratch)
    XCTAssertEqual(decoded.failure, .capacity)
    XCTAssertEqual(rows[0], sentinel)
  }

  /// Decoding scans the tree a constant number of times, so per-row cost
  /// stays level as the GPIO-controlled clock population grows.
  func testGPIOControlledClockDecodeScalesWithoutHistoryGrowth() throws {
    func makeTree(_ count: Int) -> TreeNode {
      TreeNode(
        "", [],
        [
          simpleClockNode("osc-a", handle: 1),
          simpleClockNode("osc-b", handle: 2),
          gpioControllerNode(),
        ] + (0..<count).map { index in
          if (index & 1) == 0 {
            gateClockNode(
              "gate\(index)", handle: UInt32(10 + index),
              parentTuple: [1], gpioTuple: [99, UInt32(index % 32), 0])
          } else {
            muxClockNode(
              "mux\(index)", handle: UInt32(10 + index),
              parentTuples: [1, 2], gpioTuple: [99, UInt32(index % 32), 1])
          }
        })
    }
    func measure(_ count: Int) throws -> Double {
      let tree = makeTree(count)
      let blob = flatten(tree)
      let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: count + 2)
      let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: count * 2 + 2)
      let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 8)
      let gpioProviders = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 2)
      let rows = UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClock>.allocate(capacity: count)
      let clockScratch = UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClockScanFrame>.allocate(capacity: 8)
      defer {
        providers.deallocate()
        references.deallocate()
        linkScratch.deallocate()
        gpioProviders.deallocate()
        rows.deallocate()
        clockScratch.deallocate()
      }
      guard case .success(let tables) = deviceTreeClocks(
        blob, providers: providers, references: references, scratchNodes: linkScratch)
      else {
        XCTFail("scale fixture links refused")
        return .infinity
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let decoded = deviceTreeGPIOControlledClocks(
          blob,
          clockProviders: UnsafeBufferPointer(
            start: providers.baseAddress, count: tables.providerCount),
          into: rows, gpioProviders: gpioProviders, scratchNodes: clockScratch)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try decoded.get().clockCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try measure(64)
    let large = try measure(1_024)
    print("devicetree GPIO-controlled clocks: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 4)
  }
}
