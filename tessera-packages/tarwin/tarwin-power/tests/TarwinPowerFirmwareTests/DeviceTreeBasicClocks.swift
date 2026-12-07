import TarwinPowerFirmware
import XCTest

private enum BasicClockDecodeTestError: Error, Equatable {
  case links(DeviceTreeFirmwareLinkFailure)
  case clocks(DeviceTreeBasicClockFailure)
  case resolution(DeviceTreeBasicClockRateResolutionFailure)
}

private struct DecodedBasicClocks {
  var blob: TreeBlob
  var rows: [DeviceTreeBasicClock]
}

private func fixedClockNode(
  _ name: String, handle: UInt32, frequency: UInt32?,
  accuracy: UInt32? = nil, outputName: String? = nil, status: String? = nil,
  cells: UInt32 = 0, extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .text("fixed-clock")),
    ("#clock-cells", .cells([cells])),
    ("phandle", .cells([handle])),
  ]
  if let frequency { properties.append(("clock-frequency", .cells([frequency]))) }
  if let accuracy { properties.append(("clock-accuracy", .cells([accuracy]))) }
  if let outputName { properties.append(("clock-output-names", .text(outputName))) }
  if let status { properties.append(("status", .text(status))) }
  properties += extraProperties
  return TreeNode(name, properties)
}

private func factorClockNode(
  _ name: String, handle: UInt32, parentTuple: [UInt32], multiplier: UInt32?, divider: UInt32?,
  outputName: String? = nil, status: String? = nil, cells: UInt32 = 0,
  extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .text("fixed-factor-clock")),
    ("#clock-cells", .cells([cells])),
    ("phandle", .cells([handle])),
    ("clocks", .cells(parentTuple)),
  ]
  if let multiplier { properties.append(("clock-mult", .cells([multiplier]))) }
  if let divider { properties.append(("clock-div", .cells([divider]))) }
  if let outputName { properties.append(("clock-output-names", .text(outputName))) }
  if let status { properties.append(("status", .text(status))) }
  properties += extraProperties
  return TreeNode(name, properties)
}

private func decodeBasicClocks(
  _ root: TreeNode, providerCapacity: Int = 256, referenceCapacity: Int = 256,
  rowCapacity: Int = 256, scratchCapacity: Int = 16
) throws -> DecodedBasicClocks {
  let blob = flatten(root)
  let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: providerCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: referenceCapacity)
  let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: scratchCapacity)
  let rows = UnsafeMutableBufferPointer<DeviceTreeBasicClock>.allocate(capacity: rowCapacity)
  let clockScratch = UnsafeMutableBufferPointer<DeviceTreeBasicClockScanFrame>.allocate(capacity: scratchCapacity)
  defer {
    providers.deallocate()
    references.deallocate()
    linkScratch.deallocate()
    rows.deallocate()
    clockScratch.deallocate()
  }
  let links = deviceTreeClocks(
    blob, providers: providers, references: references, scratchNodes: linkScratch)
  let providerCount: Int
  switch links {
  case .failure(let failure): throw BasicClockDecodeTestError.links(failure)
  case .success(let tables): providerCount = tables.providerCount
  }
  let decoded = deviceTreeBasicClocks(
    blob,
    providers: UnsafeBufferPointer(start: providers.baseAddress, count: providerCount),
    into: rows, scratchNodes: clockScratch)
  switch decoded {
  case .failure(let failure): throw BasicClockDecodeTestError.clocks(failure)
  case .success(let count): return DecodedBasicClocks(blob: blob, rows: Array(rows[0..<count]))
  }
}

private func resolveBasicClockRates(
  _ rows: [DeviceTreeBasicClock]
) throws -> [DeviceTreeBasicClockRateResolution] {
  try rows.withUnsafeBufferPointer { rowBuffer in
    let count = rowBuffer.count
    let resolutions = UnsafeMutableBufferPointer<DeviceTreeBasicClockRateResolution>.allocate(capacity: count)
    let order = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
    let chain = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
    let state = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count)
    defer {
      resolutions.deallocate()
      order.deallocate()
      chain.deallocate()
      state.deallocate()
    }
    switch deviceTreeResolveBasicClockRates(
      rows: rowBuffer, into: resolutions, handleOrder: order, chain: chain, state: state)
    {
    case .failure(let failure): throw BasicClockDecodeTestError.resolution(failure)
    case .success(let written): return Array(resolutions[0..<written])
    }
  }
}

