import TarwinPowerFirmware
import XCTest

private struct DecodedOperatingPointDependencies {
  var tables: DeviceTreeOperatingPointDependencyTables
  var points: [DeviceTreeOperatingPointNode]
  var dependencies: [DeviceTreeOperatingPointDependency]
  var namedElectricals: [DeviceTreeOperatingPointNamedElectrical]
}

private func decodeOperatingPointDependencies(
  _ root: TreeNode,
  pointCapacity: Int = 64,
  dependencyCapacity: Int = 64,
  depthCapacity: Int = 16,
  namedElectricalCapacity: Int = 64
) -> Result<DecodedOperatingPointDependencies, DeviceTreeOperatingPointDependencyFailure> {
  let blob = flatten(root)
  let points = UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>.allocate(
    capacity: pointCapacity)
  let dependencies = UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>.allocate(
    capacity: dependencyCapacity)
  let scratchDependencies = UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>.allocate(
    capacity: dependencyCapacity)
  let depth = UnsafeMutableBufferPointer<DeviceTreeOperatingPointScanFrame>.allocate(
    capacity: depthCapacity)
  depth.initialize(repeating: DeviceTreeOperatingPointScanFrame())
  let namedElectricals = UnsafeMutableBufferPointer<DeviceTreeOperatingPointNamedElectrical>.allocate(
    capacity: namedElectricalCapacity)
  defer {
    points.deallocate()
    dependencies.deallocate()
    scratchDependencies.deallocate()
    depth.deallocate()
    namedElectricals.deallocate()
  }
  return deviceTreeOperatingPointDependencies(
    blob, points: points, dependencies: dependencies,
    scratchDependencies: scratchDependencies, scratchNodes: depth,
    namedElectricals: namedElectricals
  ).map { tables in
    DecodedOperatingPointDependencies(
      tables: tables,
      points: Array(points[0..<tables.pointCount]),
      dependencies: Array(dependencies[0..<tables.dependencyCount]),
      namedElectricals: Array(namedElectricals[0..<tables.namedElectricalCount]))
  }
}

private func operatingPoint(
  _ name: String, handle: UInt32? = nil, frequencyHz: UInt64? = nil,
  level: UInt32? = nil, required: [UInt32] = [], status: String? = nil,
  extra: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = []
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if let frequencyHz {
    properties.append(
      ("opp-hz", .cells([UInt32(frequencyHz >> 32), UInt32(frequencyHz & 0xffff_ffff)])))
  }
  if let level { properties.append(("opp-level", .cells([level]))) }
  if !required.isEmpty { properties.append(("required-opps", .cells(required))) }
  if let status { properties.append(("status", .text(status))) }
  properties.append(contentsOf: extra)
  return TreeNode(name, properties)
}

private func operatingPointTable(
  _ name: String, _ points: [TreeNode], status: String? = nil,
  extra: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("compatible", .text("operating-points-v2"))]
  if let status { properties.append(("status", .text(status))) }
  properties.append(contentsOf: extra)
  return TreeNode(name, properties, points)
}

private func dependencyBoard() -> TreeNode {
  TreeNode(
    "", [],
    [
      operatingPointTable(
        "cpu-opp-table",
        [
          operatingPoint(
            "opp-600mhz", handle: 10, frequencyHz: 600_000_000, required: [30]),
          operatingPoint(
            "opp-1200mhz", handle: 11, frequencyHz: 1_200_000_000, required: [30, 40]),
        ]),
      operatingPointTable(
        "interconnect-opp-table",
        [operatingPoint("icc-low", handle: 30, level: 1)]),
      operatingPointTable(
        "display-domain-opp-table",
        [operatingPoint("display-performance", handle: 40, level: 7)]),
    ])
}

