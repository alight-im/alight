import TarwinPowerFirmware
import XCTest

private struct DecodedPowerDomainPerformance {
  var linkTables: DeviceTreeFirmwareLinkTables
  var performanceTables: DeviceTreePowerDomainPerformanceTables
  var links: [DeviceTreeFirmwareReference]
  var tables: [DeviceTreeOperatingPointTableIdentity]
  var references: [DeviceTreePowerDomainPerformanceReference]
  var childIDs: [DeviceTreePowerDomainChildID]
}

private func performanceTree() -> TreeNode {
  TreeNode(
    "", [],
    [
      TreeNode(
        "parent-table", [
          ("compatible", .text("operating-points-v2")),
          ("phandle", .cells([20])),
        ]),
      TreeNode(
        "child-table", [
          ("compatible", .text("operating-points-v2")),
          ("linux,phandle", .cells([30])),
        ]),
      TreeNode(
        "pd-parent", [
          ("#power-domain-cells", .cells([1])),
          ("phandle", .cells([5])),
          ("operating-points-v2", .cells([20, 30])),
        ]),
      TreeNode(
        "pd-child", [
          ("#power-domain-cells", .cells([1])),
          ("phandle", .cells([9])),
          ("power-domains", .cells([5, 2])),
          ("operating-points-v2", .cells([30])),
          ("power-domains-child-ids", .cells([7])),
        ]),
      TreeNode("device@0", [("power-domains", .cells([9, 4]))]),
    ])
}

