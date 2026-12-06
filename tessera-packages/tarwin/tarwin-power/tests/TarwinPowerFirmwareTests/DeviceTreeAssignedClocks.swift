import TarwinPowerFirmware
import XCTest

private struct DecodedAssignedClocks {
  var count: Int
  var rows: [DeviceTreeAssignedClock]
}

private enum AssignedClockDecodeSetup: Error {
  case clockLinks
}

private func clockProvider(
  _ name: String, handle: UInt32, cells: UInt32, status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("#clock-cells", .cells([cells])),
    ("phandle", .cells([handle])),
  ]
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func assignedConsumer(
  _ name: String,
  assigned: [UInt32]? = nil,
  parents: [UInt32]? = nil,
  rates: [UInt32]? = nil,
  status: String? = nil,
  extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties = extraProperties
  if let assigned { properties.append(("assigned-clocks", .cells(assigned))) }
  if let parents { properties.append(("assigned-clock-parents", .cells(parents))) }
  if let rates { properties.append(("assigned-clock-rates", .cells(rates))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func decodeAssignedClocks(
  _ root: TreeNode,
  rowCapacity: Int = 256,
  providerCapacity: Int = 256,
  referenceCapacity: Int = 256,
  scratchCapacity: Int = 16
) -> Result<DecodedAssignedClocks, DeviceTreeAssignedClockFailure> {
  let blob = flatten(root)
  let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(
    capacity: providerCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
    capacity: referenceCapacity)
  // Clock-link validation has its own scratch. Keep it deep enough for the
  // fixture so a small `scratchCapacity` exercises the assignment decoder's
  // capacity failure rather than failing before it is called.
  let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(
    capacity: max(scratchCapacity, 4))
  let rows = UnsafeMutableBufferPointer<DeviceTreeAssignedClock>.allocate(capacity: rowCapacity)
  let assignedScratch = UnsafeMutableBufferPointer<DeviceTreeAssignedClockScanFrame>.allocate(
    capacity: scratchCapacity)
  linkScratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
  assignedScratch.initialize(repeating: DeviceTreeAssignedClockScanFrame())
  defer {
    providers.deallocate()
    references.deallocate()
    linkScratch.deallocate()
    rows.deallocate()
    assignedScratch.deallocate()
  }

  guard let links = try? deviceTreeClocks(
    blob, providers: providers, references: references, scratchNodes: linkScratch
  ).get() else {
    return .failure(.malformedTree)
  }
  let providerPrefix = UnsafeBufferPointer(
    start: providers.baseAddress, count: links.providerCount)
  return deviceTreeAssignedClocks(
    blob, providers: providerPrefix, into: rows, scratchNodes: assignedScratch
  ).map {
    DecodedAssignedClocks(count: $0, rows: Array(rows[0..<$0]))
  }
}

final class DeviceTreeAssignedClockTests: XCTestCase {
  func testAssignmentsDecodeExactClockParentAndRateRows() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("fixed", handle: 4, cells: 0),
        clockProvider("mux", handle: 9, cells: 2),
        clockProvider("pll", handle: 12, cells: 1),
        assignedConsumer(
          "gpu@0",
          assigned: [4, 9, 7, 3],
          parents: [12, 1, 0],
          rates: [80_000_000, 0]),
      ])
    let decoded = try decodeAssignedClocks(tree).get()
    let blob = flatten(tree)

    XCTAssertEqual(decoded.count, 2)
    XCTAssertEqual(decoded.rows.map(\.index), [0, 1])
    XCTAssertTrue(decoded.rows.allSatisfy { $0.consumerIsNamed("gpu@0", in: blob) })

    XCTAssertEqual(decoded.rows[0].clock.providerHandle, 4)
    XCTAssertEqual(decoded.rows[0].clock.specifierCells, 0)
    XCTAssertEqual(decoded.rows[0].parent?.providerHandle, 12)
    XCTAssertEqual(decoded.rows[0].parent?.specifierCell(blob, at: 0), 1)
    XCTAssertEqual(decoded.rows[0].rateHz, 80_000_000)
    XCTAssertTrue(decoded.rows[0].parentPropertyPresent)

    XCTAssertEqual(decoded.rows[1].clock.providerHandle, 9)
    XCTAssertEqual(decoded.rows[1].clock.specifierCell(blob, at: 0), 7)
    XCTAssertEqual(decoded.rows[1].clock.specifierCell(blob, at: 1), 3)
    XCTAssertNil(decoded.rows[1].parent)
    XCTAssertEqual(decoded.rows[1].rateHz, 0)
    XCTAssertTrue(decoded.rows[1].parentPropertyPresent)
  }

  func testAbsentParallelPropertiesAreDistinctFromZeroMarkers() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("fixed", handle: 4, cells: 0),
        assignedConsumer("uart@0", assigned: [4]),
      ])
    let decoded = try decodeAssignedClocks(tree).get()
    XCTAssertEqual(decoded.count, 1)
    XCTAssertFalse(decoded.rows[0].parentPropertyPresent)
    XCTAssertNil(decoded.rows[0].parent)
    XCTAssertNil(decoded.rows[0].rateHz)
  }

  func testNestedConsumersKeepTreeOrderAndEndpointWidths() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("fixed", handle: 4, cells: 0),
        clockProvider("mux", handle: 9, cells: 1),
        TreeNode(
          "soc", [],
          [
            TreeNode(
              "bus@0", [],
              [
                assignedConsumer("first@0", assigned: [4, 9, 8], rates: [1, 2]),
                assignedConsumer("second@0", assigned: [9, 6], parents: [4], rates: [3]),
              ])
          ]),
      ])
    let decoded = try decodeAssignedClocks(tree).get()
    let blob = flatten(tree)
    XCTAssertEqual(decoded.count, 3)
    XCTAssertTrue(decoded.rows[0].consumerIsNamed("first@0", in: blob))
    XCTAssertTrue(decoded.rows[2].consumerIsNamed("second@0", in: blob))
    XCTAssertEqual(decoded.rows[0].rateHz, 1)
    XCTAssertEqual(decoded.rows[1].clock.specifierCell(blob, at: 0), 8)
    XCTAssertEqual(decoded.rows[2].parent?.providerHandle, 4)
    XCTAssertEqual(decoded.rows[2].rateHz, 3)
  }

  func testDisabledConsumersProduceNoRowsAndDoNotValidateTargets() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("fixed", handle: 4, cells: 0),
        assignedConsumer("off@0", assigned: [99], status: "disabled"),
        assignedConsumer("on@0", assigned: [4]),
      ])
    let decoded = try decodeAssignedClocks(tree).get()
    XCTAssertEqual(decoded.count, 1)
    XCTAssertTrue(decoded.rows[0].consumerIsNamed("on@0", in: flatten(tree)))
  }

  func testParallelPropertiesRequireAssignedClocksAndMatchingCardinality() throws {
    let provider = clockProvider("fixed", handle: 4, cells: 0)
    let parentsAlone = TreeNode(
      "", [], [provider, assignedConsumer("device@0", parents: [4])])
    XCTAssertEqual(decodeAssignedClocks(parentsAlone).failure, .malformedAssignment)

    let ratesAlone = TreeNode(
      "", [], [provider, assignedConsumer("device@0", rates: [1])])
    XCTAssertEqual(decodeAssignedClocks(ratesAlone).failure, .malformedAssignment)

    let shortRates = TreeNode(
      "", [], [provider, assignedConsumer("device@0", assigned: [4, 4], rates: [1])])
    XCTAssertEqual(decodeAssignedClocks(shortRates).failure, .malformedAssignment)

    let longParents = TreeNode(
      "", [], [provider, assignedConsumer("device@0", assigned: [4], parents: [4, 4])])
    XCTAssertEqual(decodeAssignedClocks(longParents).failure, .malformedAssignment)
  }

  func testUnknownDisabledZeroAndTruncatedClockEndpointsAreMalformed() throws {
    let provider = clockProvider("mux", handle: 9, cells: 2)
    let unknown = TreeNode("", [], [provider, assignedConsumer("device@0", assigned: [8, 1, 2])])
    XCTAssertEqual(decodeAssignedClocks(unknown).failure, .malformedAssignment)

    let disabledProvider = clockProvider("off", handle: 8, cells: 0, status: "disabled")
    let disabled = TreeNode("", [], [disabledProvider, assignedConsumer("device@0", assigned: [8])])
    XCTAssertEqual(decodeAssignedClocks(disabled).failure, .malformedAssignment)

    let zero = TreeNode("", [], [provider, assignedConsumer("device@0", assigned: [0])])
    XCTAssertEqual(decodeAssignedClocks(zero).failure, .malformedAssignment)

    let truncated = TreeNode("", [], [provider, assignedConsumer("device@0", assigned: [9, 1])])
    XCTAssertEqual(decodeAssignedClocks(truncated).failure, .malformedAssignment)
  }

  func testMalformedTupleByteLengthsAndDuplicatePropertiesAreMalformed() throws {
    let provider = clockProvider("fixed", handle: 4, cells: 0)
    let oddBytes = TreeNode(
      "", [],
      [
        provider,
        TreeNode("device@0", [("assigned-clocks", .bytes([0, 0]))]),
      ])
    XCTAssertEqual(decodeAssignedClocks(oddBytes).failure, .malformedAssignment)

    let duplicate = TreeNode(
      "", [],
      [
        provider,
        TreeNode(
          "device@0",
          [
            ("assigned-clocks", .cells([4])),
            ("assigned-clocks", .cells([4])),
          ]),
      ])
    XCTAssertEqual(decodeAssignedClocks(duplicate).failure, .malformedAssignment)
  }

  func testShortOutputAndNodeDepthScratchAreCapacityFailures() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("fixed", handle: 4, cells: 0),
        TreeNode("soc", [], [assignedConsumer("device@0", assigned: [4])]),
      ])
    XCTAssertEqual(decodeAssignedClocks(tree, rowCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeAssignedClocks(tree, scratchCapacity: 2).failure, .capacity)
  }

  func testFailureBeforeOutputPublicationLeavesCallerStorageUntouched() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("fixed", handle: 4, cells: 0),
        assignedConsumer("first@0", assigned: [4]),
        assignedConsumer("bad@0", assigned: [99]),
      ])
    let blob = flatten(tree)
    let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 1)
    let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: 1)
    let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 4)
    let rows = UnsafeMutableBufferPointer<DeviceTreeAssignedClock>.allocate(capacity: 1)
    let assignedScratch = UnsafeMutableBufferPointer<DeviceTreeAssignedClockScanFrame>.allocate(capacity: 4)
    linkScratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
    assignedScratch.initialize(repeating: DeviceTreeAssignedClockScanFrame())
    defer {
      providers.deallocate()
      references.deallocate()
      linkScratch.deallocate()
      rows.deallocate()
      assignedScratch.deallocate()
    }
    let links = try deviceTreeClocks(
      blob, providers: providers, references: references, scratchNodes: linkScratch
    ).get()
    let endpoint = DeviceTreeClockEndpoint(providerHandle: 77, specifierOffset: 88, specifierCells: 2)
    rows.initializeElement(
      at: 0,
      to: DeviceTreeAssignedClock(
        consumerNameOffset: 1, consumerNameLength: 2, index: 99, clock: endpoint,
        parentPropertyPresent: true, parent: endpoint, rateHz: 123))
    let providerPrefix = UnsafeBufferPointer(start: providers.baseAddress, count: links.providerCount)
    XCTAssertEqual(
      deviceTreeAssignedClocks(
        blob, providers: providerPrefix, into: rows, scratchNodes: assignedScratch).failure,
      .malformedAssignment)
    XCTAssertEqual(rows[0].index, 99)
    XCTAssertEqual(rows[0].rateHz, 123)
  }

  /// The two decoder passes are linear in tree bytes and tuple cells. This
  /// benchmark keeps the 4,096-row shape proportional to the 64-row shape
  /// rather than letting provider lookup or output copying become quadratic.
  func testDecodeScalesWithAssignmentsNotWithRowsSquared() throws {
    func tree(_ rows: Int) -> TreeNode {
      var children = [clockProvider("fixed", handle: 4, cells: 0)]
      for index in 0..<rows {
        children.append(assignedConsumer("device\(index)@0", assigned: [4], rates: [UInt32(index)]))
      }
      return TreeNode("", [], children)
    }
    func nanosecondsPerRow(_ rowsCount: Int) throws -> Double {
      let root = tree(rowsCount)
      let blob = flatten(root)
      let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 1)
      let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: 1)
      let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 4)
      let rows = UnsafeMutableBufferPointer<DeviceTreeAssignedClock>.allocate(capacity: rowsCount)
      let assignedScratch = UnsafeMutableBufferPointer<DeviceTreeAssignedClockScanFrame>.allocate(capacity: 4)
      linkScratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
      assignedScratch.initialize(repeating: DeviceTreeAssignedClockScanFrame())
      defer {
        providers.deallocate()
        references.deallocate()
        linkScratch.deallocate()
        rows.deallocate()
        assignedScratch.deallocate()
      }
      let links = try deviceTreeClocks(
        blob, providers: providers, references: references, scratchNodes: linkScratch
      ).get()
      let providerPrefix = UnsafeBufferPointer(start: providers.baseAddress, count: links.providerCount)
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let decoded = try deviceTreeAssignedClocks(
          blob, providers: providerPrefix, into: rows, scratchNodes: assignedScratch
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(decoded, rowsCount)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(rowsCount))
      }
      return best
    }
    let small = try nanosecondsPerRow(64)
    let large = try nanosecondsPerRow(4_096)
    print("devicetree assigned clocks: \(small) ns/row at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