final class DeviceTreeOperatingPointDependencyTests: XCTestCase {
  func testRequiredOperatingPointsDecodeExactForwardEvidence() throws {
    let tree = dependencyBoard()
    let blob = flatten(tree)
    let decoded = try decodeOperatingPointDependencies(tree).get()

    XCTAssertEqual(decoded.tables.pointCount, 4)
    XCTAssertEqual(decoded.tables.dependencyCount, 3)
    XCTAssertEqual(decoded.points.map(\.handle), [10, 11, 30, 40])
    XCTAssertEqual(decoded.points[0].frequencyHz(blob, at: 0), 600_000_000)
    XCTAssertNil(decoded.points[0].frequencyHz(blob, at: 1))
    XCTAssertEqual(decoded.points[2].performanceLevel, 1)
    XCTAssertTrue(decoded.points[0].isNamed("opp-600mhz", in: blob))
    XCTAssertTrue(decoded.points[0].tableIsNamed("cpu-opp-table", in: blob))

    let first = decoded.dependencies[0]
    XCTAssertTrue(first.sourceIsNamed("opp-600mhz", in: blob))
    XCTAssertTrue(first.targetIsNamed("icc-low", in: blob))
    XCTAssertEqual(first.sourceHandle, 10)
    XCTAssertEqual(first.targetHandle, 30)
    XCTAssertEqual(first.referenceIndex, 0)
    XCTAssertNotEqual(first.referenceOffset, 0)

    let second = decoded.dependencies[1]
    let third = decoded.dependencies[2]
    XCTAssertTrue(second.sourceIsNamed("opp-1200mhz", in: blob))
    XCTAssertTrue(third.sourceIsNamed("opp-1200mhz", in: blob))
    XCTAssertEqual(second.referenceIndex, 0)
    XCTAssertEqual(third.referenceIndex, 1)
    XCTAssertEqual(second.targetHandle, 30)
    XCTAssertEqual(third.targetHandle, 40)
    XCTAssertLessThan(second.referenceOffset, third.referenceOffset)
  }