private func decodePerformance(
  _ root: TreeNode,
  providerCapacity: Int = 8,
  linkCapacity: Int = 8,
  tableCapacity: Int = 8,
  referenceCapacity: Int = 8,
  childIDCapacity: Int = 8,
  scratchCapacity: Int = 16
) throws -> DecodedPowerDomainPerformance {
  let blob = flatten(root)
  let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(
    capacity: providerCapacity)
  let links = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
    capacity: linkCapacity)
  let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(
    capacity: scratchCapacity)
  let tables = UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>.allocate(
    capacity: tableCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>.allocate(
    capacity: referenceCapacity)
  let childIDs = UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>.allocate(
    capacity: childIDCapacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceScanFrame>.allocate(
    capacity: scratchCapacity)
  linkScratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
  scratch.initialize(repeating: DeviceTreePowerDomainPerformanceScanFrame())
  defer {
    providers.deallocate()
    links.deallocate()
    linkScratch.deallocate()
    tables.deallocate()
    references.deallocate()
    childIDs.deallocate()
    scratch.deallocate()
  }

  let linkTables = try deviceTreePowerDomains(
    blob, providers: providers, references: links, scratchNodes: linkScratch
  ).get()
  let initializedLinks = UnsafeBufferPointer(start: links.baseAddress, count: linkTables.referenceCount)
  let performance = try deviceTreePowerDomainPerformance(
    blob,
    powerDomainReferences: initializedLinks,
    tables: tables,
    references: references,
    childIDs: childIDs,
    scratchNodes: scratch
  ).get()
  return DecodedPowerDomainPerformance(
    linkTables: linkTables,
    performanceTables: performance,
    links: Array(links[0..<linkTables.referenceCount]),
    tables: Array(tables[0..<performance.tableCount]),
    references: Array(references[0..<performance.referenceCount]),
    childIDs: Array(childIDs[0..<performance.childIDCount]))
}

private func performanceFailure(
  _ root: TreeNode,
  tableCapacity: Int = 8,
  referenceCapacity: Int = 8,
  childIDCapacity: Int = 8
) -> DeviceTreePowerDomainPerformanceFailure? {
  let blob = flatten(root)
  let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 8)
  let links = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: 8)
  let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 16)
  let tables = UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>.allocate(
    capacity: tableCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>.allocate(
    capacity: referenceCapacity)
  let childIDs = UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>.allocate(
    capacity: childIDCapacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceScanFrame>.allocate(
    capacity: 16)
  linkScratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
  scratch.initialize(repeating: DeviceTreePowerDomainPerformanceScanFrame())
  defer {
    providers.deallocate()
    links.deallocate()
    linkScratch.deallocate()
    tables.deallocate()
    references.deallocate()
    childIDs.deallocate()
    scratch.deallocate()
  }
  guard case .success(let linkTables) = deviceTreePowerDomains(
    blob, providers: providers, references: links, scratchNodes: linkScratch)
  else { return nil }
  let initializedLinks = UnsafeBufferPointer(start: links.baseAddress, count: linkTables.referenceCount)
  switch deviceTreePowerDomainPerformance(
    blob,
    powerDomainReferences: initializedLinks,
    tables: tables,
    references: references,
    childIDs: childIDs,
    scratchNodes: scratch)
  {
  case .failure(let failure): return failure
  case .success: return nil
  }
}

final class DeviceTreePowerDomainPerformanceTests: XCTestCase {
  func testPerformanceAssociationsAndChildIDsDecodeExactly() throws {
    let tree = performanceTree()
    let blob = flatten(tree)
    let decoded = try decodePerformance(tree)

    XCTAssertTrue(
      decoded.performanceTables.tableCount == 2
        && decoded.performanceTables.referenceCount == 3
        && decoded.performanceTables.childIDCount == 1
        && decoded.tables[0].handle == 20
        && decoded.tables[0].isNamed("parent-table", in: blob)
        && decoded.tables[1].handle == 30
        && decoded.tables[1].enabled)
    XCTAssertTrue(
      decoded.references[0].providerIsNamed("pd-parent", in: blob)
        && decoded.references[0].tableIsNamed("parent-table", in: blob)
        && decoded.references[0].referenceIndex == 0
        && decoded.references[1].tableHandle == 30
        && decoded.references[1].referenceIndex == 1
        && decoded.references[2].providerIsNamed("pd-child", in: blob)
        && decoded.references[2].powerDomainCells == 1
        && decoded.references[2].referenceOffset != 0)
    XCTAssertTrue(
      decoded.childIDs[0].providerIsNamed("pd-child", in: blob)
        && decoded.childIDs[0].providerHandle == 9
        && decoded.childIDs[0].referenceIndex == 0
        && decoded.childIDs[0].childID == 7
        && decoded.childIDs[0].valueOffset != 0)
  }

  func testSingleDomainProviderMustHaveExactlyOnePerformanceTable() {
    func tree(_ references: [UInt32]) -> TreeNode {
      TreeNode(
        "", [],
        [
          TreeNode(
            "opp-table", [
              ("compatible", .text("operating-points-v2")), ("phandle", .cells([20])),
            ]),
          TreeNode(
            "pd", [
              ("#power-domain-cells", .cells([0])), ("phandle", .cells([5])),
              ("operating-points-v2", .cells(references)),
            ]),
        ])
    }
    XCTAssertNoThrow(try decodePerformance(tree([20])))
    XCTAssertEqual(performanceFailure(tree([20, 20])), .malformedReference)
  }

  func testPerformanceReferenceRejectsUnknownAndDisabledTables() {
    func tree(_ tableHandle: UInt32, tableStatus: String? = nil) -> TreeNode {
      var tableProperties: [(String, TreeNode.Value)] = [
        ("compatible", .text("operating-points-v2")), ("phandle", .cells([20])),
      ]
      if let tableStatus { tableProperties.append(("status", .text(tableStatus))) }
      return TreeNode(
        "", [],
        [
          TreeNode("opp-table", tableProperties),
          TreeNode(
            "pd", [
              ("#power-domain-cells", .cells([0])), ("phandle", .cells([5])),
              ("operating-points-v2", .cells([tableHandle])),
            ]),
        ])
    }
    XCTAssertEqual(performanceFailure(tree(99)), .malformedReference)
    XCTAssertEqual(performanceFailure(tree(20, tableStatus: "disabled")), .malformedReference)
  }

  func testDisabledProviderKeepsShapeValidationButSkipsEndpointValidation() {
    let validShapeUnknownTarget = TreeNode(
      "", [],
      [
        TreeNode(
          "pd", [
            ("#power-domain-cells", .cells([0])), ("status", .text("disabled")),
            ("operating-points-v2", .cells([99])),
          ])
      ])
    XCTAssertNil(performanceFailure(validShapeUnknownTarget))

    let truncatedShape = TreeNode(
      "", [],
      [
        TreeNode(
          "pd", [
            ("#power-domain-cells", .cells([0])), ("status", .text("disabled")),
            ("operating-points-v2", .bytes([0, 0])),
          ])
      ])
    XCTAssertEqual(performanceFailure(truncatedShape), .malformedReference)
  }

  func testChildIDsRequireMultiDomainProviderAndReferenceCardinality() {
    func tree(cells: UInt32, ids: [UInt32], parentReferences: [UInt32]?) -> TreeNode {
      var childProperties: [(String, TreeNode.Value)] = [
        ("#power-domain-cells", .cells([cells])), ("phandle", .cells([9])),
      ]
      if let parentReferences {
        childProperties.append(("power-domains", .cells(parentReferences)))
      }
      childProperties.append(("power-domains-child-ids", .cells(ids)))
      return TreeNode(
        "", [],
        [
          TreeNode(
            "pd-parent", [
              ("#power-domain-cells", .cells([1])), ("phandle", .cells([5])),
            ]),
          TreeNode("pd-child", childProperties),
        ])
    }
    XCTAssertEqual(performanceFailure(tree(cells: 0, ids: [], parentReferences: nil)), .malformedReference)
    XCTAssertEqual(performanceFailure(tree(cells: 1, ids: [7], parentReferences: nil)), .malformedReference)
    XCTAssertNoThrow(try decodePerformance(tree(cells: 1, ids: [7], parentReferences: [5, 2])))
  }

  func testChildIDsOnANonProviderAreMalformed() {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "device@0", [
            ("power-domains-child-ids", .cells([7])),
          ])
      ])
    XCTAssertEqual(performanceFailure(tree), .malformedReference)
  }

  func testExtraPowerDomainLinkInputIsMalformed() throws {
    let tree = performanceTree()
    let blob = flatten(tree)
    let decoded = try decodePerformance(tree)
    let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 8)
    let links = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: 8)
    let linkScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 16)
    let tables = UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>.allocate(capacity: 8)
    let references = UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>.allocate(capacity: 8)
    let childIDs = UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>.allocate(capacity: 8)
    let scratch = UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceScanFrame>.allocate(capacity: 16)
    linkScratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
    scratch.initialize(repeating: DeviceTreePowerDomainPerformanceScanFrame())
    defer {
      providers.deallocate()
      links.deallocate()
      linkScratch.deallocate()
      tables.deallocate()
      references.deallocate()
      childIDs.deallocate()
      scratch.deallocate()
    }
    let linkTables = try deviceTreePowerDomains(
      blob, providers: providers, references: links, scratchNodes: linkScratch
    ).get()
    XCTAssertEqual(decoded.links.count, linkTables.referenceCount)

    links.initializeElement(
      at: linkTables.referenceCount,
      to: DeviceTreeFirmwareReference(
        consumerNameOffset: 1, consumerNameLength: 1, providerHandle: 5,
        specifierOffset: 0, specifierCells: 0, referenceIndex: 0,
        nameOffset: 0, nameLength: 0))
    let extra = UnsafeBufferPointer(start: links.baseAddress, count: linkTables.referenceCount + 1)
    switch deviceTreePowerDomainPerformance(
      blob,
      powerDomainReferences: extra,
      tables: tables,
      references: references,
      childIDs: childIDs,
      scratchNodes: scratch)
    {
    case .failure(let failure): XCTAssertEqual(failure, .malformedReference)
    case .success: XCTFail("extra power-domain reference input decoded")
    }
  }

  func testPowerDomainPerformanceScalesToMachineTablesAndHierarchy() throws {
    var nodes = [
      TreeNode(
        "pd-parent", [
          ("#power-domain-cells", .cells([1])), ("phandle", .cells([5])),
        ])
    ]
    for index in 0..<64 {
      let tableHandle = UInt32(200 + (index * 17) % 64)
      nodes.append(
        TreeNode(
          "opp-table-\(index)", [
            ("compatible", .text("operating-points-v2")), ("phandle", .cells([tableHandle])),
          ]))
      nodes.append(
        TreeNode(
          "pd-child-\(index)", [
            ("#power-domain-cells", .cells([1])), ("phandle", .cells([UInt32(1000 + index)])),
            ("power-domains", .cells([5, UInt32(index)])),
            ("operating-points-v2", .cells([tableHandle])),
            ("power-domains-child-ids", .cells([UInt32(index * 3)])),
          ]))
    }
    let tree = TreeNode("", [], nodes)
    let blob = flatten(tree)
    let decoded = try decodePerformance(
      tree, providerCapacity: 80, linkCapacity: 80, tableCapacity: 80,
      referenceCapacity: 80, childIDCapacity: 80, scratchCapacity: 16)

    XCTAssertTrue(
      decoded.performanceTables.tableCount == 64
        && decoded.performanceTables.referenceCount == 64
        && decoded.performanceTables.childIDCount == 64
        && decoded.tables.first?.handle == 200
        && decoded.tables.last?.handle == 263
        && decoded.references[17].providerIsNamed("pd-child-17", in: blob)
        && decoded.references[17].referenceIndex == 0
        && decoded.childIDs[63].referenceIndex == 0
        && decoded.childIDs[63].childID == 189)
  }

  func testDuplicateTableHandlesAndOutputCapacityFailExactly() {
    let duplicate = TreeNode(
      "", [],
      [
        TreeNode(
          "opp-a", [
            ("compatible", .text("operating-points-v2")), ("phandle", .cells([20])),
          ]),
        TreeNode(
          "opp-b", [
            ("compatible", .text("operating-points-v2")), ("phandle", .cells([20])),
          ]),
      ])
    XCTAssertEqual(performanceFailure(duplicate), .malformedTable)
    XCTAssertEqual(performanceFailure(performanceTree(), tableCapacity: 1), .capacity)
    XCTAssertEqual(performanceFailure(performanceTree(), referenceCapacity: 2), .capacity)
    XCTAssertEqual(performanceFailure(performanceTree(), childIDCapacity: 0), .capacity)
  }
}
