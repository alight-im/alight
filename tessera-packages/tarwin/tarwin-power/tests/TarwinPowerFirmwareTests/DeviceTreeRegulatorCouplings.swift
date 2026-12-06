import TarwinPowerFirmware
import XCTest

private struct DecodedRegulatorCouplings {
  var count: Int
  var couplings: [DeviceTreeRegulatorCoupling]
}

private func decodeCouplings(
  _ root: TreeNode, capacity: Int = 128, nodeCapacity: Int = 128, scratchCapacity: Int = 16
) -> Result<DecodedRegulatorCouplings, DeviceTreeRegulatorCouplingFailure> {
  let blob = flatten(root)
  let output = UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>.allocate(
    capacity: capacity)
  let edges = UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>.allocate(
    capacity: capacity)
  let nodes = UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingNode>.allocate(
    capacity: nodeCapacity)
  let depth = UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingScanFrame>.allocate(
    capacity: scratchCapacity)
  nodes.initialize(repeating: DeviceTreeRegulatorCouplingNode())
  depth.initialize(repeating: DeviceTreeRegulatorCouplingScanFrame())
  defer {
    output.deallocate()
    edges.deallocate()
    nodes.deallocate()
    depth.deallocate()
  }
  return deviceTreeRegulatorCouplings(
    blob, into: output, scratchCouplings: edges, scratchNodes: nodes, scratchDepth: depth
  ).map {
    DecodedRegulatorCouplings(count: $0, couplings: Array(output[0..<$0]))
  }
}

private func couplingRail(
  _ name: String, _ handle: UInt32, coupledWith: [UInt32] = [], spread: [UInt32] = [],
  status: String? = nil, extra: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("regulator-name", .text(name))]
  properties.append(("phandle", .cells([handle])))
  if !coupledWith.isEmpty {
    properties.append(("regulator-coupled-with", .cells(coupledWith)))
  }
  if !spread.isEmpty {
    properties.append(("regulator-coupled-max-spread", .cells(spread)))
  }
  properties.append(contentsOf: extra)
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func coupledPair(spread: UInt32 = 50_000) -> TreeNode {
  TreeNode(
    "", [],
    [
      couplingRail("rail-a", 1, coupledWith: [2], spread: [spread]),
      couplingRail("rail-b", 2, coupledWith: [1], spread: [spread]),
    ])
}

final class DeviceTreeRegulatorCouplingTests: XCTestCase {
  func testReciprocalPairDecodesDirectedRowsSortedByFirmwareHandles() throws {
    let tree = coupledPair()
    let decoded = try decodeCouplings(tree).get()
    let blob = flatten(tree)
    XCTAssertEqual(decoded.count, 2)
    XCTAssertTrue(
      decoded.couplings[0].consumerHandle == 1 && decoded.couplings[0].coupledHandle == 2
        && decoded.couplings[0].consumerIsNamed("rail-a", in: blob)
        && decoded.couplings[0].coupledIsNamed("rail-b", in: blob)
        && decoded.couplings[0].referenceIndex == 0
        && decoded.couplings[0].maximumSpreadMicrovolts == 50_000)
    XCTAssertTrue(
      decoded.couplings[1].consumerHandle == 2 && decoded.couplings[1].coupledHandle == 1
        && decoded.couplings[1].consumerIsNamed("rail-b", in: blob)
        && decoded.couplings[1].coupledIsNamed("rail-a", in: blob)
        && decoded.couplings[1].maximumSpreadMicrovolts == 50_000)
  }

