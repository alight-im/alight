import TarwinPowerFirmware
import XCTest

private struct DecodedOperatingPointDependencies {
  var tables: DeviceTreeOperatingPointDependencyTables
  var points: [DeviceTreeOperatingPointNode]
  var dependencies: [DeviceTreeOperatingPointDependency]
}

private func decodeOperatingPointDependencies(
  _ root: TreeNode,
  pointCapacity: Int = 64,
  dependencyCapacity: Int = 64,
  depthCapacity: Int = 16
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
  defer {
    points.deallocate()
    dependencies.deallocate()
    scratchDependencies.deallocate()
    depth.deallocate()
  }
  return deviceTreeOperatingPointDependencies(
    blob, points: points, dependencies: dependencies,
    scratchDependencies: scratchDependencies, scratchNodes: depth
  ).map { tables in
    DecodedOperatingPointDependencies(
      tables: tables,
      points: Array(points[0..<tables.pointCount]),
      dependencies: Array(dependencies[0..<tables.dependencyCount]))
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
  _ name: String, _ points: [TreeNode], status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("compatible", .text("operating-points-v2"))]
  if let status { properties.append(("status", .text(status))) }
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