  func testBandwidthOperatingPointsDecodeExactPeakAndAverageEvidence() throws {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("device-fast", handle: 1, frequencyHz: 1_000, required: [20])]),
        operatingPointTable(
          "fabric-opp-table",
          [
            operatingPoint(
              "fabric-fast", handle: 20,
              extra: [
                ("opp-peak-kBps", .cells([800_000, 400_000])),
                ("opp-avg-kBps", .cells([500_000, 200_000])),
              ])
          ]),
      ])
    let blob = flatten(tree)
    let decoded = try decodeOperatingPointDependencies(tree).get()
    XCTAssertEqual(decoded.tables.pointCount, 2)
    XCTAssertEqual(decoded.tables.dependencyCount, 1)
    let fabric = decoded.points[1]
    XCTAssertNil(fabric.frequencyHz(blob, at: 0))
    XCTAssertEqual(fabric.peakBandwidthKBps(blob, at: 0), 800_000)
    XCTAssertEqual(fabric.peakBandwidthKBps(blob, at: 1), 400_000)
    XCTAssertNil(fabric.peakBandwidthKBps(blob, at: 2))
    XCTAssertEqual(fabric.averageBandwidthKBps(blob, at: 0), 500_000)
    XCTAssertEqual(fabric.averageBandwidthKBps(blob, at: 1), 200_000)
  }

  func testElectricalEvidencePreservesSupplyCellsAndRanges() throws {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "device-fixed", handle: 1, frequencyHz: 100_000_000,
              extra: [
                ("opp-microvolt", .cells([600_000])),
                ("opp-microamp", .cells([8_000])),
                ("opp-microwatt", .cells([20_000])),
                ("clock-latency-ns", .cells([4_000])),
                ("turbo-mode", .empty),
                ("opp-suspend", .empty),
              ]),
            operatingPoint(
              "device-dual", handle: 2, frequencyHz: 200_000_000,
              extra: [
                ("opp-microvolt", .cells([800_000, 900_000])),
                ("opp-microamp", .cells([12_000, 0])),
                ("opp-microwatt", .cells([30_000, 0])),
              ]),
            operatingPoint(
              "device-ranged", handle: 3, frequencyHz: 300_000_000,
              extra: [("opp-microvolt", .cells([1_000_000, 900_000, 1_100_000]))]),
            operatingPoint(
              "device-inverted", handle: 4, frequencyHz: 400_000_000,
              extra: [("opp-microvolt", .cells([1_000_000, 1_100_000, 900_000]))]),
          ])
      ])
    let blob = flatten(tree)
    let decoded = try decodeOperatingPointDependencies(tree).get()
    XCTAssertEqual(decoded.tables.pointCount, 4)

    let fixed = decoded.points[0]
    XCTAssertEqual(fixed.voltageCount, 1)
    XCTAssertEqual(fixed.voltageCell(blob, at: 0), 600_000)
    XCTAssertNil(fixed.voltageCell(blob, at: 1))
    let fixedVoltage = fixed.voltage(blob, supply: 0, supplyCount: 1)
    XCTAssertEqual(fixedVoltage?.target, 600_000)
    XCTAssertEqual(fixedVoltage?.minimum, 600_000)
    XCTAssertEqual(fixedVoltage?.maximum, 600_000)
    XCTAssertEqual(fixed.currentMicroamps(blob, supply: 0, supplyCount: 1), 8_000)
    XCTAssertEqual(fixed.powerMicrowatts(blob, supply: 0, supplyCount: 1), 20_000)
    XCTAssertEqual(fixed.transitionLatencyNS, 4_000)
    XCTAssertTrue(fixed.turbo)
    XCTAssertTrue(fixed.suspend)

    let dual = decoded.points[1]
    XCTAssertEqual(dual.transitionLatencyNS, 0)
    XCTAssertFalse(dual.turbo)
    XCTAssertFalse(dual.suspend)
    XCTAssertEqual(dual.voltageCount, 2)
    XCTAssertNil(dual.voltage(blob, supply: 0, supplyCount: 1))
    XCTAssertEqual(dual.voltage(blob, supply: 0, supplyCount: 2)?.target, 800_000)
    XCTAssertEqual(dual.voltage(blob, supply: 1, supplyCount: 2)?.target, 900_000)
    XCTAssertEqual(dual.currentMicroamps(blob, supply: 0, supplyCount: 2), 12_000)
    // Zero is the binding's explicit regulator-current-not-required marker.
    XCTAssertEqual(dual.currentMicroamps(blob, supply: 1, supplyCount: 2), 0)
    XCTAssertEqual(dual.powerMicrowatts(blob, supply: 0, supplyCount: 2), 30_000)
    XCTAssertEqual(dual.powerMicrowatts(blob, supply: 1, supplyCount: 2), 0)
    XCTAssertNil(dual.currentMicroamps(blob, supply: 0, supplyCount: 1))
    XCTAssertNil(dual.powerMicrowatts(blob, supply: 0, supplyCount: 1))

    let ranged = decoded.points[2]
    let triplet = ranged.voltage(blob, supply: 0, supplyCount: 1)
    XCTAssertEqual(ranged.voltageCount, 3)
    XCTAssertEqual(triplet?.target, 1_000_000)
    XCTAssertEqual(triplet?.minimum, 900_000)
    XCTAssertEqual(triplet?.maximum, 1_100_000)

    // Range consistency is enforced once composition supplies the grouping;
    // the immutable cells remain readable either way.
    let inverted = decoded.points[3]
    XCTAssertNil(inverted.voltage(blob, supply: 0, supplyCount: 1))
    XCTAssertEqual(inverted.voltageCell(blob, at: 0), 1_000_000)
    XCTAssertEqual(inverted.voltageCell(blob, at: 2), 900_000)
  }

  func testNamedElectricalEvidenceIsExactAndSelectsPerPointFallback() throws {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "device-low", handle: 1, frequencyHz: 100_000_000,
              extra: [
                ("opp-microvolt", .cells([600_000])),
                ("opp-microamp", .cells([8_000])),
                ("opp-microwatt", .cells([20_000])),
                ("opp-microvolt-performance", .cells([700_000, 650_000, 750_000])),
                ("opp-microamp-performance", .cells([12_000])),
                ("opp-microwatt-performance", .cells([35_000])),
              ]),
            operatingPoint(
              "device-middle", handle: 2, frequencyHz: 200_000_000,
              extra: [
                ("opp-microvolt", .cells([800_000])),
                ("opp-microamp", .cells([15_000])),
              ]),
            operatingPoint(
              "device-high", handle: 3, frequencyHz: 300_000_000,
              extra: [("opp-microvolt-performance", .cells([1_000_000]))]),
          ])
      ])
    let blob = flatten(tree)
    let decoded = try decodeOperatingPointDependencies(tree).get()
    XCTAssertEqual(decoded.tables.pointCount, 3)
    XCTAssertEqual(decoded.tables.namedElectricalCount, 4)
    let low = decoded.points[0]
    let middle = decoded.points[1]
    let high = decoded.points[2]
    XCTAssertEqual(low.namedElectricalStart, 0)
    XCTAssertEqual(low.namedElectricalCount, 3)
    XCTAssertEqual(middle.namedElectricalCount, 0)
    XCTAssertEqual(high.namedElectricalCount, 1)
    XCTAssertEqual(decoded.namedElectricals[0].kind, .voltage)
    XCTAssertTrue(decoded.namedElectricals[0].variantIsNamed("performance", in: blob))
    XCTAssertEqual(decoded.namedElectricals[0].cell(blob, at: 1), 650_000)

    decoded.namedElectricals.withUnsafeBufferPointer { named in
      let selected = low.electricalEvidence(
        blob, namedElectricals: named, kind: .voltage, variantName: "performance")
      XCTAssertEqual(selected?.namedVariant, true)
      XCTAssertEqual(selected?.cell(blob, at: 0), 700_000)
      XCTAssertEqual(selected?.cell(blob, at: 2), 750_000)
      XCTAssertEqual(
        low.electricalEvidence(
          blob, namedElectricals: named, kind: .current, variantName: "performance")?
          .cell(blob, at: 0),
        12_000)
      XCTAssertEqual(
        low.electricalEvidence(
          blob, namedElectricals: named, kind: .power, variantName: "performance")?
          .cell(blob, at: 0),
        35_000)

      let fallback = middle.electricalEvidence(
        blob, namedElectricals: named, kind: .voltage, variantName: "performance")
      XCTAssertEqual(fallback?.namedVariant, false)
      XCTAssertEqual(fallback?.cell(blob, at: 0), 800_000)
      let namedOnly = high.electricalEvidence(
        blob, namedElectricals: named, kind: .voltage, variantName: "performance")
      XCTAssertEqual(namedOnly?.namedVariant, true)
      XCTAssertEqual(namedOnly?.cell(blob, at: 0), 1_000_000)
      XCTAssertNil(
        high.electricalEvidence(
          blob, namedElectricals: named, kind: .voltage, variantName: "efficiency"))
    }
  }

  func testTableSharingIsExactPresenceOnlyEvidence() throws {
    let shared = TreeNode(
      "", [],
      [
        operatingPointTable(
          "shared-opp-table",
          [operatingPoint("shared-point", handle: 1, frequencyHz: 1_000)],
          extra: [("opp-shared", .empty)]),
        operatingPointTable(
          "independent-opp-table",
          [operatingPoint("independent-point", handle: 2, frequencyHz: 2_000)]),
      ])
    let decoded = try decodeOperatingPointDependencies(shared).get()
    XCTAssertEqual(decoded.points.map(\.tableShared), [true, false])

    let malformedShared: [[(String, TreeNode.Value)]] = [
      [("opp-shared", .cells([1]))],
      [("opp-shared", .empty), ("opp-shared", .empty)],
    ]
    for properties in malformedShared {
      let malformed = TreeNode(
        "", [],
        [
          operatingPointTable(
            "bad-opp-table",
            [operatingPoint("bad-point", handle: 1, frequencyHz: 1_000)],
            extra: properties)
        ])
      XCTAssertEqual(decodeOperatingPointDependencies(malformed).failure, .malformedPoint)
    }

    let outsideTable = TreeNode(
      "", [],
      [
        TreeNode("implementation", [("opp-shared", .cells([1]))]),
        operatingPointTable(
          "good-opp-table",
          [operatingPoint("good-point", handle: 1, frequencyHz: 1_000)]),
      ])
    XCTAssertNoThrow(try decodeOperatingPointDependencies(outsideTable).get())
  }

  func testMalformedElectricalEvidenceIsRejected() {
    func refusal(_ properties: [(String, TreeNode.Value)]) -> DeviceTreeOperatingPointDependencyFailure? {
      let tree = TreeNode(
        "", [],
        [
          operatingPointTable(
            "device-opp-table",
            [operatingPoint("bad", handle: 1, frequencyHz: 1_000, extra: properties)])
        ])
      return decodeOperatingPointDependencies(tree).failure
    }

    XCTAssertEqual(refusal([("opp-microvolt", .cells([]))]), .malformedPoint)
    XCTAssertEqual(refusal([("opp-microvolt", .bytes([1, 2]))]), .malformedPoint)
    XCTAssertEqual(
      refusal([("opp-microvolt", .cells(Array(repeating: 1_000_000, count: 10)))]),
      .malformedPoint)
    XCTAssertEqual(
      refusal([("opp-microvolt", .cells(Array(repeating: 1_000_000, count: 25)))]),
      .malformedPoint)
    XCTAssertEqual(
      refusal([
        ("opp-microvolt", .cells([1_000_000])), ("opp-microvolt", .cells([1_000_000])),
      ]), .malformedPoint)
    XCTAssertEqual(refusal([("opp-microamp", .cells([]))]), .malformedPoint)
    XCTAssertEqual(
      refusal([("opp-microamp", .cells(Array(repeating: 1_000, count: 9)))]), .malformedPoint)
    XCTAssertEqual(
      refusal([
        ("opp-microamp", .cells([1_000])), ("opp-microamp", .cells([1_000])),
      ]), .malformedPoint)
    XCTAssertEqual(refusal([("opp-microwatt", .cells([]))]), .malformedPoint)
    XCTAssertEqual(
      refusal([("opp-microwatt", .cells(Array(repeating: 1_000, count: 9)))]), .malformedPoint)
    XCTAssertEqual(
      refusal([
        ("opp-microwatt", .cells([1_000])), ("opp-microwatt", .cells([1_000])),
      ]), .malformedPoint)
    XCTAssertEqual(refusal([("clock-latency-ns", .cells([]))]), .malformedPoint)
    XCTAssertEqual(refusal([("clock-latency-ns", .cells([1, 2]))]), .malformedPoint)
    XCTAssertEqual(
      refusal([
        ("clock-latency-ns", .cells([1])), ("clock-latency-ns", .cells([1])),
      ]), .malformedPoint)
    XCTAssertEqual(refusal([("turbo-mode", .cells([1]))]), .malformedPoint)
    XCTAssertEqual(refusal([("turbo-mode", .empty), ("turbo-mode", .empty)]), .malformedPoint)
    XCTAssertEqual(refusal([("opp-suspend", .cells([1]))]), .malformedPoint)
    XCTAssertEqual(refusal([("opp-suspend", .empty), ("opp-suspend", .empty)]), .malformedPoint)
    XCTAssertEqual(refusal([("opp-microvolt-", .cells([700_000]))]), .malformedPoint)
    XCTAssertEqual(refusal([("opp-microvolt-performance", .cells([]))]), .malformedPoint)
    XCTAssertEqual(refusal([("opp-microvolt-performance", .bytes([1, 2]))]), .malformedPoint)
    XCTAssertEqual(
      refusal([("opp-microvolt-performance", .cells(Array(repeating: 1_000_000, count: 10)))]),
      .malformedPoint)
    XCTAssertEqual(
      refusal([("opp-microamp-performance", .cells(Array(repeating: 1_000, count: 9)))]),
      .malformedPoint)
    XCTAssertEqual(
      refusal([("opp-microwatt-performance", .cells(Array(repeating: 1_000, count: 9)))]),
      .malformedPoint)
    XCTAssertEqual(
      refusal([
        ("opp-microvolt-performance", .cells([700_000])),
        ("opp-microvolt-performance", .cells([700_000])),
      ]),
      .malformedPoint)
  }

  func testNamedElectricalStorageCapacityIsExact() {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "device", handle: 1, frequencyHz: 100_000_000,
              extra: [("opp-microvolt-performance", .cells([700_000]))])
          ])
      ])
    XCTAssertEqual(
      decodeOperatingPointDependencies(tree, namedElectricalCapacity: 0).failure, .capacity)
    XCTAssertNoThrow(
      try decodeOperatingPointDependencies(tree, namedElectricalCapacity: 1).get())
  }

  func testFrequencyCardinalityBoundary() throws {
    let wide = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "wide", handle: 1,
              extra: [("opp-hz", .cells(Array(repeating: 1, count: 64)))])
          ])
      ])
    let wideBlob = flatten(wide)
    let decoded = try decodeOperatingPointDependencies(wide).get()
    XCTAssertEqual(decoded.points[0].frequencyCount, 32)
    XCTAssertEqual(decoded.points[0].frequencyHz(wideBlob, at: 31), 0x1_0000_0001)
    XCTAssertNil(decoded.points[0].frequencyHz(wideBlob, at: 32))

    let tooWide = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "bad", handle: 1,
              extra: [("opp-hz", .cells(Array(repeating: 1, count: 66)))])
          ])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(tooWide).failure, .malformedPoint)
  }

  func testSupportedHardwareSubgroupsMatchByHierarchy() throws {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "fast", handle: 1, frequencyHz: 1_000,
              extra: [("opp-supported-hw", .cells([1, 3, 2, 1]))]),
            operatingPoint("unrestricted", handle: 2, frequencyHz: 2_000),
          ])
      ])
    let blob = flatten(tree)
    let decoded = try decodeOperatingPointDependencies(tree).get()
    let point = decoded.points[0]
    XCTAssertEqual(point.supportedHardwareCell(blob, at: 0), 1)
    XCTAssertEqual(point.supportedHardwareCell(blob, at: 3), 1)
    XCTAssertNil(point.supportedHardwareCell(blob, at: 4))
    var masks: [UInt32] = [2, 1]
    masks.withUnsafeBufferPointer { mask in
      XCTAssertEqual(point.supportsHardware(blob, masks: mask, levels: 2), true)
      XCTAssertEqual(decoded.points[1].supportsHardware(blob, masks: mask, levels: 2), true)
      XCTAssertNil(point.supportsHardware(blob, masks: mask, levels: 3))
      XCTAssertNil(point.supportsHardware(blob, masks: mask, levels: -1))
    }
    masks[0] = 4
    masks.withUnsafeBufferPointer { mask in
      XCTAssertEqual(point.supportsHardware(blob, masks: mask, levels: 2), false)
    }
  }

  func testSupportedHardwareAcceptsTheBindingsFlattenedSubgroupCapacity() throws {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "wide", handle: 1, frequencyHz: 1_000,
              extra: [("opp-supported-hw", .cells(Array(repeating: 1, count: 33)))]),
            operatingPoint(
              "widest", handle: 2, frequencyHz: 2_000,
              extra: [("opp-supported-hw", .cells(Array(repeating: 1, count: 128)))]),
            operatingPoint(
              "five-level-shape", handle: 3, frequencyHz: 3_000,
              extra: [("opp-supported-hw", .cells(Array(repeating: 1, count: 5)))]),
          ])
      ])
    let blob = flatten(tree)
    let decoded = try decodeOperatingPointDependencies(tree).get()
    XCTAssertEqual(decoded.points.map(\.supportedHardwareCount), [33, 128, 5])
    XCTAssertEqual(decoded.points[0].supportedHardwareCell(blob, at: 32), 1)
    XCTAssertEqual(decoded.points[1].supportedHardwareCell(blob, at: 127), 1)
    [UInt32(1), 1, 1].withUnsafeBufferPointer { masks in
      XCTAssertEqual(decoded.points[0].supportsHardware(blob, masks: masks, levels: 3), true)
    }
    [UInt32(1), 1, 1, 1].withUnsafeBufferPointer { masks in
      XCTAssertEqual(decoded.points[1].supportsHardware(blob, masks: masks, levels: 4), true)
    }
    [UInt32(1)].withUnsafeBufferPointer { masks in
      XCTAssertNil(decoded.points[1].supportsHardware(blob, masks: masks, levels: 1))
    }
    [UInt32(1), 1, 1, 1, 1].withUnsafeBufferPointer { masks in
      XCTAssertNil(decoded.points[2].supportsHardware(blob, masks: masks, levels: 5))
    }
  }

  func testMalformedBandwidthShapesAreRejected() {
    let averageWithoutPeak = TreeNode(
      "", [],
      [
        operatingPointTable(
          "fabric-opp-table",
          [operatingPoint("bad", handle: 1, extra: [("opp-avg-kBps", .cells([1]))])])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(averageWithoutPeak).failure, .malformedPoint)

    let mismatchedCounts = TreeNode(
      "", [],
      [
        operatingPointTable(
          "fabric-opp-table",
          [
            operatingPoint(
              "bad", handle: 1,
              extra: [
                ("opp-peak-kBps", .cells([1, 2])), ("opp-avg-kBps", .cells([1])),
              ])
          ])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(mismatchedCounts).failure, .malformedPoint)

    let emptyPeak = TreeNode(
      "", [],
      [
        operatingPointTable(
          "fabric-opp-table",
          [operatingPoint("bad", handle: 1, extra: [("opp-peak-kBps", .cells([]))])])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(emptyPeak).failure, .malformedPoint)

    let duplicatedPeak = TreeNode(
      "", [],
      [
        operatingPointTable(
          "fabric-opp-table",
          [
            operatingPoint(
              "bad", handle: 1,
              extra: [
                ("opp-peak-kBps", .cells([1])), ("opp-peak-kBps", .cells([2])),
              ])
          ])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(duplicatedPeak).failure, .malformedPoint)

    let tooManyPaths = TreeNode(
      "", [],
      [
        operatingPointTable(
          "fabric-opp-table",
          [
            operatingPoint(
              "bad", handle: 1,
              extra: [("opp-peak-kBps", .cells(Array(repeating: 1, count: 33)))])
          ])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(tooManyPaths).failure, .malformedPoint)

    let badHardwareShape = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "bad", handle: 1, frequencyHz: 1_000,
              extra: [("opp-supported-hw", .bytes([1, 2, 3]))])
          ])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(badHardwareShape).failure, .malformedPoint)

    let tooMuchHardware = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "bad", handle: 1, frequencyHz: 1_000,
              extra: [("opp-supported-hw", .cells(Array(repeating: 1, count: 129)))])
          ])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(tooMuchHardware).failure, .malformedPoint)
  }

  func testHandlelessSourceCanDependOnNamedTarget() throws {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("device-fast", frequencyHz: 50_000_000, required: [20])]),
        operatingPointTable(
          "fabric-opp-table",
          [operatingPoint("fabric-fast", handle: 20, level: 4)]),
      ])
    let decoded = try decodeOperatingPointDependencies(tree).get()
    XCTAssertEqual(decoded.tables.pointCount, 2)
    XCTAssertEqual(decoded.tables.dependencyCount, 1)
    XCTAssertEqual(decoded.dependencies[0].sourceHandle, 0)
    XCTAssertEqual(decoded.dependencies[0].targetHandle, 20)
  }

  func testReferencesToUnknownDisabledOrSameTablePointsAreRejected() {
    let unknown = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("device-fast", handle: 1, frequencyHz: 1_000, required: [99])])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(unknown).failure, .malformedReference)

    let disabledTarget = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("device-fast", handle: 1, frequencyHz: 1_000, required: [20])]),
        operatingPointTable(
          "fabric-opp-table",
          [operatingPoint("fabric-fast", handle: 20, level: 4, status: "disabled")]),
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(disabledTarget).failure, .malformedReference)

    let sameTable = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint("device-slow", handle: 1, frequencyHz: 1_000),
            operatingPoint("device-fast", handle: 2, frequencyHz: 2_000, required: [1]),
          ])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(sameTable).failure, .malformedReference)
  }

  func testOnePropertyMayNotNameTwoPointsOfOneTargetTable() {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("device-fast", handle: 1, frequencyHz: 1_000, required: [20, 21])]),
        operatingPointTable(
          "fabric-opp-table",
          [
            operatingPoint("fabric-slow", handle: 20, level: 1),
            operatingPoint("fabric-fast", handle: 21, level: 2),
          ]),
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(tree).failure, .malformedReference)
  }

  func testDisabledSourcesProduceNoDependenciesAndDoNotValidateTargets() throws {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [
            operatingPoint(
              "device-fast", handle: 1, frequencyHz: 1_000, required: [99],
              status: "disabled")
          ])
      ])
    let decoded = try decodeOperatingPointDependencies(tree).get()
    XCTAssertEqual(decoded.tables.pointCount, 1)
    XCTAssertEqual(decoded.tables.dependencyCount, 0)
    XCTAssertFalse(decoded.points[0].enabled)
  }

  func testMalformedPointShapesAndDuplicatePhandlesAreRejected() {
    let badFrequency = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("bad", handle: 1, extra: [("opp-hz", .cells([1]))])])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(badFrequency).failure, .malformedPoint)

    let badRequiredShape = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("bad", handle: 1, extra: [("required-opps", .bytes([1, 2, 3]))])])
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(badRequiredShape).failure, .malformedPoint)

    let missingPerformanceIdentity = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("bad", handle: 1)])
      ])
    XCTAssertEqual(
      decodeOperatingPointDependencies(missingPerformanceIdentity).failure, .malformedPoint)

    let duplicatedHandle = TreeNode(
      "", [],
      [
        operatingPointTable(
          "first-opp-table", [operatingPoint("first", handle: 7, frequencyHz: 1)]),
        operatingPointTable(
          "second-opp-table", [operatingPoint("second", handle: 7, level: 1)]),
      ])
    XCTAssertEqual(decodeOperatingPointDependencies(duplicatedHandle).failure, .malformedPoint)
  }

  func testOutputAndDepthCapacitiesAreExact() {
    let tree = dependencyBoard()
    XCTAssertEqual(decodeOperatingPointDependencies(tree, pointCapacity: 3).failure, .capacity)
    XCTAssertEqual(decodeOperatingPointDependencies(tree, dependencyCapacity: 2).failure, .capacity)
    XCTAssertEqual(decodeOperatingPointDependencies(tree, depthCapacity: 1).failure, .capacity)
  }

  func testAReferenceFailureLeavesDependencyOutputStorageUntouched() {
    let tree = TreeNode(
      "", [],
      [
        operatingPointTable(
          "device-opp-table",
          [operatingPoint("device-fast", handle: 1, frequencyHz: 1_000, required: [99])])
      ])
    let blob = flatten(tree)
    let points = UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>.allocate(capacity: 1)
    let output = UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>.allocate(capacity: 1)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>.allocate(capacity: 1)
    let depth = UnsafeMutableBufferPointer<DeviceTreeOperatingPointScanFrame>.allocate(capacity: 4)
    depth.initialize(repeating: DeviceTreeOperatingPointScanFrame())
    defer {
      points.deallocate()
      output.deallocate()
      scratch.deallocate()
      depth.deallocate()
    }
    let bytes = UnsafeMutableRawBufferPointer(
      start: output.baseAddress, count: MemoryLayout<DeviceTreeOperatingPointDependency>.stride)
    bytes.initializeMemory(as: UInt8.self, repeating: 0xa5)
    XCTAssertEqual(
      deviceTreeOperatingPointDependencies(
        blob, points: points, dependencies: output,
        scratchDependencies: scratch, scratchNodes: depth
      ).failure,
      .malformedReference)
    XCTAssertEqual(bytes[0], 0xa5)
  }

  /// Dependency validation bisects the sorted point table once per reference
  /// rather than scanning every operating point once per edge.
  func testDecodeScalesWithOperatingPointDependencies() throws {
    func tree(_ edgeCount: Int) -> TreeNode {
      var sources: [TreeNode] = []
      var targets: [TreeNode] = []
      for index in 0..<edgeCount {
        let sourceHandle = UInt32(index + 1)
        let targetHandle = UInt32(10_000 + index)
        sources.append(
          operatingPoint(
            "source-\(index)", handle: sourceHandle,
            frequencyHz: UInt64(100_000_000 + index), required: [targetHandle]))
        targets.append(
          operatingPoint("target-\(index)", handle: targetHandle, level: UInt32(index % 8)))
      }
      return TreeNode(
        "", [],
        [
          operatingPointTable("source-opp-table", sources),
          operatingPointTable("target-opp-table", targets),
        ])
    }
    func nanosecondsPerEdge(_ edgeCount: Int) throws -> Double {
      let blob = flatten(tree(edgeCount))
      let points = UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>.allocate(
        capacity: edgeCount * 2)
      let dependencies = UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>.allocate(
        capacity: edgeCount)
      let scratchDependencies = UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>.allocate(
        capacity: edgeCount)
      let depth = UnsafeMutableBufferPointer<DeviceTreeOperatingPointScanFrame>.allocate(
        capacity: 4)
      depth.initialize(repeating: DeviceTreeOperatingPointScanFrame())
      defer {
        points.deallocate()
        dependencies.deallocate()
        scratchDependencies.deallocate()
        depth.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = deviceTreeOperatingPointDependencies(
          blob, points: points, dependencies: dependencies,
          scratchDependencies: scratchDependencies, scratchNodes: depth)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try result.get().dependencyCount, edgeCount)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(edgeCount))
      }
      return best
    }
    let small = try nanosecondsPerEdge(64)
    let large = try nanosecondsPerEdge(1_024)
    print("devicetree operating-point dependencies: \(small) ns/edge at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 100) * 8)
  }
}