  func testCompleteCouplingGroupDecodesEveryDirectedReference() throws {
    let tree = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2, 3], spread: [40_000, 40_000]),
        couplingRail("rail-b", 2, coupledWith: [1, 3], spread: [40_000, 40_000]),
        couplingRail("rail-c", 3, coupledWith: [1, 2], spread: [40_000, 40_000]),
      ])
    let decoded = try decodeCouplings(tree).get()
    XCTAssertEqual(decoded.count, 6)
    XCTAssertTrue(
      decoded.couplings.allSatisfy { $0.maximumSpreadMicrovolts == 40_000 }
        && decoded.couplings.filter { $0.consumerHandle == 1 }.count == 2
        && decoded.couplings.filter { $0.consumerHandle == 2 }.count == 2
        && decoded.couplings.filter { $0.consumerHandle == 3 }.count == 2)
  }

  func testLinuxCouplingParityRejectsMissingReverseCountAndSpreadMismatch() {
    let missingReverse = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2], spread: [50_000]),
        couplingRail("rail-b", 2),
      ])
    XCTAssertEqual(decodeCouplings(missingReverse).failure, .malformedCoupling)

    let countMismatch = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2, 3], spread: [50_000, 50_000]),
        couplingRail("rail-b", 2, coupledWith: [1], spread: [50_000]),
        couplingRail("rail-c", 3, coupledWith: [1], spread: [50_000]),
      ])
    XCTAssertEqual(decodeCouplings(countMismatch).failure, .malformedCoupling)

    let spreadMismatch = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2], spread: [50_000]),
        couplingRail("rail-b", 2, coupledWith: [1], spread: [40_000]),
      ])
    XCTAssertEqual(decodeCouplings(spreadMismatch).failure, .malformedCoupling)
  }

  func testMalformedCouplingShapesAndEndpointsAreRejected() {
    let zeroSpread = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2], spread: [0]),
        couplingRail("rail-b", 2, coupledWith: [1], spread: [0]),
      ])
    XCTAssertEqual(decodeCouplings(zeroSpread).failure, .malformedCoupling)

    let selfCoupled = TreeNode(
      "", [],
      [couplingRail("rail-a", 1, coupledWith: [1], spread: [50_000])])
    XCTAssertEqual(decodeCouplings(selfCoupled).failure, .malformedCoupling)

    let unknownTarget = TreeNode(
      "", [],
      [couplingRail("rail-a", 1, coupledWith: [99], spread: [50_000])])
    XCTAssertEqual(decodeCouplings(unknownTarget).failure, .malformedCoupling)

    let spreadWithoutCoupling = TreeNode(
      "", [],
      [couplingRail("rail-a", 1, spread: [50_000])])
    XCTAssertEqual(decodeCouplings(spreadWithoutCoupling).failure, .malformedCoupling)

    let mismatchedArrays = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2], spread: [50_000, 60_000])
      ])
    XCTAssertEqual(decodeCouplings(mismatchedArrays).failure, .malformedCoupling)
  }

  func testDuplicateReferencesAndPhandlesAreRejected() {
    let duplicateReference = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2, 2], spread: [50_000, 50_000]),
        couplingRail("rail-b", 2, coupledWith: [1, 1], spread: [50_000, 50_000]),
      ])
    XCTAssertEqual(decodeCouplings(duplicateReference).failure, .malformedCoupling)

    let duplicateHandle = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2], spread: [50_000]),
        couplingRail("rail-b", 2, coupledWith: [1], spread: [50_000]),
        couplingRail("rail-c", 2),
      ])
    XCTAssertEqual(decodeCouplings(duplicateHandle).failure, .malformedCoupling)
  }

  func testDisabledConsumersProduceNoRowsAndDisabledTargetsAreMalformed() throws {
    let disabledConsumer = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2], spread: [50_000], status: "disabled"),
        couplingRail("rail-b", 2),
      ])
    XCTAssertEqual(try decodeCouplings(disabledConsumer).get().count, 0)

    let disabledTarget = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2], spread: [50_000]),
        couplingRail("rail-b", 2, status: "disabled"),
      ])
    XCTAssertEqual(decodeCouplings(disabledTarget).failure, .malformedCoupling)
  }

  func testOutputNodeAndDepthCapacitiesAreExact() {
    let tree = coupledPair()
    XCTAssertEqual(decodeCouplings(tree, capacity: 1).failure, .capacity)
    XCTAssertEqual(decodeCouplings(tree, nodeCapacity: 1).failure, .capacity)
    XCTAssertEqual(decodeCouplings(tree, scratchCapacity: 1).failure, .capacity)
  }

  func testAGraphFailureLeavesOutputStorageUntouched() {
    let tree = TreeNode(
      "", [],
      [
        couplingRail("rail-a", 1, coupledWith: [2], spread: [50_000]),
        couplingRail("rail-b", 2),
      ])
    let blob = flatten(tree)
    let output = UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>.allocate(capacity: 2)
    let edges = UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>.allocate(capacity: 2)
    let nodes = UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingNode>.allocate(capacity: 4)
    let depth = UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingScanFrame>.allocate(
      capacity: 4)
    nodes.initialize(repeating: DeviceTreeRegulatorCouplingNode())
    depth.initialize(repeating: DeviceTreeRegulatorCouplingScanFrame())
    defer {
      output.deallocate()
      edges.deallocate()
      nodes.deallocate()
      depth.deallocate()
    }
    let bytes = UnsafeMutableRawBufferPointer(
      start: output.baseAddress, count: MemoryLayout<DeviceTreeRegulatorCoupling>.stride)
    bytes.initializeMemory(as: UInt8.self, repeating: 0xa5)
    XCTAssertEqual(
      deviceTreeRegulatorCouplings(
        blob, into: output, scratchCouplings: edges, scratchNodes: nodes, scratchDepth: depth
      ).failure,
      .malformedCoupling)
    XCTAssertEqual(bytes[0], 0xa5)
  }

  /// Coupling validation sorts fixed caller-pinned node and edge tables once,
  /// then resolves references and reverse edges by binary search; it never
  /// scans the whole table once per coupling edge.
  func testDecodeScalesWithCoupledRails() throws {
    func tree(_ pairs: Int) -> TreeNode {
      var rails: [TreeNode] = []
      for index in 0..<pairs {
        let first = UInt32(index * 2 + 1)
        let second = first + 1
        rails.append(
          couplingRail(
            "rail-\(index)-a", first, coupledWith: [second], spread: [50_000]))
        rails.append(
          couplingRail(
            "rail-\(index)-b", second, coupledWith: [first], spread: [50_000]))
      }
      return TreeNode("", [], rails)
    }
    func nanosecondsPerEdge(_ pairs: Int) throws -> Double {
      let edgeCount = pairs * 2
      let blob = flatten(tree(pairs))
      let output = UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>.allocate(
        capacity: edgeCount)
      let edges = UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>.allocate(
        capacity: edgeCount)
      let nodes = UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingNode>.allocate(
        capacity: edgeCount)
      let depth = UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingScanFrame>.allocate(
        capacity: 4)
      nodes.initialize(repeating: DeviceTreeRegulatorCouplingNode())
      depth.initialize(repeating: DeviceTreeRegulatorCouplingScanFrame())
      defer {
        output.deallocate()
        edges.deallocate()
        nodes.deallocate()
        depth.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = deviceTreeRegulatorCouplings(
          blob, into: output, scratchCouplings: edges, scratchNodes: nodes, scratchDepth: depth)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try result.get(), edgeCount)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(edgeCount))
      }
      return best
    }
    let small = try nanosecondsPerEdge(64)
    let large = try nanosecondsPerEdge(1_024)
    print("devicetree regulator couplings: \(small) ns/edge at 128, \(large) at 2,048")
    XCTAssertLessThan(large, max(small, 100) * 8)
  }
}