private func manualBasicClock(
  handle: UInt32, enabled: Bool = true, rate: DeviceTreeBasicClockRate
) -> DeviceTreeBasicClock {
  DeviceTreeBasicClock(
    nodeNameOffset: 0, nodeNameLength: 0, handle: handle, enabled: enabled,
    outputNameOffset: 0, outputNameLength: 0, rate: rate)
}

final class DeviceTreeBasicClockTests: XCTestCase {
  func testFixedAndFactorClocksDecodeExactRateEvidenceInTreeOrder() throws {
    let tree = TreeNode(
      "", [],
      [
        fixedClockNode(
          "clock-25000000", handle: 1, frequency: 25_000_000,
          accuracy: 50, outputName: "osc"),
        factorClockNode(
          "clock-factor", handle: 2, parentTuple: [1], multiplier: 3, divider: 7,
          outputName: "osc-x3d7"),
        fixedClockNode(
          "disabled-clock", handle: 3, frequency: 12_000_000, status: "disabled"),
      ])
    let decoded = try decodeBasicClocks(tree)

    XCTAssertEqual(decoded.rows.count, 3)
    XCTAssertTrue(decoded.rows[0].nodeIsNamed("clock-25000000", in: decoded.blob))
    XCTAssertTrue(decoded.rows[0].outputIsNamed("osc", in: decoded.blob))
    XCTAssertEqual(
      decoded.rows[0].rate, .fixed(frequencyHz: 25_000_000, accuracyPPB: 50))
    XCTAssertTrue(decoded.rows[1].nodeIsNamed("clock-factor", in: decoded.blob))
    guard case .fixedFactor(let parent, _, let specifierCells, let multiplier, let divider) = decoded.rows[1].rate
    else {
      XCTFail("factor row did not preserve factor rate evidence")
      return
    }
    XCTAssertEqual(parent, 1)
    XCTAssertEqual(specifierCells, 0)
    XCTAssertEqual(multiplier, 3)
    XCTAssertEqual(divider, 7)
    XCTAssertNil(decoded.rows[1].factorParentSpecifierCell(decoded.blob, at: 0))
    XCTAssertEqual(decoded.rows[1].factorRateHz(parentHz: 100_000_000), 42_857_142)
    XCTAssertEqual(decoded.rows[2].handle, 3)
    XCTAssertFalse(decoded.rows[2].enabled)
  }

  func testFixedFactorPreservesNonzeroWidthParentSpecifierCells() throws {
    let parent = TreeNode(
      "clock-controller",
      [
        ("#clock-cells", .cells([2])), ("phandle", .cells([9])),
      ])
    let factor = factorClockNode(
      "factor", handle: 10, parentTuple: [9, 44, 77], multiplier: 5, divider: 2)
    let decoded = try decodeBasicClocks(TreeNode("", [], [parent, factor]))

    XCTAssertEqual(decoded.rows.count, 1)
    XCTAssertEqual(decoded.rows[0].factorParentSpecifierCell(decoded.blob, at: 0), 44)
    XCTAssertEqual(decoded.rows[0].factorParentSpecifierCell(decoded.blob, at: 1), 77)
    XCTAssertNil(decoded.rows[0].factorParentSpecifierCell(decoded.blob, at: 2))
  }

  func testZeroMultiplierIsBindingEvidenceAndProducesZeroRate() throws {
    let tree = TreeNode(
      "", [],
      [
        fixedClockNode("parent", handle: 1, frequency: 1),
        factorClockNode("factor", handle: 2, parentTuple: [1], multiplier: 0, divider: 7),
      ])
    let decoded = try decodeBasicClocks(tree)
    XCTAssertEqual(decoded.rows.count, 2)
    XCTAssertEqual(decoded.rows[1].factorRateHz(parentHz: 100_000_000), 0)
  }

  func testRateResolutionFollowsAChainOnceAndPreservesRowOrder() throws {
    let tree = TreeNode(
      "", [],
      [
        factorClockNode("leaf", handle: 3, parentTuple: [2], multiplier: 5, divider: 4),
        fixedClockNode("osc", handle: 1, frequency: 24_000_000),
        factorClockNode("middle", handle: 2, parentTuple: [1], multiplier: 3, divider: 2),
      ])
    let decoded = try decodeBasicClocks(tree)

    let resolved = try resolveBasicClockRates(decoded.rows)
    XCTAssertEqual(resolved, [
      .resolved(rateHz: 45_000_000),
      .resolved(rateHz: 24_000_000),
      .resolved(rateHz: 36_000_000),
    ])
  }

  func testRateResolutionReportsExternalParentAndDisabledRowsExactly() throws {
    let controller = TreeNode(
      "clock-controller", [("#clock-cells", .cells([1])), ("phandle", .cells([9]))])
    let factor = factorClockNode(
      "factor", handle: 10, parentTuple: [9, 0], multiplier: 2, divider: 1)
    let decoded = try decodeBasicClocks(TreeNode("", [], [controller, factor]))
    XCTAssertEqual(try resolveBasicClockRates(decoded.rows), [.externalParent(handle: 9)])

    let disabled = manualBasicClock(
      handle: 2, enabled: false, rate: .fixed(frequencyHz: 12_000_000, accuracyPPB: nil))
    XCTAssertEqual(try resolveBasicClockRates([disabled]), [.disabled])
  }

  func testRateResolutionFailsFactorCyclesClosed() throws {
    let tree = TreeNode(
      "", [],
      [
        factorClockNode("first", handle: 1, parentTuple: [2], multiplier: 1, divider: 1),
        factorClockNode("second", handle: 2, parentTuple: [1], multiplier: 1, divider: 1),
      ])
    let decoded = try decodeBasicClocks(tree)
    XCTAssertEqual(try resolveBasicClockRates(decoded.rows), [.cyclic, .cyclic])
  }

  func testRateResolutionOverflowPropagatesDownstreamWithoutWrapping() throws {
    let rows = [
      manualBasicClock(handle: 1, rate: .fixed(frequencyHz: .max, accuracyPPB: nil)),
      manualBasicClock(
        handle: 2,
        rate: .fixedFactor(
          parentHandle: 1, parentSpecifierOffset: 0, parentSpecifierCells: 0,
          multiplier: .max, divider: 1)),
      manualBasicClock(
        handle: 3,
        rate: .fixedFactor(
          parentHandle: 2, parentSpecifierOffset: 0, parentSpecifierCells: 0,
          multiplier: .max, divider: 1)),
      manualBasicClock(
        handle: 4,
        rate: .fixedFactor(
          parentHandle: 3, parentSpecifierOffset: 0, parentSpecifierCells: 0,
          multiplier: 0, divider: 7)),
    ]

    let resolved = try resolveBasicClockRates(rows)
    guard case .resolved(let firstFactored) = resolved[1] else {
      XCTFail("the first in-range factor row did not resolve")
      return
    }
    XCTAssertEqual(firstFactored, UInt64(UInt32.max) * UInt64(UInt32.max))
    XCTAssertEqual(resolved[2], .unrepresentable)
    XCTAssertEqual(resolved[3], .unrepresentable)
  }

  func testRateResolutionRejectsContradictoryRowsBeforePublication() throws {
    let duplicate = manualBasicClock(
      handle: 1, rate: .fixed(frequencyHz: 1, accuracyPPB: nil))
    XCTAssertThrowsError(try resolveBasicClockRates([duplicate, duplicate])) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .resolution(.malformedRows))
    }

    let zeroDivider = manualBasicClock(
      handle: 2,
      rate: .fixedFactor(
        parentHandle: 1, parentSpecifierOffset: 0, parentSpecifierCells: 0,
        multiplier: 1, divider: 0))
    XCTAssertThrowsError(try resolveBasicClockRates([zeroDivider])) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .resolution(.malformedRows))
    }
  }

  /// Resolution walks every edge once and uses sorted-handle lookup, so its
  /// per-row cost stays bounded as long firmware clock chains grow.
  func testBasicClockRateResolutionScalesWithoutHistoryGrowth() throws {
    func rows(_ count: Int) -> [DeviceTreeBasicClock] {
      var made = [
        manualBasicClock(handle: 1, rate: .fixed(frequencyHz: 24_000_000, accuracyPPB: nil))
      ]
      for index in 1..<count {
        made.append(
          manualBasicClock(
            handle: UInt32(index + 1),
            rate: .fixedFactor(
              parentHandle: UInt32(index), parentSpecifierOffset: 0, parentSpecifierCells: 0,
              multiplier: 1, divider: 1)))
      }
      return made.reversed()
    }
    func measure(_ count: Int) throws -> Double {
      let input = rows(count)
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let resolved = try resolveBasicClockRates(input)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(resolved.count, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try measure(64)
    let large = try measure(1_024)
    print("devicetree basic-clock rate resolution: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 4)
  }

  func testFactorRateDivisionIsExactAndNeverWraps() throws {
    let row = DeviceTreeBasicClock(
      nodeNameOffset: 0, nodeNameLength: 0, handle: 1, enabled: true,
      outputNameOffset: 0, outputNameLength: 0,
      rate: .fixedFactor(
        parentHandle: 2, parentSpecifierOffset: 0, parentSpecifierCells: 0,
        multiplier: 2, divider: 2))
    XCTAssertEqual(row.factorRateHz(parentHz: .max), .max)

    let overflowing = DeviceTreeBasicClock(
      nodeNameOffset: 0, nodeNameLength: 0, handle: 1, enabled: true,
      outputNameOffset: 0, outputNameLength: 0,
      rate: .fixedFactor(
        parentHandle: 2, parentSpecifierOffset: 0, parentSpecifierCells: 0,
        multiplier: .max, divider: 1))
    XCTAssertNil(overflowing.factorRateHz(parentHz: .max))

    let invalidDivider = DeviceTreeBasicClock(
      nodeNameOffset: 0, nodeNameLength: 0, handle: 1, enabled: true,
      outputNameOffset: 0, outputNameLength: 0,
      rate: .fixedFactor(
        parentHandle: 2, parentSpecifierOffset: 0, parentSpecifierCells: 0,
        multiplier: 1, divider: 0))
    XCTAssertNil(invalidDivider.factorRateHz(parentHz: 100))
  }

  func testMissingWrongOrContradictoryBindingPropertiesFailClosed() throws {
    let missingFrequency = TreeNode(
      "", [],
      [fixedClockNode("clock", handle: 1, frequency: nil)])
    XCTAssertThrowsError(try decodeBasicClocks(missingFrequency)) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .clocks(.malformedClock))
    }

    let nonzeroCells = TreeNode(
      "", [],
      [fixedClockNode("clock", handle: 1, frequency: 1, cells: 1)])
    XCTAssertThrowsError(try decodeBasicClocks(nonzeroCells)) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .clocks(.malformedClock))
    }

    let zeroDivider = TreeNode(
      "", [],
      [
        fixedClockNode("parent", handle: 1, frequency: 1),
        factorClockNode("factor", handle: 2, parentTuple: [1], multiplier: 1, divider: 0),
      ])
    XCTAssertThrowsError(try decodeBasicClocks(zeroDivider)) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .clocks(.malformedClock))
    }

    let extraCompatible = TreeNode(
      "", [],
      [
        TreeNode(
          "clock",
          [
            ("compatible", .texts(["fixed-clock", "extra"])),
            ("#clock-cells", .cells([0])), ("phandle", .cells([1])),
            ("clock-frequency", .cells([1])),
          ]),
      ])
    XCTAssertThrowsError(try decodeBasicClocks(extraCompatible)) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .clocks(.malformedClock))
    }
  }

  func testMultipleParentsSelfReferenceAndBadOutputNamesFailClosed() throws {
    let twoParents = TreeNode(
      "", [],
      [
        fixedClockNode("parent", handle: 1, frequency: 1),
        factorClockNode("factor", handle: 2, parentTuple: [1, 1], multiplier: 1, divider: 1),
      ])
    XCTAssertThrowsError(try decodeBasicClocks(twoParents)) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .clocks(.malformedClock))
    }

    let selfParent = TreeNode(
      "", [],
      [factorClockNode("factor", handle: 2, parentTuple: [2], multiplier: 1, divider: 1)])
    XCTAssertThrowsError(try decodeBasicClocks(selfParent)) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .clocks(.malformedClock))
    }

    let additionalProperty = TreeNode(
      "", [],
      [
        fixedClockNode(
          "clock", handle: 1, frequency: 1,
          extraProperties: [("vendor,unregistered-rate", .cells([1]))]),
      ])
    XCTAssertThrowsError(try decodeBasicClocks(additionalProperty)) {
      XCTAssertEqual($0 as? BasicClockDecodeTestError, .clocks(.malformedClock))
    }
  }

  func testEmptyOutputNameIsDistinctFromOmission() throws {
    let tree = TreeNode(
      "", [],
      [
        fixedClockNode("empty-output", handle: 1, frequency: 1, outputName: ""),
        fixedClockNode("omitted-output", handle: 2, frequency: 1),
      ])
    let decoded = try decodeBasicClocks(tree)
    XCTAssertTrue(decoded.rows[0].hasOutputName)
    XCTAssertEqual(decoded.rows[0].outputNameLength, 0)
    XCTAssertTrue(decoded.rows[0].outputIsNamed("", in: decoded.blob))
    XCTAssertFalse(decoded.rows[1].hasOutputName)
    XCTAssertFalse(decoded.rows[1].outputIsNamed("", in: decoded.blob))
  }

  func testCapacityFailureLeavesRowsUntouched() throws {
    let tree = TreeNode(
      "", [],
      [fixedClockNode("clock", handle: 1, frequency: 1)])
    let blob = flatten(tree)
    let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 4)
    let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: 4)
    let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 8)
    let rows = UnsafeMutableBufferPointer<DeviceTreeBasicClock>.allocate(capacity: 1)
    let clockScratch = UnsafeMutableBufferPointer<DeviceTreeBasicClockScanFrame>.allocate(capacity: 8)
    defer {
      providers.deallocate()
      references.deallocate()
      linkScratch.deallocate()
      rows.deallocate()
      clockScratch.deallocate()
    }
    let sentinel = DeviceTreeBasicClock(
      nodeNameOffset: 99, nodeNameLength: 1, handle: 99, enabled: false,
      outputNameOffset: 0, outputNameLength: 0,
      rate: .fixed(frequencyHz: 99, accuracyPPB: nil))
    rows.initializeElement(at: 0, to: sentinel)
    guard case .success(let tables) = deviceTreeClocks(
      blob, providers: providers, references: references, scratchNodes: linkScratch)
    else {
      XCTFail("valid generic clock links refused")
      return
    }
    let decoded = deviceTreeBasicClocks(
      blob,
      providers: UnsafeBufferPointer(start: providers.baseAddress, count: tables.providerCount),
      into: UnsafeMutableBufferPointer(start: rows.baseAddress, count: 0),
      scratchNodes: clockScratch)
    XCTAssertEqual(decoded.failure, .capacity)
    XCTAssertEqual(rows[0], sentinel)
  }

  /// Decoding scans the tree a constant number of times, so per-row cost
  /// stays level as firmware clock population grows.
  func testBasicClockDecodeScalesWithoutHistoryGrowth() throws {
    func makeTree(_ count: Int) -> TreeNode {
      TreeNode(
        "", [],
        (0..<count).map {
          fixedClockNode("clock\($0)", handle: UInt32($0 + 1), frequency: UInt32(1_000_000 + $0))
        })
    }
    func measure(_ count: Int) throws -> Double {
      let tree = makeTree(count)
      let blob = flatten(tree)
      let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: count)
      let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: 1)
      let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 8)
      let rows = UnsafeMutableBufferPointer<DeviceTreeBasicClock>.allocate(capacity: count)
      let clockScratch = UnsafeMutableBufferPointer<DeviceTreeBasicClockScanFrame>.allocate(capacity: 8)
      defer {
        providers.deallocate()
        references.deallocate()
        linkScratch.deallocate()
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
        let decoded = deviceTreeBasicClocks(
          blob,
          providers: UnsafeBufferPointer(start: providers.baseAddress, count: tables.providerCount),
          into: rows, scratchNodes: clockScratch)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try decoded.get(), count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try measure(64)
    let large = try measure(1_024)
    print("devicetree basic clocks: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 4)
  }
}
